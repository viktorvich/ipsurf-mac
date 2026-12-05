import Foundation
import NetworkExtension
import SystemExtensions

/// Installs IPSurf's network filter (a system extension) and keeps its configuration enabled.
/// macOS asks the person once to allow the extension and once to let it filter traffic. The filter
/// has its own version, which moves only with its code: an update of the app that leaves it unchanged
/// does not touch it, and one that changes it replaces it without asking macOS's questions again.
/// Next to another filter, any of these breaks other programs' open connections (`FilterImpact`), so
/// the person is asked before it.
final class FilterInstaller: NSObject, OSSystemExtensionRequestDelegate {
    enum Progress: Equatable { case checking, installing, awaitingApproval, enabling, awaitingPermission }

    var onProgress: ((Progress) -> Void)?
    /// Asked before a change that breaks other programs' open connections; false leaves everything as it is.
    var agree: @MainActor () async -> Bool = { false }
    private var activation: CheckedContinuation<Void, Error>?
    private var properties: CheckedContinuation<[OSSystemExtensionProperties], Never>?
    private var propertiesRequest: OSSystemExtensionRequest?
    /// macOS offered to replace the filter with the same one, and that was declined.
    private var keptInstalled = false

    @MainActor
    func ensureEnabled() async throws {
        onProgress?(.checking)
        let build = Bundle.main.object(forInfoDictionaryKey: "IPSurfFilterBuild") as? String
        let installed = await currentProperties()
        let saved = await configuration()
        let serving = installed.contains { Self.serves($0, build: build) }
        if !serving || !saved.wanted {
            try await agreeToChange(filterRuns: saved.on && Self.anyRunning(installed))
        }
        if !serving {
            // Replacing a running filter restarts it, and only a configuration that already asks for it
            // keeps other programs' connections.
            if saved.on { try await enableConfiguration() }
            onProgress?(.installing)
            try await submit(.activationRequest(forExtensionWithIdentifier: Identifiers.filter, queue: .main))
        }
        onProgress?(.enabling)
        try await enableConfiguration()
    }

    /// Removes the filter configuration and the extension; macOS asks for an administrator.
    @MainActor
    func uninstall() async throws {
        let installed = await currentProperties()
        if await configuration().on, Self.anyRunning(installed) {
            try await agreeToChange(filterRuns: true)
        }
        let manager = NEFilterManager.shared()
        try await manager.loadFromPreferences()
        if manager.providerConfiguration != nil {
            try await manager.removeFromPreferences()
        }
        try await submit(.deactivationRequest(forExtensionWithIdentifier: Identifiers.filter, queue: .main))
    }

    @MainActor
    private func agreeToChange(filterRuns: Bool) async throws {
        guard FilterImpact.breaksConnections(FilterImpact.Kernel.current(), filterRuns: filterRuns) else { return }
        guard await agree() else { throw Notice("filter.later") }
    }

    /// The installed filter is the one inside this app (the filter's version is in Config/Version.xcconfig).
    private static func serves(_ filter: OSSystemExtensionProperties, build: String?) -> Bool {
        filter.isEnabled && !filter.isUninstalling && filter.bundleVersion == build
    }

    private static func anyRunning(_ filters: [OSSystemExtensionProperties]) -> Bool {
        filters.contains { $0.isEnabled && !$0.isUninstalling }
    }

    @MainActor
    private func enableConfiguration() async throws {
        let manager = NEFilterManager.shared()
        do {
            try await manager.loadFromPreferences()
            if !manager.isEnabled || !FilterConfiguration.isCurrent(manager.providerConfiguration) {
                manager.providerConfiguration = FilterConfiguration.wanted()
                manager.localizedDescription = "IPSurf for Mac"
                manager.isEnabled = true
                onProgress?(.awaitingPermission)
                try await manager.saveToPreferences()
                try await manager.loadFromPreferences()
            }
        } catch {
            throw Notice("filter.notAllowed", detail: error.localizedDescription)
        }
        guard manager.isEnabled else { throw Notice("filter.notAllowed") }
    }

    /// IPSurf's saved filter configuration: whether it is on, and whether it is the one wanted.
    @MainActor
    private func configuration() async -> (on: Bool, wanted: Bool) {
        let manager = NEFilterManager.shared()
        guard (try? await manager.loadFromPreferences()) != nil else { return (false, false) }
        let on = manager.isEnabled && manager.providerConfiguration?.filterDataProviderBundleIdentifier == Identifiers.filter
        return (on, on && FilterConfiguration.isCurrent(manager.providerConfiguration))
    }

    @MainActor
    private func currentProperties() async -> [OSSystemExtensionProperties] {
        await withCheckedContinuation { continuation in
            let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: Identifiers.filter, queue: .main)
            request.delegate = self
            properties = continuation
            propertiesRequest = request
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    @MainActor
    private func submit(_ request: OSSystemExtensionRequest) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            activation = continuation
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    // MARK: OSSystemExtensionRequestDelegate (on the main queue)

    func request(_ request: OSSystemExtensionRequest, foundProperties found: [OSSystemExtensionProperties]) {
        guard request === propertiesRequest else { return }
        let waiting = properties
        properties = nil
        propertiesRequest = nil
        waiting?.resume(returning: found)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        onProgress?(.awaitingApproval)
    }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        // Replacing the same filter would restart it for nothing - next to another filter, breaking connections.
        guard Self.serves(existing, build: replacement.bundleVersion) else { return .replace }
        keptInstalled = true
        return .cancel
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if request === propertiesRequest { return }
        let waiting = activation
        activation = nil
        keptInstalled = false
        if result == .completed {
            waiting?.resume()
        } else {
            waiting?.resume(throwing: Notice("filter.reboot"))
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if request === propertiesRequest {
            let waiting = properties
            properties = nil
            propertiesRequest = nil
            waiting?.resume(returning: [])
            return
        }
        let waiting = activation
        activation = nil
        if keptInstalled {
            keptInstalled = false
            waiting?.resume()
            return
        }
        let code = (error as? OSSystemExtensionError)?.code
        let key: String
        switch code {
        case .codeSignatureInvalid: key = "filter.signature"
        case .unsupportedParentBundleLocation: key = "filter.location"
        case .authorizationRequired, .requestCanceled: key = "filter.notAllowed"
        default: key = "filter.failed"
        }
        waiting?.resume(throwing: Notice(key, detail: error.localizedDescription))
    }
}
