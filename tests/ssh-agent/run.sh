#!/bin/bash
# Run the Ed25519 iSH agent protocol through stock Alpine OpenSSH tools on macOS.
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$script_dir/../.." && pwd)"
build="${1:?Usage: tests/ssh-agent/run.sh MESON_BUILD_DIR OFFLINE_ROOT}"
root="${2:?Supply a stopped fakefs root containing data/ and meta.db}"
test -f "$build/build.ninja" && test -d "$root/data" && test -f "$root/meta.db" || exit 2
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/module-cache"

swift_sources=("$repo/app/SSHAgent.swift" "$repo/app/SSHAgentProtocol.swift" "$script_dir/SSHAgentGuestTest.swift")
xcrun swiftc -parse-as-library -module-cache-path "$scratch/module-cache" "${swift_sources[@]}" \
    "$script_dir/SSHAgentProtocolTests.swift" -o "$scratch/protocol-tests"
"$scratch/protocol-tests"

cp -R "$root" "$scratch/root"
ninja -C "$build" ish
xcrun clang -fblocks -I"$repo" -DENGINE_ASBESTOS=1 -c "$repo/main.c" -o "$scratch/ish-main.o"
xcrun clang -I"$repo" -c "$script_dir/ssh_agent_fixture.c" -o "$scratch/ssh-agent-fixture.o"
xcrun swiftc -parse-as-library -module-cache-path "$scratch/module-cache" "${swift_sources[@]}" \
    "$scratch/ish-main.o" "$scratch/ssh-agent-fixture.o" "$build"/{libish,libish_emu,libfakefs}.a \
    -lm -ldl -lsqlite3 -o "$scratch/ish-ssh-agent-test"
"$scratch/ish-ssh-agent-test" -f "$scratch/root" /bin/sh -s <<'GUEST'
set -eu
export SSH_AUTH_SOCK=/dev/ish-ssh-agent
work=$(mktemp -d)
# Test-only fixed passphrase for a freshly generated identity.
printf '%s\n' '#!/bin/sh' 'echo disposable' > "$work/askpass"
chmod 700 "$work/askpass"
export SSH_ASKPASS="$work/askpass" SSH_ASKPASS_REQUIRE=force

/usr/bin/ssh-keygen -q -t ed25519 -a 1 -N disposable -C ish-agent-disposable -f "$work/ed25519"
/usr/bin/ssh-add "$work/ed25519"
/usr/bin/ssh-add -l | grep -F 'ish-agent-disposable'
/usr/bin/ssh-add -L > "$work/listed.pub"
cmp "$work/ed25519.pub" "$work/listed.pub"
mv "$work/ed25519" "$work/stored"
mv "$work/askpass" "$work/disabled"
/usr/bin/ssh-add -T "$work/ed25519.pub"
mv "$work/stored" "$work/ed25519"
mv "$work/disabled" "$work/askpass"
echo 'PASS ssh-add import, list, public export, and signing test'

/usr/bin/ssh-add -d "$work/ed25519"
if /usr/bin/ssh-add -l > /dev/null 2>&1; then
    echo 'FAIL ssh-add -d retained identity' >&2
    exit 1
fi
echo 'PASS ssh-add -d'

/usr/bin/ssh-add "$work/ed25519"
/usr/bin/ssh-add -D
if /usr/bin/ssh-add -l > /dev/null 2>&1; then
    echo 'FAIL ssh-add -D retained identity' >&2
    exit 1
fi
echo 'PASS ssh-add -D'

/usr/bin/ssh-keygen -q -t rsa -b 2048 -N '' -C ish-agent-unsupported-rsa -f "$work/rsa"
if /usr/bin/ssh-add "$work/rsa" > /dev/null 2>&1; then
    echo 'FAIL unsupported RSA import succeeded' >&2
    exit 1
fi
echo 'PASS unsupported RSA import rejected'

if /usr/bin/ssh-add -c -t 60 "$work/ed25519" > /dev/null 2>&1; then
    echo 'FAIL constrained identity import succeeded' >&2
    exit 1
fi
echo 'PASS constrained identity import rejected'
GUEST
