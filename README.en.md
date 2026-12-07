# 🚀 xpro — Secure VPN Deploy

**Your server. Your infrastructure. Your control.**

[Русский](README.md) · **English**

[![v1.7.0](https://img.shields.io/badge/version-v1.7.0-2f6f44?style=flat-square)](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.0)
![Debian and Ubuntu](https://img.shields.io/badge/Linux-Debian%20%7C%20Ubuntu-424950?style=flat-square)
[![GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-424950?style=flat-square)](LICENSE)

xpro deploys, secures, and helps you operate a self-hosted VPN and proxy stack on Debian and Ubuntu. One script and one menu for connections, users, certificates, and diagnostics.

## ⚡ Quick start

**Current version from the repository**

```bash
wget -4 -O xpro.sh https://raw.githubusercontent.com/sheijuro/xpro-deploy/main/xpro.sh && sudo bash xpro.sh
```

**Latest published release**

```bash
wget -4 -O xpro.sh https://github.com/sheijuro/xpro-deploy/releases/latest/download/xpro.sh && sudo bash xpro.sh
```

**Open the menu after installation**

```bash
xpro
```

> Review the downloaded script before running it. Installation changes system settings.

## ✨ Highlights

- 🌐 **One entry point on 443.** VPN traffic, the 3x-ui panel, and subscriptions share a TLS entry point. Manage inbounds and clients from the terminal.
- 🔒 **Nginx and HTTPS.** xpro keeps routing in sync with inbounds, issues Let’s Encrypt certificates, and configures renewal.
- 🎭 **Decoy sites.** Choose a built-in page for a domain or provide your own HTML.
- 🛡️ **Four admin access modes.** Reach the panel and Dashboard over HTTPS, restrict them by country or address, or require access through a local socket.
- 📊 **Dashboard and diagnostics.** Review Fail2ban bans, check services, and record Xray memory history.
- 🔄 **Updates with backups.** Upgrade 3x-ui from the menu with a SQLite backup and rollback for detected failures.

The CLI is available in English and Russian.

## 🔌 Supported connections

| Protocols | Transport | Security | Domain |
| --- | --- | --- | --- |
| VLESS, Trojan | TCP, gRPC, XHTTP | REALITY in Xray | Unique SNI per inbound |
| VLESS, Trojan | TCP | TLS in Xray | Dedicated domain and certificate |
| VLESS, Trojan, Shadowsocks 2022 | WebSocket, gRPC, XHTTP | TLS at Nginx | Main domain, distinct path or service name |

Choose a ready-to-use VLESS TCP, gRPC, or XHTTP profile with REALITY or TLS. Advanced mode retains the other combinations. Check fingerprint and XHTTP support for your client version. [Compatibility](docs/NETWORK_COMPATIBILITY.md)

## 🛡️ Security

- **Network.** UFW limits incoming ports, and Fail2ban protects SSH and HTTP on port 80. Internal services use loopback and Unix sockets.
- **Admin access.** In [3] → [11], choose GeoIP [1], Standard [2], Whitelist only [3], or Local only via SSH [4]. These modes apply to the panel and Dashboard. VPN and subscriptions keep their own routes.
- **Dashboard.** New passwords use bcrypt. Server-side sessions expire, and sign-in is rate-limited. The HTTP process runs without root privileges, while the privileged handler performs a fixed set of Fail2ban operations.
- **Updates.** xpro verifies 3x-ui archives and keeps a local snapshot for rollback. Use a VPS snapshot for whole-system recovery.

See the [audit](docs/AUDIT.md) for security boundaries and [SECURITY.md](SECURITY.md) for private vulnerability reporting.

## 📊 Fail2ban Dashboard

The optional OLED Dashboard shows active bans, statistics, and history. Filter the list or unban an address. On phones, entries are displayed as cards. Rotate the password under `[3] → [10] → [2]`.

## 🩺 Xray diagnostics

Open `[4] Service status → [2] Xray and memory diagnostics`. Check RSS, PSS, anonymous memory, swap, file descriptors, TCP/UDP sockets, sampled OOM events, and routing indicators. The current report can be exported as sanitized JSON.

History records a sample every **5 minutes**, up to **288 samples** per run and **4 MiB** on disk. It shows a per-series summary and an RSS/PSS chart. Press `Ctrl+C` to stop and retain saved samples.

Open [4] → [3] to check a selected inbound, DNS, certificate, ALPN, listener, and route consistency.

## 🏗️ Architecture

```mermaid
flowchart TD
    CLIENT["Clients and administrators"] -->|TCP 443| STREAM["Nginx Stream · SNI"]
    STREAM -->|REALITY / TCP + TLS| XRAY["Xray · loopback"]
    STREAM -->|Main domain / default| HTTPS["Nginx · HTTPS"]
    HTTPS -->|WebSocket / gRPC / XHTTP| XRAY
    HTTPS -->|loopback| PANEL["3x-ui and subscriptions"]
    HTTPS -->|Unix socket| DASH["Fail2ban Dashboard"]
    HTTPS --> SITE["Decoy sites"]
    XRAY -. REALITY target / TLS fallback .-> SITE
```

Nginx routes connections by SNI. Xray handles REALITY and direct TCP + TLS. For main-domain routes, Nginx terminates TLS and proxies requests by path.

## 🖥️ System requirements

- **Debian 12/13** or **Ubuntu 22.04/24.04/26.04** with systemd. See the [acceptance matrix](docs/SERVER_TEST.md) for tested scenarios.
- A dedicated VPS, root, an interactive terminal, and working IPv4 SSH. Installation disables host IPv6 and resets UFW rules.
- Two domains with A records pointing to the VPS. HTTP-01 requires inbound TCP 80 for certificate issuance and renewal, even when the port is normally closed.

## 🔄 Updates

Under `[5] Updates`, select `[1]` to check the published `main` branch or `[3]` to upgrade 3x-ui. To update from a stable release, download and inspect the release asset, then run it on the existing installation. Keep provider console access and take a VPS snapshot first.

For development testing, use the [script on main](https://raw.githubusercontent.com/sheijuro/xpro-deploy/main/xpro.sh). See the [operations guide](docs/OPERATIONS.md) for rollback and recovery.

## 📚 Documentation

- [Operations and troubleshooting](docs/OPERATIONS.md) · [Audit and Dashboard security diagram](docs/AUDIT.md#путь-запроса-в-fail2ban-dashboard)
- [Server acceptance](docs/SERVER_TEST.md) · [Changelog](CHANGELOG.md) · [Releases](https://github.com/sheijuro/xpro-deploy/releases)
- [Transport matrix](docs/TRANSPORT_TESTS.md) · [iPhone acceptance](docs/IOS_TROUBLESHOOTING.md)
- [Contributing](CONTRIBUTING.md) · [Roadmap](ROADMAP.md) · [Gallery checklist](docs/screenshots/README.md)

## ❤️ Credits

[3x-ui](https://github.com/MHSanaei/3x-ui) · [Xray-core](https://github.com/XTLS/Xray-core) · [Nginx](https://nginx.org/) · [Fail2ban](https://github.com/fail2ban/fail2ban) · [Certbot](https://certbot.eff.org/) · [Let’s Encrypt](https://letsencrypt.org/) · [Apache ECharts](https://echarts.apache.org/) · [DB-IP Country Lite](https://db-ip.com/db/download/ip-to-country-lite) (CC BY 4.0).

## 📄 License

[GNU General Public License v3.0](LICENSE).

If xpro has been useful, consider [giving the project a star](https://github.com/sheijuro/xpro-deploy).
