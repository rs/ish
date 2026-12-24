#include "DNSMessage.h"

#include <arpa/nameser.h>
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static uint16_t get16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | p[1]);
}

static size_t put_name(uint8_t *out, const char *name) {
    uint8_t wire[256];
    assert(ns_name_pton(name, wire, sizeof(wire)) == 1);
    size_t n = 0;
    for (;;) {
        uint8_t label = wire[n++];
        if (!label)
            break;
        assert(label <= 63);
        n += label;
        assert(n < sizeof(wire));
    }
    memcpy(out, wire, n);
    return n;
}

static size_t make_query(uint8_t *out, const char *name, uint16_t type,
                         bool edns, uint16_t udp_size, uint16_t edns_flags,
                         const uint8_t *options, uint16_t options_length) {
    size_t at = 12;
    memset(out, 0, 2048);
    out[0] = 0x12;
    out[1] = 0x34;
    out[2] = 0x01; /* RD */
    out[5] = 1;    /* QDCOUNT */
    at += put_name(out + at, name);
    out[at++] = (uint8_t)(type >> 8);
    out[at++] = (uint8_t)type;
    out[at++] = 0;
    out[at++] = ns_c_in;
    if (edns) {
        out[11] = 1;
        out[at++] = 0;
        out[at++] = 0;
        out[at++] = ns_t_opt;
        out[at++] = (uint8_t)(udp_size >> 8);
        out[at++] = (uint8_t)udp_size;
        out[at++] = 0;
        out[at++] = 0;
        out[at++] = (uint8_t)(edns_flags >> 8);
        out[at++] = (uint8_t)edns_flags;
        out[at++] = (uint8_t)(options_length >> 8);
        out[at++] = (uint8_t)options_length;
        if (options_length) {
            memcpy(out + at, options, options_length);
            at += options_length;
        }
    }
    return at;
}

static void test_valid_aaaa(void) {
    uint8_t query[2048], answer[2048], ipv6[16] = {0xfd, 0x7a, 1, 2};
    struct dns_message m;
    ns_msg parsed;
    ns_rr rr;
    size_t qlen = make_query(query, "node.tail.example.", ns_t_aaaa,
                             false, 0, 0, NULL, 0);
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 1);
    assert(strcmp(m.name, "node.tail.example.") == 0);
    assert(m.type == ns_t_aaaa);
    assert(dns_message_add(&m, m.name, ns_t_aaaa, 30, ipv6, sizeof(ipv6)));
    size_t length = dns_message_finish(&m, 0);
    assert(length <= 512);
    assert(ns_initparse(answer, (int)length, &parsed) == 0);
    assert(ns_msg_id(parsed) == 0x1234);
    assert(ns_msg_getflag(parsed, ns_f_qr));
    assert(ns_msg_getflag(parsed, ns_f_rd));
    assert(ns_msg_getflag(parsed, ns_f_ra));
    assert(!ns_msg_getflag(parsed, ns_f_ad));
    assert(ns_msg_count(parsed, ns_s_qd) == 1);
    assert(ns_msg_count(parsed, ns_s_an) == 1);
    assert(ns_msg_count(parsed, ns_s_ar) == 0);
    assert(ns_parserr(&parsed, ns_s_an, 0, &rr) == 0);
    assert(ns_rr_type(rr) == ns_t_aaaa);
    assert(ns_rr_ttl(rr) == 30);
    assert(ns_rr_rdlen(rr) == sizeof(ipv6));
    assert(memcmp(ns_rr_rdata(rr), ipv6, sizeof(ipv6)) == 0);
}

static void test_owner_escaping_and_label_limits(void) {
    uint8_t query[2048], answer[2048], address[4] = {192, 0, 2, 1};
    char max_label[64];
    char long_label[65];
    char owner[96];
    struct dns_message m;
    ns_msg parsed;
    ns_rr rr;
    size_t qlen = make_query(query, "x.example.", ns_t_a,
                             false, 0, 0, NULL, 0);
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 1);
    assert(dns_message_add(&m, "a\\.b.example.", ns_t_a, 9,
                           address, sizeof(address)));
    size_t response_length = dns_message_finish(&m, 0);
    assert(response_length > 0);
    assert(ns_initparse(answer, (int)response_length, &parsed) == 0);
    assert(ns_parserr(&parsed, ns_s_an, 0, &rr) == 0);
    assert(strcmp(ns_rr_name(rr), "a\\.b.example") == 0);

    memset(max_label, 'a', 63);
    max_label[63] = '\0';
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 1);
    snprintf(owner, sizeof(owner), "%s.example.", max_label);
    assert(dns_message_add(&m, owner, ns_t_a, 1, address, sizeof(address)));
    memset(long_label, 'b', 64);
    long_label[64] = '\0';
    snprintf(owner, sizeof(owner), "%s.example.", long_label);
    assert(!dns_message_add(&m, owner, ns_t_a, 1, address, sizeof(address)));
    assert(dns_message_finish(&m, 0) > 0);
    assert((get16(answer + 2) & 0x0200) == 0);
}

static void test_compression_and_trailing_bytes_are_rejected(void) {
    uint8_t query[2048], answer[2048], compressed[2048];
    struct dns_message m;
    size_t qlen = make_query(query, "node.example.", ns_t_aaaa,
                             false, 0, 0, NULL, 0);
    memcpy(compressed, query, 12);
    compressed[12] = 0xc0;
    compressed[13] = 0x0c; /* self pointer in the first question name */
    uint8_t name_wire[256];
    size_t name_length = put_name(name_wire, "node.example.");
    memcpy(compressed + 14, query + 12 + name_length, 4);
    size_t compressed_length = 18;
    assert(dns_message_begin(&m, compressed, compressed_length,
                             answer, sizeof(answer), false) == 0);
    assert(dns_message_finish(&m, 0) == 12);
    assert((get16(answer + 2) & 0x000f) == ns_r_formerr);

    query[qlen++] = 0xaa; /* byte outside the counted DNS sections */
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 0);
    assert(dns_message_finish(&m, 0) == 12);
    assert((get16(answer + 2) & 0x000f) == ns_r_formerr);
}

static void test_edns_cookie(void) {
    uint8_t query[2048], answer[2048];
    const uint8_t cookie[] = {0, 10, 0, 8, 1, 2, 3, 4, 5, 6, 7, 8};
    struct dns_message m;
    ns_msg parsed;
    ns_rr rr;
    size_t qlen = make_query(query, "magic.example.", ns_t_aaaa,
                             true, 4096, 0x8000, cookie, sizeof(cookie));
    int begin = dns_message_begin(&m, query, qlen, answer, sizeof(answer), false);
    assert(begin == 1);
    assert(m.edns && m.edns_payload == 4096 && m.edns_flags == 0x8000);
    size_t length = dns_message_finish(&m, 0);
    assert(length <= 1232);
    assert(ns_initparse(answer, (int)length, &parsed) == 0);
    assert(ns_msg_count(parsed, ns_s_ar) == 1);
    assert(ns_parserr(&parsed, ns_s_ar, 0, &rr) == 0);
    assert(ns_rr_type(rr) == ns_t_opt);
    assert(ns_rr_class(rr) == 1232);
    assert(ns_rr_rdlen(rr) == 0);
    assert((ns_rr_ttl(rr) & 0x8000) != 0);
}

static void test_udp_truncation_and_tcp(void) {
    uint8_t query[2048], answer[2048], payload[700];
    struct dns_message m;
    memset(payload, 'z', sizeof(payload));
    size_t qlen = make_query(query, "large.example.", ns_t_txt,
                             true, 512, 0, NULL, 0);
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 1);
    assert(!dns_message_add(&m, "large.example.", ns_t_txt, 60,
                            payload, sizeof(payload)));
    size_t length = dns_message_finish(&m, 0);
    assert(length <= 512 && (get16(answer + 2) & 0x0200));
    assert(get16(answer + 6) == 0 && get16(answer + 10) == 1);

    qlen = make_query(query, "large.example.", ns_t_txt,
                      false, 0, 0, NULL, 0);
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), true) == 1);
    assert(dns_message_add(&m, "large.example.", ns_t_txt, 5,
                           payload, sizeof(payload)));
    length = dns_message_finish(&m, 0);
    assert(length > 512 && (get16(answer + 2) & 0x0200) == 0);
    assert(get16(answer + 6) == 1);
}

static void test_errors_and_ignored_packets(void) {
    uint8_t query[2048], answer[2048];
    struct dns_message m;
    size_t qlen = make_query(query, "bad.example.", ns_t_a,
                             false, 0, 0, NULL, 0);
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 1);
    size_t length = dns_message_finish(&m, ns_r_servfail);
    assert(length && (get16(answer + 2) & 0x000f) == ns_r_servfail);

    query[2] |= 0x80;
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == -1);
    query[2] = 0x28; /* unsupported opcode */
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 0);
    length = dns_message_finish(&m, 0);
    assert(length == 12 && (get16(answer + 2) & 0x000f) == ns_r_notimpl);

    query[2] = 1;
    qlen = 15; /* cut off the question name */
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 0);
    length = dns_message_finish(&m, 0);
    assert(length == 12 && (get16(answer + 2) & 0x000f) == ns_r_formerr);
    assert(dns_message_begin(&m, query, 1, answer, sizeof(answer), false) == -1);
}

static void test_edns_validation_and_zone_transfers(void) {
    uint8_t query[2048], answer[2048];
    const uint8_t bad_option[] = {0, 10, 0, 9, 1};
    struct dns_message m;
    size_t qlen = make_query(query, "bad.example.", ns_t_a, true, 1232, 0,
                             bad_option, sizeof(bad_option));
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 0);
    size_t length = dns_message_finish(&m, 0);
    assert(length == 12 && (get16(answer + 2) & 0x000f) == ns_r_formerr);

    qlen = make_query(query, "zone.example.", ns_t_axfr, false, 0, 0, NULL, 0);
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 0);
    length = dns_message_finish(&m, 0);
    assert(length == 12 && (get16(answer + 2) & 0x000f) == ns_r_notimpl);

    qlen = make_query(query, "zone.example.", ns_t_ixfr, false, 0, 0, NULL, 0);
    assert(dns_message_begin(&m, query, qlen, answer, sizeof(answer), false) == 0);
    assert(dns_message_finish(&m, 0) == 12);
    assert((get16(answer + 2) & 0x000f) == ns_r_notimpl);
}

int main(void) {
    test_valid_aaaa();
    test_owner_escaping_and_label_limits();
    test_compression_and_trailing_bytes_are_rejected();
    test_edns_cookie();
    test_udp_truncation_and_tcp();
    test_errors_and_ignored_packets();
    test_edns_validation_and_zone_transfers();
    puts("DNS wire tests passed");
    return 0;
}
