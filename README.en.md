# 🚀 xpro — Secure VPN Deploy

[Русский](README.md) | **English**

![version](https://img.shields.io/badge/version-1.7.0--rc-blue) ![platform](https://img.shields.io/badge/Debian%20%7C%20Ubuntu-supported-success)

An interactive bash script that installs and manages [3x-ui](https://github.com/MHSanaei/3x-ui) on Debian and Ubuntu.

VPN and HTTPS share port 443. Nginx routes by SNI and path. Internal services use loopback and Unix sockets. SSH and HTTP-01 on port 80 are managed separately.

## ⚡ Installation

```bash
wget -4 -O xpro.sh https://raw.githubusercontent.com/sheijuro/xpro-deploy/main/xpro.sh && sudo bash xpro.sh
```

To install exactly the latest published release instead of the current file in the repository:

```bash
wget -4 -O xpro.sh https://github.com/sheijuro/xpro-deploy/releases/latest/download/xpro.sh && sudo bash xpro.sh
```

After the first run the menu is available from anywhere:

```bash
xpro
```

If the command is not run as root, the script asks for privileges through `sudo` by itself.

The interface language (English or Russian) is chosen on the first run and can be changed in the menu: Server settings → Язык / Language.

## ✨ Features

- 🔒 **One port exposed.** Only SSH, 443 and, if you choose so, 80 are open. Connection ports are unreachable from outside even with the firewall off.
- 🧩 **Flexible connections.** VLESS and Trojan over TCP, gRPC or XHTTP with Reality; TCP with its own TLS certificate; VLESS, Trojan and Shadowsocks over WebSocket, gRPC or XHTTP with TLS on the main domain.
- ➕ **As many connections as you need.** Add, change and delete them from the menu, no manual Nginx editing.
- 🌐 **Domains and certificates under control.** See what each domain is used for, where its DNS points and when its certificate expires. Unused domains are removed from the menu, and after a connection is deleted the script offers to remove its domain.
- 🔗 **Panel and subscription without ports in the URL.** HTTPS only, behind a secret path: `https://domain/secret-path/`.
- ✅ **Availability check.** After installation the script checks the panel, the dashboard and the subscription — directly and through Nginx — and shows what works and what does not.
- 🩺 **Nginx configuration checks.** The script runs `nginx -t` before applying changes. A running Nginx reloads its configuration. If applying changes fails, the script restores the saved configuration.
- 🚀 **Verified 3x-ui downloads.** The archive is downloaded to a private directory and accepted only if its size and SHA-256 match. The script tries explicitly configured HTTPS mirrors (XPRO_MIRRORS) when GitHub is slow and retries from scratch when the server rejects resume requests.
- 📜 **Let's Encrypt certificates.** Certbot issues and renews them using HTTP-01 and webroot. A running Nginx keeps serving port 443. After renewal, the deploy hook checks and reloads the configuration.
- 🎭 **Decoy websites.** 25 built-in pages, nothing is downloaded from the internet. Every domain of the server gets its own page with its own name — two domains never look like the same site. Change them from the menu one by one or all at once, or install your own HTML.
- 👥 **Client management from the terminal.** Add and remove clients without opening the web panel.
- 🔄 **Updates from the menu.** The script is replaced atomically after validation. Panel releases are staged before switching, and a failed switch restores the previous files and SQLite snapshot.
- 🛡️ **Fail2ban.** The bundled rules protect SSH and HTTP on port 80. The xpro web jails exclude port 443. Whitelist changes are synchronized with `ignoreip`.
- 📊 **Fail2ban dashboard.** The OLED dashboard shows active bans by jail and ban history for the past 24 hours, 7 days and 30 days. Search for an IPv4 address, select its jail and confirm the unban. Ban timestamps appear when the Fail2ban database still has the record. The dashboard refreshes once a minute while the tab is visible.
- 🌍 **Access modes.** Standard, GeoIP + whitelist, Whitelist only or Local only over SSH.
- 🕵️ **Fallback to the website.** Separate loopback vhosts for the Reality target and TCP+TLS fallback, including Vision, serve only the decoy site.
- 🚪 **Port 80, your choice.** Open mode redirects HTTP to HTTPS. Closed mode adds a temporary rule for HTTP-01, which the post-hook removes.
- 🔏 **Encrypted DNS.** DNS over TLS for the system as a separate menu item, rolled back automatically if the host blocks it.
- 🧯 **Mistake protection.** Irreversible actions require typing the word `yes`; a second simultaneous menu session is blocked.
- 🏳️ **Flag names.** A flag emoji is added by country: `🇫🇮 Finland`.
- 🌐 **Two languages.** The menu and installed dashboard switch between Russian and English.
- ⌨️ **The `xpro` command.** The script installs itself into the system on the first run.

## 📋 Requirements

- 🖥️ Debian 12/13 or Ubuntu 22.04/24.04/26.04, root access
- 🌐 Two domains (or subdomains) with A records pointing to the server: the main one and one for Reality
- ➕ One extra domain for every additional Reality or TCP+TLS connection
- 📡 IPv4 access to the server — IPv6 is disabled during installation

## 🧭 Menu

| Item | Action |
|---|---|
| 1️⃣ | 🔐 Show access details: links to the panel and dashboard, the list of connections, saved logins and passwords |
| 2️⃣ | 👥 Manage users: the list of clients with their subscription links, add or remove a client |
| 3️⃣ | 🛠 Server settings: connections, decoy site, secret paths, Fail2ban, GeoIP, language, reinstall, full removal |
| 4️⃣ | 📊 Service status: Nginx, 3x-ui, Fail2ban, Xray, UFW, TCP/UDP listeners and UFW rules, certificates and the availability check |
| 5️⃣ | 🔄 Updates: the script itself, system packages, the 3x-ui panel, the GeoIP database |

Before 3x-ui is installed, item 1 is "Install 3x-ui from scratch" and item 2 is hidden.

### Server settings

| Item | Action |
|---|---|
| 1 | Add a connection |
| 2 | Change a connection (protocol or transport) |
| 3 | Delete a connection |
| 4 | Domains and certificates: which are used, DNS, certificate expiry; remove unused ones |
| 5 | Change the decoy site: for a chosen domain or for all at once |
| 6 | Install your own HTML for the decoy site of a chosen domain |
| 7 | Change secret paths (panel, dashboard, subscription) |
| 8 | Change the 3x-ui panel login and password |
| 9 | Port 80: keep it open or closed |
| 10 | Fail2ban and the dashboard |
| 11 | GeoIP and whitelist |
| 12 | Encrypted DNS (DNS over TLS) |
| 13 | Язык / Language |
| 14 | Reinstall 3x-ui from scratch |
| 15 | Full removal of everything |

Connections in the menu are numbered in order (1, 2, 3…), even if their IDs in the panel database have gaps after deletions.

## 🔄 Updates

The check runs on request: main menu → "Update the system and script" → item 1. The script compares itself with the file in the repository:

- a higher version number — a **new version** is offered;
- the same number but a changed file — a **fix** is offered;
- the same file — there is nothing to update.

After confirmation, the script atomically installs the same file it downloaded and validated. The previous command is saved as `/usr/local/bin/xpro.bak`. A panel update stages the release before stopping the service, then checks the SQLite migration and the Xray TCP listeners.

## Admin access · 1.7.0 RC

Server acceptance is pending. The installation commands above fetch published GitHub files. Use the [staging checklist](SERVER_TEST.md) for this local candidate. Snapshot the VPS and keep SSH open. Running the updated script migrates an installed dashboard. Existing GeoIP settings carry over. Installations without GeoIP use Standard.

**Server settings → [11] GeoIP and whitelist** controls access to both admin interfaces. Subscription and VPN routes stay public.

| Item | Mode | Who can reach sign-in |
|---|---|---|
| 2 | Standard | Any network over HTTPS, including dynamic IPs |
| 1 | GeoIP + whitelist | The allowed country and trusted IPv4 addresses or CIDRs |
| 6 | Whitelist only | Explicit entries only. Add an address with item 3 first |
| 7 | Local only | The local TLS socket at `/run/xpro-nginx/ssh/admin.sock` |

To recover over SSH, run `sudo xpro` → [3] → [11] → [2]. For Local only, see [SSH forwarding and certificate checks](SERVER_TEST.md#ssh). Keep the current SSH session open until a second connection works. A private URL still requires credentials. The whitelist also feeds Fail2ban exemptions.

### Fail2ban

Rotate credentials under [3] → [10]. New passwords use bcrypt with cost factor 10 and a 72-byte limit. Save the password when displayed. Migration removes recognizable legacy dashboard password lines from the standard summary only. Rotate your old password after upgrading. Basic credentials travel once over HTTPS. A token stays in tab memory for 30 minutes at most. There is no session cookie or sliding expiration. Reloading requires a new login. Signing out revokes the token. Login allows five requests per minute per IP and 30 overall, with small bursts.

Two Unix sockets sit behind the public Nginx entry point. The HTTP worker runs as `xpro-dash` and asks a separate privileged process for a summary or an unban. Check `sudo journalctl -t xpro_security` on systems with journal logging. The app does not keep a separate audit log file.

The OLED sign-in screen respects reduced motion. Enter submits the form and Escape cancels an unban. Local charts load after login. Auto-refresh runs once a minute while the tab is visible. Search covers up to 10,000 active IPv4 records. Each page shows 50 rows, displayed as cards on phones.

### Xray diagnostics

Open [4] Service status → [1] for services, listeners, UFW and endpoint checks. Under [4] → [2] Xray and memory diagnostics, [1] shows the current report and offers a sanitized JSON export under `/root`. [2] records memory, [3] shows the latest 12 samples, and [4] deletes the history after confirmation. Use [0] to go back at either level.

Compare the same PID before, during and after load. Memory is in KiB. Compare PSS, anonymous memory, swap, descriptors and TCP states with MemAvailable. A snapshot checks up to 1,000 recent lines per source from the current boot and keeps error categories. Routing and freedom.finalRules checks describe the JSON structure. Verify isolation from a real client.

For a missing XHTTP latency reading, compare the imported URI and JSON subscription, SNI, path, host and mode. Test actual HTTPS traffic through the proxy. Saving XHTTP with unchanged security preserves the stream and hosts. See the [audit](AUDIT.md) and [release notes](RELEASE.en.md).

### Operating the RC

Nginx owns `/run/xpro-nginx/gateway/http.sock` and the TLS socket for Local only mode. systemd manages their runtime directories with nginx.service. The Dashboard API owns `/run/xpro-dashboard/api.sock`. If the API stops, Dashboard operations fail while Nginx continues to serve VPN traffic, the panel and subscriptions under the configured policy.

An earlier RC could lose Nginx and port 443 after a reboot because a listener used a persistent socket path. The administrator verified recovery in place, migration to `/run` and a normal reboot on a test VPS. Update existing Local only SSH forwards to use `/run/xpro-nginx/ssh/admin.sock`. See the [recovery and acceptance guide](SERVER_TEST.md) for the remaining checks.

Menu [1] reads the current Dashboard login from htpasswd. To rotate credentials, choose [3] → [10] → [2]. Passwords are stored as bcrypt hashes and rotation revokes existing sessions. Client links are available under [2]. Menu [4] reports listeners, Unix sockets and UFW rules separately. Internet reachability also depends on the provider's network policy.

The foreground recorder samples every five minutes and limits each run to 288 samples and `/root/xpro-memory.jsonl` to 4 MiB. The terminal shows an elapsed time and a countdown on one line. The display refresh reads the clock only. Ctrl+C stops recording and keeps saved samples. If SSH disconnects and sends SIGHUP, the recorder stops and keeps saved samples.

Routine operations retain one SQLite backup at `/root/.xpro-rollback/last.sqlite`. Local snapshots contain credentials and require root access. Reinstallation and interrupted recovery may leave separate directories. After a successful clean install, xpro on compatible systemd-resolved setups offers to disable LLMNR, with No as the default. The option preserves DNS over TLS settings.

## 🔌 Connection types

| Transport | Security | Protocols | Needs its own domain |
|---|---|---|---|
| TCP, gRPC, XHTTP | Reality | VLESS, Trojan | yes |
| TCP | TLS (own certificate) | VLESS, Trojan | yes |
| WebSocket, gRPC, XHTTP | TLS via Nginx | VLESS, Trojan, Shadowsocks | no |

## 🏗️ How it works

```
Internet ──443──> Nginx (stream, SNI)
    ├─ domain of a Reality / TCP+TLS connection ──> 127.0.0.1:<port>  (Xray)
    └─ main domain                              ──> Nginx HTTPS
          ├─ /secret/  → 3x-ui panel           (ACL)
          ├─ /secret/  → Fail2ban dashboard    (ACL)
          ├─ /secret/  → subscription
          ├─ /path     → WebSocket / gRPC / XHTTP connections
          └─ /         → decoy website
```

GeoIP applies to the public panel and dashboard routes. Subscriptions and VPN routes are available regardless of country. Separate internal vhosts serve the decoy site for the Reality target and TCP+TLS fallback.

## ⚠️ Important

- 🗑️ Reinstall and full removal erase the panel and the database with all clients. Both require typing the word `yes`; on reinstall a copy of the database is saved to `/root/`.
- 🌍 With GeoIP protection on, the panel will not open from another country unless your IP is whitelisted. You can turn it off over SSH: `sudo xpro` → Server settings → GeoIP.
- 🔑 New dashboard passwords are shown once. Save yours in a password manager. The root-only summary at `/root/xpro-summary.txt` may still contain the panel password, old dashboard passwords and private URLs. Rotate old credentials and restrict backups.
- 🙈 Links to the panel and the dashboard are not printed in the menu header.
- 🩺 If the script replaced `nginx.conf`, the previous file is kept next to it: `/etc/nginx/nginx.conf.xpro-bak.<number>`.
- 🧹 After changing the decoy site your browser may keep showing the previous page from its cache. Reload with Ctrl+Shift+R or open it in a private window.
- 🔄 An installation made by version 1.0.0 is not recognised: file names on the server have changed. Remove the old installation and install again.

## 📝 Changelog

See [Releases](https://github.com/sheijuro/xpro-deploy/releases).

## 📄 License

Distributed under the [GPL-3.0](LICENSE) license: you may use, modify and redistribute the script, but derived versions must stay open under the same license.

## 🙏 Projects used

- [3x-ui](https://github.com/MHSanaei/3x-ui) — Xray control panel, GPL-3.0
- [DB-IP Country Lite](https://db-ip.com/db/download/ip-to-country-lite) — GeoIP database, CC BY 4.0
