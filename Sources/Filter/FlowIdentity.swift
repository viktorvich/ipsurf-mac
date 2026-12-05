import Darwin
import Foundation
import Security

/// Classifies the processes behind flows by their audit token. A token carries the process
/// generation, so a recycled PID never inherits another process's classification.
final class SenderClassifier {
    private final class Box {
        let value: FlowSender
        init(_ value: FlowSender) { self.value = value }
    }

    private let cache = NSCache<NSData, Box>()
    private let routeRequirement: SecRequirement?
    /// Fallback for a process whose kernel signing identifier cannot be read: anything run
    /// from IPSurf's own bundle is treated as the browser (restrictive).
    private let bundlePrefix = "/Applications/IPSurf for Mac.app/"

    init(team: String) {
        cache.countLimit = 4096
        var requirement: SecRequirement?
        let text = Identifiers.requirement(Identifiers.route, team: team)
        SecRequirementCreateWithString(text as CFString, [], &requirement)
        routeRequirement = requirement
    }

    func classify(_ token: Data?) -> FlowSender {
        guard let token, token.count == MemoryLayout<audit_token_t>.size else { return .unknown }
        let key = token as NSData
        if let cached = cache.object(forKey: key) { return cached.value }
        let audit = token.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
        let sender: FlowSender
        if let task = SecTaskCreateWithAuditToken(nil, audit),
            let identifier = SecTaskCopySigningIdentifier(task, nil) as String?, !identifier.isEmpty
        {
            if Identifiers.isBrowser(identifier) {
                sender = .browser
            } else if identifier == Identifiers.route {
                // An exemption needs the whole proof: our team's signature, still valid.
                sender = passes(routeRequirement, token: token) ? .route : .browser
            } else {
                sender = .other
            }
        } else if let path = executablePath(audit), path.hasPrefix(bundlePrefix) {
            sender = .browser
        } else {
            return .unknown  // not cached: the next flow may find the process identifiable
        }
        cache.setObject(Box(sender), forKey: key)
        return sender
    }

    private func passes(_ requirement: SecRequirement?, token: Data) -> Bool {
        guard let requirement else { return false }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: token] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private func executablePath(_ token: audit_token_t) -> String? {
        var token = token
        var path = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        guard proc_pidpath_audittoken(&token, &path, UInt32(path.count)) > 0 else { return nil }
        return String(cString: path)
    }
}
