<p align="center">
  <img src="docs/images/icon.png" width="96" height="96" alt="IPSurf for Mac">
</p>

<h1 align="center">IPSurf for Mac</h1>

<p align="center">
  <b>Browse through your own server. See the verified exit IP in every window.</b><br>
  Chromium for Apple silicon, with separate browser data for each server.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20silicon-24292f?logo=apple" alt="macOS 15+ on Apple silicon">
  <img src="https://img.shields.io/badge/engine-Chromium%20%C2%B7%20CEF-4285F4?logo=googlechrome&amp;logoColor=white" alt="Chromium with CEF">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0--or--later-238636" alt="AGPL-3.0-or-later"></a>
</p>

<p align="center">
  <a href="docs/INSTALL.md">Install</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="docs/LEAKS.md">Leak measurements</a> ·
  <a href="SECURITY.md">Security</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="README.ru.md">Русский</a>
</p>

---

## Why IPSurf

Use one server address for an office allowlist, a hosting panel, or an account that checks where you sign in from. IPSurf
gives each server its own cookies, tabs, bookmarks and history. Your other apps keep their usual network routes.

Mac and iPhone can use the same server and access-key format. Give each device its own key when you want to revoke
access independently. [IPSurf for iPhone](https://github.com/viktorvich/ip-browser)

## Quick start

**The public release includes the source and build instructions.** Build a signed package on an Apple silicon Mac with
macOS 15 or later. [Source releases](https://github.com/viktorvich/ipsurf-mac/releases) · [Build from source](#build-from-source)

| Where you are starting | What to do |
| --- | --- |
| You have an access key or a QR code | Choose **I have a key or QR code**. Paste the key, open a QR image, or click the `ipbrowser://` link. |
| You have your own VPS | Choose **Server → Add a Server → My server**. Enter the IP and password from your hosting provider. [Server requirements](#your-server) |
| You are updating IPSurf | Quit the app and install the new signed package. Existing profiles, site data and tabs are preserved. [Update and recovery](docs/INSTALL.md#update-or-recover) |

### First launch

1. Open IPSurf from Applications and follow the macOS prompts to allow its network filter.
2. Select your server. Once verification succeeds, the toolbar shows its name and exit IP.
3. Open **Server → Leak Test** to see the observed address, WebRTC, geolocation and time-zone results.

[Installation, filter approval and removal](docs/INSTALL.md)

## What you can do

| Use IPSurf for | What you get |
| --- | --- |
| Everyday browsing | Chromium tabs, address-bar search, downloads, bookmarks, history, find on page, zoom, sign-in popups and Incognito. You can make IPSurf your default browser. |
| Separate accounts | Each server profile reopens with its own sign-ins, site data and tabs. Switch profiles from the **Server** menu. |
| A visible, verified route | The toolbar in every window shows the profile, exit IP and connection state. If verification fails, new pages wait. A verified alternative can carry new requests. |
| Consistent site location signals | IPSurf uses the learned server time zone for pages, frames and workers. It uses UTC while the zone is unknown. Geolocation requests are denied and WebRTC cannot reveal the Mac's address. |
| Sharing access | Create a key or QR code for another device and revoke that device from **Server → Servers…**. Open the **⋯** menu beside a managed server and choose **Devices…**. |

## How it works

```mermaid
flowchart LR
    subgraph MAC["Your Mac"]
        B["Chromium browser"] --> G["Loopback gate<br/>127.0.0.1"]
        G -->|"Verified transports"| X["IPSurf route service<br/>Xray core"]
        K["Kernel sandbox"] -. "Limits the network process to loopback" .-> B
        F["macOS network filter"] -. "Restricts browser socket flows" .-> B
    end
    X -->|"UDP · Hysteria 2"| S["Your server"]
    X -->|"TCP 443 · VLESS over XHTTP"| S
    S -->|"Website requests · pinned IPv4"| W["Websites"]
    classDef route fill:#12465d,stroke:#2786a4,color:#fff;
    class G,X,S route;
```

The gate admits each transport after two of three public IP witnesses agree on the profile's address. The app checks again
while the route is in use. The route service reaches the selected server, where website names are resolved. Hysteria uses
port hopping. XHTTP is available when the server's TCP front end is configured.

[Architecture and recovery](docs/ARCHITECTURE.md) · [Route tests](docs/TESTING.md)

## Security model

| Check | What to expect |
| --- | --- |
| Network route | The browser can reach its loopback gate. When a transport loses admission, the gate closes its open streams. macOS system services and other apps use their usual routes. |
| Public IP | The installer pins the source address on the VPS while its firewall rule is in place. If the provider changes NAT outside the VPS, websites can see a different address until the next check detects it. |
| SSH setup | Compare the SSH host-key fingerprint with the hosting console before sending a password. IPSurf remembers the confirmed key, discards the password, and uses a restricted management key. |
| Site privacy | Websites can still see identifying traits such as language and display size. The server operator can see which sites are reached. HTTPS protects page contents in transit. |
| Leak Test | The built-in page reports completed and incomplete checks separately. Use the linked external tests for DNS, WebTransport and passkey requests. |

The browser stops when it loses verified filter protection. With a second active content filter, macOS can interrupt other
apps' open TCP connections during a filter change. IPSurf asks first when it detects this case.

IPSurf has no accounts, analytics or ads. [Security reports](SECURITY.md) · [Measurements and limits](docs/LEAKS.md) · [Privacy](docs/PRIVACY.md)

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

## Questions

**What if the connection chip changes colour?** **Server → Check the Route Again** starts another verification round.
**Server → Connection Log…** shows the result. Compare an unexpected exit IP with your server before accepting it.

**Does IPSurf replace my VPN?** IPSurf routes its own browser through your server. Your VPN can still carry the connection
from the Mac to that server. Other apps continue using their existing routes.

**Can I use a profile from 0.1?** Add the server again with an IPSurf access key or install the 0.2 server. Version 0.1 used
SSH sessions and kept its browser data separately.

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
installer. The codec patent terms are separate from IPSurf's source license. [CEF documentation on proprietary codecs](https://support.google.com/webdesigner/answer/10043691)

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
