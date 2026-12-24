#!/bin/sh
python3 - <<'PY'
import os
import signal

signals = {signal.SIGTERM}
signal.pthread_sigmask(signal.SIG_BLOCK, signals)
for _ in range(2):
    os.kill(os.getpid(), signal.SIGTERM)
    info = signal.sigtimedwait(signals, 0)
    assert info is not None and info.si_signo == signal.SIGTERM
    assert signal.SIGTERM not in signal.sigpending()
print('Blocked signal consumed twice')
PY
