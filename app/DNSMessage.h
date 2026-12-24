#ifndef ISH_DNS_MESSAGE_H
#define ISH_DNS_MESSAGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define DNS_MESSAGE_NAME_MAX 1024
#define DNS_UDP_LIMIT 1232

/*
 * DNS wire adapter for one IN question. dns_message_begin copies the question
 * into answer. dns_message_add appends uncompressed IN RRs. dns_message_finish
 * writes final flags and, for EDNS, an empty response OPT record.
 *
 * begin returns 1 when name/type may be resolved, 0 when finish should produce
 * a local error response, and -1 when the datagram should be ignored.
 * For a begin return of 0, finish(m, 0) uses m's stored error. A nonzero
 * finish rcode overrides that error. Rcodes are the low four-bit DNS rcodes.
 */
struct dns_message {
    char name[DNS_MESSAGE_NAME_MAX];
    uint16_t type;

    /* Private per-request state. Initialize through dns_message_begin. */
    uint8_t *answer;
    size_t limit;
    size_t length;
    uint16_t request_flags;
    uint16_t answer_count;
    uint16_t edns_payload;
    uint16_t edns_flags;
    uint8_t begin_rcode;
    bool edns;
    bool truncated;
};

int dns_message_begin(struct dns_message *m, const uint8_t *query,
                      size_t length, uint8_t *answer, size_t capacity,
                      bool tcp);

/* owner is a DNS presentation-format name. rdata is uncompressed wire RDATA. */
bool dns_message_add(struct dns_message *m, const char *owner, uint16_t type,
                     uint32_t ttl, const void *rdata, uint16_t size);

/* Returns the completed response length, or zero if it cannot be encoded. */
size_t dns_message_finish(struct dns_message *m, int rcode);

#endif
