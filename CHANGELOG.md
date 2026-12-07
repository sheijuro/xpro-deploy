# Changelog · История изменений

## 1.8.0-rc.1 (local candidate)

- Fixed GeoIP and whitelist numbering and aligned Russian and English navigation. Kept menu item numbers visible before installation with availability labels.
- Added PID and UTC start time to lock-conflict diagnostics when the owner can be verified. An interrupted memory recorder can close without keeping the session lock, and configuration transactions retain their kernel lock during rollback.
- Kept private admin paths and raw panel journal lines out of the automatic availability report.
- Added VLESS TCP, gRPC, and XHTTP profile shortcuts for REALITY and TLS. Advanced mode retains the existing protocol combinations.
- Added client fingerprint selection for REALITY and direct TCP + TLS, and XHTTP mode selection for REALITY. In-place edits preserve stream fields, hosts, and externalProxy outside the explicitly selected settings.
- Added per-inbound DNS, TLS/SNI, ALPN, listeners, and route diagnostics for SQLite, Nginx, and Xray.
- Added per-series Xray memory summaries and an RSS/PSS chart. Series account for process lifetime and recorded environment changes. Existing history and recorder limits remain supported.
- Added a reproducible transport acceptance matrix and an iPhone investigation guide. External VPS and client acceptance remain pending.

## [1.7.0](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.0)

### Added

- Four admin access modes and local SSH forwarding for the 3x-ui panel and Fail2ban Dashboard.
- Separate service status and Xray diagnostics menus, sanitized JSON export, and a bounded foreground memory recorder.
- Optional LLMNR disablement after a compatible clean install, with a DNS check and recovery on failure.

### Security and reliability

- Dashboard moved to Unix sockets, with an unprivileged HTTP process, a restricted root broker, bcrypt for new passwords, short-lived sessions, and request throttling.
- Nginx runtime directories moved under `/run`. In-place migration and normal reboot were verified on one test VPS.
- XHTTP editing preserves connection settings when security stays the same and preserves the path when switching security. Nginx regeneration preserves existing WebSocket ALPN.
- SQLite snapshot rotation keeps the latest routine backup. Copies of WAL-mode databases are normalized before rotation, and unexpected snapshot contents are retained for review.
- Dashboard uses a responsive OLED layout with reduced-motion support. CLI shows listeners and UFW rules separately.

See the [published v1.7.0 release notes](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.0) and the [acceptance matrix](docs/SERVER_TEST.md). Earlier releases are listed on [GitHub Releases](https://github.com/sheijuro/xpro-deploy/releases).

## Repository documentation

- Bilingual READMEs now cover deployment, routing, access controls, diagnostics, and recovery.
- Added an SVG banner, two architecture diagrams per language, a screenshot checklist, contribution and security policies, and GitHub report templates.
