import Foundation

/// What macOS does to other programs' open connections when IPSurf changes the set of content filters
/// on the Mac: turns its filter on, replaces it or removes it. XNU's `content_filter.c` keeps them only
/// when every running content filter asks to; next to one that does not (some VPN clients and
/// firewalls), it drops their data. Then IPSurf asks before it changes anything.
enum FilterImpact {
    /// The kernel's view of the content filters.
    struct Kernel: Equatable {
        /// How many run.
        var active: Int
        /// Every one of them asks to keep open connections (CFIL_BEHAVIOR_FLAG_PRESERVE_CONNECTIONS).
        var keepsConnections: Bool

        /// nil when this macOS does not tell.
        static func current() -> Kernel? {
            guard let active = value("net.cfil.active_count") else { return nil }
            return Kernel(active: active, keepsConnections: (value("net.cfil.behavior_flags") ?? 0) & 1 != 0)
        }

        private static func value(_ name: String) -> Int? {
            var number: UInt32 = 0
            var size = MemoryLayout<UInt32>.size
            return sysctlbyname(name, &number, &size, nil, 0) == 0 ? Int(number) : nil
        }
    }

    /// Whether a change of IPSurf's filter, which runs now or not, breaks other programs' open connections.
    /// Without the kernel's answer it is taken to.
    static func breaksConnections(_ kernel: Kernel?, filterRuns: Bool) -> Bool {
        guard let kernel else { return true }
        return kernel.active > (filterRuns ? 1 : 0) && !kernel.keepsConnections
    }
}
