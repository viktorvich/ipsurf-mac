import AppKit

/// Puts a downloaded, checked IPSurf package in place. macOS asks for an administrator in its own dialog; then a
/// background job, as root, copies the package into a root-only folder, checks it again there (the SHA-256 of the
/// signed feed, Apple's notarization, the Developer ID Installer of IPSurf's team) once this IPSurf has quit,
/// installs it and opens IPSurf for the person — the new one, or the old one again when anything failed. When IPSurf
/// does not quit (a page asked to stay), nothing is done.
/// Its journal is /var/log/ipsurf-update.log.
enum UpdateInstaller {
    private static let job = """
        set -u
        pkg=$1; sum=$2; pid=$3; uid=$4
        exec >>/var/log/ipsurf-update.log 2>&1
        echo "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ) IPSurf update from $pkg"
        reopen() { /bin/launchctl asuser "$uid" /usr/bin/sudo -u "#$uid" /usr/bin/open "/Applications/IPSurf for Mac.app"; }
        i=0
        while /bin/kill -0 "$pid" 2>/dev/null; do
          i=$((i+1)); [ $i -le 240 ] || { echo "IPSurf did not quit: nothing done"; exit 1; }
          /bin/sleep 0.5
        done
        work=$(/usr/bin/mktemp -d /private/var/tmp/ipsurf-update.XXXXXX) || { reopen; exit 1; }
        fail() { echo "refused: $1"; /bin/rm -rf "$work"; reopen; exit 1; }
        /bin/cp "$pkg" "$work/u.pkg" || fail copy
        [ "$(/usr/bin/shasum -a 256 "$work/u.pkg" | /usr/bin/cut -c1-64)" = "$sum" ] || fail sha256
        /usr/sbin/spctl --assess --type install -vv "$work/u.pkg" 2>&1 | /usr/bin/grep -q "source=Notarized Developer ID" || fail notarization
        /usr/sbin/pkgutil --check-signature "$work/u.pkg" | /usr/bin/grep -q "Developer ID Installer: .*(WFY99289Q7)" || fail team
        /usr/sbin/installer -pkg "$work/u.pkg" -target / ; rc=$?
        /bin/rm -rf "$work"
        echo "installer exit $rc"
        reopen
        """

    /// nil: the job runs and this IPSurf should quit now; else why it did not start (the person cancelled: `update.cancelled`).
    @MainActor
    static func start(package: String, sha256: String, version: String) -> Notice? {
        guard sha256.count == 64, sha256.allSatisfy({ $0.isHexDigit }), FileManager.default.fileExists(atPath: package) else {
            return Notice("update.mismatch")
        }
        let source = """
            set j to "\(literal(job))"
            set p to "\(literal(package))"
            do shell script "/bin/sh -c " & quoted form of j & " ipsurf-update " & quoted form of p & " \(sha256) \
            \(ProcessInfo.processInfo.processIdentifier) \(getuid()) >/dev/null 2>&1 &" with prompt "\(literal(L("update.prompt", version)))" \
            with administrator privileges
            """
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return Notice("update.installFailed") }
        script.executeAndReturnError(&error)
        guard let error else { return nil }
        if (error[NSAppleScript.errorNumber] as? Int) == -128 { return Notice("update.cancelled") }
        return Notice("update.installFailed", detail: error[NSAppleScript.errorMessage] as? String ?? "")
    }

    /// An AppleScript string literal's inside.
    private static func literal(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
