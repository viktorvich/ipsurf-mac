<p align="center">
  <img src="docs/images/icon.png" width="96" height="96" alt="IPSurf for Mac">
</p>

<h1 align="center">IPSurf for Mac</h1>

<p align="center">
  <b>A Mac browser that reaches the internet only from your own server's IP address.<br>
  If the server cannot be reached, pages wait. They never go out from your own address.</b>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B%20·%20Apple%20silicon-black?logo=apple" alt="macOS 15+ on Apple silicon">
  <img src="https://img.shields.io/badge/engine-Chromium%20(CEF%20158)-4285F4?logo=googlechrome&logoColor=white" alt="Chromium, CEF 158">
  <img src="https://img.shields.io/badge/server-Hysteria%202%20·%20XHTTP-0a7bbb" alt="Hysteria 2 and XHTTP">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-blue" alt="AGPL-3.0"></a>
</p>

<p align="center">
  <a href="#first-launch">First launch</a> ·
  <a href="#your-server">Your server</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#security-model">Security model</a> ·
  <a href="#questions">Questions</a> ·
  <a href="#build-from-source">Build</a> ·
  <a href="README.ru.md">Русский</a>
</p>

---

## Why

Some services let you in only from one IP address: an office allowlist, a hosting panel, an account that locks itself when
the address changes. Others show what they show by country. IPSurf for Mac is **one browser that always uses one address —
your server's — and keeps those logins apart from everything else**, while the rest of the Mac keeps its own network. It is
the Mac sibling of IPSurf for iPhone and opens the same access keys.

## Features

- **A real browser.** Chromium's own tabs, address bar and search, downloads, find on page, zoom, bookmarks, history, tabs
  restored after quitting, sign-in popups and 3-D Secure, per-site permissions, Incognito windows, H.264/AAC video. It can be
  your default browser.
- **One address, enforced twice.** A kernel sandbox around Chromium's network process and a macOS network filter around every
  browser process leave only one way out: IPSurf's own tunnel to your server. There is no direct route to fall back to.
- **The address in sight.** A button in the toolbar of every window, full screen included, names the server and the address
  websites see, and says when it is being checked.
- **Pages wait, tabs stay.** After sleep, a change of network or a silent server, new requests wait until the exit address is
  confirmed again.
- **One server, one browser.** Each server has its own sign-ins, cookies and site data, tabs, bookmarks and history.
- **Looks local, not just routed.** Websites see the server's time zone in pages, frames and workers; they get no location
  and no address of your Mac through WebRTC.
- **Your server in minutes.** Type its address and root password: IPSurf installs the server part over SSH and forgets the
  password.
- **Two connections, chosen for you.** UDP (Hysteria 2 with port hopping) and TCP (VLESS Encryption over XHTTP on port 443),
  each proven to leave from the server's address before it may carry a page.
- **Leak test built in.** *Server → Leak Test*.
- **No accounts, no analytics, no ads, no servers of ours.** [Privacy](docs/PRIVACY.md).

## First launch

**You need** a Mac with Apple silicon and macOS 15 or later (measured on macOS 27.2), and either an access key or a server of
your own.

1. Install the package (`ipsurf-mac-<version>.pkg`) and open **IPSurf for Mac** from Applications.
2. Allow its network filter, once:
   - macOS asks about a new network extension: open **System Settings → General → Login Items & Extensions → Network
     Extensions**, turn **IPSurf for Mac** on and enter an administrator's password;
   - macOS then asks whether IPSurf for Mac may filter network content: choose **Allow**.

   Without the filter the browser does not open.
3. Add a server:
   - **Access key**: paste it (⌘V) or open a picture of its QR code. Clicking an `ipbrowser://` link works too.
   - or **Install on my server** (below).
4. Browse. The toolbar button turns green with the server's name and address. *Server → Leak Test* shows what websites can see.

## Your server

Any VPS with **Ubuntu 22.04/24.04 or Debian 12/13**, x86_64 or arm64, 1 GB of RAM and one public IPv4. Choose the country
whose address websites should see.

*Server → Add a Server → Install on my server*: address, user (`root`, or a user with `sudo`), password → **Install**.
IPSurf installs Hysteria 2 (UDP 443 with port hopping) and Xray-core (VLESS Encryption over XHTTP on TCP 443, next to a small
website with a Let's Encrypt certificate for the server's address). If the certificate cannot be issued — TCP 80 closed at the
provider or taken by another program — the server offers UDP only and the app says so. Only official releases, checked by
checksum. The password is not stored. Before the first password goes, the app shows the server's SSH key fingerprint to compare with the
hosting console; the accepted key is remembered and checked before a password is ever sent again, and
the app's own key on the server can run one management command, never a shell.

*Server → Servers…* switches, renames, deletes and shares servers (a key or QR code; anyone with it uses your server). For a
server installed from this Mac it also lists devices: a new key for another device, or revoke one. To remove IPSurf from the
server: `sudo ip-browser-manage uninstall`.

## How it works

```mermaid
flowchart LR
    B["Chromium<br/>(pages, frames, workers)"] -- "proxy only,<br/>per-session credential" --> G["LocalGate<br/>127.0.0.1"]
    G -- "only connections whose exit<br/>was verified" --> X["Xray core<br/>in the app's service"]
    X -- "UDP · Hysteria 2" --> S[("Your server")]
    X -- "TCP 443 · VLESS over XHTTP" --> S
    S --> W["Websites see<br/>one address"]
    F["macOS network filter"] -. "drops every other flow<br/>of the browser" .- B
    K["kernel sandbox:<br/>loopback only"] -. "around the network process" .- B
```

- The connection core has no direct route: its only outbounds are your server's two connections. Names are resolved on the
  server.
- Before pages pass, three public address services are asked through each connection; two must see the profile's address.
  A different address closes websites until you accept it.
- The filter is proven every two seconds: if it stops dropping the browser's test connection, the browser closes at once and
  the next launch repairs the protection.

More: [architecture](docs/ARCHITECTURE.md) · [leak measurements](docs/LEAKS.md) · [privacy](docs/PRIVACY.md) ·
[testing](docs/TESTING.md)

## Security model

| IPSurf for Mac makes sure that… | …and does not claim to |
|---|---|
| pages, their names and downloads leave your Mac only through your server, or not at all; websites see the server's address, checked before pages pass and again while they do | hide what you do from **your server's owner** (they see which sites you connect to, not HTTPS content) |
| each connection proved its exit address before carrying a page | make you anonymous like Tor: your Mac's traits (screen, fonts, graphics, language) are visible to websites |
| WebRTC gives pages no address of your Mac, and location is refused | route macOS's own system services (updates, certificate checks) — they are not website traffic |
| servers share nothing in the browser: sign-ins, cookies, storage, tabs, history | defend against someone with administrator rights on your Mac |
| other programs' traffic is left alone (only a change of the filter next to another network filter can break their open connections, and IPSurf asks first) | protect other programs |
| the app's key on your server runs one management command, never a shell; your password goes only to the server key you confirmed | compare that key for you: before the first password is sent, IPSurf shows the server's key fingerprint to check against your hoster's console, then requires that key every time |
| on the server, IPSurf's parts send only from the address its setup recorded (an nftables rule: keep it, do not flush nftables) | the address a provider's NAT in front of your server shows: if it changes between two checks, websites can see the new one until the next check closes them |

Found a way around it? Please report it privately: [SECURITY.md](SECURITY.md).

## Questions

**Does it change my Mac's network?** No. Only IPSurf's browser is routed to your server; VPN apps, SSH and other programs
keep their own routes. The filter looks at every new connection of the Mac to find the browser's own and lets all others
pass. Turning the filter on, replacing it or removing it leaves other programs' open connections alone — unless another
network filter is running that does not ask macOS to keep them, as some VPN clients and firewalls don't (Cisco Secure
Client, LuLu). Then macOS itself drops other programs' open TCP connections at that moment (in measurements, SSH sessions
and downloads ended; UDP went on; new connections worked at once), so IPSurf asks first: **Now** or **Later**, which
changes nothing. At the instant the filter is first turned on, a single new request of another program can fail
([measurements](docs/LEAKS.md#other-programs-on-the-mac)).

**Why does macOS ask about the local network?** Only if you install a server whose address is in your local network.

**The button says «no network», «checking…» or «exit address changed».** Pages wait. *Server → Check the Route Again*
repeats the check; *Server → Connection Log…* says what happened. An «exit address changed» means websites would now see
another address: accept it only if you moved the server.

**IPSurf closed itself with a message about its filter.** The filter stopped protecting the browser (turned off, replaced or
crashed). Open IPSurf again: it explains and repairs; your tabs come back.

**Updating?** Install the newer package over the old one: servers, tabs and site data stay. The network filter has its own
version: IPSurf replaces it only when the filter itself changed, without macOS asking its questions again, and asks you
first if another network filter would make the replacement break open connections.

**I used a 0.1 build.** Version 0.2 connects through the IPSurf server and access keys instead of SSH sessions; add your
server again. Data of 0.1 is not used. The first start of 0.2 replaces the network filter once.

**How do I remove it?** *IPSurf for Mac → Remove the Network Filter…* (administrator; next to another network filter IPSurf
asks about open connections first), move the app to the Trash, delete
`~/Library/Application Support/IPSurf for Mac` and, in Keychain Access, the items «IPSurf for Mac servers» and
«IPSurf for Mac Safe Storage».

## Build from source

On a Mac with Apple silicon, full Xcode, [CMake](https://cmake.org) 3.21+, [XcodeGen](https://github.com/yonaskolb/XcodeGen),
Go (the pinned toolchain is fetched), git and python3. Building Chromium needs about 150 GB of free disk and several hours.

```sh
tools/cef/build.sh ~/cef-work          # Chromium with IPSurf's patches and H.264/AAC; prints the archive's SHA-256
#   put that digest into CEF_DIST_SHA256 in tools/cef/version.sh
CEF_DIST=~/cef-work/dist/<archive>.tar.bz2 tools/setup.sh      # also builds the connection core (libXray)
tools/test.sh
TEAM=<team> tools/build.sh
TEAM=<team> IDENTITY="Developer ID Application: …" PROFILES=<folder> tools/sign.sh "build/IPSurf for Mac.app"
INSTALLER_IDENTITY="Developer ID Installer: …" tools/package.sh "build/IPSurf for Mac.app" IPSurf.pkg
```

H.264 and AAC are patented, and their licenses are separate from this source code: whoever distributes a build that contains
them answers for those licenses. `CODECS=open tools/cef/build.sh ~/cef-work` builds Chromium without them (VP8, VP9, AV1, Opus
and Vorbis remain); sites that offer only H.264 or AAC then do not play.

Then notarize the package (`xcrun notarytool`) and staple the ticket: macOS loads the network filter only from a notarized,
Developer ID signed app. Signing needs your own bundle identifiers (they start with `app.ipsurf.mac`: `project.yml`,
`Config/`, `Sources/Shared/Identifiers.swift` and the places that name them) and two Developer ID provisioning profiles that
grant the content filter (see `tools/sign.sh`). `tools/setup.sh --official` uses CEF's official build instead: it compiles and
runs the tests, but without IPSurf's patches the browser refuses to serve pages.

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
