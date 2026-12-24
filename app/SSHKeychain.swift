import Foundation
import Security

/// Each installed filesystem has its own Keychain namespace. The identifier
/// lives beside meta.db, outside the mounted data/ tree and fakefs exports.
struct SSHKeychain: SSHAgentStore {
    private let service: String

    init(root: URL) throws {
        let marker = root.appendingPathComponent(".ssh-agent-id")
        if !FileManager.default.fileExists(atPath: marker.path) {
            try Data(UUID().uuidString.utf8).write(to: marker, options: .withoutOverwriting)
        }
        let text = try String(contentsOf: marker, encoding: .utf8)
        guard let id = UUID(uuidString: text), let bundle = Bundle.main.bundleIdentifier else {
            throw failure(errSecParam)
        }
        service = "\(bundle).ssh-agent.\(id.uuidString)"
    }

    private func query(_ publicKey: Data? = nil) -> [String: Any] {
        var attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
        ]
        if let publicKey {
            attributes[kSecAttrAccount as String] = publicKey.base64EncodedString()
        }
        return attributes
    }

    func identities() throws -> [(Data, String)] {
        var match = query()
        match[kSecReturnAttributes as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw failure(status) }
        guard let items = result as? [[String: Any]] else { throw failure(errSecDecode) }
        return try items.map { item in
            guard let account = item[kSecAttrAccount as String] as? String,
                  let publicKey = Data(base64Encoded: account), publicKey.count == 32 else {
                throw failure(errSecDecode)
            }
            return (publicKey, item[kSecAttrLabel as String] as? String ?? "")
        }
    }

    // Only a signing request reads secret data. Never retain a key between requests.
    func seed(for publicKey: Data) throws -> Data {
        var match = query(publicKey)
        match[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &result)
        guard status == errSecSuccess else { throw failure(status) }
        guard let seed = result as? Data, seed.count == 32 else { throw failure(errSecDecode) }
        return seed
    }

    func add(seed: Data, publicKey: Data, comment: String) throws {
        var item = query(publicKey)
        item[kSecAttrLabel as String] = comment
        item[kSecValueData as String] = seed
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status) }
    }

    func remove(_ publicKey: Data) throws {
        let status = SecItemDelete(query(publicKey) as CFDictionary)
        guard status == errSecSuccess else { throw failure(status) }
    }
}

private func failure(_ status: OSStatus) -> NSError {
    NSError(domain: NSOSStatusErrorDomain, code: Int(status))
}
