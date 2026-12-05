import Foundation

/// The app's own arguments, given by the instance it follows (Chromium never sees them).
struct LaunchOptions {
    var profile: UUID?
    /// The instance before this one stopped because the filter stopped protecting it.
    var protectionLost = false
    var uninstallFilter = false
    /// The person agreed that removing the filter breaks other programs' open connections.
    var connectionsAgreed = false
    /// Browser data of a removed profile, to delete now that its browser has quit.
    var forget: UUID?

    init(_ arguments: [String]) {
        for argument in arguments.dropFirst() {
            if argument.hasPrefix("--profile=") {
                profile = UUID(uuidString: String(argument.dropFirst("--profile=".count)))
            } else if argument.hasPrefix("--forget=") {
                forget = UUID(uuidString: String(argument.dropFirst("--forget=".count)))
            } else if argument == "--protection-lost" {
                protectionLost = true
            } else if argument == "--uninstall-filter" {
                uninstallFilter = true
            } else if argument == "--connections-agreed" {
                connectionsAgreed = true
            }
        }
    }
}

enum Relaunch {
    /// Opens the app again once this process has gone - at most a minute later, else not at all.
    static func afterExit(arguments: [String]) {
        let script = """
            n=0
            while /bin/kill -0 "$1" 2>/dev/null; do n=$((n+1)); [ "$n" -gt 300 ] && exit 0; /bin/sleep 0.2; done
            /bin/sleep 0.3; app="$2"; shift 2; exec /usr/bin/open -n "$app" --args "$@"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "relaunch", String(getpid()), Bundle.main.bundlePath] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
