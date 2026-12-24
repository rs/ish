import CryptoKit
import Darwin
import Foundation

protocol SSHAgentStore {
    func identities() throws -> [(Data, String)]
    func seed(for publicKey: Data) throws -> Data
    func add(seed: Data, publicKey: Data, comment: String) throws
    func remove(_ publicKey: Data) throws
}

enum SSHAgentChange: Equatable {
    case add(fingerprint: String)
    case remove(fingerprint: String)
    case removeAll(count: Int)
}

/// The guest connects to a private socket pair. No network or filesystem
/// listener exists. Only the worker that owns a descriptor ever closes it.
final class SSHAgent {
    private let store: SSHAgentStore
    private let confirm: (SSHAgentChange) -> Bool
    private let state = NSLock()
    private var available = false
    private var generation: UInt64 = 0
    private var connections = Set<Int32>()
    // Serialize changes with signatures, including the snapshot shown for -D.
    // The main thread never acquires this lock.
    private let operations = NSLock()

    init(store: SSHAgentStore, confirm: @escaping (SSHAgentChange) -> Bool) {
        self.store = store
        self.confirm = confirm
    }

    func setAvailable(_ available: Bool) {
        state.lock()
        defer { state.unlock() }
        self.available = available
        if !available {
            generation &+= 1
            for fd in connections {
                shutdown(fd, SHUT_RDWR)
            }
        }
    }

    private func isCurrent(_ session: UInt64) -> Bool {
        state.lock()
        defer { state.unlock() }
        return available && generation == session
    }

    func accept(_ fd: Int32) -> Bool {
        state.lock()
        defer { state.unlock() }
        guard available, connections.count < 8 else { return false }
        var yes: Int32 = 1
        let size = socklen_t(MemoryLayout.size(ofValue: yes))
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, size) == 0 else { return false }
        let session = generation
        connections.insert(fd)
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                self.state.lock()
                self.connections.remove(fd)
                close(fd)
                self.state.unlock()
            }
            while self.isCurrent(session) && autoreleasepool(invoking: {
                self.serveRequest(fd, session: session)
            }) {}
        }
        return true
    }

    private func serveRequest(_ fd: Int32, session: UInt64) -> Bool {
        guard let header = readExactly(fd, count: 4) else { return false }
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...262144).contains(length),
              var packet = readExactly(fd, count: length) else { return false }
        defer { packet.resetBytes(in: 0..<packet.count) }
        let request = SSHAgentRequest.parse(packet)
        // Do not service a forwarded connection, even if the client ignores
        // the failed extension. We do not implement host binding.
        if case .bind(forwarding: true) = request {
            _ = sendFrame(fd, SSHAgentResponse.extensionFailure)
            return false
        }
        let response = (try? respond(to: request, session: session)) ?? SSHAgentResponse.failure
        return isCurrent(session) && sendFrame(fd, response)
    }

    private func respond(to request: SSHAgentRequest?, session: UInt64) throws -> Data {
        operations.lock()
        defer { operations.unlock() }
        let failure = SSHAgentResponse.failure
        guard isCurrent(session), let request else { return failure }
        switch request {
        case .list:
            return SSHAgentResponse.identities(try store.identities())
        case let .add(seed, publicKey, comment):
            let identities = try store.identities()
            if identities.contains(where: { $0.0 == publicKey }) { return SSHAgentResponse.success }
            guard identities.count < 64,
                  confirm(.add(fingerprint: SSHAgentResponse.fingerprint(publicKey))),
                  isCurrent(session) else { return failure }
            try store.add(seed: seed, publicKey: publicKey, comment: comment)
        case let .remove(publicKey):
            guard try store.identities().contains(where: { $0.0 == publicKey }),
                  confirm(.remove(fingerprint: SSHAgentResponse.fingerprint(publicKey))),
                  isCurrent(session) else { return failure }
            try store.remove(publicKey)
        case .removeAll:
            let identities = try store.identities()
            guard identities.isEmpty || confirm(.removeAll(count: identities.count)) else { return failure }
            for (publicKey, _) in identities {
                guard isCurrent(session) else { return failure }
                try store.remove(publicKey)
            }
        case let .sign(publicKey, message):
            var seed = try store.seed(for: publicKey)
            defer { seed.resetBytes(in: 0..<seed.count) }
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            guard key.publicKey.rawRepresentation == publicKey, isCurrent(session) else { return failure }
            return SSHAgentResponse.signature(try key.signature(for: message))
        case .bind:
            return SSHAgentResponse.extensionFailure
        case .lock:
            return failure
        }
        return SSHAgentResponse.success
    }

    private func readExactly(_ fd: Int32, count: Int) -> Data? {
        var data = Data(count: count)
        let complete = data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
            var offset = 0
            while offset < count {
                let n = read(fd, bytes.baseAddress! + offset, count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
        return complete ? data : nil
    }

    private func sendFrame(_ fd: Int32, _ payload: Data) -> Bool {
        var length = UInt32(payload.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(payload)
        return frame.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            var offset = 0
            while offset < bytes.count {
                let n = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }
}
