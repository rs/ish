# Run Script in iSH

On iOS 27, launch iSH, then open Shortcuts, create a shortcut and look under
**Apps → iSH** for **Run Script in iSH**. Opening iSH Settings also requests
a refresh and provides a Shortcuts button for the **Run Script** App Shortcut.
Both entry points require the same review and confirmation.

If iSH is missing from Apps, check the device log for the app’s bundle identifier
and the Shortcuts category at first activation. The refresh message reports how
many shortcuts the provider declared and whether the app found its compiled
metadata. Verify discovery separately in Shortcuts. A refresh request alone
does not confirm that the system registered the action. Keep the existing app
installed to preserve its Linux files.

To accept text supplied by a link, create a shortcut named **iSH**, set the script
to **Shortcut Input**, and finish with **Show Result**. The built-in App Shortcut
and a user-created shortcut named **iSH** are separate.

The action runs in the iSH app process. Add **Run Script in iSH** to a shortcut,
enter a script or pass text from a preceding action, then add **Show Result**.
Check the entire preview, including its end marker, before choosing **Run once**.
Each invocation requires an unlocked device and a new on-screen confirmation.
Voice-only invocations are refused.

Scripts have root access inside the current iSH filesystem. They can modify files,
read mounted locations, and use the network. The preview shows the supplied script.
It cannot show what a script might download or what local programs, aliases, and
functions might do. Only approve scripts and inputs you trust.

By default, the action starts a separate noninteractive /bin/sh in /.
Enable **Use Main Shell** for the most recently active default Alpine login terminal.
Leave it at a fresh empty prompt. A partial line, changed prompt, active foreground
command, custom startup command, missing terminal or unsupported shell can cause
the action to refuse the run. Press Return on an empty line to get a new prompt.
The script is sourced in the live shell. Directory, environment, and shell changes
persist. Running exit or exec can end or replace that shell.

Both modes use empty standard input and return combined stdout and stderr as UTF-8
text. A nonzero status fails the action with the captured text. Limits are one
running script, 4,096 UTF-8 input bytes, 64 KiB of output, and 20 seconds of
execution. iOS may stop background work sooner. Cancellation stops tagged children
and requests an interrupt in the interactive shell. An interactive script can
override signal handling. Changes already made are retained.

## Tests

On macOS, run the following with a native Meson build and a stopped Alpine
fakefs root. The test works on a temporary copy and takes at least 20 seconds.

    tests/shortcuts/run.sh build /path/to/alpine-root

On the folded iPhone Duo display, enter `uname -a`. Verify that the preview
shows both the initial `u` and the final `a`, the complete warning, and the
8-byte end marker. Cancel, then run again. A new review must appear before
Shortcuts receives any output. Also try a multiline script taller than the
card and scroll to verify the last line and the end marker before cancelling.

For a device check, cancel once and then approve a script such as
the following with **Use Main Shell** enabled.

    cd /tmp
    export ISH_CHECK=ok
    printf '%s %s\n' "$PWD" "$ISH_CHECK"

Verify that Show Result displays /tmp ok, then run the last line in iSH.
Repeat while typing and while a foreground command is running to verify refusal.
Try separate mode to check that changes to shell state stay local to the script.
