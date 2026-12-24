import CryptoKit
import Foundation

private struct PacketWriter {
    var data = Data()
    mutating func byte(_ value: UInt8) { data.append(value) }
    mutating func uint32(_ value: UInt32) {
        data.append(UInt8(truncatingIfNeeded: value >> 24))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value))
    }
    mutating func string(_ value: Data) {
        uint32(UInt32(value.count))
        data.append(value)
    }
}

private func keyBlob(_ publicKey: Data) -> Data {
    var w = PacketWriter()
    w.string(Data("ssh-ed25519".utf8))
    w.string(publicKey)
    return w.data
}

private func addPacket(seed: Data, comment: String = "test key") -> (Data, Data) {
    let privateKey = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    let publicKey = privateKey.publicKey.rawRepresentation
    var w = PacketWriter()
    w.byte(17)
    w.string(Data("ssh-ed25519".utf8))
    w.string(publicKey)
    w.string(seed + publicKey)
    w.string(Data(comment.utf8))
    return (w.data, publicKey)
}

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@main
private enum SSHAgentProtocolTests {
    static func main() throws {
        let seed = Data((0..<32).map(UInt8.init))
        let (add, publicKey) = addPacket(seed: seed, comment: "Duo key")
        require(SSHAgentRequest.parse(Data([11])) == .list, "identity-list request")
        require(SSHAgentRequest.parse(add) == .add(seed: seed, publicKey: publicKey, comment: "Duo key"),
                "validated Ed25519 add request")
        require(SSHAgentRequest.parse(addPacket(seed: seed, comment: String(repeating: "a", count: 255)).0) != nil,
                "255-byte comment accepted")
        require(SSHAgentRequest.parse(addPacket(seed: seed, comment: String(repeating: "a", count: 256)).0) == nil,
                "comment over 255 bytes rejected")
        require(SSHAgentRequest.parse(addPacket(seed: seed, comment: String(repeating: "é", count: 128)).0) == nil,
                "multibyte comment over 255 bytes rejected")
        require(SSHAgentRequest.parse(addPacket(seed: seed, comment: "bad\ncomment").0) == nil,
                "control characters in comment rejected")
        require(SSHAgentRequest.parse(addPacket(seed: seed, comment: "bad\u{200E}comment").0) == nil,
                "Unicode format characters in comment rejected")

        var remove = PacketWriter()
        remove.byte(18)
        remove.string(keyBlob(publicKey))
        require(SSHAgentRequest.parse(remove.data) == .remove(publicKey: publicKey),
                "remove request key blob")
        remove.byte(0)
        require(SSHAgentRequest.parse(remove.data) == nil, "trailing bytes rejected")

        var sign = PacketWriter()
        sign.byte(13)
        sign.string(keyBlob(publicKey))
        sign.string(Data("payload".utf8))
        sign.uint32(0)
        require(SSHAgentRequest.parse(sign.data) == .sign(publicKey: publicKey, message: Data("payload".utf8)),
                "Ed25519 sign request")
        var flagged = sign
        flagged.data[flagged.data.count - 1] = 1
        require(SSHAgentRequest.parse(flagged.data) == nil, "unsupported signature flags rejected")

        var bind = PacketWriter()
        bind.byte(27)
        bind.string(Data("session-bind@openssh.com".utf8))
        bind.string(Data("host key".utf8))
        bind.string(Data("session id".utf8))
        bind.string(Data("host signature".utf8))
        bind.byte(1)
        require(SSHAgentRequest.parse(bind.data) == .bind(forwarding: true), "forwarded bind parsed for denial")
        try testSession(add: add, sign: sign.data, forwarded: bind.data)
        bind.byte(0)
        require(SSHAgentRequest.parse(bind.data) == nil, "trailing bind bytes rejected")

        var lock = PacketWriter()
        lock.byte(22)
        lock.string(Data("sensitive".utf8))
        require(SSHAgentRequest.parse(lock.data) == .lock, "lock parsed without retaining passphrase")

        require(SSHAgentRequest.parse(Data([19])) == .removeAll, "remove all request")
        require(SSHAgentRequest.parse(Data([19, 0])) == nil, "remove all trailing bytes")
        require(SSHAgentRequest.parse(Data([23, 0, 0, 0, 0])) == nil, "unlock unsupported")
        require(SSHAgentRequest.parse(Data([25])) == nil, "constrained add unsupported")
        require(SSHAgentRequest.parse(Data([0])) == nil, "unknown request rejected")
        require(SSHAgentRequest.parse(Data()) == nil, "empty request rejected")

        var malformedLength = PacketWriter()
        malformedLength.byte(13)
        malformedLength.uint32(UInt32.max)
        require(SSHAgentRequest.parse(malformedLength.data) == nil, "oversized string length rejected")

        var badPrivate = addPacket(seed: seed, comment: "").0
        // The last four bytes hold the empty comment length.
        badPrivate[badPrivate.count - 5] ^= 0x80
        require(SSHAgentRequest.parse(badPrivate) == nil, "invalid repeated public key rejected")

        var badSeed = addPacket(seed: seed, comment: "").0
        badSeed[badSeed.count - 4 - 64] ^= 1
        require(SSHAgentRequest.parse(badSeed) == nil, "seed must match public key")

        var invalidPublic = PacketWriter()
        invalidPublic.byte(17)
        invalidPublic.string(Data("ssh-ed25519".utf8))
        invalidPublic.string(Data(repeating: 0, count: 31))
        invalidPublic.string(Data(repeating: 0, count: 64))
        invalidPublic.string(Data())
        require(SSHAgentRequest.parse(invalidPublic.data) == nil, "bad public key size rejected")

        let signatures = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            .signature(for: Data("payload".utf8))
        let signatureResponse = SSHAgentResponse.signature(signatures)
        require(signatureResponse.first == 14, "sign response message type")
        require(SSHAgentResponse.signature(Data(repeating: 0, count: 63)) == SSHAgentResponse.failure,
                "signature length checked")

        let identities = SSHAgentResponse.identities([(publicKey, "Duo key")])
        var response = SSHAgentReaderForTest(identities)
        require(response.byte() == 12 && response.uint32() == 1, "identity answer header")
        require(response.string() == keyBlob(publicKey), "identity key blob")
        require(response.string() == Data("Duo key".utf8) && response.isAtEnd, "identity comment and packet end")
        require(SSHAgentResponse.identities([(publicKey, String(repeating: "a", count: 256))]) ==
                SSHAgentResponse.failure, "unsafe identity comment rejected")

        require(SSHAgentResponse.failure == Data([5]), "failure response")
        require(SSHAgentResponse.success == Data([6]), "success response")
        require(SSHAgentResponse.extensionFailure == Data([28]), "extension failure response")

        let fingerprint = SSHAgentResponse.fingerprint(publicKey)
        require(fingerprint == "SHA256:lbmsoA0yIEcEiVDRnMWuzm+nV+3ZEEpVIURqFoeSspg",
                "OpenSSH fingerprint matches ssh-keygen format")

        var signedResponse = SSHAgentReaderForTest(signatureResponse)
        require(signedResponse.byte() == 14, "sign response message type")
        guard let signatureBlob = signedResponse.string() else {
            fatalError("missing signature blob")
        }
        var parsedSignature = SSHAgentReaderForTest(signatureBlob)
        require(parsedSignature.string() == Data("ssh-ed25519".utf8), "signature algorithm")
        require(parsedSignature.string() == signatures && parsedSignature.isAtEnd &&
                signedResponse.isAtEnd, "signature bytes and packet end")

        var badLock = lock
        badLock.byte(0)
        require(SSHAgentRequest.parse(badLock.data) == nil, "lock trailing bytes rejected")
        let emptyIdentityList = SSHAgentResponse.identities([])
        require(emptyIdentityList == Data([12, 0, 0, 0, 0]), "empty identity answer")
        print("SSH agent protocol tests passed")
    }
}

private struct SSHAgentReaderForTest {
    private var data: Data
    private var offset = 0
    init(_ data: Data) { self.data = data }
    var isAtEnd: Bool { offset == data.count }
    mutating func byte() -> UInt8? {
        guard offset < data.count else { return nil }
        defer { offset += 1 }
        return data[offset]
    }
    mutating func uint32() -> UInt32? {
        guard data.count - offset >= 4 else { return nil }
        let b = data[offset..<offset + 4]
        offset += 4
        return b.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
    mutating func string() -> Data? {
        guard let n = uint32(), UInt64(n) <= UInt64(data.count - offset) else { return nil }
        defer { offset += Int(n) }
        return Data(data[offset..<offset + Int(n)])
    }
}

private func connect(_ agent: SSHAgent) -> Int32 {
    var pair: [Int32] = [-1, -1]
    require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0, "socketpair")
    if !agent.accept(pair[1]) {
        close(pair[0])
        close(pair[1])
        return -1
    }
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    let size = socklen_t(MemoryLayout.size(ofValue: timeout))
    require(setsockopt(pair[0], SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0, "read timeout")
    return pair[0]
}

private func readBytes(_ fd: Int32, _ count: Int) -> Data {
    var data = Data(count: count)
    let n = data.withUnsafeMutableBytes { recv(fd, $0.baseAddress, count, MSG_WAITALL) }
    require(n == count, "short agent response")
    return data
}

private func request(_ fd: Int32, _ payload: Data) -> Data {
    var w = PacketWriter()
    w.string(payload)
    let n = w.data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    require(n == w.data.count, "short request")
    let length = readBytes(fd, 4).reduce(0) { ($0 << 8) | Int($1) }
    require((1...262144).contains(length), "invalid response length")
    return readBytes(fd, length)
}

private func testSession(add: Data, sign: Data, forwarded: Data) throws {
    let store = InMemorySSHAgentStore()
    let agent = SSHAgent(store: store) { _ in false }
    require(connect(agent) == -1, "disabled at startup")
    agent.setAvailable(true)
    let fd = connect(agent)
    defer { close(fd) }
    require(fd >= 0, "accept while active")
    require(request(fd, add) == SSHAgentResponse.failure, "declined save")
    let empty = try store.identities().isEmpty
    require(empty, "no key saved after decline")

    let approved = SSHAgent(store: store) { _ in true }
    approved.setAvailable(true)
    let other = connect(approved)
    defer { close(other) }
    require(request(other, add) == SSHAgentResponse.success, "approved save")
    require(request(fd, Data([19])) == SSHAgentResponse.failure, "declined delete")
    require(request(fd, sign).first == 14, "sign without additional approval")
    agent.setAvailable(false)
    require(connect(agent) == -1, "reject background connection")
    agent.setAvailable(true)
    var byte: UInt8 = 0
    require(read(fd, &byte, 1) == 0, "no revival of background socket")
    let fresh = connect(agent)
    defer { close(fresh) }
    require(request(fresh, sign).first == 14, "sign on new connection after resume")
    require(request(fresh, forwarded) == SSHAgentResponse.extensionFailure, "deny forwarding")
    require(read(fresh, &byte, 1) == 0, "close forwarded connection")
    let oversized = connect(agent)
    defer { close(oversized) }
    var header = UInt32.max
    require(write(oversized, &header, 4) == 4 && read(oversized, &byte, 1) == 0, "reject oversized frame")
    print("PASS agent confirmation, suspension, reactivation, forwarding and frame limits")
}
