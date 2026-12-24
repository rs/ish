# SSH agent for iOS

The default interactive root login sets `SSH_AUTH_SOCK=/dev/ish-ssh-agent`.
This address is virtual. It works with OpenSSH even though it has no directory
entry. A custom root login can export the same variable. Skip starting another
`ssh-agent`, which would replace the variable.

## Add an Ed25519 key

Install the OpenSSH client if needed and run these in iSH.

```sh
ssh-keygen -lf ~/.ssh/id_ed25519.pub
ssh-add ~/.ssh/id_ed25519
ssh-add -l
ssh-add -T ~/.ssh/id_ed25519.pub
```

Enter the passphrase in `ssh-add` once. Compare the native prompt with the
fingerprint from the first command before tapping **Save Key**. OpenSSH
decrypts the key inside iSH. The agent stores the Ed25519 seed in the iOS
Keychain and uses CryptoKit to sign. It never needs the passphrase.
`ssh-add -T` requests and verifies a signature locally without an SSH server.
The saved identity is available on later launches without running `ssh-add`
again.

Use `ssh-add -d ~/.ssh/id_ed25519.pub` to remove one saved key or `ssh-add -D`
to remove all saved keys for this filesystem. Confirm in iSH. The original
files stay in place. Remove saved keys before deleting the filesystem or app.
Keep an encrypted backup. Keychain items are local to this device, require a
device passcode, and are deleted if the passcode is removed. An exported
filesystem excludes the agent's Keychain entries but can still contain the
original key files.

## Access and limits

Any trusted or untrusted root program in this filesystem can request signatures
while iSH is active and the device is unlocked. There is no second Face ID
prompt. The agent closes connections on loss of foreground activity or
protected data. Open a new connection after resuming. New connections from
non-root users and tasks tagged as Shortcuts jobs are denied. A guest root is
a shared trust boundary, so run only trusted code, including Shortcuts.

Keep `ForwardAgent no`. The agent closes connections that declare forwarding
through the OpenSSH session binding extension. Older clients may omit the
extension. This version supports up to 64 plain Ed25519 identities. It rejects
certificates, other key types, constrained imports such as `-c`, `-t` and
`-h`, and agent password locking with `-x` or `-X`.

## Tests

Run on macOS with a native Meson build and a stopped Alpine x86 fakefs root
containing BusyBox and OpenSSH with `ssh-add -T` support.

```sh
tests/ssh-agent/run.sh /path/to/meson-build /path/to/stopped-root
```

The test copies the root and uses a disposable encrypted key with an in-memory
store. It checks protocol parsing, policy, shutdown, signature verification
without the original file, removal and rejected imports. It never connects to
a remote host or uses the Mac's agent.

For an iOS check, use a throwaway identity. Cancel the first save, verify
`ssh-add -l` is empty, then approve the matching fingerprint. Restart iSH and
repeat `ssh-add -T` with only the public key in place. Background iSH during
a removal prompt, resume, and confirm the identity remains. Finally approve
removal and verify the list is empty.
