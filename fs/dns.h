#ifndef ISH_FS_DNS_H
#define ISH_FS_DNS_H

#include <stdbool.h>
#include <stdint.h>

// Optional guest DNS endpoint. Only the iOS app installs this before boot.
// The host port is in network byte order and belongs to one guest socket.
#define ISH_DNS_ADDRESS "127.0.0.53"
struct dns_resolver_ops {
    void *(*open)(int client, bool stream, uint16_t *port);
    void (*close)(void *context);
};
extern const struct dns_resolver_ops *guest_dns;

#endif
