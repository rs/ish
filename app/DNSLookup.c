#include "DNSLookup.h"
#include "DNSMessage.h"

#include <arpa/nameser.h>
#include <dns_sd.h>
#include <errno.h>
#include <poll.h>
#include <time.h>

struct lookup {
    struct dns_message *message;
    int rcode;
    bool answered;
    bool complete;
};

static int dns_error(DNSServiceErrorType error) {
    switch (error) {
        case kDNSServiceErr_NoSuchName: return ns_r_nxdomain;
        // An empty AAAA result must not also suppress an A lookup.
        case kDNSServiceErr_NoSuchRecord: return ns_r_noerror;
        default: return ns_r_servfail;
    }
}

static void record_reply(DNSServiceRef service, DNSServiceFlags flags, uint32_t interface,
        DNSServiceErrorType error, const char *name, uint16_t type, uint16_t rrclass,
        uint16_t size, const void *rdata, uint32_t ttl, void *context) {
    (void) service;
    (void) interface;
    struct lookup *lookup = context;
    struct dns_message *message = lookup->message;
    if (lookup->complete)
        return;
    if (error) {
        lookup->rcode = dns_error(error);
        lookup->complete = true;
        return;
    }

    if ((flags & kDNSServiceFlagsAdd) && rrclass == kDNSServiceClass_IN) {
        if (!dns_message_add(message, name, type, ttl, rdata, size)) {
            lookup->rcode = message->truncated ? ns_r_noerror : ns_r_servfail;
            lookup->complete = true;
            return;
        }
        // A CNAME may arrive in a separate batch before the requested RRset.
        if (type == message->type || message->type == kDNSServiceType_ANY)
            lookup->answered = true;
    }
    if (lookup->answered && !(flags & kDNSServiceFlagsMoreComing)) {
        lookup->rcode = ns_r_noerror;
        lookup->complete = true;
    }
}

static int64_t monotonic_ms(void) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) < 0)
        return -1;
    return (int64_t) now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

int dns_lookup(struct dns_message *message) {
    // The guest already expanded its search list. Submit an absolute name
    // on the default interface so the system can apply per-domain routing.
    struct lookup lookup = {.message = message, .rcode = ns_r_servfail};
    DNSServiceRef service = NULL;
    int64_t start = monotonic_ms();
    if (start < 0)
        return ns_r_servfail;
    DNSServiceErrorType error = DNSServiceQueryRecord(&service,
            kDNSServiceFlagsReturnIntermediates | kDNSServiceFlagsTimeout,
            kDNSServiceInterfaceIndexAny, message->name, message->type,
            kDNSServiceClass_IN, record_reply, &lookup);
    if (error)
        return dns_error(error);

    // QueryRecord is a subscription. End it after the first complete set,
    // with an independent deadline even if the system never calls back.
    struct pollfd fd = {.fd = DNSServiceRefSockFD(service), .events = POLLIN};
    while (fd.fd >= 0 && !lookup.complete) {
        int64_t now = monotonic_ms();
        int64_t remaining = start + 3000 - now;
        if (now < 0 || remaining <= 0)
            break;
        int n = poll(&fd, 1, (int) remaining);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0 || !(fd.revents & POLLIN) || DNSServiceProcessResult(service) != kDNSServiceErr_NoError)
            break;
    }
    DNSServiceRefDeallocate(service);
    return lookup.rcode;
}
