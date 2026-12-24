#include "DNSMessage.h"

#include <arpa/nameser.h>
#include <string.h>

enum {
    FLAG_QR = 0x8000, FLAG_TC = 0x0200, FLAG_RD = 0x0100,
    FLAG_RA = 0x0080, FLAG_CD = 0x0010,
    OPT_SIZE = 1 + NS_RRFIXEDSZ,
};

// A single question has no previous name to reference. Never copy a
// compression pointer into a response which omits parts of the request.
static size_t question_length(const uint8_t *name, const uint8_t *end) {
    const uint8_t *p = name;
    while (p < end) {
        uint8_t n = *p++;
        if (n > NS_MAXLABEL || end - p < n)
            return 0;
        if (!n)
            return p - name;
        p += n;
    }
    return 0;
}

static bool valid_options(const uint8_t *data, size_t length) {
    while (length) {
        if (length < 4)
            return false;
        size_t size = 4 + ns_get16(data + 2);
        if (size > length)
            return false;
        data += size;
        length -= size;
    }
    return true;
}

static int reject(struct dns_message *m, int rcode) {
    m->begin_rcode = rcode;
    m->edns = false;
    m->length = NS_HFIXEDSZ;
    return 0;
}

int dns_message_begin(struct dns_message *m, const uint8_t *query,
        size_t length, uint8_t *answer, size_t capacity, bool tcp) {
    if (!m || !query || !answer || length < 2 || capacity < NS_HFIXEDSZ)
        return -1;
    uint16_t flags = length >= 4 ? ns_get16(query + 2) : 0;
    if (flags & FLAG_QR)
        return -1;
    *m = (struct dns_message) {.answer = answer, .request_flags = flags};
    memcpy(answer, query, 2); // transaction ID

    ns_msg parsed;
    if (length < NS_HFIXEDSZ || length > UINT16_MAX || ns_initparse(query, (int) length, &parsed) < 0)
        return reject(m, ns_r_formerr);
    if (ns_msg_getflag(parsed, ns_f_opcode) != ns_o_query)
        return reject(m, ns_r_notimpl);
    if (ns_msg_count(parsed, ns_s_qd) != 1 || ns_msg_count(parsed, ns_s_an) ||
            ns_msg_count(parsed, ns_s_ns) || ns_msg_count(parsed, ns_s_ar) > 1)
        return reject(m, ns_r_formerr);

    const uint8_t *name = query + NS_HFIXEDSZ;
    size_t wire_length = question_length(name, query + length);
    size_t question_end = NS_HFIXEDSZ + wire_length + NS_QFIXEDSZ;
    if (!wire_length || wire_length > NS_MAXCDNAME || question_end > length ||
            ns_name_ntop(name, m->name, sizeof(m->name) - 1) < 0)
        return reject(m, ns_r_formerr);
    if (strcmp(m->name, ".") != 0)
        strcat(m->name, ".");
    m->type = ns_get16(name + wire_length);
    if (m->type == ns_t_axfr || m->type == ns_t_ixfr)
        return reject(m, ns_r_notimpl);
    if (ns_get16(name + wire_length + 2) != ns_c_in)
        return reject(m, ns_r_refused);

    size_t udp_limit = NS_PACKETSZ;
    if (ns_msg_count(parsed, ns_s_ar)) {
        ns_rr opt;
        if (ns_parserr(&parsed, ns_s_ar, 0, &opt) < 0 || ns_rr_type(opt) != ns_t_opt ||
                strcmp(ns_rr_name(opt), ".") || (ns_rr_ttl(opt) & 0x00ff0000) ||
                !valid_options(ns_rr_rdata(opt), ns_rr_rdlen(opt)))
            return reject(m, ns_r_formerr);
        m->edns = true;
        m->edns_payload = ns_rr_class(opt);
        m->edns_flags = ns_rr_ttl(opt) & 0x8000;
        if (m->edns_payload > udp_limit)
            udp_limit = m->edns_payload > DNS_UDP_LIMIT ? DNS_UDP_LIMIT : m->edns_payload;
    }
    size_t limit = tcp ? UINT16_MAX : udp_limit;
    if (capacity < limit)
        limit = capacity;
    size_t reserve = m->edns ? OPT_SIZE : 0;
    if (question_end + reserve > limit)
        return reject(m, ns_r_formerr);
    m->limit = limit - reserve;
    m->length = question_end;
    memcpy(answer, query, question_end);
    return 1;
}

bool dns_message_add(struct dns_message *m, const char *owner, uint16_t type,
        uint32_t ttl, const void *rdata, uint16_t size) {
    if (!m || !m->length || m->begin_rcode || m->truncated || !owner || (size && !rdata))
        return false;
    uint8_t name[NS_MAXCDNAME];
    int n = ns_name_compress(owner, name, sizeof(name), NULL, NULL);
    if (n < 0)
        return false;
    size_t length = n + NS_RRFIXEDSZ + size;
    if (length > m->limit - m->length) {
        m->truncated = true;
        return false;
    }
    uint8_t *p = m->answer + m->length;
    memcpy(p, name, n);
    p += n;
    ns_put16(type, p);
    ns_put16(ns_c_in, p + 2);
    ns_put32(ttl, p + 4);
    ns_put16(size, p + 8);
    if (size)
        memcpy(p + NS_RRFIXEDSZ, rdata, size);
    m->length += length;
    m->answer_count++;
    return true;
}

size_t dns_message_finish(struct dns_message *m, int rcode) {
    if (!m || !m->length)
        return 0;
    size_t length = m->length;
    if (m->edns) {
        // Empty OPT record. Never reflect a client cookie or claim validation.
        uint8_t *opt = m->answer + length;
        opt[0] = 0;
        ns_put16(ns_t_opt, opt + 1);
        ns_put16(DNS_UDP_LIMIT, opt + 3);
        ns_put32(m->edns_flags, opt + 5);
        ns_put16(0, opt + 9);
        length += OPT_SIZE;
    }
    if (!rcode)
        rcode = m->begin_rcode;
    if (rcode < 0 || rcode > 15)
        rcode = ns_r_servfail;
    uint16_t flags = FLAG_QR | FLAG_RA | (m->request_flags & (FLAG_RD | FLAG_CD)) | rcode;
    if (m->truncated)
        flags |= FLAG_TC;
    ns_put16(flags, m->answer + 2);
    ns_put16(m->begin_rcode ? 0 : 1, m->answer + 4);
    ns_put16(m->answer_count, m->answer + 6);
    ns_put16(0, m->answer + 8);
    ns_put16(m->edns ? 1 : 0, m->answer + 10);
    return length;
}
