# Changelog

All notable user-facing changes to TunHub are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- Linux: the primary selection works. Text selected in a field or in selectable text can be pasted into another app with the middle mouse button, and a middle click on a text field pastes the text selected elsewhere at the click point. Password fields never share their text. Ctrl+C/V is unchanged.

### Changed

- The app update notice is shown at the top of the Clients tab as well as Servers, under the page title. A server or client opened from the list and Settings do not repeat it.
- A connection check that fails the way a provider's temporary limit does (the server address answers, but the VPN handshake times out) is named a likely limit instead of a setup error and is checked once more about five minutes later, not again and again. A series of checks of one server from one network (three within three minutes, on any port, SNI search candidates included) also makes a failure in the next 15 minutes a likely limit, and an SNI search candidate that fails then is not rejected, unless the server answered as it does to wrong settings (a REALITY authentication or certificate error): such a failure keeps Reconfigure; a single check, or one that worked, no longer does. Connection checks of SNI search candidates are at least a minute apart (the button counts down). A manual check stays available while such a window is open, with the time after which it is better. The repeat after a likely limit keeps its time when the app restarts and runs at once when the device moves to another network. The check itself no longer adds to such a limit: a working check opens one connection through the server for TCP (the 100 KB transfer, when it runs, is that check) and one for UDP, the test destinations are tried one after another instead of all at once, and a failed check is not repeated through the server at once; a slow mobile network gets more time for each step. When TCP works and only the UDP DNS check through the server does not answer, the check says so with the likely causes (the server's network does not let UDP to port 53 out, or a slow new connection on a mobile network) as a warning: it is not named a limit, not repeated, offers no Reconfigure, and an SNI search candidate with it counts as working.
- After a VLESS or TrustTunnel change is applied, the server tells the app whether its inbounds are confirmed to accept clients: a VLESS job now waits (up to 30 s) for TLS inbounds such as XHTTP/TLS to answer as well, and TrustTunnel endpoints are already checked with a TLS handshake. The connection check right after the change is repeated 20 seconds later only when that is not confirmed: after Xray restarts a REALITY inbound (REALITY first probes its target and holds its clients for several seconds meanwhile), when an inbound did not answer in time, or with an older runner that does not say. After a change of TLS inbounds, TrustTunnel endpoints or clients only, a failure is shown at once (runner v112).
- The connection check of a REALITY search candidate asks where to check: on the inbound's port (as clients will connect) or on a high port. When the edited inbound itself holds that port, it takes the target, SNI and transport for the check and then gets its settings back; its connections drop for about half a minute. The temporary inbound now has the card's transport (XHTTP or RAW) instead of always RAW (runner v111).
- A new VLESS inbound listens on the server's public IPv4 by default instead of `0.0.0.0`, like the AmneziaWG endpoint; without a public IPv4 it stays `0.0.0.0`.
- A new TrustTunnel endpoint also listens on the server's public IPv4 by default instead of `0.0.0.0`, and its port is picked for that address; without a public IPv4 it stays `0.0.0.0`.
- A new VLESS inbound uses the XHTTP transport by default, with a generated path; RAW/TCP · Vision is still one tap away in the form.
- Publishing one client's profile (including Force overwrite) makes fewer Drive requests: the publication registry read by the previous run is checked by its version alongside the folder instead of being downloaded again, a bound client's registry is not read twice in a row, and an existing public link is not read back after it is confirmed.

### Fixed

- “Check all” checked only the first connection: the others were refused while it ran and were left without a result. Connections are now checked one after another, so a server never gets several checks at once.
- When the 100 KB transfer of a connection check was cut and the UDP check did not answer either, the details showed the code `udp` at the transfer step; they now show `transfer`.
- Changing a VLESS inbound's listen address on the same port (for example `0.0.0.0:443` → the server IP `:443`) is no longer refused as “listen address or port unavailable”: the server now knows the port is held by that same inbound (runner v110).
- The same for TrustTunnel: moving a managed or existing endpoint's listen address on the port it holds is no longer refused as a busy port (runner v112).
- The first-launch guide no longer gets lost when Start search opens the “How to search” dialog: it now outlines the dialog's Start, keeps the choices usable and explains them.

## [1.0.0] - 2026-12-03

First TunHub release.

### Added

- A control panel for your own Ubuntu VPS on Linux, Windows and Android. The app connects over SSH (password, key or agent, with host key pinning), installs the `tunhub-runner` service and applies every change as a resumable server job, with a plan shown before anything changes.
- Protocols: VLESS (REALITY, Vision, XHTTP) through 3x-ui, including existing inbounds, with REALITY target search on the server; AmneziaWG; TrustTunnel with a Certbot certificate or your own files. Internet egress through another server, component updates checked from this device, SSH hardening and fail2ban protection.
- Clients: one Mihomo profile per client across all servers, shared by QR code or a Google Drive subscription link, with per-client traffic.
- Sync between devices through the hidden app folder in your Google Drive (end-to-end encrypted), password-encrypted backup files, a first-run guide, signed automatic app updates.
