#!/bin/sh
python3 - <<'PY'
import socket

opt = (socket.SOL_SOCKET, socket.SO_REUSEPORT)
with socket.socket(type=socket.SOCK_DGRAM) as first, socket.socket(type=socket.SOCK_DGRAM) as second:
    assert first.getsockopt(*opt) == 0
    first.setsockopt(*opt, 1)
    assert first.getsockopt(*opt) == 1
    assert first.getsockopt(*opt, 1) == b'\x01'
    assert first.getsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR) == 0
    first.setsockopt(*opt, 0)
    assert first.getsockopt(*opt) == 0

    for sock in (first, second):
        sock.setsockopt(*opt, 1)
    first.bind(('127.0.0.1', 0))
    second.bind(first.getsockname())
    print('UDP port shared')
PY
