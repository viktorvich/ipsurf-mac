import Foundation
import NetworkExtension

/// The network filter's configuration, as `FilterInstaller` saves it to macOS.
///
/// Turning a content filter on, replacing or removing it makes macOS drop the data of TCP connections
/// that were already open (XNU's `content_filter.c`, «Drop pre-existing TCP sockets»): other programs'
/// SSH sessions, calls and downloads hang or end. macOS spares them when every content filter's
/// configuration asks to keep existing connections. That property has no public header, so it is set
/// only where this macOS has it; without it only that courtesy is lost. The browser gains nothing from
/// it: it starts after the filter is proven and stops with it. Next to a filter that does not ask,
/// `FilterImpact` has the person agree first.
enum FilterConfiguration {
    private static let keepExisting = "preserveExistingConnections"

    static func wanted() -> NEFilterProviderConfiguration {
        let configuration = NEFilterProviderConfiguration()
        configuration.filterSockets = true
        configuration.filterDataProviderBundleIdentifier = Identifiers.filter
        if canKeepExisting(configuration) { configuration.setValue(true, forKey: keepExisting) }
        return configuration
    }

    static func isCurrent(_ configuration: NEFilterProviderConfiguration?) -> Bool {
        guard let configuration, configuration.filterSockets,
              configuration.filterDataProviderBundleIdentifier == Identifiers.filter
        else { return false }
        return !canKeepExisting(configuration) || configuration.value(forKey: keepExisting) as? Bool == true
    }

    private static func canKeepExisting(_ configuration: NEFilterProviderConfiguration) -> Bool {
        configuration.responds(to: NSSelectorFromString("setPreserveExistingConnections:"))
    }
}
