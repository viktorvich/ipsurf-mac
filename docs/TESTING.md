# Testing

Three layers, each proving something the others cannot.

## 1. Unit tests

`tools/setup.sh`, then `tools/test.sh`. Each file covers a named risk:

| Test | What it proves |
|---|---|
| `FilterPolicyTests` | the filter lets IPSurf's browser reach only the gate of a running route service (TCP on IPv4 loopback); everything else of the browser is dropped, including a system daemon acting for it; other programs are never touched; only IPSurf's signed browser counts as the browser |
| `FilterConfigurationTests` | the saved filter configuration asks macOS to keep other programs' open connections, and an older saved configuration without that is saved again |
| `FilterProbeTests` | the proof of the filter is «no byte gets through»: without a filter the test byte comes back; a connection that opens and carries nothing (next to another content filter) counts as blocked |
| `FilterImpactTests` | next to a filter that does not keep connections, every change of IPSurf's filter is asked about first; alone or among filters that keep them, nothing is |
| `FilterVersionTests` | the filter's build number moves with the filter's code (else an update would keep the old filter) and only with it (else macOS would replace it for nothing) |
| `LocalGateTests` | the gate against stand-in doors that, like Xray's HTTP inbound, say «200» before reaching anything: a page waits while the exit is verified; strangers and other credentials are refused; withdrawing a door cuts its open connections and preserves streams through a door that still has proof; a silent door hands a TLS handshake to the other kind, and with no other kind asks for a route check; a closing door hands a GET over but never a request that may have reached the site; parallel attempts never duplicate data |
| `ExitVerdictTests` | websites open only when the kinds that answered left from one address and it is the profile's; two of three witnesses are needed through each door; a raw key's first agreed address is pinned; a previously proven kind gets one automatic repair per outage |
| `RelaunchTests` | a profile switch opens the next instance without the time zone the last server's pages had, so «Напрямую» shows this Mac's own clock; the profile argument still reaches it |
| `ProfileLibraryTests` | profiles of 0.2.17 move their server out once under the same ids; an unreadable library is never written over; a subscription refresh keeps servers in use and numbers names; a profile's server changes while its data stays, and a new key is only merged until its exit is seen; the country is what most of seven services say, Google apart; «Напрямую» never reaches local networks or UDP and server profiles never go the Mac's own way; Kit reads subscriptions and SSH keys |
| `AccessKeyTests` | keys round-trip; plain Hysteria 2 (no Salamander), VLESS without XHTTP/TLS or without VLESS Encryption, and malformed keys are refused |
| `NAT64Tests` | on an IPv6-only network the server's IPv4 address is dialed as the synthesized IPv6 address and the TLS name stays; other networks are unchanged |
| `PlainHTTPTests` | plain-HTTP requests: proxy headers never reach the site; only absolute requests are taken |
| `StartPageTests` | titles and addresses chosen by websites cannot become markup or code on the start page |

## 2. Real runs on an installed build

The walls only exist in an installed, signed and notarized app, so they are measured there — a fresh macOS in a virtual
machine works:

1. Install the package, allow the filter, add a server.
2. Capture all traffic with the sending process: `sudo tcpdump -i pktap -s 256 -w run.pcapng`, then
   `tcpdump -r run.pcapng -n -k INPD`.
3. Browse. **Server → Leak Test**, [leaks.psylo.app](https://leaks.psylo.app), [dnsleaktest.com](https://www.dnsleaktest.com).
4. The positive control: the same pages in Safari must show your own address and resolver in the same capture.
5. Break things with a page open: stop the server, cut the network, sleep the Mac, turn the filter off in System Settings,
   end its process. New requests must wait or the browser must stop; the capture must show no packet from IPSurf's browser
   processes off loopback.
6. Other programs: with an SSH session and another long connection open, allow the filter for the first time, install a
   newer package over the old one and remove the filter. Those connections must go on without a gap, and an update that
   leaves the filter unchanged must not replace it (`systemextensionsctl list`).
7. Next to another content filter that does not keep connections (LuLu, say): IPSurf must ask before turning its filter on,
   replacing or removing it; «Later» must break nothing. The browser must start there and stay: its filter proof holds next
   to the second filter.

For your own test server, `tools/leaklab/observer.py` serves a page that records the address the server saw for HTTPS and
WebSocket from the page, a frame and a worker; run it on a host you control.

## 3. The server

Mac and iPhone ship the same `Server/install.sh`. The iPhone repository tests the server life cycle in throwaway Linux
guests, from installation to device revocation and uninstall. Installation from the Mac app's window is part of the real
runs.

Measurements and what is still open: [LEAKS.md](LEAKS.md).
