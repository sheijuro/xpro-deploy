# xpro v1.7.0 — Security & Reliability Update

xpro 1.7.0 hardens admin access, isolates the Fail2ban Dashboard API and adds Xray diagnostics. This release text is prepared for publication after final acceptance.

## New features

- Clean installation offers opt-in LLMNR disablement with a DNS check and rollback on failure.

- Under [3] → [11], choose Standard, GeoIP + whitelist, Whitelist only or Local only. The last option supports SSH forwarding. Restore Standard over SSH with item [2] in that menu.
- The policy applies to the panel and dashboard. VPN and subscription routes remain separate.

## Stability fixes

- The earlier RC could lose port 443 after reboot. Nginx now creates its listeners under systemd-managed `/run/xpro-nginx`. One external test VPS recovered in place, migrated the Nginx gateway socket and booted successfully with all four services active and no new EADDRINUSE errors. Sites, VLESS + XHTTP + REALITY, panel, Dashboard and subscriptions responded.
- Routine operations retain one SQLite backup. Reinstall archives and copies from interrupted recoveries remain available.
- During a 3x-ui upgrade, backups of WAL-mode databases are converted to a self-contained SQLite file before validation and rotation. This prevents leftover `-wal` and `-shm` files from blocking snapshot cleanup. Snapshots with unexpected contents are kept for review.

- Saving XHTTP with unchanged security preserves stream_settings, hosts and externalProxy. Switching security keeps the path. Unknown transports fail explicitly.
- Route conflicts are checked before stopping the panel. Rebuilding Nginx no longer rewrites ALPN on existing WebSocket hosts. Check legacy WebSocket entries for http/1.1 if they were previously misconfigured.

## Security fixes

- A single Basic login over HTTPS issues a random token valid for 30 minutes. Sign-out revokes it. Login has per-IP and global rate limits. New passwords use bcrypt at cost 10 without automatic downgrade.
- The HTTP worker runs as xpro-dash. A privileged broker handles only summaries and unban requests. Unix sockets replace dashboard listeners on 63034 and 63035. The systemd unit, HTTP parser checks, forwarded headers and static file access have been tightened.
- Security events go to the local logging system under xpro_security. New dashboard passwords are omitted from the summary. Third-party 3x-ui mirrors require explicit XPRO_MIRRORS configuration. Archive entries are checked before extraction.

## Dashboard improvements

- OLED sign-in includes CSS stars, reduced-motion support and keyboard focus cues. Active bans appear as cards on phones. Local ECharts loads after login.
- Up to six HTTP handlers, a five-second summary cache and batched history queries limit load. The dashboard displays 50 entries per page and identifies results capped at 10,000 active IPv4 records. Hidden tabs pause polling. An empty ban chart uses a neutral gray ring.

## Xray diagnostics

Use [4] → [2] for current Xray and per-service memory data, descriptors, threads, sockets, error categories, routing indicators and sanitized JSON. The foreground recorder takes a sample every five minutes, up to 288 per run and 4 MiB on disk. A one-line timer shows elapsed time and time to the next sample. You can view, stop or delete history.

## CLI improvements

- [4] → [1] checks services, listeners, UFW and endpoint availability. [4] → [2] opens Xray diagnostics and history. The main menu keeps its existing layout.
- [1] reads the active Dashboard username and [2] provides client links. Listener reporting distinguishes TCP/UDP, Unix sockets and local firewall rules.

## Upgrade and compatibility

Snapshot the VPS and keep SSH open while running the verified candidate. The migration is designed to preserve the previous mode and existing clients. On a detected dashboard upgrade failure, xpro attempts to restore matching files and service state. It removes recognized legacy dashboard password lines from the standard summary. Rotate old credentials and save the new password when shown. New hashes require bcrypt support in Nginx. Passwords are limited to 72 bytes.

API clients that sent Basic credentials directly must adopt login and session tokens. Reloading the tab requires a fresh login. Replace old Dashboard TCP health checks with Unix socket checks. For Local only, point SSH forwarding at `/run/xpro-nginx/ssh/admin.sock`.

## Known limitations

The cause of memory growth to 800 MB on the affected server is still open. One successful VLESS + XHTTP + REALITY scenario covers that client and configuration. Before stable publication, complete Linux CI, clean install and both migration paths on the final build, controlled rollback, power-loss and backend outage checks, access policy checks, and the remaining transport matrix. See the [server acceptance guide](SERVER_TEST.md) and [audit](AUDIT.md).
