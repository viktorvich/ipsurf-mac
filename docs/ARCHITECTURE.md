# Architecture

The routing description below applies to a server profile. The Direct profile uses the device connection. Profiles keep their own website data when switching servers. See [the current release guide](../README.md).

## One route

```
Chromium (CEF, Chrome style): proxy 127.0.0.1:<gate> only — no bypass, no direct fallback, no local DNS
──HTTP CONNECT, one credential per session──▶ LocalGate (route service): a page passes only after the exit was verified
──▶ Xray core inside the route service (libXray): one HTTP inbound per connection kind;
    the only outbounds are the profile's server; no direct outbound, local destinations dropped
──▶ HOP (Hysteria 2 + Salamander, UDP with port hopping, pinned certificate)
    and/or XHTTP (VLESS Encryption over XHTTP, TLS on TCP 443)
──▶ your server: website names are resolved there ──▶ the internet from one address
```

Around it, two walls hold whatever the engine tries on its own:

1. **A kernel sandbox wall** around Chromium's network process: it may connect only to loopback. The refusal comes before
   any packet exists. The helper proves the wall before it serves the first request, and exits if it does not hold
   (`Sources/Helper/main.mm`, `tools/cef/patches/chromium/network-wall.patch`).
2. **A macOS network filter** (system extension): every flow of the browser and its helpers is dropped unless it goes to the
   gate (`Sources/Filter/FilterPolicy.swift`). Other applications are never touched. macOS lets a TCP connection open before
   a filter's verdict, which is why the sandbox wall exists as well.

## Processes

| Process | Signed identifier | May reach |
|---|---|---|
| IPSurf for Mac: the browser (AppKit and Chromium's browser process) | `app.ipsurf.mac` | only the gate |
| Chromium helpers: renderer, GPU, network, utility | `app.ipsurf.mac.helper…` | only the gate; the network process also behind the sandbox wall |
| Route service (XPC service inside the app) | `app.ipsurf.mac.route` | the network: your server (and SSH to it while installing) |
| Network filter (system extension) | `app.ipsurf.mac.filter` | nothing: it decides about flows |

They appear to the person as one application: one Dock icon, one menu bar, Chrome-style browser windows. The filter admits
the route service only when it carries the full code-signing requirement of the team; browser identifiers are restricted
whoever claims them. XPC peers check each other's signatures in both directions.

## The browser

- **Chromium Embedded Framework, Chrome style**: tabs, address bar and search, downloads, find on page, zoom, bookmarks,
  history, session restore, popups with their opener (sign-ins, 3-D Secure), site permissions, Incognito windows — Chromium's
  own interface. The engine is built from source by `tools/cef/build.sh` with H.264/AAC and a small patch set
  (`tools/cef/patches/`): the route button in the toolbar, proxy sign-in without a prompt, popups, the local new tab page,
  the sandbox wall, product name and icon, settings without Google services, location off.
- **The route button** in the toolbar names the server and the verified address in every window, full screen included.
  Its colour and the menu behind it say what is happening (checking, waiting for the network, the address changed).
- **The start page** (`ipsurf://start/`) is made by the app from the profile's own bookmarks and history; page titles and
  addresses chosen by websites are escaped and never become code.
- **No own profiles, no sign-in, no sync, no updater, no Google services**: Safe Browsing, Translate, AI features,
  autofill uploads, metrics, crash reports, component updates and network prediction are off.

## Profiles

Profiles reference a server or use Direct = one browser of its own: cookies, site data, tabs, bookmarks, history, permissions and downloads
list live in `~/Library/Application Support/IPSurf for Mac/Profiles/<id>`. Switching a server restarts the browser into that
folder, with the server's time zone in `TZ`, so every window, frame and worker shows the server's clock. Removing a server
deletes its folder.

Keys live in the route service's item of the login Keychain (never iCloud). Chromium never receives them: it gets only the
gate's address and a per-session credential; the app asks the service for a key only when you share it.

## The route service

| Part | What it does |
|---|---|
| `Core/TunnelController` | the route's state: core start, verification, network changes, sleep and wake, re-checks |
| `Core/RouteProbes`, `Core/ExitVerdict` | three public address services through each connection kind; two must agree on the profile's address |
| `Core/XrayEngine`, `Core/NAT64` | the core's configuration; on IPv6-only networks the server's address is dialed through NAT64 |
| `Core/Region` | the exit address's time zone and country, asked once through the tunnel |
| `Gate/LocalGate`, `Gate/GateBridge`, `Gate/PlainHTTP` | the loopback proxy: admission, choosing a verified kind per connection, handing a silent TLS handshake to the other kind |
| `Core/ProfileStore`, `Core/AccessKey` | servers and their keys; only the two masked kinds are accepted |
| `Install/` | SSH (SwiftNIO SSH) and the installer driver around `Server/install.sh`; new device keys, revocation |
| `Core/ConnectionLog` | the log shown in the app; addresses are hidden when shared |

## Verification and failure

- Websites open only through connection kinds whose own door of the running core was confirmed: two of
  `checkip.amazonaws.com`, `api.ipify.org` and `ipv4.icanhazip.com` saw the profile's address through it. A raw key's first
  agreed address is pinned.
- A different address closes websites until the person accepts it. Services or kinds seeing different addresses close them
  too.
- A completed check removes every unverified door from the gate and closes its website connections. Requests wait when
  no door remains. After 20 seconds without proof the app replaces the core. It backs off up to two minutes if the
  replacements also fail to prove the exit. «Check the route again» on a waiting route starts a fresh core at once.
- When a previously verified kind stays missing for 20 seconds, the app tries a fresh core once while the other kind is
  still healthy. A replacement that starts during a complete outage leaves that repair available when service returns.
  A replacement with a confirmed route spends the attempt. The surviving kind can keep working on its own. A later
  successful proof makes the missing kind eligible for recovery in its next outage.
- A key that changes the profile's exit address, like one with new links, restarts the route closed.
- A network change or a wake after more than 25 seconds starts a fresh core, closed until verified. Pages and tabs stay;
  new requests wait.
- A silent server: the gate hands a TLS handshake to the other kind after its patience; with no other kind, the request
  waits and a route check starts, so the route button stops saying «verified».
- The filter is proven continuously: every 2 seconds the browser tries a loopback probe port whose listener sends every
  byte back. No byte may come back - the connect fails, or, next to another content filter, may open and carry nothing -
  and the filter must report the drop. Without that proof the browser stops at once and the next launch explains and
  repairs (`Sources/App/Protection/FilterProbe.swift`).

## The filter and other programs

macOS asks the filter about every new connection of the Mac, because that is how it finds the browser's own; another
program's connection is allowed at once, without its data being looked at (`Sources/Filter/FilterProvider.swift`).

Turning a content filter on, replacing or removing it normally makes macOS drop the data of every TCP connection that is
already open (XNU, `bsd/net/content_filter.c`), unless every running content filter asks to keep them. The saved filter
configuration asks for that through `preserveExistingConnections`, a property of `NEFilterProviderConfiguration` without a
public header. It is set only where this macOS has it (`Sources/App/Protection/FilterConfiguration.swift`), and a unit test
fails if the SDK or macOS it runs on no longer has it. The browser gains nothing from it: it starts only after the filter is
proven and stops with it. Alone, or next to filters that ask too (macOS's own firewall does), IPSurf's filter changes drop
nothing.

Another filter that does not ask, as some VPN clients and firewalls don't, takes that away for every filter, and no setting
of IPSurf can give it back. Then IPSurf asks before every change of its filter (`Sources/App/Protection/FilterImpact.swift`
reads the kernel's count of running filters, `net.cfil.active_count`, and whether it keeps connections,
`net.cfil.behavior_flags`): «Now» goes on, «Later» changes nothing, and with a filter that is not up to date the browser
stays closed. A removal asks the same before the configuration is removed.

The filter has its own version (`Config/Version.xcconfig`), which moves only with its code; a unit test records which code
the number stands for. An update of the app that leaves the filter unchanged does not replace it, and a replacement by the
same filter is declined. The step from 0.1 to 0.2 replaces it once.

## Server

Mac and iPhone ship `Server/install.sh` with the same server behaviour (as of 16.12.2026 the two copies still differ in
download diagnostics and message texts) and use the same `ipbrowser://…` access keys. The installer uses
Hysteria 2 (Salamander, UDP 443 with port hopping) and Xray-core VLESS Encryption over XHTTP on TCP 443 behind a small
website with its own certificate when the provider allows one. It verifies the checksums of the official releases.
Each device has its own key and must have a unique device name. The app's SSH key runs the server's management command.
To uninstall, run `sudo ip-browser-manage uninstall` on the server.

The installer pins the local source in `/etc/ip-browser/src`. A public exit address held by the server takes precedence,
including when updating a server with a stale pin. Otherwise the installer keeps the saved source. If no pin exists, it
uses the previous Hysteria bind address when available or takes the source of the current route once. Both transports
bind outbound connections to the pin (`bindIPv4` in Hysteria and `sendThrough` in Xray). An nftables rule rewrites other
new connections of their service user to the same source, including optional DoH (`install --dns doh`). By default
Hysteria and Xray resolve website names through the host's resolver, the operator's (DNS mode `system`), so a DNS test
shows the resolvers that operator uses. `install --dns local` is an option: Unbound from the distribution in its own unit on 127.0.0.1:5335, asking the
root and authoritative servers itself from the pinned source, with DNSSEC validation, forwarding nothing; a DNS test then
sees only the exit address. The choice is saved and kept by device changes and later installs. The upstream
provider controls any NAT beyond the server. The app periodically verifies the public address through each transport.

Hysteria listens on that same exit source only, and UDP 443 and the hop range on any address of the server reach it by
DNAT. Bound, it answers from the exit source, and connection tracking turns each answer back into the address and port the
client called, so the key's entry may be any address of the server (a provider's floating address, a second address),
whatever the default route says. An obfuscated Hysteria socket cannot choose an answer's source per packet; before 0.2.5
an answer could leave from another address or from 443 instead of the hop port, and the UDP way went silent. The
nftables table is replaced in one transaction, and the tunnels do not run without it (`Requires=`).

## Choices

- **A filter and a sandbox, not a VPN**: only IPSurf uses the server; the rest of the Mac keeps its own network.
- **Developer ID, not the Mac App Store**: the engine needs its own patches and helper processes, and the filter is a system
  extension distributed outside the Store.
- **The core inside the app**: no system-wide tunnel, no conflict with VPNs or other network software.
