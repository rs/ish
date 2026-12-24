#ifndef ISH_DNS_LOOKUP_H
#define ISH_DNS_LOOKUP_H

struct dns_message;

/* Resolve m->name and m->type through the host resolver and return a DNS RCODE. */
int dns_lookup(struct dns_message *m);

#endif
