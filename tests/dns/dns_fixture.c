#include "DNSMessage.h"
#include "DNSResolver.h"

#include <arpa/inet.h>
#include <arpa/nameser.h>
#include <stdint.h>
#include <string.h>

__attribute__((constructor)) static void install_test_resolver(void) {
    ish_dns_install();
}

#ifndef ISH_TEST_SYSTEM_DNS
/* Deterministic .test-only answers. No host lookup or external network. */
int dns_lookup(struct dns_message *message) {
    static const uint8_t ipv4[4] = {192, 0, 2, 42};
    static const uint8_t ipv6[16] = {
        0xfd, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x42
    };
    static const uint8_t srv[] = {
        0, 0,             /* priority */
        0, 5,             /* weight */
        0x13, 0xc4,       /* port 5060 */
        3, 's', 'i', 'p', 4, 't', 'e', 's', 't', 0
    };
    static const char suffix[] = ".test.";
    size_t name_length;

    if (!message || !message->name[0])
        return ns_r_servfail;
    name_length = strlen(message->name);
    if (name_length < sizeof(suffix) - 1 ||
        strcmp(message->name + name_length - (sizeof(suffix) - 1), suffix) != 0)
        return ns_r_noerror;
    if (strcmp(message->name, "missing.test.") == 0)
        return ns_r_nxdomain;

    switch (message->type) {
    case ns_t_a:
        if (strcmp(message->name, "large.test.") == 0) {
            for (int i = 0; i < 100; ++i) {
                if (!dns_message_add(message, message->name, ns_t_a, 60,
                                     ipv4, sizeof(ipv4)))
                    break; /* Retain NOERROR and let DNSMessage set TC. */
            }
            return ns_r_noerror;
        }
        return dns_message_add(message, message->name, ns_t_a, 60,
                               ipv4, sizeof(ipv4)) ? ns_r_noerror : ns_r_servfail;
    case ns_t_aaaa:
        return dns_message_add(message, message->name, ns_t_aaaa, 60,
                               ipv6, sizeof(ipv6)) ? ns_r_noerror : ns_r_servfail;
    case ns_t_srv:
        if (strcmp(message->name, "_sip._tcp.service.test.") != 0)
            return ns_r_noerror;
        return dns_message_add(message, message->name, ns_t_srv, 60,
                               srv, sizeof(srv)) ? ns_r_noerror : ns_r_servfail;
    default:
        return ns_r_noerror; /* NODATA for unsupported record types. */
    }
}
#endif
