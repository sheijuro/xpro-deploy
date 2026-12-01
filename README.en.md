# 🚀 xpro — Secure VPN Deploy

[Русский](README.md) | **English**

![version](https://img.shields.io/badge/version-1.6.0-blue) ![platform](https://img.shields.io/badge/Debian%20%7C%20Ubuntu-supported-success)

An interactive bash script that installs and manages [3x-ui](https://github.com/MHSanaei/3x-ui) on Debian and Ubuntu.

All external traffic goes through a single port — 443. Nginx routes it by SNI and by path, while the panel, the subscription service and every connection listen on `127.0.0.1` only.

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
- 🚀 **Verified 3x-ui downloads.** The archive is downloaded to a private directory and accepted only if its size and SHA-256 match. The script tries mirrors when GitHub is slow and retries from scratch when the server rejects resume requests.
- 📜 **Let's Encrypt certificates.** Certbot issues and renews them using HTTP-01 and webroot. A running Nginx keeps serving port 443. After renewal, the deploy hook checks and reloads the configuration.
- 🎭 **Decoy websites.** 25 built-in pages, nothing is downloaded from the internet. Every domain of the server gets its own page with its own name — two domains never look like the same site. Change them from the menu one by one or all at once, or install your own HTML.
- 👥 **Client management from the terminal.** Add and remove clients without opening the web panel.
- 🔄 **Updates from the menu.** The script is replaced atomically after validation. Panel releases are staged before switching, and a failed switch restores the previous files and SQLite snapshot.
- 🛡️ **Fail2ban.** The bundled rules protect SSH and HTTP on port 80. The xpro web jails exclude port 443. Whitelist changes are synchronized with `ignoreip`.
- 📊 **Fail2ban dashboard.** The OLED dashboard shows active bans by jail and ban history for the past 24 hours, 7 days and 30 days. Search for an IPv4 address, select its jail and confirm the unban. Ban timestamps appear when the Fail2ban database still has the record. The dashboard refreshes once a minute while the tab is visible.
- 🌍 **GeoIP protection and whitelist.** The panel and dashboard are available from the allowed country or a trusted IPv4 address. VPN and subscriptions stay reachable from any country.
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
| 1️⃣ | 🔐 Show access details: links to the panel, dashboard and subscription, the list of connections, saved logins and passwords |
| 2️⃣ | 👥 Manage users: the list of clients with their subscription links, add or remove a client |
| 3️⃣ | 🛠 Server settings: connections, decoy site, secret paths, Fail2ban, GeoIP, language, reinstall, full removal |
| 4️⃣ | 📊 Service status: Nginx, 3x-ui, Fail2ban, UFW, open ports, certificates and the availability check |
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
          ├─ /secret/  → 3x-ui panel           (GeoIP)
          ├─ /secret/  → Fail2ban dashboard    (GeoIP)
          ├─ /secret/  → subscription
          ├─ /path     → WebSocket / gRPC / XHTTP connections
          └─ /         → decoy website
```

GeoIP applies to the public panel and dashboard routes. Subscriptions and VPN routes are available regardless of country. Separate internal vhosts serve the decoy site for the Reality target and TCP+TLS fallback.

## ⚠️ Important

- 🗑️ Reinstall and full removal erase the panel and the database with all clients. Both require typing the word `yes`; on reinstall a copy of the database is saved to `/root/`.
- 🌍 With GeoIP protection on, the panel will not open from another country unless your IP is whitelisted. You can turn it off over SSH: `sudo xpro` → Server settings → GeoIP.
- 🔑 Logins and passwords saved at installation and when changed from the menu are stored in `/root/xpro-summary.txt` and shown by item 1. Passwords are masked by default.
- 🙈 Links to the panel and the dashboard are not printed in the menu header — the secret paths are visible only in item 1.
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
