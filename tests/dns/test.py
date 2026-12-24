import socket
import struct
import subprocess
import threading

DNS = ("127.0.0.53", 53)


def check(condition, name):
    if not condition:
        raise AssertionError(name)
    print("PASS", name)


def dig_lines(*args):
    result = subprocess.check_output(
        ["dig", "+time=2", "+tries=1", "+short", *args], text=True)
    return result.splitlines()


check(len(dig_lines("+bufsize=512", "@127.0.0.53", "A", "large.test")) == 100,
      "dig automatic TCP retry after UDP truncation")
check(len(dig_lines("+tcp", "@127.0.0.53", "A", "large.test")) == 100,
      "dig TCP large answer")


check(dig_lines("AAAA", "missing.test") == [], "missing DNS name")

# libc getaddrinfo must apply the guest search suffix and query both families.
addresses = socket.getaddrinfo("searched", None, socket.AF_INET6, socket.SOCK_STREAM)
check(any(item[4][0] == "fd00::42" for item in addresses),
      "getaddrinfo AAAA with search suffix")
addresses = socket.getaddrinfo("searched", None, socket.AF_INET, socket.SOCK_STREAM)
check(any(item[4][0] == "192.0.2.42" for item in addresses),
      "getaddrinfo A with search suffix")


def query(name, qtype):
    encoded = b"".join(bytes([len(label)]) + label.encode("ascii")
                      for label in name.rstrip(".").split(".")) + b"\0"
    return struct.pack("!HHHHHH", 0x6A17, 0x0100, 1, 0, 0, 0) + encoded + struct.pack("!HH", qtype, 1)


def answer_address(packet, expected_type, expected_address):
    check(len(packet) >= 12, "DNS response header")
    ident, flags, questions, answers, _, _ = struct.unpack("!HHHHHH", packet[:12])
    check(ident == 0x6A17 and flags & 0x8000 and flags & 0xF == 0,
          "DNS response ID, QR and NOERROR")
    check(questions == 1 and answers >= 1, "DNS question and answer counts")
    offset = 12
    while packet[offset] != 0:
        offset += packet[offset] + 1
    offset += 1 + 4
    # DNSMessage may encode an owner as labels or a compression pointer.
    if packet[offset] & 0xC0 == 0xC0:
        offset += 2
    else:
        while packet[offset] != 0:
            offset += packet[offset] + 1
        offset += 1
    rrtype, rrclass, ttl, size = struct.unpack("!HHIH", packet[offset:offset + 10])
    offset += 10
    data = packet[offset:offset + size]
    check(rrtype == expected_type and rrclass == 1, "answer type and class")
    check(socket.inet_ntop(socket.AF_INET6 if rrtype == 28 else socket.AF_INET, data)
          == expected_address, "answer address")


def recv_exact(connection, size):
    chunks = bytearray()
    while len(chunks) < size:
        part = connection.recv(size - len(chunks))
        if not part:
            raise AssertionError("short TCP DNS response")
        chunks.extend(part)
    return bytes(chunks)


# Exercise multiple length-prefixed messages on the same connection.
with socket.create_connection(DNS, timeout=3) as client:
    request = query("v6.test", 28)
    client.sendall(struct.pack("!H", len(request)) + request)
    size = struct.unpack("!H", recv_exact(client, 2))[0]
    answer_address(recv_exact(client, size), 28, "fd00::42")
    request = query("v4.test", 1)
    client.sendall(struct.pack("!H", len(request)) + request)
    size = struct.unpack("!H", recv_exact(client, 2))[0]
    answer_address(recv_exact(client, size), 1, "192.0.2.42")
    check(client.getpeername() == DNS, "two DNS queries on one TCP connection")

# IPv4-mapped IPv6 datagrams exercise sendmsg/recvmsg address translation.
with socket.socket(socket.AF_INET6, socket.SOCK_DGRAM) as client:
    client.settimeout(3)
    mapped_dns = ("::ffff:127.0.0.53", 53, 0, 0)
    client.sendmsg([query("v6.test", 28)], [], 0, mapped_dns)
    reply, _, _, peer = client.recvmsg(2048)
    check(peer[0].endswith("127.0.0.53") and peer[1] == 53,
          "IPv4-mapped recvmsg peer address")
    answer_address(reply, 28, "fd00::42")


# Direct datagram path must return the synthetic DNS endpoint as the peer.
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
    client.settimeout(3)
    client.sendto(query("v6.test", 28), DNS)
    reply, peer = client.recvfrom(2048)
    check(peer == DNS, "UDP recvfrom reports 127.0.0.53:53")
    answer_address(reply, 28, "fd00::42")

# Reusing a transaction ID must not mix two clients' answers.
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as first, \
        socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as second:
    for client in (first, second):
        client.settimeout(3)
    for i in range(8):
        first.sendto(query("v6.test", 28), DNS)
        second.sendto(query("v4.test", 1), DNS)
        for client, expected in ((second, "192.0.2.42"), (first, "fd00::42")):
            reply, peer = client.recvfrom(2048)
            assert peer == DNS and reply.endswith(socket.inet_pton(
                socket.AF_INET if client is second else socket.AF_INET6, expected))
    print("PASS independent UDP clients with identical transaction IDs")

# Connected UDP must preserve the DNS endpoint in getpeername and receive source.
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
    client.settimeout(3)
    client.connect(DNS)
    check(client.getpeername() == DNS, "connected UDP getpeername reports 127.0.0.53:53")
    client.send(query("v4.test", 1))
    reply = client.recv(2048)
    answer_address(reply, 1, "192.0.2.42")

# A malformed-but-addressable request gets FORMERR from the DNS shim.
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
    client.settimeout(3)
    client.sendto(struct.pack("!HHHHHH", 0x6A17, 0x0100, 0, 0, 0, 0), DNS)
    reply, peer = client.recvfrom(2048)
    check(peer == DNS, "malformed UDP response source")
    ident, flags = struct.unpack("!HH", reply[:4])
    check(ident == 0x6A17 and flags & 0x8000 and flags & 0xF == 1,
          "malformed request returns FORMERR")

# The resolver's private endpoint must not capture ordinary loopback traffic.
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as server:
    server.bind(("127.0.0.1", 0))
    server.settimeout(3)
    port = server.getsockname()[1]

    def echo_once():
        payload, address = server.recvfrom(64)
        server.sendto(payload, address)

    worker = threading.Thread(target=echo_once)
    worker.start()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
        client.settimeout(3)
        client.sendto(b"ordinary-loopback", ("127.0.0.1", port))
        payload, peer = client.recvfrom(64)
        check(payload == b"ordinary-loopback" and peer == ("127.0.0.1", port),
              "unrelated UDP loopback echo")
    worker.join(3)
    check(not worker.is_alive(), "loopback echo server completed")
