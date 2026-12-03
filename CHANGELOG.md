# Changelog

All notable user-facing changes to TunHub are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Changed

- A new VLESS inbound uses the XHTTP transport by default, with a generated path; RAW/TCP · Vision is still one tap away in the form.

### Fixed

- The first-launch guide no longer gets lost when Start search opens the “How to search” dialog: it now outlines the dialog's Start, keeps the choices usable and explains them.

## [1.0.0] - 2026-12-03

First TunHub release.

### Added

- A control panel for your own Ubuntu VPS on Linux, Windows and Android. The app connects over SSH (password, key or agent, with host key pinning), installs the `tunhub-runner` service and applies every change as a resumable server job, with a plan shown before anything changes.
- Protocols: VLESS (REALITY, Vision, XHTTP) through 3x-ui, including existing inbounds, with REALITY target search on the server; AmneziaWG; TrustTunnel with a Certbot certificate or your own files. Internet egress through another server, component updates checked from this device, SSH hardening and fail2ban protection.
- Clients: one Mihomo profile per client across all servers, shared by QR code or a Google Drive subscription link, with per-client traffic.
- Sync between devices through the hidden app folder in your Google Drive (end-to-end encrypted), password-encrypted backup files, a first-run guide, signed automatic app updates.
