#if os(iOS)
import UIKit

@objc(ISHSSHAgent)
final class SSHAgentUI: NSObject {
    private static var installed: SSHAgentUI?
    private let store: SSHKeychain
    private lazy var agent = SSHAgent(store: store) { [weak self] change in
        self?.confirm(change) ?? false
    }

    @objc(installForRoot:)
    static func install(root: URL) -> Bool {
        guard let store = try? SSHKeychain(root: root) else { return false }
        installed = SSHAgentUI(store: store)
        return true
    }

    // Called on guest threads. Both objects are initialized on the main
    // thread before guest startup and never replaced.
    @objc(acceptSocket:)
    static func accept(_ fd: Int32) -> Bool {
        installed?.agent.accept(fd) ?? false
    }

    private init(store: SSHKeychain) {
        self.store = store
        super.init()
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification,
                     UIApplication.protectedDataDidBecomeAvailableNotification] {
            center.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }
        for name in [UIApplication.willResignActiveNotification,
                     UIApplication.didEnterBackgroundNotification,
                     UIApplication.protectedDataWillBecomeUnavailableNotification] {
            center.addObserver(self, selector: #selector(suspend), name: name, object: nil)
        }
        refresh()
    }

    private var active: Bool {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    @objc private func refresh() {
        agent.setAvailable(active)
    }

    @objc private func suspend() {
        agent.setAvailable(false)
        if let pending { finish(pending, allowed: false) }
    }

    private final class Decision {
        let signal = DispatchSemaphore(value: 0)
        var allowed = false
        weak var alert: UIAlertController?
    }

    private var pending: Decision?

    // Only the socket worker waits. Cancellation, UI and expiry run on main.
    private func confirm(_ change: SSHAgentChange) -> Bool {
        let decision = Decision()
        DispatchQueue.main.async {
            self.pending = decision
            self.present(change, decision)
        }
        decision.signal.wait()
        return decision.allowed
    }

    private func finish(_ decision: Decision, allowed: Bool) {
        guard decision === pending else { return }
        pending = nil
        if !allowed { decision.alert?.dismiss(animated: false) }
        decision.allowed = allowed && active
        decision.signal.signal()
    }

    private func present(_ change: SSHAgentChange, _ decision: Decision) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard active,
              var presenter = scenes.first(where: { $0.activationState == .foregroundActive })?
                .windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            finish(decision, allowed: false)
            return
        }
        while let child = presenter.presentedViewController { presenter = child }
        guard !(presenter is UIAlertController), !presenter.isBeingDismissed,
              presenter.viewIfLoaded?.window != nil else {
            finish(decision, allowed: false)
            return
        }

        let title: String, message: String, action: String, style: UIAlertAction.Style
        switch change {
        case let .add(fingerprint):
            title = "Save Ed25519 key in Keychain?"
            message = "\(fingerprint)\n\nRoot programs in this iSH filesystem can use this key to sign without another prompt while iSH is active and your device is unlocked. Keep your original key as a backup."
            action = "Save Key"
            style = .default
        case let .remove(fingerprint):
            title = "Remove SSH key from Keychain?"
            message = "\(fingerprint)\n\nThe original key file will stay in place."
            action = "Remove Key"
            style = .destructive
        case let .removeAll(count):
            title = "Remove all SSH keys from Keychain?"
            let keys = count == 1 ? "1 saved SSH key" : "\(count) saved SSH keys"
            message = "This removes \(keys) for this iSH filesystem. Original files will stay in place."
            action = "Remove All"
            style = .destructive
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
            self.finish(decision, allowed: false)
        })
        alert.addAction(UIAlertAction(title: action, style: style) { _ in
            self.finish(decision, allowed: true)
        })
        decision.alert = alert
        presenter.present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak decision] in
            if let decision { self.finish(decision, allowed: false) }
        }
    }
}
#endif
