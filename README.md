<p align="center"><img src="docs/images/icon.png" width="88" alt="IPSurf"></p>

# IPSurf for Mac

[Русский](README.ru.md) · [ipsurf.org](https://ipsurf.org/en/) · [iPhone](https://github.com/viktorvich/ip-browser) · [Android](https://github.com/viktorvich/ipsurf-android) · [v0.2.25](https://github.com/viktorvich/ipsurf-mac/releases/tag/v0.2.25)

A Chromium browser for Apple silicon Macs running macOS 15 or later. Each window shows the active profile’s exit address. A macOS network filter constrains connections from browser processes.

[Download the signed 0.2.25 installer (build 48)](https://ipsurf.org/download/ipsurf-mac-0.2.25.pkg) · [Install and remove](docs/INSTALL.md) · [Changelog](CHANGELOG.md)

The package includes Chromium with H.264 and AAC support. When tabs reopen, the leak test now checks the current profile’s server address and time zone.

## Quick start

1. Verify the package, open it and follow the installer.
2. Open IPSurf from Applications and allow its network extension in System Settings.
3. Add a server and check the exit address in the Server menu. In-app updates verify the signed feed and ask before installation.

```sh
cd ~/Downloads
echo "493fe54efcd9afafaa1160cdbcdad7fae6a98621274efe35a4e01dc899f10934  ipsurf-mac-0.2.25.pkg" | shasum -a 256 -c -
spctl --assess --verbose=2 --type install ipsurf-mac-0.2.25.pkg
```

## Profiles and servers

A profile keeps its tabs, history and site data. Several profiles can share a server. Switching servers keeps your sign-ins in the profile. IPSurf warns you that sites may see a different IP address and country.

In a server profile, IPSurf checks the exit IP before opening a page. An IPSurf server can offer Hysteria 2 over UDP and XHTTP over TCP. If a connection leads to a different exit, the browser leaves it out. If no verified connection is available, browsing waits for the server to recover.

Choose **Direct** to browse with the device’s usual network address. Other apps keep their own network settings.

## Keys and subscriptions

Scan a QR code, paste an IPSurf key or import an HTTPS subscription. Without a verified server, the app asks before contacting the provider directly. A direct request reveals your network address to that provider. Each document is limited to 500 accepted entries. Connections to one server can appear together.

Treat keys and subscription URLs like passwords. Keep them out of issue reports and screenshots.

## Security model

The built-in test shows the IP and time zone a test page can observe. The flag follows the most frequent country among at least three responses, with a unique lead and at least two matching votes. Google’s result is shown separately. If sources return a country without a time zone, the browser may use a default zone for that country. It can differ from the server’s actual location.

[Architecture](docs/ARCHITECTURE.md) · [Privacy](docs/PRIVACY.md) · [Testing](docs/TESTING.md) · [Routing limits](docs/LEAKS.md)

## Your server

| Requirement | Details |
| --- | --- |
| Host | Ubuntu 22.04 or 24.04, or Debian 12 or 13. x86_64 or arm64, systemd, one public IPv4. Start with 1 GB of RAM. |
| UDP | Hysteria 2 uses UDP 443 and ports 20000–29999 for port hopping. |
| TCP | Xray-core uses VLESS Encryption over XHTTP on TCP 443, behind a small Caddy site. TCP 80 allows certificate issuance. If the certificate cannot be issued, the installer can offer UDP only. |
| Device access | The installer creates a separate key per device. The Mac that installed the server can list, add and revoke devices. |
| Remove | Run `sudo ip-browser-manage uninstall` on your server to remove the IPSurf services and the firewall openings they added. |

Open **Server → Add a Server → My server** and enter the IP and password. If your provider gave you a different SSH username
or port, open **Change username, port or name**. The first connection asks you to check the server fingerprint. [Shared installer](Server/install.sh) · [Installation guide](docs/INSTALL.md)

## Build from source

On a Mac with Apple silicon, full Xcode, [CMake](https://cmake.org) 3.21+, [XcodeGen](https://github.com/yonaskolb/XcodeGen),
Go (the pinned toolchain is fetched), git and python3. Building Chromium needs about 150 GB of free disk and several hours.

```sh
# Choose a codec mode. Use a separate work directory for each mode.
CODECS=open tools/cef/build.sh "$HOME/cef-work-open"
# Put the printed digest in CEF_DIST_SHA256 in tools/cef/version.sh.
CEF_DIST=$(find "$HOME/cef-work-open/dist" -maxdepth 1 -name '*.tar.bz2' -print)
CEF_DIST="$CEF_DIST" tools/setup.sh
tools/test.sh
# Set TEAM, IDENTITY, PROFILES and INSTALLER_IDENTITY for your own Apple Developer account.
TEAM="$TEAM" tools/build.sh
TEAM="$TEAM" IDENTITY="$IDENTITY" PROFILES="$PROFILES" tools/sign.sh "build/IPSurf for Mac.app"
INSTALLER_IDENTITY="$INSTALLER_IDENTITY" tools/package.sh "build/IPSurf for Mac.app" IPSurf.pkg
```

Then notarize the package (`xcrun notarytool`) and staple the ticket: macOS loads the network filter only from a notarized,
Developer ID signed app. Signing needs your own bundle identifiers (they start with `app.ipsurf.mac`: `project.yml`,
`Config/`, `Sources/Shared/Identifiers.swift` and the places that name them) and two Developer ID provisioning profiles that
grant the content filter (see `tools/sign.sh`). `tools/setup.sh --official` uses CEF's official build instead: it compiles and
runs the tests, but without IPSurf's patches the browser refuses to serve pages.

### Codec modes

| Build command | Video and audio support |
|---|---|
| `CODECS=open tools/cef/build.sh ~/cef-work-open` | VP8, VP9, AV1, Opus and Vorbis. Sites that require H.264 or AAC media may fail to play it. |
| `CODECS=proprietary tools/cef/build.sh ~/cef-work-proprietary` | Includes H.264 and AAC software decoding in the bundled FFmpeg and H.264 encoding in OpenH264. Chromium can also use macOS media frameworks where available. |

Use the archive SHA-256 printed by the build for the selected mode in `tools/cef/version.sh`, then pass that archive to
`tools/setup.sh`. The current pinned archive was built with `CODECS=proprietary`. Release notes state the mode of the exact
installer. The codec patent terms are separate from IPSurf's source license.

<details><summary><b>Project layout</b></summary>

```
Sources/App       the application: windows, menus, servers, the route button, Chromium's host
Sources/Engine    the CEF engine: switches, preferences, the start page and leak test pages
Sources/Helper    Chromium's helper processes, which prove the sandbox wall
Sources/Route     the route service: gate, Xray core, exit verification, servers, SSH installer
Sources/Filter    the network filter (system extension) and its rule
Sources/Shared    identifiers and the messages between these parts
Server/install.sh the whole server side
tools/cef         the engine build and IPSurf's patches
Tests/            unit tests
```
</details>

## Acknowledgments

IPSurf for Mac stands on [Chromium](https://www.chromium.org) and the
[Chromium Embedded Framework](https://github.com/chromiumembedded/cef), [Xray-core](https://github.com/XTLS/Xray-core) and
[libXray](https://github.com/XTLS/libXray), [Hysteria](https://github.com/apernet/hysteria),
[Caddy](https://github.com/caddyserver/caddy), Apple's [SwiftNIO](https://github.com/apple/swift-nio),
[SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) and [Swift Crypto](https://github.com/apple/swift-crypto). Their
licenses: [Resources/licenses.txt](Resources/licenses.txt).

## Contributing

See the [contribution guide](CONTRIBUTING.md) for local tests, bug reports and the checklist for route changes. User-facing
changes should include both languages and a [changelog entry](CHANGELOG.md).

## License

IPSurf for Mac is open source and dual-licensed:

1. **Open source:** the [GNU Affero General Public License v3.0 or later](LICENSE) (AGPL-3.0-or-later). Anyone may use, study,
   change and share it. A modified version you give to others, as an app or as a network service, must come with its complete
   source under the same license.
2. **Commercial:** a separate license is available to anyone who cannot meet the AGPL, for example a closed-source product. Ask
   in this repository's issues.

Copyright © 2026 viktorvich. The name "IPSurf" and its icon are not covered by either license: a modified version must use its
own name and icon. Chromium, CEF and the other bundled components keep their own licenses
([Resources/licenses.txt](Resources/licenses.txt)).
