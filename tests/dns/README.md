# System DNS in iSH

The iOS app writes a single guest nameserver, `127.0.0.53`, and keeps the
search suffixes supplied by the system. Linux programs can use ordinary DNS
queries and libc name resolution. The app asks Apple's DNSServiceQueryRecord
for each absolute name, so VPN domains follow the system's resolver selection.
There is no hardcoded tailnet, secondary LAN server or extra iSH cache.
A short name still needs the relevant search suffix in the guest.

Only traffic to port 53 on the guest address (including its IPv4-mapped
equivalent) is translated. Each client gets a temporary loopback endpoint
restricted to its source port. The app opens no permanent listener and does
not change the phone's DNS settings. Explicit queries to other servers use
the normal socket path. The standalone CLI and Linux-kernel build are unchanged
unless a test explicitly installs the resolver.

The stub handles single-question IN requests over UDP and TCP. It returns
records and TTLs reported by the OS, including CNAMEs. It cannot reproduce
a recursive resolver's authority section, DNSSEC validation flags or upstream
EDNS options. A system "no such record" becomes an empty NOERROR response
even when the upstream name may not exist. Explicit "no such name" becomes
NXDOMAIN. UDP replies are limited to 512 bytes without EDNS and at most
1232 bytes with EDNS. Larger replies use the TC flag for TCP retry.

System queries have a three-second deadline. Up to 32 datagrams and 8 TCP
streams can be processed at a time. Excess datagrams receive SERVFAIL and
excess streams are closed. TCP I/O has a five-second inactivity timeout.

## Tests

On macOS, supply a native Meson build and a stopped Alpine fakefs root with
dig and Python 3. The runner copies the root before it changes the guest
configuration. By default it runs DNS packet tests and exercises the guest
using local .test records without contacting a DNS server.

```sh
tests/dns/run.sh build /path/to/offline-root
```

To also query a known IPv6 name through the Mac's actual system resolver,
supply its fully qualified name and expected AAAA address. For example, to
test loopback without needing a VPN, run

```sh
tests/dns/run.sh build /path/to/offline-root localhost. ::1
```

On iOS, check /etc/resolv.conf and run the following with a known DNS name
while its network is active. The server should be 127.0.0.53. Use the full
name first, then test the short name if the search list includes its domain.

```sh
cat /etc/resolv.conf
nslookup -type=aaaa "$name"
dig +time=4 +tries=1 "$name" AAAA
dig +tcp +time=4 +tries=1 "$name" AAAA
```
