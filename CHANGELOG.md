# IPSurf for Mac changelog

[Русский](CHANGELOG.ru.md)

## 0.2.25 · build 48

- If a profile loses its saved server, sites stay blocked until you choose a server. Direct remains available in its own profile.

## 0.2.24 · build 47

The leak test now uses the server and time zone of the active profile at page load. Restoring a tab after a server change no longer compares with the previous server. The signed package uses the H.264 and AAC codec build.

## 0.2.23

- In-app updates verify the feed signature, package SHA-256 and Developer ID. The installer asks for confirmation.
- Connections leading to an unrelated server are excluded when a key contains multiple endpoints.

## 0.2.20–0.2.22

- Clarified the Direct profile’s address and clock. Improved country and status display, subscription refresh and the server catalog.

## 0.2.16–0.2.19

- Separate profiles and servers. Switch servers while keeping website data. Import subscriptions, manage SSH keys and use Direct.
- Fixed migration of existing profiles to the new library. Updated server setup and connection diagnostics.

## 0.2.15

- Server setup starts with the IP address and password. SSH overrides are optional, and keys and QR codes have their own entry point.
- Setup shows the component being downloaded and gives a reason and a next step when it stops. If another service is using a TCP port, IPSurf shows the port and service and reports whether setup proceeded with UDP only.

## 0.2.14

- Clarify the Linux installer’s rollback condition and make the shell checks pass. Mac and iPhone build 50 include the same installer. Existing device keys and the network filter remain compatible.

## 0.2.13

First public source release of IPSurf for Mac. Requires Apple silicon and macOS 15 or later. [Installation and downloads](docs/INSTALL.md)

### Browser and profiles

- Chromium 158 with tabs, address-bar search, history, downloads, bookmarks, sign-in popups and private windows.
  The toolbar shows the server profile and verified exit IP in every window.
- Profiles keep their own cookies, site storage, bookmarks, history and tabs. A profile reopens with its own data and
  the app keeps its pages on its own route during a switch.
- Access keys are shared with IPSurf for iPhone. The Servers window can add, rename, delete, share and manage device keys
  for servers installed from the Mac. Device revocation asks for confirmation.

### Routing and recovery

- The app verifies the exit through each available transport before admitting it. Hysteria 2 uses UDP with port hopping.
  VLESS Encryption over XHTTP provides a TCP alternative on the same server when configured.
- The active verification round controls which transports may carry new pages. Existing connections through a withdrawn
  transport are closed. A verified alternative can take over, and recovery rearms after a complete outage.
- The route gate waits when verification fails. It never gives Chromium a direct route. An unexpected exit IP needs
  confirmation. A provider NAT that changes the IP between checks can only be detected at the next successful check.
- Chromium's network process is limited to loopback and the app also checks its macOS content filter. The browser
  stops when it loses protection. An unchanged filter stays in place during updates.

### Leak test and display

- **Server → Leak Test** shows the observed IP, the check using an IPv6-capable service, WebRTC, the server's clock in
  the tested frames and worker, location and profile-storage markers.
- The page distinguishes unavailable measurements from a pass. It accepts equivalent IANA time-zone names only when the
  current offset and a fixed winter clock reading also agree. DNS and packet-level checks are documented separately.
- A server's IP and GeoIP-based time zone are separate signals. The app uses UTC until it learns the server's time zone.
  [Measurement scope and remaining cases](docs/LEAKS.md)

### Server installation

- The app asks you to verify the server's SSH host-key fingerprint before sending the password. Reinstall uses the
  remembered key. The server management key can run only the management command.
- The server sends traffic from the recorded exit address. Hysteria replies use the address and hop port the client
  called. Firewall rule updates are atomic and failed installs can restore the previous rules.
- Duplicate device names are rejected. The installer's apt/dpkg lock detection works on Ubuntu 22.04 as well as newer
  coreutils. If certificate setup fails, the app explains why the server offers UDP only.

### Packaging and verification

- The source build can produce an Apple-notarized Developer ID installer. The package created by the project script
  installs IPSurf into Applications.
- Release builds omit local build-machine paths from the linker debug map. The CEF and LibXray build inputs are pinned.
  The source can build in either open or proprietary codec mode. [Build instructions](README.md#build-from-source)
