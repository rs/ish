#!/bin/sh
python3 - <<'PY'
import errno
import socket

opt = (socket.IPPROTO_TCP, 18)  # Linux TCP_USER_TIMEOUT, in milliseconds
with socket.socket() as sock:
    assert sock.getsockopt(*opt) == 0
    for value in (1, 1250, 30000, 0):
        sock.setsockopt(*opt, value)
        assert sock.getsockopt(*opt) == value
    try:
        sock.setsockopt(*opt, -1)
    except OSError as err:
        assert err.errno == errno.EINVAL
    else:
        raise AssertionError("negative timeout accepted")
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_MAXSEG, 512)
    assert sock.getsockopt(socket.IPPROTO_TCP, socket.TCP_MAXSEG) == 512
    print("TCP timeout and MSS")
PY
