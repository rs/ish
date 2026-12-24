#!/bin/bash
# Run on macOS with a stopped Alpine fakefs root containing dig and Python 3.
set -euo pipefail
cd "$(dirname "$0")/../.."
build="${1:?Usage: tests/dns/run.sh MESON_BUILD_DIR OFFLINE_ROOT}"
root="${2:?Supply a stopped fakefs root containing data/ and meta.db}"
test -f "$build/build.ninja" && test -d "$root/data" && test -f "$root/meta.db" || exit 2
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

xcrun clang -std=c11 -Wall -Wextra -Werror -Iapp app/DNSMessage.c tests/dns/DNSMessageTests.c \
    -lresolv -o "$scratch/wire"
"$scratch/wire"
cp -R "$root" "$scratch/root"
ninja -C "$build" ish
build_guest() {
    xcrun clang -fblocks -I. -Iapp -DENGINE_ASBESTOS=1 main.c tests/dns/dns_fixture.c "$@" \
        app/DNSResolver.c app/DNSMessage.c "$build"/{libish,libish_emu,libfakefs}.a \
        -lresolv -lm -ldl -lsqlite3 -o "$scratch/ish-dns-test"
}
build_guest

"$scratch/ish-dns-test" -f "$scratch/root" /bin/sh -c '
set -eu
mkdir -p /etc
printf "nameserver 127.0.0.53\nsearch test\noptions timeout:2 attempts:1\n" > /etc/resolv.conf
test "$(dig +time=2 +tries=1 +short @127.0.0.53 AAAA v6.test)" = "fd00::42"
echo "PASS dig UDP AAAA"
test "$(dig +time=2 +tries=1 +short @127.0.0.53 A v4.test)" = "192.0.2.42"
echo "PASS dig UDP A"
test "$(dig +tcp +time=2 +tries=1 +short @127.0.0.53 AAAA v6.test)" = "fd00::42"
echo "PASS dig TCP AAAA"
test "$(dig +time=2 +tries=1 +short AAAA v6.test)" = "fd00::42"
echo "PASS dig without explicit server"
test "$(dig +search +time=2 +tries=1 +short @127.0.0.53 AAAA searched)" = "fd00::42"
echo "PASS dig search suffix"
test "$(dig +time=2 +tries=1 +short @127.0.0.53 SRV _sip._tcp.service.test)" = "0 5 5060 sip.test."
echo "PASS dig SRV"
/usr/bin/python3 -
' < "tests/dns/test.py"

# Opt in to a real system lookup by specifying a name and expected IPv6 address.
if (( $# > 2 )); then
    test "$#" -eq 4 || { echo "Supply both a DNS name and its expected AAAA address" >&2; exit 2; }
    build_guest -DISH_TEST_SYSTEM_DNS app/DNSLookup.c
    "$scratch/ish-dns-test" -f "$scratch/root" /bin/sh -ec '
        printf "nameserver 127.0.0.53\n" > /etc/resolv.conf
        for transport in +notcp +tcp; do
            dig +time=4 +tries=1 +short "$transport" -q "$1" -t AAAA | grep -Fx "$2"
            echo "PASS system resolver AAAA $transport"
        done
    ' sh "$3" "$4"
fi
