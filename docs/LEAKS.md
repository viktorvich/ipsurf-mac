# Leaks — what was measured, and what was not

These measurements describe server profiles and the builds named below. The Direct profile uses the device connection. A test of one page cannot cover every worker context or every network transition.

IPSurf for Mac promises one thing about the network: what a website opened in it can learn about where you are comes from
your server, and the browser's traffic leaves the Mac only for that server. This page says how that was measured, what came
out, and what is still open.

## Method

- Fresh macOS 27.2 virtual machines on Apple silicon, the app installed from a notarized package, a profile whose server is
  in another country than the Mac.
- A packet capture inside the machine that names the process of every packet (`sudo tcpdump -i pktap -k INPD`), running over
  the whole session.
- A positive control: the same test pages in Safari, in the same capture. A channel counts as measured only if Safari shows
  your own address or resolver there.
- The pages: the built-in **Server → Leak Test**, [leaks.psylo.app](https://leaks.psylo.app) (its authoritative DNS server
  and WebTransport endpoint see what arrives from outside), [dnsleaktest.com](https://www.dnsleaktest.com) (extended), a
  video site.

## Results — notarized 0.2.0, 4 December 2026

| Channel | Safari on the same Mac (control) | IPSurf for Mac |
|---|---|---|
| Packets from the browser's processes off loopback | — | none; only the route service sent packets, and only to the two entry addresses in the server's key |
| DNS lookups of visited sites | sent to the local router's resolver | none: the capture has no lookup attributed to IPSurf and none for the visited sites before Safari was opened; the test sites saw only resolvers in the server's country |
| Website DNS | Server profiles | The server resolves site names. Its operator’s resolver may forward requests to an upstream service in a different country. Direct uses the device network. |
| HTTPS | the Mac's own address | the server's address |
| WebRTC¹ | `srflx` candidates carrying the Mac's address, STUN datagrams straight from the Mac | 0 candidates in the page, a markup frame, a script-created frame, `srcdoc`, sandboxed, `data:` and `blob:` frames; no STUN datagram |
| WebTransport | QUIC packets straight from the Mac to the test endpoint | not available to the page; no packet |
| WebAuthn Related Origin Requests | — (the checker's request stayed unanswered) | went through the server |
| `<link rel=dns-prefetch>` | looked up at the local resolver | no lookup |
| Time zone | the Mac's | the server's, in every frame and in a `Blob` worker |
| Location | asked from you | refused to websites |
| Local network | — | no multicast, no «find devices on local networks» question |

Re-checked on 0.2.9 and 0.2.10, 5 December 2026: while the server was cut off and while the route to it went over another
interface, the browser's processes sent no packet off loopback and the route service sent only to the server; the Leak Test
page showed 0 WebRTC candidates, the server's time zone in every frame and worker, and location refused.

¹ The Safari side of the WebRTC row, with the STUN datagrams in the capture, comes from a test build of the same day; the
IPSurf side was measured again on the final package.

The local network question did appear in an earlier build on the leak test: Chromium opens multicast DNS sockets for any
WebRTC connection, and starts an on-device AI rating service. Both are switched off since.

## The two walls

A macOS network filter alone is not enough: it holds a connection's data, but it lets a TCP connection **open** before the
verdict, which already shows your address to the destination. Measured with a test program signed as the browser: the
connection to a public host left the Mac, the answer came back, and only then the filter dropped it. So Chromium's network
process runs inside a kernel sandbox that may connect to loopback only: public TCP, UDP and name lookups fail before any
packet exists, and the helper proves that before serving its first request. The filter covers everything else of the
browser, and is proven again every two seconds.

Limit: the application process itself, which carries Chromium's browser process, stands behind the filter only. Chromium
does its networking in the network process, and no capture showed a packet from the application process off loopback.

## When something goes wrong

Measured on development builds of the same engine, with a page open (the first two events also with a capture running):

| Event | What happens | Packets from the browser off loopback |
|---|---|---|
| The server stops, then returns | the toolbar button says «checking…», the page waits, then loads; tabs stay | none |
| The network interface goes down, then up | «no network», the page waits, then loads through the server after a fresh exit check | none |
| The filter's process is killed (notarized 0.2.0 build) | the browser closes within half a second and says why; «Try again» brings back the tabs | none |
| The exit address is not the profile's | websites stay closed until you accept the new address | — |
| The server's routes change or it gets a second address | nothing changes for websites: both server parts send only from the source recorded at the first install, and since 0.2.3 the kernel holds the same line for everything they open, including optional DoH; website names are resolved by the host’s resolver by default (DNS mode `system`), or with `install --dns local` by the server’s own recursive resolver from that source; Hysteria is bound to the same address and its answers return from the address and hop port the client called (since 0.2.5; before, an answer could leave from the default route's address and silence the UDP way); the rules are replaced in one transaction and the tunnels need them; a rebuild (a device added or revoked) never picks another address (`decide_source`, `write_nft` in Server/install.sh) | — |
| The exit check stays unanswered for 20 s (a stuck session after a cut path) | websites wait, a fresh core replaces the old one; the same tab loads once the exit is seen again (0.2.3) | — |
| One connection kind is blocked (UDP or TCP) | pages continue through the other kind of the same server | — |

A control request from another program during the same server outage went out directly, so the capture would have shown a
direct attempt.

## Other programs on the Mac

Turning a content filter on, replacing or removing it makes macOS drop the data of every TCP connection that is already
open, unless every running filter asks to keep them: with an earlier build, SSH sessions of other programs froze until they
reconnected. IPSurf asks macOS to keep them (see [architecture](ARCHITECTURE.md#the-filter-and-other-programs)).

Measured with the notarized 0.2.0 package, with another program's TCP, SSH and UDP connections open to a test server and a
new web request every half second, on a Mac with no other network filter:

- first activation (on a Mac that never had IPSurf, and again after removal): the open connections continued without a
  gap; at the instant of «Allow» a single new operation can fail — in one run one name lookup, in another one UDP datagram
  on each socket;
- update from 0.1.12 (the filter is replaced): no gap, no failed request, no question from macOS;
- removal (**Remove the Network Filter…**) and quitting or reopening the app: no gap, no failed request.

With a second content filter that does not ask to keep connections (LuLu 4.6.0 standing in for the kind; Cisco Secure
Client's socket filter does not ask either, by its saved configuration), and a download besides the connections above,
macOS drops open data whatever IPSurf asks:

- first activation: the SSH session, the TCP stream and the download broke at «Allow»;
- removal: the SSH session, the TCP stream and the download broke as soon as the filter's configuration was removed;
- replacement (0.1.12 → 0.2.0): the download and one new request broke; the quiet SSH session and TCP stream survived;
- UDP went on each time, and new connections worked at once.

IPSurf therefore asks before any of these where macOS would drop them. Measured with the notarized 0.2.1 in that setup:

- an update that leaves the filter unchanged (0.2.0 → 0.2.1): the filter is not replaced, nothing is asked, nothing
  breaks;
- the first start of 0.2.1 over 0.1.12 with its filter on: asked first; «Later» broke nothing and left the browser
  closed; «Try again» asked again; «Now» replaced the filter - the download and one new request broke, quiet SSH and TCP
  and all UDP went on;
- **Remove the Network Filter…**: asked before anything changes; «Later» broke nothing and the browser went on; «Now»
  removed the filter, and the SSH session, the TCP stream and the download broke at that moment;
- the first enable after that removal: asked first; «Later» broke nothing; «Try again» and «Now» led to macOS's own
  approval, and the three broke at «Allow».

A replacement on a real Mac with System Integrity Protection on behaved differently from the disposable test Macs above
(their SIP was off): after 0.1.11 → 0.2.0/22 macOS kept the old filter's XPC name registered until a restart, the new
filter's listener got «Operation not permitted», and the browser never started («The network filter does not respond»).
This is Apple's FB17032197. Since 0.2.2 every filter build listens on its own XPC name (the build number is its last
part), so a replaced filter is reachable at once.

The browser itself runs next to that second filter and keeps proving its own: here macOS can let the test connection open
before dropping it, so the proof is that no byte comes back through it and that the filter reports the drop. Browsing
there through a real server, the leak checker saw only the server, and a packet capture showed no packet from the
browser's processes off loopback.

## Not covered

- macOS's own system services (software updates, certificate and security checks) use the Mac's normal network. They are
  not website traffic.
- The server's owner sees which sites you connect to.
- Until the server's time zone is learned (once per exit address), websites see UTC, and the leak test says the clock
  was not compared.
- A website can still recognize the Mac by its screen, fonts, graphics and language; the language follows the Mac.

## Not measured yet

- Separation between two servers in a released build. Each server has its own browser folder, and the leak test marks the
  storage; the check has not been run with two servers.
- Sleep and wake with open pages. The app starts a fresh connection core after a wake and keeps websites closed until the
  exit is confirmed; that path has not been run end to end.
- A change between real networks (Wi-Fi, cable, another provider): only an interface going down and up in a virtual machine.
- IPv6-only networks: the NAT64 handling is covered by unit tests only.
- Turning the filter off in System Settings while a page is open in a released build. The design closes the browser when a
  byte comes back through its test connection, or when the filter stops reporting that it dropped it.
- A Mac with encrypted DNS configured system-wide (a DoH or DoT profile).
- Cisco Secure Client and Tailscale themselves next to IPSurf's filter: the second-filter measurements used LuLu.

## Check it yourself

**Server → Leak Test** shows the exit address websites see, WebRTC candidates in every kind of frame, the clock each context
sees, the location answer and the storage of other servers. What needs a server on the other side — DNS, WebTransport,
passkey requests — is checked by the external pages it links. For a packet capture, see [testing](TESTING.md).
