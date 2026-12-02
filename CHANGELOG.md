# Changelog

All notable user-facing changes to AntiRKN are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- A new VLESS inbound or TrustTunnel endpoint gets port 443 if it is free on the chosen listen address, otherwise 8443; when both are taken the port is left empty for you to choose. The port is picked again whenever the address changes, until you type a port yourself. The app knows what the server listens on (from the last server inventory) and what is saved for it here but not applied yet. A port already taken on the address is shown under the field before Check; the server still verifies it when applying.
- The address clients connect to is now chosen the same way everywhere: the server's first public IPv4, or, if it has none (for example a VPS behind the provider's NAT), the SSH address when that is a domain or a public IP. A new AmneziaWG interface starts with it in "Connection IP or domain" (and switches to the public IPv4 once the server overview arrives), and new or adopted VLESS inbounds and existing AmneziaWG interfaces use it too, so connecting over SSH through a private or tunnel address no longer hands clients that address. You can still type another address or pick one from the list; the app leaves a field you edited alone.

### Changed

- Bare full-width progress bars are gone. Running work now shows a small ring next to words saying what is happening ("Waiting to publish", "Saving…", "Checking for updates…"), in a pill as wide as its text. It appears only if the work takes longer than a moment, so short requests no longer flash. In dialogs the ring sits on the button you pressed. Background refreshes of the server list float over it without moving the rows.
- Settings → About now shows sections in this order: Purpose, Licenses (with disclaimer and source code), Version, and Report a problem in a separate block at the bottom.
- The SSH protection wizard has less text: shorter server card banner, title, description, Cloud Firewall notice and field labels; the password label no longer gets cut off on phones.
- The server runner keeps its 3x-ui panel login between requests instead of logging in for each one, and a REALITY target check no longer holds up other server requests. Before, a series of target checks right after creating a VLESS inbound could make the panel refuse logins for a while and leave the inbound unsent. Server runner v104.
- New app icon: a server stack, a globe and a shield with a lock inside an open ring. On Android 12+ it still takes the colors of the system theme (light and dark), and on Android 13+ the themed (monochrome) icon is supported as before.
- While the app opens its local database and data synced from Google Drive, the startup screen shows the animated app mark instead of a plain spinner: light runs along the ring, the servers blink, the globe turns and the shield pulses. The mark is larger (176 dp on phones, the same as the Android launch screen, so it does not jump; 264 dp on desktop), and a caption under it says what is happening: "Syncing" while data is pulled from Google Drive, otherwise "Loading"; its letters rise in a wave. It takes the colors of the theme (light, dark and Material You); with system animations off the mark and the caption stand still.
- On Android the launch screen shown before the app starts is no longer a plain white or black window: it shows the same app mark on the same background, in the theme's colors (Material You on Android 12 and later), so it turns straight into the animation.
- When the connection check after a change fails soon after SNI search checks on the same server port, it is repeated after 20 s even if the server address did not answer. If the repeat fails too, the app says it may be a temporary block and suggests checking again in 10 minutes or from another network instead of "review the settings": those checks send one address a series of connections with changing SNI and 100 KB downloads, after which the provider may close the address for a while.
- While SNI search looks for TLS on the addresses, it now shows how many addresses go on to the certificate-name check instead of "suitable: 0": whether a site is suitable is known only after that check. The suitable count appears with its first answers.
- Updates and Versions are shorter: the Versions window no longer opens with a paragraph of rules (the safety terms stay in the confirmation), versions are marked only when verified, and the notes on the Updates page fit in a line.
- TrustTunnel and AmneziaWG updates are now checked from this device, like 3x-ui and Xray updates. Before the switch the app checks every enabled connection of the component and repeats the checks after it. The new version stays only if the connections work no worse. If they got worse, the checks are not confirmed within 5 minutes, or the device loses the server, the server returns the previous version by itself, even with the runner service stopped. Before, the server only checked that the port was open and kept a version that broke client connections while the port stayed up. A first install and an update without enabled connections are checked as before. Server runner v102.
- TrustTunnel betas and release candidates can now be installed from Versions on the TrustTunnel card. They are marked "beta", and the confirmation warns that the developers do not consider them stable yet. Update still offers only stable releases; on a beta, the app offers the next stable one newer than it. Server runner v100.
- A new TrustTunnel endpoint gets TrustTunnel 1.3.1 (before: 1.1.0). Servers on 1.1.0 keep working: their clients are still added and removed, and Updates offers 1.3.1, which keeps the endpoint and its clients. Client apps need no update: AntiRKN does not turn on the new 1.3 options. Server runner v97.
- Removing several clients at once revokes them together: one change per protocol on each server instead of one per client, so the removal finishes several times sooner.
- A new server gets 3x-ui 3.11.0 with Xray 26.11.9, and the panel update brings an existing one to the same pair (before: 3x-ui 3.7.0 with Xray 26.7.28, updated to 3.8.0). Xray comes from its official release archive, verified by its checksum, instead of the older core bundled with 3x-ui. Servers on 3x-ui 3.7–3.10 keep working and can be updated. Server runner v96.
- A client saved while the app was still applying the previous change now reaches the servers on the next pass; before, its access could wait until the next manual sync. While one protocol of a server is being changed, the app no longer sends the others only to have them refused, so a new client gets access sooner.
- Adding or removing a VLESS client no longer restarts Xray when the panel already applied the change to the running core: other VLESS users keep their connections (REALITY inbounds used to pass no traffic for 10–15 s after a restart), and the change finishes sooner. The runner checks the running Xray's client list first and still restarts when it differs, when an inbound itself changed, or when Xray's API does not answer. Server runner v95.
- Removing a client finishes much sooner. While access is being revoked, the app checks the servers every second instead of every 5 seconds, so the next protocol on a server starts as soon as the previous one is done. Server changes now show "Revoking access" with progress for the protocol being changed; the protocols still in line keep "Waiting to revoke access".
- The Service history sheet on Server About is redesigned: a status card with the last check time and a Check button on top, then recent failures with short names and a repeat count, or an empty state. Report preview moves to the bottom and stands out only when the service has failed. Times from today read "Today, 18:51".

### Fixed

- The guide's outline around a section of the navigation rail no longer cuts the corners of the section name. On the "Key file" step the outline covers the key name and the hint above the button too, so the hint card no longer hides them and you see which key you picked. A button or section the guide pointed at no longer stays highlighted after the guide moves on or closes.
- A REALITY target or SNI typed in Cyrillic (or any non-Latin script) is now marked on its field with how to write it: Latin letters, or the `xn--…` form for a non-Latin domain. Before, a Cyrillic target filled SNI with an unreadable `%D0%B0…`, its server check failed without a reason, and Save showed only the general "check names, addresses, ports" notice. The target check button stays off until the target can be checked.
- A VLESS inbound whose server failed one 3x-ui check (Xray not running yet right after the panel install, a login limit, a busy runner) is no longer left on the phone until you press a button. While the app is open it checks the panel again by itself, at first after 15 s and then less often, and sends the inbound once the check passes. Meanwhile the notice names the reason: "3x-ui is not ready yet" or "Checking 3x-ui" instead of "Sign in to 3x-ui", and a panel the app has just installed no longer asks you to sign in after such a failure.
- Saving a VLESS inbound with a new or changed REALITY target now checks the target from the server first. If it fails the check or cannot be checked, the app asks whether to save anyway: clients cannot connect through a target that does not answer over TLS, and every change to such an inbound waited up to 30 seconds on the server. The server step that applies VLESS, AmneziaWG and TrustTunnel changes now reads "Applying the configuration on the server" instead of "Applying client access", which showed even when no clients were involved.
- The "not on the server yet" notice no longer promises that the app sends a connection by itself when it cannot; it says so and names the reason. A VLESS inbound created for a server added in the same app session is sent right away; before, it stayed on the device and "Send to server" did nothing until the app was restarted. A press stopped by the runner or the 3x-ui check shows why instead of having no effect.
- Saving SSH access settings now returns to the server card, as it does when a server is added: after Save, and after Connect or Save and connect as soon as the connection starts, so the card shows its progress and any error. Before, editing access later (for example after tapping a connection error) left you on the settings page. Settings with an error, such as an invalid port, keep the page open with the error.
- The setup guide no longer jumps back to "Install VLESS" for a few seconds after you confirm the 3x-ui install: it shows the install step from the confirmation on.
- Deleting a server from the list asks once and says what it leaves behind: VPN protocols of the server leave this device's client profiles and keep working on the VPS; an unfinished client revocation or server operation is called out, because access already issued may stay active; another server's SSH jump through it is removed. The app no longer calls such a server inaccessible, no longer asks a second time, and no longer leaves a red "connection changed in another instance" error after a refusal or Cancel. A connected server and background connection checks no longer prevent the deletion; a server busy with an operation or with unsaved connection changes says so. Nothing on the VPS is changed.
- Checking a REALITY target candidate from the SNI search now runs on the port of the inbound you are editing (usually 443) when the server has it free, so the check sees what that port will see; when the port is taken (for example by the inbound itself), the check runs on a free high port and its details say so, since a provider or a hosting firewall may treat the two ports differently. A connection check that fails now says where it stopped: the control destinations, the server address, the handshake with the server, the 100 KB transfer or UDP. The first check after saving a connection that fails is repeated once about 20 s later instead of keeping the failure for 5 minutes: the server may still be starting the inbound. When the server address does not answer from this network, the check says so and is not repeated soon, so the device does not keep knocking on the address from that network.
- A VLESS change that restarts Xray now finishes only once its REALITY inbounds accept connections again (at most 30 s more), so the connection check the app runs right after saving no longer lands in the window where REALITY still holds every handshake and fails. Checking a REALITY target candidate likewise waits for a real TLS handshake through the temporary inbound instead of an open port, so the check no longer starts too early. Server runner v105.
- A connection check no longer turns into "not tested: timed out" on a slow network. The two test addresses (1.1.1.1 and gstatic) are now tried at once and the first answer counts, so one silent address no longer delays the check by 4 seconds; with the transfer and UDP checks on, a stalled transfer now ends in time as a cut transfer instead of the whole check running out of time. The SNI search now reaches candidate targets with a browser-like TLS greeting.
- The SNI search for REALITY is gentler on your network and the server's neighbours. "Server neighbours" now searches the /26 by default (62 addresses instead of 254); the /24 can be chosen in Where to search, and the /22, /23 and /25 are gone. Addresses are probed four at a time instead of ten, in random order rather than one after another, with a pause of 0.5–1 s between batches. The range shown under Server neighbours now names the real subnet (before, a /26 was always shown as starting at .0).
- Connection checks in a row no longer probe the ten control addresses each time: controls that passed vouch for the same network for a minute. When the first try through the server fails, the second try now also transfers 100 KB if the check asked for it, so a cut transfer can no longer pass as a working connection on the retry.
- When a resource saved for a new server has not reached it, the "not on the server yet" notice now says why: the server's runner is busy, the 3x-ui panel needs a login, the SSH connection is down, or the send failed while planning. Before, the notice only offered to send again. The app also sends such a resource as soon as the server's runner becomes free, instead of waiting for the next periodic pass.
- A VLESS inbound saved right after choosing a REALITY target on a new server is sent to it. Before, the server checks of the search's best targets still ran after the choice, the save found the server busy with them and failed asking to connect to the server for the panel, and the inbound stayed "Not sent to the server yet". Choosing a target or closing the search page now stops those checks (the one already running finishes); Save waits for the check of the chosen target with a progress indicator; sending waits for the server's current operation instead of failing beside it, and a server that stays busy says so. A target check no longer fails just because the server is busy with another one, and a failed check no longer shows as a server error.
- A failed check of the 3x-ui panel installed by the app is no longer silent. The app tells apart a rejected login (it asks for the login), too many login attempts, a panel it cannot reach, and a panel that is not ready (Xray not running or the panel settings changed); the "not on the server yet" notice shows the reason, and the panel login window shows it while open. Xray that is restarting is read again for a few seconds before it counts as not ready. The panel is checked again only for VLESS work: AmneziaWG, TrustTunnel and system actions (including sending only AmneziaWG/TrustTunnel changes) no longer log in to 3x-ui after a reconnect, and a check asked while another server operation runs waits for it instead of being skipped.
- A resource that has not reached its server yet is no longer given up on after three automatic tries when the server was only busy for a while: its runner busy with another operation or check, too many 3x-ui logins, a panel check that did not pass yet, or a lost connection. Before, the app stopped until the connection changed and waited for you to press "Send to server". Now it tries again by itself after a pause that grows from 15 seconds to at most 5 minutes, until the send gets through. A failed read of the server after reconnecting is also retried after such a pause instead of every 5 seconds, each time logging in to 3x-ui again. Other refusals are still tried three times and then wait for you, and a send you stopped is not repeated.
- SSH connections now share a single `connectTimeout` budget across TCP, handshake and authentication instead of stacking timeouts across stages, while pausing the timer during an interactive host key prompt so confirming the key no longer causes a timeout; aborted auth caused by a changed host key or disconnect code 14 is reported accurately, and connection steps and safe failure codes are written to the diagnostic log without exposing addresses or secrets.
- Editing a VLESS inbound to change its transport on the same port (or moving it back to a recently freed port) no longer fails with a false "address or port unavailable" error when 3x-ui returns an empty listen address for `0.0.0.0` or client connections remain in `TIME_WAIT`; a failed plan check also no longer shows a false "Server configuration has changed" conflict on the inbound card. Server runner v103.
- The AmneziaWG connection check works again: the server could not give it temporary diagnostic access and answered with an error. Server runner v102.
- After restarting the server from the Ubuntu card in "Updates", the "Restart server" button no longer stays on the card until the next check: it goes away as soon as the server is back.
- While the server applies a change to a VLESS inbound, an AmneziaWG interface or a TrustTunnel endpoint, a separate strip with a status, a "0 / 3" counter and a cancel button no longer appears under the list for a couple of seconds. The job's progress, its current step and "Cancel server job" are now shown by the same "Applying changes…" banner at the top of the page, which no longer disappears when the request becomes a job.
- A protocol that is being installed no longer offers to install it again. The card on the server page stayed busy only until you left the page: after coming back, tapping it asked "Install?" a second time while the installation was still running. The card now stays busy for the whole installation — while it waits its turn, runs, and until the server's software list shows the protocol — for VLESS, AmneziaWG and TrustTunnel alike.
- Client statistics: traffic that went through a newly created protocol before its counters were first read was added to "All time" only, so the total exceeded the only month. It now counts for the current month. Traffic already counted that way stays in the total only. Server runner v101.
- Uploading profiles to Drive while Drive publication is not set up no longer reports "Profiles published to Drive: 0 of 1". It now says publication is not set up and offers Set up publication: one tap creates the "AntiRKN profiles" folder shared by link, as Settings → Client profiles would, and uploads the profiles. The client card offers the same button instead of showing nothing. Publication switched off in the settings is reported as off and is not switched on by itself. If the upload is put off because the app is busy with another action, it says so instead of reporting zero uploads. The setup hint now names the right page, Settings → Client profiles.
- Choosing a server for Internet egress no longer says "An unsupported configuration was found" when the app could not read that server's panel (for example, with a VPN on the phone) or the server has no enabled VLESS inbound. The app now reads the panel again when you pick the server and says which of the two happened.
- A VLESS inbound saved after the SSH session to the server dropped (for example during the REALITY target search) is now sent to the server. Before, the app kept the panel's access but forgot that it had been verified, did not verify it again, and left the inbound only on the phone without a word: the card said the server had not confirmed it yet, and Refresh did nothing. The panel is now verified again before the change; if its password no longer works, the app asks to sign in. An error from saving and sending is no longer cleared by the app's own background work before you see it, and the reason is written to the diagnostic log.
- A VLESS inbound, AmneziaWG interface or TrustTunnel endpoint that never reached its server now reads "Not sent to the server yet" instead of waiting for the server to confirm it, and offers Send to server. The app also sends it by itself once the server can be reached: it reads the server first and sends only what is missing there.
- The guide now walks through filling in the VLESS inbound: without a REALITY target it could not be saved, yet the hint said the fields could stay as they were. It highlights Find, then Start search and Use on the best site found; your own address can be typed in the field. At the publication stage the hint no longer sends you back and forth between the Settings menu and Client profiles: it highlights the Profile publication row and, once publication is on, Close.
- The guide opened from Settings continues from the stage where it was closed, and a finished guide starts over instead of jumping to a stage this device has not reached. Skip stage moves on to the next stage; the close button in the hint's corner ends the guide. If the app closed in the middle of the guide, the next launch shows the paused note.
- The invitation to the guide is redesigned: an icon, a short text about the stages and two buttons, Not now and Start. The I have a backup button is gone. Hint buttons wrap into rows instead of a column, so the hint covers less of the form.
- The first-run guide's "Open Servers / Clients / Settings" steps outline the section to tap, not the whole navigation bar or rail; keyboard focus lands on that section.
- The first-run guide no longer leaves server steps (connect, sudo, host key, VLESS) without a highlight when you are in another section or on another page of the server: it points at Servers or at Back first. On a settings page other than Sync, the account step points at Back.
- The guide walks the 3x-ui panel sign-in field by field (login, password, Connect) instead of outlining the whole dialog. On the changed host key card nothing is focused in advance, so Enter does not trust the new key.
- Internet egress through another server's inbound now follows edits of that inbound. After a port, SNI, REALITY key or transport change, the app updates the egress of every server that goes through it and checks that the server took the new settings. If that cannot be done without asking (a server offline, a panel login needed, the probe on the exit failed), the server's Internet egress card and the inbound list of the server with the inbound show a note with the reason and an Update exit button. A service account removed from the inbound is issued again only from that button, since it restarts Xray there. Egress set up before this version or from a pasted link is not followed: set it up again by choosing the server. Needs runner v100 on both servers.
- Opening Updates no longer shows "Checking connections before updating…" on the 3x-ui / Xray card. The app was only reading the update plan; the check now appears only after you tap Update.
- Entering or leaving selection mode on a scrolled list of clients or servers no longer shifts the rows: the content the mode hides above the list collapses out of view, and the clients list keeps its end spacing.

## [0.1.6] - 2026-11-30

### Added

- AntiRKN ships a default base config, so client profiles are built without choosing a YAML file first. Settings → Client profiles can reset your own file to it; the README links the file for download and editing. In it, AmneziaWG nodes are a hidden reserve matched by the app's name prefix, and an empty group rejects connections instead of sending them direct.
- A visual guide over the real app. On a clean first launch it offers to walk from signing in to Google (a returning user's data comes back by itself; it can be passed by) through adding a server field by field, connecting, installing VLESS and adding an inbound, turning on profile publishing and adding a client, to the client's QR code. It can also go straight to restoring a backup. Each step dims the rest of the screen and outlines the real control, dialogs included; the guide follows Enter, focus and taps between fields and waits during long operations without blocking the app. It never types, presses or confirms anything itself. Skip closes it at any point; Back and Escape pause it with a Continue note. An existing workspace is never interrupted; Settings → Help → Getting started opens the guide at any time. Whether it was shown is stored on this device only. In the server form, Enter now moves to the next field.
- The address sheet of a service form (VLESS, AmneziaWG, TrustTunnel) marks each public IP with the latest IP diagnostics result from this device: reachable, signs of blocking, no connection, error, outdated (older than 7 days) or not checked. A tooltip gives the protocol, the result and the time. A line at the bottom shows when the addresses were checked, explains the icons in use and has "Check", which runs the same diagnostics as the server page.
- Settings → About shows the app version and build, the platform with CPU and install type, the bundled server runner version and the Mihomo core version. A button copies these details for a bug report, together with the build commit, update channel, OS version, runner release hash and the Flutter and Dart versions.
- AntiRKN keeps a local history of unhandled Flutter and Dart errors. After restarting, it offers to open a report that can be reviewed before sharing via GitHub.
- The service report preview and Settings → About can copy a short diagnostic summary and open a new GitHub issue in the browser.
- Server About now shows runner failures retained across automatic restarts. If SSH is lost, the service status is shown as unknown. A preview lets you save a JSON report locally.

### Changed

- The base config check understands AND, OR and NOT rules and no longer warns about an empty proxy group that sets `empty-fallback`.
- The TLS certificates of a TrustTunnel server show at once when its card opens: the last list read from the server is kept on the device and refreshed in the background.
- Diagnostic `sync_diag` lines no longer appear in the terminal that started the app on Linux or Windows. Start the app with `ANTIRKN_DIAG=1` to get them; Android still writes them to logcat.
- The update window opened from the home banner shows "What's new" collapsed: the version, size and buttons fit without scrolling, and a tap opens the changes.
- A TLS certificate row deletes the certificate (with a confirmation) instead of opening an edit form that changed nothing for ACME. Tapping the row shows its details; certificates from server files or imported PEM can be edited from there.

### Fixed

- Disabling automatic sync, pausing it for network diagnostics, closing the app or switching the Google account while a "Sync now" or a choice between versions waited for the current exchange no longer runs that command afterwards.
- A temporary failure of "Sync now" is retried automatically (honouring the server's requested delay) like a scheduled exchange, instead of staying "retrying" until the next event. A failed choice between diverged versions is never repeated without you: the next exchange shows the versions again.
- After a cloud pull, a server whose services had never been read on this device is no longer marked as up to date without a read, and closing the app during the read no longer removes servers listed for the next launch.
- A runner reply about another job no longer confirms a submitted job: the request is kept and its outcome is read back by its own ID.
- Messages after reading or planning a TrustTunnel or AmneziaWG change belong to that action, instead of repeating an earlier refusal when the server was not connected or busy.
- Deleting a TrustTunnel TLS certificate is confirmed (with the delete vibration) only after the server job has finished and the certificate list no longer has it; a failed, cancelled or still running job is reported as such.
- IP diagnostics history no longer drops one server's result when another server's run started at the same moment.
- Closing a screen with traffic figures cancels the server reads still in progress, and a late reply no longer changes the data.
- The IP diagnostics HTTP check behaves the same on desktop and Android: it waits for the end of the status line and accepts 200 with or without a reason phrase, rejecting 204, a cut-off line and anything else.
- TLS scanning accepts the same targets in the app and in the native scanner: any globally reachable unicast address, including 6to4 and some IANA service ranges the app used to refuse; reserved ranges such as 0.0.0.0/8 and 3fff::/20 are refused everywhere.
- Closing the app no longer hangs if its database worker stopped answering: closing waits at most ten seconds in all, then stops the worker.
- Text limits for server requests and resource names count characters the same way in the app and on the server, so names with emoji or other characters beyond the basic plane are no longer refused early.
- Undoing a common exit setup that was stopped before it changed anything no longer restarts Xray on the server.
- Traffic of AmneziaWG in a Docker container on the host network is no longer counted twice when the container restarts while its interface stays.
- Around midnight UTC at the turn of a month, the "Traffic for …" line above the client list names the same month as the figures and their order (the server counts months in UTC).
- Saving the profile of one client no longer fails on VPN data first stored by an early version without a profile list.
- If another device uploaded while this one was downloading the synced data, the newer data is no longer recorded under the older cloud version: the app lists the version again after each download and receives the newer one instead.
- Choosing which version to keep after devices diverged no longer returns a client deletion that one version had already finished on a server to "waiting": the confirmed revocation is kept whichever version is chosen. If the devices each started their own deletion of the client, the chosen one continues and takes over the servers and the published file the other has already confirmed.
- When Google Drive asks to slow down, background publication of client profiles waits for the requested time instead of retrying within seconds, and stops starting other clients until the next run; the retry button and signing in again still publish at once.
- If setting up the common exit was interrupted after the routing reached the panel but before Xray restarted, the repeated attempt now restarts Xray instead of taking the panel's settings as already running; the same applies to undoing it.
- Cancelling a system package update while the server's job service is stopped no longer reports it as cancelled when the package manager had already started: it is shown as interrupted with an unknown result, as the status already said.
- When cancelling a new AmneziaWG or TrustTunnel setup before it changed the server fails to restore the previous state, the server keeps its copy of that state for a repeated attempt instead of deleting it; the job is shown as needing attention.
- Traffic of AmneziaWG running in a Docker container is no longer undercounted when the container is recreated or restarted and its new counters already exceed the old ones.
- In the address picker, the last check time changes only when a new measurement of the address arrives, not when a new check merely starts.
- About shows the installed version and build even when app updates are unavailable.

### Security

- The built-in Mihomo core uses current Go libraries: golang.org/x/crypto 0.52, golang.org/x/net 0.55, klauspost/compress 1.18.7 and insomniacslk/dhcp of 2026-07. This closes 21 GitHub advisories; most concern SSH code the core does not link, and the relevant ones are an HTTP proxy bypass via IPv6 zone IDs and a DoS on a malformed DHCP packet.

## [0.1.5] - 2026-11-29

### Added

- A TLS certificate of TrustTunnel can be deleted: "Delete" in its editor, as for an inbound, removes the certificate, its key and its renewal from the server (server runner v90). The server refuses while an endpoint uses it and says so.

### Fixed

- The app's memory no longer grows the longer it runs: every database read (server profiles with their secrets, the client list, whole sync snapshots) stayed in memory until the app closed. A deleted server no longer keeps its closed connection and job history in memory; reopening the workspace stops the old update check; the GitHub release cache is limited.
- The app no longer keeps the downloaded update (an APK, setup or archive of 40–90 MB) once the new version has started; one that did not start keeps it for a retry. Windows: updating no longer grows the uninstaller's file list and removes files the new version no longer ships. Android: a failed install no longer leaves a staged copy of the APK in system storage. Linux AppImage: half-written copies after a crash are removed at the next start. Linux and Windows: interrupted configuration checks no longer leave temporary folders. Settings of a deleted server are deleted with it.
- The TLS certificate editor opens as a dialog on a phone instead of filling the screen; its hints are shorter.
- A server page now shows under its header what it is waiting for: the connection by stage ("Connecting…", "Checking administrative access…") with a note that actions on the page run once connected, the server key check, loading data, a request to the server, applying changes. Before, a tap on a switch or the pencil during a connection waited silently and the app looked frozen. The banner is on every tab and in selection mode, appears only for work longer than 0.3 s and does not flash; while a protocol job runs, its own progress stays instead.
- Tooltips of unavailable actions give the real reason: "Loading data…" instead of "Wait for the current change to finish", and "Connect to the server to confirm its key" for a server whose key was never confirmed. The AmneziaWG refresh and software update buttons are unavailable while the server runs another operation and say so, instead of ignoring the tap.
- Server runner v89. Removing TrustTunnel also removes its TLS certificates and stops their renewal (certbot kept renewing them every 12 hours). The server keeps only the active certificate pair and the one before it, and 10 certbot logs instead of 1000. Old runner versions, closed update confirmation records and the APT package cache no longer pile up. A server with 1000 jobs in its history no longer refuses new operations.
- Server runner v88. The server no longer keeps the downloads of a failed or cancelled install or update forever: a failed AmneziaWG build left 0.4–0.7 GB, a failed 3x-ui update about 300 MB. A failed job can still be resumed for 7 days, or until a newer one for the same component or panel. Each TrustTunnel or AmneziaWG update no longer leaves every older version behind: the current and the previous one stay. The record of a common exit access keeps only its link.

## [0.1.4] - 2026-11-29

### Fixed

- Server runner v87. TrustTunnel traffic is no longer shown with download and upload swapped (watching video looked like uploading). Totals and months already counted are corrected when the server updates its runner.
- A downloaded newer version that waits to be applied now says what holds it (an open server page, a dialog, profiles being published, an operation on servers, and so on) instead of a generic "close editors and dialogs". A server page left open on another tab no longer holds it.
- A client whose published file this device has not checked yet (after a sync) no longer shows "Rebinding is pending": nothing is rebound, the file is checked and written only if it differs.
- The client list shows one progress banner instead of two: while servers are being checked and profiles published, the "Applying changes on servers" banner stays hidden (what needs you is still shown). The server changes sheet no longer says "Queued" with an empty progress bar for each protocol; it names the current step (preparing, applying, checking).
- After syncing, settings changed on another device no longer show "The server reported different settings" for every client: the app re-reads that server in the background instead of waiting for a manual connection.
- Server runner v84. A TrustTunnel certificate change on a server set up with runner v24–v83 no longer fails with a conflict: the renewal service those versions wrote is taken over. A power loss while a new certificate pair is stored no longer blocks the next attempt.
- After a failed 3x-ui update is rolled back, clients' traffic is no longer counted a second time (the restored database's counters were taken for new traffic).
- A stuck DNS resolver on the server no longer holds all server operations while the common exit for clients is set up: the name is resolved with a time limit.
- Certbot's error text no longer leaves the server; the app gets only the error code.
- Linux and Windows: a Google sign-in made with an imported Desktop client (0.1.2) moves to the client built into the app at the next sign-in, and a sign-in that the old client can no longer refresh asks to sign in again instead of showing a configuration error. A new secret of the built-in client is picked up without signing in again.
- Choosing "Keep this device's data" after a sync conflict no longer brings back a client another device has finished deleting. Choosing the cloud version while another device uploads a newer one compares the versions again instead of applying one that was not shown.
- With system animations turned off, progress bars and rings no longer move: they stand still, and the pane divider no longer animates.
- Page headers no longer squeeze their title: when the buttons do not fit beside it (a narrow pane, a client card open beside the list, large text), they move to a row under the title. With a client card open at 1200 dp the Clients header no longer overflows.
- While servers are being checked, the Clients page keeps showing that progress even when Google needs a new sign-in; the sign-in button is in the same banner. Applying a change while servers are busy shows one progress bar instead of two.
- A selected client is announced as selected by screen readers and uses the matching text colour; selected traffic cards too. Banners that open details are announced as buttons.
- Switches in forms and settings move under their text with large text instead of squeezing it.
- Traffic chart bars show the tap, hover and keyboard focus highlight over the bars.
- TrustTunnel is harder to recognise. Client profiles open its TLS connection with a Chrome fingerprint, as the official TrustTunnel client does, instead of the Go library's own (also for adopted TrustTunnel and VLESS-over-TLS servers). Server runner v85: a request without valid credentials, including simply opening the domain in a browser, gets an ordinary "404" ("405" for CONNECT) instead of "407 Proxy Authentication Required", which revealed a proxy. Existing endpoints get it once after the runner update (a short restart of each endpoint; one that does not come back gets its old settings).
- Server runner v86: a job no longer shows as queued while the server reads traffic counters before its first step; it shows as running. A slow reading is noted in the runner log with its duration.
- TrustTunnel certificate errors say what happened: Let's Encrypt rate limit reached, domain not found in public DNS, or the server unreachable on port 80, instead of a generic issuance failure.
- A manual connection check whose connection dropped at the end reconnects and removes its temporary test client from the server, instead of leaving it there for up to 15 minutes and blocking further checks and updates meanwhile.
- When updates cannot be offered (for example, the Windows version could not be read), the app writes the reason to its diagnostics instead of nothing.
- On a phone (or wherever twelve months would make the bars too narrow to tap) the client's traffic chart shows the last six months with wider bars; wide screens keep twelve.
- Linux: if a new version installed by the app (AppImage or archive) does not start, for example because of a missing system library, the previous version is put back and started automatically. The app then says the update did not take effect and offers to try again instead of silently offering the same version (also when an install on Windows or Android did not go through).

## [0.1.3] - 2026-11-29

### Added

- The release page has a download table: one button per platform and package.
- Linux, any distribution including Arch: the `.tar.gz` has `install.sh`, which installs the app for the current user in `~/.local/opt/antirkn` with a menu entry and the `antirkn_manager` command; it keeps updating itself (`./install.sh --uninstall` removes it, workspace data stays).
- Linux: a `.deb` package for Ubuntu and Debian (`sudo apt install ./AntiRKN-…-linux-x64.deb`). It reports new versions with a link to the release page; the AppImage and the archive keep updating themselves.

### Changed

- Publishing a changed client to Drive takes fewer requests: the publication registry is checked once per run, the privacy check runs alongside the file read, and Drive's own content hash replaces downloading the file to compare it.
- Windows and Linux: Google sign-in no longer asks for a Desktop OAuth JSON file; the client is built into the app, as on Android.

### Fixed

- Publishing to Drive no longer lets a device with an older copy of the workspace overwrite a client's profile published from a newer one: the profile file records the sync version it was compiled at, and an older version waits for sync (shown as a conflict with the explicit overwrite) instead of replacing it.
- Windows: Settings → Updates no longer says updates are not available; the app reads its version from the executable.

## [0.1.2] - 2026-11-28

### Added

- The licenses page lists the licenses of all Go modules built into the Mihomo core.
- VLESS REALITY form: **Find** searches the server's neighbours for a suitable target and SNI from this device (TLS 1.3, HTTP/2, key exchange, verified certificate, DNS), checks the best from the server itself (3x-ui) with the server-to-target time, recommends the best with reasons, can check a candidate's connection through a temporary inbound on the server with a 100 KB download, fills Target and SNI, can stop and continue, and exports results as JSON or CSV. The best result is offered to the next inbound of the server.
- Settings → About: what the app is for, open-source licenses (GPL-3.0 and components) and a link to the source code.
- The project is licensed under GPL-3.0; added a disclaimer (intended use, no warranty) and a security policy.

### Changed

- Licenses page redesigned in Material 3: the app card, component search, license counts, and on a wide window the text beside the list; on a phone the component opens as its own page. License text can be selected and copied.
- Clients tab: on a wide window the client's card opens beside the list and the list gives way; an arrow hides the card and the list takes the whole width again.
- Clients tab: "Publish verified profiles" is a button in the header again; the full check of servers and Drive files stays in the menu.
- Clients tab: sorting is a choice of criterion (date added, name, traffic this month); the sort icon beside it turns the order around.
- Wide windows (clients, licenses): a drag handle between the list and the open item resizes them, by mouse, touch or arrow keys.
- Clients tab: tapping a client opens its card (a bottom sheet on phones, a dialog on medium windows) with the QR always in view and a one-line hint; traffic opens in place under the month and all-time cards; Edit and Delete are in the card, and the QR button is gone from the row.
- Clients tab: from seven clients a search field narrows the list by name, disabled clients included.
- Clients tab: one status above the list, only when needed — Google sign-in, the check in progress or profiles that failed (with "Show" to narrow the list to them); a Drive or account problem is no longer repeated on every client; switching a client's access shows "Undo".
- Clients tab: one header with the add button (a floating button on phones) and a menu for checking servers and publishing; each row shows the client's traffic this month instead of the shared protocol list, an error takes one line, sorting is a menu and disabled clients fold into a group.
- XHTTP inbounds get a generated path (like `/assets/k3x9q2m7wd`) when the target is checked or chosen, if the path is still `/`.
- The REALITY target check button is now called **Check**.
- Release packages for Windows and Linux include the license and disclaimer; the Windows installer shows the license.
- Settings: the sync status card is now the only entry to Synchronization and is named "Synchronization"; the duplicate list item is gone.
- README rewritten in Russian and English; the user guide and privacy policy are updated and list every network destination of the app.
- Component update details show why a failed connection check failed (for example a timeout or a REALITY authentication error) and whether the server address was reachable, instead of only "Connection failed".
- Profile details are shorter and show when this device last published the profile.

### Fixed

- Updates: Ubuntu packages are checked automatically on connection (read-only, at most every 6 hours) and the result is kept across leaving the page and restarts; preparing other components no longer resets it to "Not checked". Update with an older result reads the package list again first.
- Settings → Synchronization shows the Google account picture for an account connected before pictures were kept; it is picked up at the next access renewal, without signing in again.
- The 3x-ui / Xray update shows the same progress, Stop and result as other components, without a duplicate job card.
- The TrustTunnel card is usable right after connecting: its own refresh no longer disables Add, Enabled and Edit.
- A 3x-ui update no longer fails while the new panel is still starting; a rollback restores the previous database, versions and connections, so client profiles do not stay unconfirmed.
- Updating 3x-ui or Xray no longer rolls back a working upgrade because the connection was checked too early: after a restart a REALITY inbound answers only after 10–20 s. The server now waits until its own traffic through the inbound passes before the device checks, probes an inbound bound to a specific address at that address, and after a rollback reports it only once traffic is back. The device retries a failing check for up to a minute instead of judging one attempt.
- If the connection to the server drops during a checked update (the server's Xray restarts, the phone's network or VPN changes), the app reconnects and confirms the update instead of giving up and letting it roll back.
- After an update whose end was interrupted by a lost connection, the test client of its connection check is removed as soon as the server is reachable again, and the app no longer offers to resend (and refuse as a conflict) a connection that only carries that test client.
- Updating only the Xray core now also waits on the server until traffic passes through the new core before the device checks it, and reports a rollback only once traffic is back; requests of a checked update reconnect when the connection drops. On Android a failed connection check again tells whether the server address itself was reachable.
- Google Drive sync on Android no longer renews access on almost every return to the app (the access token is reused for 45 minutes instead of 5, and the account is confirmed once per launch), and an upload no longer sends the snapshot twice after the file was downloaded somewhere; publishing and sync are much faster on a slow network.
- A server whose state could not be read for lack of a connection is shown as "Waiting for a connection to the server", not as "Applying changes on servers".

## [0.1.1] - 2026-11-28

### Added

- Signed in-app updates from GitHub Releases for Android, Windows and Linux.

### Changed

- Settings → Updates now controls app updates; server component checks are always on.

### Fixed

- After a sync from another device, a server whose last operation came from that device is no longer reported as "another device is applying changes" forever: its state is read again, and the app stops re-checking it every two seconds.
- Reading servers again after a sync waits for a connection that is still being established, instead of reporting "Connect to this server" until Retry.
- Android: app updates were always reported as unavailable.
- Android: Google Drive could look signed out after the phone was idle for a long time.

## [0.1.0] - 2026-11-27

### Added

- First release: VPS setup and management over SSH with the `antirkn-runner` service on Ubuntu.
- VLESS, TrustTunnel and AmneziaWG resources, client users and Mihomo profile compilation.
- Encrypted local storage, backups and Google Drive synchronization.
