import Foundation

/// The app's words, from Localizable.strings (en, ru).
func L(_ key: String, _ arguments: CVarArg...) -> String {
    let format = NSLocalizedString(key, comment: "")
    return arguments.isEmpty ? format : String(format: format, locale: L10n.locale, arguments: arguments)
}

enum L10n {
    static var isRussian: Bool { (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("ru") }
    static var locale: Locale { Locale(identifier: isRussian ? "ru_RU" : "en_US") }

    static func countryName(_ code: String) -> String? { locale.localizedString(forRegionCode: code) }

    /// The flag of a two-letter country code, or a globe.
    static func flag(_ code: String?) -> String {
        guard let code = code?.uppercased(), code.count == 2, code.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) })
        else { return "🌐" }
        var flag = String.UnicodeScalarView()
        for scalar in code.unicodeScalars {
            if let indicator = Unicode.Scalar(127_397 + scalar.value) { flag.append(indicator) }
        }
        return String(flag)
    }

    /// A localized text, or nil when there is none for this key.
    private static func known(_ key: String) -> String? {
        let value = NSLocalizedString(key, comment: "")
        return value == key ? nil : value
    }

    static func progress(_ kind: InstallProgress.Kind) -> String {
        switch kind {
        case .connecting(let host): return L("install.connecting", host)
        case .retrying(let attempt): return L("install.retry", attempt)
        case .step(let number, _, let text):
            if number == 2, text.hasPrefix("Downloading "),
                let component = text.split(separator: " ").dropFirst().first,
                ["Hysteria", "Xray", "Caddy"].contains(component)
            {
                return L("step.2.component", String(component))
            }
            let key = text.hasPrefix("Waiting") ? "step.\(number).waiting" : "step.\(number)"
            return known(key) ?? known("step.\(number)") ?? text
        case .warning(let code, _): return known("warn.\(code)") ?? L("warn.other")
        }
    }

    static func problem(_ failure: InstallFailure) -> (title: String, advice: String) {
        let title = known("problem.\(failure.code).title") ?? L("problem.other.title")
        let advice = known("problem.\(failure.code).advice") ?? ""
        return (
            title.replacingOccurrences(of: "%HOST%", with: failure.host),
            advice.replacingOccurrences(of: "%HOST%", with: failure.host))
    }

    static func issue(_ issue: RouteIssue?) -> String {
        switch issue {
        case nil: return ""
        case .noReply(let kinds, let websiteResponded):
            return L(websiteResponded ? "issue.noReplyButSites" : "issue.noReply", kinds.joined(separator: ", "))
        case .noAgreement: return L("issue.noAgreement")
        case .localGateway: return L("issue.localGateway")
        case .zoneUnknown(let said): return L("issue.zoneUnknown", said)
        }
    }
}

extension Notice {
    var text: String {
        let format = NSLocalizedString(key, comment: "")
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: L10n.locale, arguments: arguments.map { $0 as CVarArg })
    }
}
