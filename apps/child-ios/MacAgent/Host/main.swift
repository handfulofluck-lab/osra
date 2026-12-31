import Foundation
import NetworkExtension
import OSRAMacMenu
import SystemExtensions

/// The app that carries the Mac content filter (roadmap 5.9, step (iii), #988).
///
/// The system accepts a system extension only from an app bundle that has it in
/// `Contents/Library/SystemExtensions/`, and a filter runs only once an app has saved a filter configuration
/// that is switched on. This does both, prints what the system said and exits.
///
/// Opened without a command it is the OSRA menu in the menu bar (step (iv), #2032).
///
///     /Applications/OSRAMacHost.app/Contents/MacOS/OSRAMacHost activate     install the extension, turn it on
///     /Applications/OSRAMacHost.app/Contents/MacOS/OSRAMacHost status       what the system has saved
///     /Applications/OSRAMacHost.app/Contents/MacOS/OSRAMacHost deactivate   remove the filter and the extension
///
/// macOS asks a person twice during `activate`: to allow the extension in System Settings, and to allow the
/// filter. Nothing here can answer for them. The printed words are for the test bed and the installer.
private let extensionIdentifier = "com.osratech.agent.filter"

private func finish(_ message: String, code: Int32) -> Never {
    print(message)
    exit(code)
}

private func describe(_ error: Error) -> String {
    let error = error as NSError
    return "\(error.domain) \(error.code): \(error.localizedDescription)"
}

/// The saved configuration, which is what actually starts and stops the filter.
private enum FilterSwitch {
    static func turnOn(then done: @escaping () -> Void) {
        load { manager in
            let configuration = NEFilterProviderConfiguration()
            configuration.filterSockets = true
            configuration.filterPackets = false
            configuration.filterDataProviderBundleIdentifier = extensionIdentifier
            manager.providerConfiguration = configuration
            manager.localizedDescription = "OSRA"
            manager.isEnabled = true
            save(manager, then: done)
        }
    }

    /// Takes "OSRA" out of the filters in System Settings. Without its extension the entry filters nothing, so a failure
    /// here is only printed.
    static func forget(then done: @escaping () -> Void) {
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { _ in
            guard manager.providerConfiguration != nil else { return done() }
            manager.removeFromPreferences { error in
                if let error { print("left: filter configuration: \(describe(error))") }
                done()
            }
        }
    }

    static func load(then use: @escaping (NEFilterManager) -> Void) {
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { error in
            if let error { finish("failed: load filter configuration: \(describe(error))", code: 1) }
            use(manager)
        }
    }

    private static func save(_ manager: NEFilterManager, then done: @escaping () -> Void) {
        manager.saveToPreferences { error in
            if let error { finish("failed: save filter configuration: \(describe(error))", code: 1) }
            done()
        }
    }
}

private final class ExtensionRequest: NSObject, OSSystemExtensionRequestDelegate {
    private let isRemoval: Bool
    private let completed: () -> Void

    init(isRemoval: Bool = false, completed: @escaping () -> Void = {}) {
        self.isRemoval = isRemoval
        self.completed = completed
    }

    /// Ends a removal. Only now, so that a removal that fails has changed nothing.
    private func removed(_ message: String, code: Int32) {
        FilterSwitch.forget { finish(message, code: code) }
    }

    func submit(_ request: OSSystemExtensionRequest) {
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        // The daemon owns the policy file, so replacing a running extension loses nothing.
        print("replacing: \(existing.bundleVersion) with \(ext.bundleVersion)")
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        print("needs_approval: allow \(extensionIdentifier) in System Settings")
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        guard result == .completed else {
            if isRemoval { return removed("result: will_complete_after_reboot", code: 3) }
            finish("result: will_complete_after_reboot", code: 3)
        }
        if isRemoval { return removed("result: extension_removed", code: 0) }
        completed()
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        // A Mac on which nobody ever allowed the filter has none to remove.
        if isRemoval, (error as? OSSystemExtensionError)?.code == .extensionNotFound {
            return removed("result: extension_not_there", code: 0)
        }
        finish("failed: \(describe(error))", code: 1)
    }
}

/// An update that was installed while nobody was logged in could not replace the running web filter, because only an app
/// in somebody's session can ask macOS for that. The menu does it at its next start. It asks nobody: a filter that is
/// not there or not allowed yet is left to `activate`, and one that macOS allowed before is replaced without a question.
private final class FilterUpdate: NSObject, OSSystemExtensionRequestDelegate {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

    func start() { submit(.propertiesRequest(forExtensionWithIdentifier: extensionIdentifier, queue: .main)) }

    private func submit(_ request: OSSystemExtensionRequest) {
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let running = properties.filter { $0.isEnabled && !$0.isUninstalling }
        guard let version, !running.isEmpty, !running.contains(where: { $0.bundleVersion == version }) else { return }
        submit(.activationRequest(forExtensionWithIdentifier: extensionIdentifier, queue: .main))
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {}
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {}

    // The old filter goes on with the same rules, and the next start of the menu tries again.
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        NSLog("event=filter_update_failed error=%@", describe(error))
    }
}

// Kept for the life of the process: the request holds its delegate weakly.
private let filterUpdate = FilterUpdate()
private var pending: ExtensionRequest?

switch CommandLine.arguments.dropFirst().first {
case "activate":
    pending = ExtensionRequest {
        print("result: extension_active")
        FilterSwitch.turnOn { finish("result: filter_on", code: 0) }
    }
    pending?.submit(.activationRequest(forExtensionWithIdentifier: extensionIdentifier, queue: .main))
case "deactivate":
    pending = ExtensionRequest(isRemoval: true)
    pending?.submit(.deactivationRequest(forExtensionWithIdentifier: extensionIdentifier, queue: .main))
case "status":
    FilterSwitch.load { manager in
        let state = manager.providerConfiguration == nil ? "not_configured" : (manager.isEnabled ? "on" : "off")
        finish("filter: \(state)", code: 0)
    }
case .none:
    MenuDoor.wait()
    filterUpdate.start()
    OSRAMenuApp.main()
default:
    finish("usage: OSRAMacHost [activate | status | deactivate]", code: 2)
}
RunLoop.main.run()
