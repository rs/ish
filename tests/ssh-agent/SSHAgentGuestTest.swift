import Foundation

final class InMemorySSHAgentStore: SSHAgentStore {
    private let lock = NSLock()
    private var keys: [Data: (Data, String)] = [:]

    func identities() throws -> [(Data, String)] {
        lock.lock()
        defer { lock.unlock() }
        return keys.map { ($0.key, $0.value.1) }
    }

    func seed(for publicKey: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = keys[publicKey] else { throw StoreError.missing }
        return entry.0
    }

    func add(seed: Data, publicKey: Data, comment: String) throws {
        lock.lock()
        defer { lock.unlock() }
        keys[publicKey] = (seed, comment)
    }

    func remove(_ publicKey: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        keys.removeValue(forKey: publicKey)
    }

    private enum StoreError: Error { case missing }
}

private let testAgent = SSHAgent(store: InMemorySSHAgentStore(), confirm: { _ in true })

@_cdecl("ish_test_ssh_agent_accept")
func ishTestSSHAgentAccept(_ fd: Int32) -> Bool {
    testAgent.setAvailable(true)
    return testAgent.accept(fd)
}
