#include "DNSResolver.h"
#include "DNSLookup.h"
#include "DNSMessage.h"
#include "fs/dns.h"

#include <arpa/inet.h>
#include <arpa/nameser.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

// Keep network I/O off the guest and UI threads. Only this serial queue
// touches a listening socket. DNS-SD work runs on a bounded worker pool.
static dispatch_queue_t io_queue;
static dispatch_semaphore_t datagrams;
static dispatch_semaphore_t streams;

static size_t answer_query(const uint8_t *query, size_t length, uint8_t *answer, size_t capacity, bool tcp) {
    struct dns_message message;
    int status = dns_message_begin(&message, query, length, answer, capacity, tcp);
    if (status < 0)
        return 0;
    int rcode = status ? dns_lookup(&message) : 0;
    return dns_message_finish(&message, rcode);
}

static void receive_datagram(int fd, dispatch_source_t source) {
    uint8_t packet[4097];
    ssize_t length;
    do {
        length = recv(fd, packet, sizeof(packet), 0);
    } while (length < 0 && errno == EINTR);
    if (length <= 0 || (size_t) length == sizeof(packet))
        return;

    uint8_t *query = NULL;
    if (!dispatch_semaphore_wait(datagrams, DISPATCH_TIME_NOW)) {
        query = malloc(length);
        if (!query)
            dispatch_semaphore_signal(datagrams);
    }
    if (!query) {
        // Fail promptly if all workers are busy. Parsing stays local.
        struct dns_message message;
        uint8_t answer[DNS_UDP_LIMIT];
        int status = dns_message_begin(&message, packet, length, answer, sizeof(answer), false);
        if (status >= 0)
            send(fd, answer, dns_message_finish(&message, status ? ns_r_servfail : 0), 0);
        return;
    }
    memcpy(query, packet, length);
    dispatch_retain(source);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        uint8_t *answer = malloc(DNS_UDP_LIMIT);
        size_t size = answer ? answer_query(query, length, answer, DNS_UDP_LIMIT, false) : 0;
        free(query);
        dispatch_async(io_queue, ^{
            // A client may close while a lookup is pending. Never write to
            // a recycled descriptor or a new client that reused its port.
            if (size && !dispatch_source_testcancel(source))
                send(fd, answer, size, 0);
            free(answer);
            dispatch_release(source);
            dispatch_semaphore_signal(datagrams);
        });
    });
}

static bool transfer(int fd, uint8_t *bytes, size_t size, bool writing) {
    while (size) {
        ssize_t n = writing ? send(fd, bytes, size, 0) : recv(fd, bytes, size, 0);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            return false;
        size -= n;
        bytes += n;
    }
    return true;
}

static void serve_stream(int fd) {
    struct timeval timeout = {.tv_sec = 5};
    int yes = 1;
    if (fcntl(fd, F_SETFL, 0) < 0 ||
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) < 0 ||
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) < 0 ||
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) < 0)
        return;

    // DNS over TCP uses a two-byte length before each message. Support
    // repeated queries, including a retry after a truncated UDP response.
    uint8_t *query = malloc(UINT16_MAX);
    uint8_t *answer = malloc(UINT16_MAX + 2);
    uint16_t length;
    while (query && answer && transfer(fd, (uint8_t *) &length, 2, false)) {
        if (!length || !transfer(fd, query, ntohs(length), false))
            break;
        size_t n = answer_query(query, ntohs(length), answer + 2, UINT16_MAX, true);
        length = htons(n);
        memcpy(answer, &length, 2);
        if (!n || !transfer(fd, answer, n + 2, true))
            break;
    }
    free(query);
    free(answer);
}

static void accept_stream(int listener, uint16_t port, dispatch_source_t source) {
    struct sockaddr_in peer;
    socklen_t len = sizeof(peer);
    int fd = accept(listener, (struct sockaddr *) &peer, &len);
    if (fd < 0)
        return;
    if (peer.sin_addr.s_addr != htonl(INADDR_LOOPBACK) || peer.sin_port != port) {
        close(fd);
        return;
    }
    if (dispatch_semaphore_wait(streams, DISPATCH_TIME_NOW)) {
        close(fd);
        return;
    }
    dispatch_source_cancel(source);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        serve_stream(fd);
        close(fd);
        dispatch_semaphore_signal(streams);
    });
}

// Allocate the client's source port before the first send. Respect a port
// already chosen by the guest (e.g. dig) and the original socket family.
static uint16_t client_port(int client) {
    struct sockaddr_storage addr;
    socklen_t len = sizeof(addr);
    if (getsockname(client, (struct sockaddr *) &addr, &len) < 0)
        return 0;
    uint16_t *port;
    if (addr.ss_family == AF_INET) {
        struct sockaddr_in *v4 = (void *) &addr;
        if (v4->sin_addr.s_addr != INADDR_ANY && v4->sin_addr.s_addr != htonl(INADDR_LOOPBACK))
            return 0;
        port = &v4->sin_port;
    } else if (addr.ss_family == AF_INET6) {
        struct sockaddr_in6 *v6 = (void *) &addr;
        uint32_t loopback = htonl(INADDR_LOOPBACK);
        if (!IN6_IS_ADDR_UNSPECIFIED(&v6->sin6_addr) && !(IN6_IS_ADDR_V4MAPPED(&v6->sin6_addr) &&
                !memcmp(&v6->sin6_addr.s6_addr[12], &loopback, sizeof(loopback))))
            return 0;
        port = &v6->sin6_port;
    } else {
        return 0;
    }
    if (!*port && (bind(client, (struct sockaddr *) &addr, len) < 0 ||
            getsockname(client, (struct sockaddr *) &addr, &len) < 0))
        return 0;
    return *port;
}

static void *open_endpoint(int client, bool stream, uint16_t *port) {
    uint16_t peer_port = client_port(client);
    if (!peer_port)
        return NULL;
    int fd = socket(AF_INET, stream ? SOCK_STREAM : SOCK_DGRAM, 0);
    if (fd < 0)
        return NULL;
    struct sockaddr_in local = {
        .sin_len = sizeof(local), .sin_family = AF_INET,
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
    };
    socklen_t len = sizeof(local);
    if (fcntl(fd, F_SETFL, O_NONBLOCK) < 0 ||
            bind(fd, (struct sockaddr *) &local, len) < 0 ||
            getsockname(fd, (struct sockaddr *) &local, &len) < 0)
        goto fail;
    *port = local.sin_port;
    local.sin_port = peer_port;
    // No persistent DNS port. Only accept packets from the guest socket
    // that created this endpoint, even from other apps on this device.
    if (stream ? listen(fd, 1) < 0 : connect(fd, (struct sockaddr *) &local, len) < 0)
        goto fail;

    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, io_queue);
    if (!source)
        goto fail;
    dispatch_source_set_cancel_handler(source, ^{ close(fd); });
    dispatch_source_set_event_handler(source, ^{
        if (stream)
            accept_stream(fd, peer_port, source);
        else
            receive_datagram(fd, source);
    });
    dispatch_resume(source);
    return source;
fail:
    close(fd);
    return NULL;
}

static void close_endpoint(void *context) {
    dispatch_source_t source = context;
    dispatch_source_cancel(source);
    dispatch_release(source);
}

void ish_dns_install(void) {
    static const struct dns_resolver_ops ops = {open_endpoint, close_endpoint};
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        io_queue = dispatch_queue_create("ish.dns", DISPATCH_QUEUE_SERIAL);
        datagrams = dispatch_semaphore_create(32);
        streams = dispatch_semaphore_create(8);
        guest_dns = &ops;
    });
}
