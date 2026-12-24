import CryptoKit
import Foundation

/// A validated SSH agent request payload. The stream frame length prefix has
/// already been removed by the Unix socket transport.
enum SSHAgentRequest: Equatable {
    case list
    case add(seed: Data, publicKey: Data, comment: String)
    case remove(publicKey: Data)
    case removeAll
    case sign(publicKey: Data, message: Data)
    case lock
    case bind(forwarding: Bool)

    static func parse(_ packet: Data) -> SSHAgentRequest? {
        var reader = SSHAgentReader(packet)
        guard let type = reader.readByte() else { return nil }

        switch type {
        case 11: // SSH_AGENTC_REQUEST_IDENTITIES
            guard reader.isAtEnd else { return nil }
            return .list

        case 17: // SSH_AGENTC_ADD_IDENTITY
            guard reader.readString() == Data("ssh-ed25519".utf8),
                  let publicKey = reader.readString(), publicKey.count == 32,
                  let privateKey = reader.readString(), privateKey.count == 64,
                  let commentData = reader.readString(),
                  let comment = String(data: commentData, encoding: .utf8),
                  isSafeComment(comment),
                  reader.isAtEnd else { return nil }

            let seed = privateKey.prefix(32)
            let repeatedPublicKey = privateKey.suffix(32)
            guard Data(repeatedPublicKey) == publicKey,
                  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: Data(seed)),
                  key.publicKey.rawRepresentation == publicKey else { return nil }
            return .add(seed: Data(seed), publicKey: publicKey, comment: comment)

        case 18: // SSH_AGENTC_REMOVE_IDENTITY
            guard let keyBlob = reader.readString(),
                  let publicKey = parseEd25519KeyBlob(keyBlob),
                  reader.isAtEnd else { return nil }
            return .remove(publicKey: publicKey)

        case 19: // SSH_AGENTC_REMOVE_ALL_IDENTITIES
            guard reader.isAtEnd else { return nil }
            return .removeAll

        case 13: // SSH_AGENTC_SIGN_REQUEST
            guard let keyBlob = reader.readString(),
                  let publicKey = parseEd25519KeyBlob(keyBlob),
                  let message = reader.readString(),
                  let flags = reader.readUInt32(),
                  flags == 0,
                  reader.isAtEnd else { return nil }
            return .sign(publicKey: publicKey, message: message)

        case 22: // SSH_AGENTC_LOCK
            // Locking is handled by the Keychain authorization policy. Parse
            // the standard request fully, without retaining its passphrase.
            guard reader.readString() != nil, reader.isAtEnd else { return nil }
            return .lock

        case 27: // SSH_AGENTC_EXTENSION, session-bind@openssh.com
            guard reader.readString() == Data("session-bind@openssh.com".utf8),
                  reader.readString() != nil, // host key blob
                  reader.readString() != nil, // session identifier
                  reader.readString() != nil, // host signature
                  let forwarding = reader.readByte(),
                  forwarding <= 1,
                  reader.isAtEnd else { return nil }
            return .bind(forwarding: forwarding == 1)

        default:
            return nil
        }
    }

    private static func parseEd25519KeyBlob(_ blob: Data) -> Data? {
        var reader = SSHAgentReader(blob)
        guard reader.readString() == Data("ssh-ed25519".utf8),
              let publicKey = reader.readString(), publicKey.count == 32,
              reader.isAtEnd else { return nil }
        return publicKey
    }
}

enum SSHAgentResponse {
    static let failure = Data([5]) // SSH_AGENT_FAILURE
    static let success = Data([6]) // SSH_AGENT_SUCCESS
    static let extensionFailure = Data([28]) // SSH_AGENT_EXTENSION_FAILURE

    static func identities(_ keys: [(Data, String)]) -> Data {
        guard keys.count <= Int(UInt32.max) else { return failure }
        var body = SSHAgentWriter()
        body.appendByte(12) // SSH_AGENT_IDENTITIES_ANSWER
        body.appendUInt32(UInt32(keys.count))
        for (publicKey, comment) in keys {
            guard publicKey.count == 32, isSafeComment(comment) else { return failure }
            var keyBlob = SSHAgentWriter()
            keyBlob.appendString(Data("ssh-ed25519".utf8))
            keyBlob.appendString(publicKey)
            body.appendString(keyBlob.data)
            body.appendString(Data(comment.utf8))
        }
        return body.data
    }

    /// Encodes the OpenSSH signature blob around a raw 64-byte Ed25519
    /// signature, then wraps it in SSH_AGENT_SIGN_RESPONSE.
    static func signature(_ bytes: Data) -> Data {
        guard bytes.count == 64 else { return failure }
        var signatureBlob = SSHAgentWriter()
        signatureBlob.appendString(Data("ssh-ed25519".utf8))
        signatureBlob.appendString(bytes)
        var response = SSHAgentWriter()
        response.appendByte(14) // SSH_AGENT_SIGN_RESPONSE
        response.appendString(signatureBlob.data)
        return response.data
    }

    static func fingerprint(_ publicKey: Data) -> String {
        var keyBlob = SSHAgentWriter()
        keyBlob.appendString(Data("ssh-ed25519".utf8))
        keyBlob.appendString(publicKey)
        let digest = Data(SHA256.hash(data: keyBlob.data))
        let encoded = digest.base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:" + encoded
    }
}

private func isSafeComment(_ comment: String) -> Bool {
    guard comment.utf8.count <= 255 else { return false }
    return comment.unicodeScalars.allSatisfy {
        $0.properties.generalCategory != .control &&
        $0.properties.generalCategory != .format
    }
}

private struct SSHAgentReader {
    private let data: Data
    private(set) var offset = 0

    init(_ data: Data) {
        self.data = data
    }

    var isAtEnd: Bool { offset == data.count }

    mutating func readByte() -> UInt8? {
        guard offset < data.count else { return nil }
        defer { offset += 1 }
        return data[data.index(data.startIndex, offsetBy: offset)]
    }

    mutating func readUInt32() -> UInt32? {
        guard data.count - offset >= 4 else { return nil }
        let start = data.index(data.startIndex, offsetBy: offset)
        let value = (UInt32(data[start]) << 24) |
                    (UInt32(data[data.index(after: start)]) << 16) |
                    (UInt32(data[data.index(start, offsetBy: 2)]) << 8) |
                    UInt32(data[data.index(start, offsetBy: 3)])
        offset += 4
        return value
    }

    mutating func readString() -> Data? {
        guard let length = readUInt32(),
              UInt64(length) <= UInt64(data.count - offset) else { return nil }
        let end = offset + Int(length)
        defer { offset = end }
        let startIndex = data.index(data.startIndex, offsetBy: offset)
        let endIndex = data.index(data.startIndex, offsetBy: end)
        return Data(data[startIndex..<endIndex])
    }
}

private struct SSHAgentWriter {
    private(set) var data = Data()

    mutating func appendByte(_ value: UInt8) {
        data.append(value)
    }

    mutating func appendUInt32(_ value: UInt32) {
        data.append(UInt8(truncatingIfNeeded: value >> 24))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value))
    }

    mutating func appendString(_ value: Data) {
        precondition(value.count <= Int(UInt32.max))
        appendUInt32(UInt32(value.count))
        data.append(value)
    }
}
