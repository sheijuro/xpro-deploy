# 🚀 xpro — Secure VPN Deploy

**Your server. Your infrastructure. Your rules.**

[Русский](README.md) · **English**

[![xpro v1.7.2](https://img.shields.io/badge/xpro-v1.7.2-238636?style=flat-square&logo=github)](https://github.com/sheijuro/xpro-deploy/releases/tag/v1.7.2)
[![Debian 12 / 13](https://img.shields.io/badge/Debian-12%20%7C%2013-A81D33?style=flat-square&logo=debian)](https://www.debian.org/releases/)
[![Ubuntu LTS](https://img.shields.io/badge/Ubuntu-LTS-E95420?style=flat-square&logo=ubuntu&logoColor=white)](https://ubuntu.com/server)
[![3x-ui v3.13.0](https://img.shields.io/badge/3x--ui-v3.13.0-0969DA?style=flat-square)](https://github.com/MHSanaei/3x-ui/releases/tag/v3.13.0)
[![Xray-core v26.12.22](https://img.shields.io/badge/Xray--core-v26.12.22-7253B6?style=flat-square)](https://github.com/XTLS/Xray-core/releases/tag/v26.12.22)
[![GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-475569?style=flat-square)](LICENSE)

**xpro** deploys 3x-ui and Xray behind Nginx on Debian and Ubuntu. From one SSH menu you can add a connection, give a client a subscription, restrict panel access and check server health.

## ⚡ Quick start

> [!IMPORTANT]
> Use a dedicated VPS with working IPv4 SSH. Installation changes network settings and **disables IPv6 on the host**. Prepare your [domains and ports](#requirements) and take a VPS snapshot.

**Choose one installation command.** Omit `sudo` if you are already logged in as `root`.

**Latest published release · recommended**

```bash
wget -4 -O xpro.sh https://github.com/sheijuro/xpro-deploy/releases/latest/download/xpro.sh && bash -n xpro.sh && sudo bash xpro.sh
```

**Current repository version · Main**

```bash
wget -4 -O xpro.sh https://raw.githubusercontent.com/sheijuro/xpro-deploy/main/xpro.sh && bash -n xpro.sh && sudo bash xpro.sh
```

Review the script before running it. `bash -n` only checks syntax. Both commands overwrite the local `xpro.sh` file.

<details>
<summary>Preview, curl and a specific release</summary>

To inspect the script first, download it separately. Press `q` to leave the viewer.

```bash
curl -4fsSL https://github.com/sheijuro/xpro-deploy/releases/latest/download/xpro.sh -o xpro.sh && less xpro.sh
```

For **v1.7.2**, use this download instead

```bash
wget -4 -O xpro.sh https://github.com/sheijuro/xpro-deploy/releases/download/v1.7.2/xpro.sh && less xpro.sh
```

After a successful download and review, run

```bash
bash -n xpro.sh && sudo bash xpro.sh
```

</details>

**On a fresh VPS**, choose your language, then **[1] 🚀 Install 3x-ui from scratch (Nginx, SSL, UFW, DB)**. Follow the prompts and save the generated passwords. After installation, reopen the menu with

```bash
xpro
```

## ✨ Highlights

- 🚀 **Guided setup.** Choose domains and connection types. xpro installs dependencies, configures the panel and creates Nginx routes.
- 🌐 **One entry point on TCP 443.** VPN, panel, subscriptions and decoy sites share a port. Nginx routes requests by hostname and path.
- 👥 **Connections and clients.** Add and edit connections, manage users and retrieve subscription links from the terminal.
- 🔐 **Certificates and sites.** Issue Let’s Encrypt certificates with automatic renewal through Certbot and choose decoy sites for your domains.
- 🛡️ **Access and bans.** Restrict panel access with GeoIP and an allowlist, and track Fail2ban bans.
- 🩺 **Diagnostics and recovery.** Check service health and Xray memory history. Before panel changes, xpro creates a WAL-aware SQLite backup.

## 🔌 Supported protocols

| Protocol | Transport | Security | Route |
|---|---|---|---|
| VLESS, Trojan | TCP, gRPC, XHTTP | REALITY | Dedicated SNI → Xray |
| VLESS, Trojan | TCP | TLS | Dedicated domain and certificate → Xray |
| VLESS, Trojan, Shadowsocks 2022 | WebSocket, gRPC, XHTTP | TLS | Main domain → Nginx → Xray |

> [!TIP]
> REALITY requires a client that supports **X25519MLKEM768**. Upgrade incompatible clients and refresh the subscription after changing transport.

## 🛡️ Security

- **UFW** keeps existing rules. xpro checks SSH ports before enabling the firewall. Check rule order and the provider firewall as well.
- **Fail2ban** protects SSH and HTTP on port 80. The xpro jails exclude VPN traffic on 443.
- **Nginx** passes the client address via PROXY protocol. The panel and subscription service listen on loopback. Dashboard and its API use separate Unix sockets.
- **SHA-256** checks cover the 3x-ui archive and ECharts library. Panel installation also checks archive size, architecture and binary versions.

## 🌍 GeoIP and whitelist

**[3] Server settings → [11] GeoIP and whitelist**

| Mode | Who can reach the panel and Dashboard |
|---|---|
| **[1] GeoIP + Whitelist** | Selected countries, trusted networks, localhost and the server’s own addresses. |
| **[2] Standard** | Any IP. Authentication is still required. |
| **[3] Whitelist only** | Only explicitly listed IPv4 addresses and CIDR networks. |
| **[4] Local only** | Only through an [SSH tunnel](docs/OPERATIONS.md) to the local Unix socket. |

**Management** · [5] Add IP · [6] Remove IP · [7] Update GeoIP database · [0] Back

Enter one or more countries, for example `RU, KZ`. Older installations without a list default to `RU`. Keep a second SSH session open until you verify browser access.

**These restrictions do not apply to VPN traffic or subscriptions.** The admin allowlist and Fail2ban exclusions are independent.

## 📊 Fail2ban Dashboard

**[3] → [10]** · A dark OLED interface with a RU/EN switch and separate login. Charts show ban history over 24 hours, 7 days or 30 days and the breakdown by jail. Search active bans by IP and confirm an unban.

## 🩺 Xray diagnostics

**[4] Service status** shows the state of Nginx, 3x-ui and Fail2ban. Open **[4] → [2]** to inspect Xray memory usage and network sockets, record samples in the terminal, review history and export an anonymized JSON snapshot.

## 🏗️ Architecture

```mermaid
flowchart TD
    C["Client"] -->|TCP 443| S{"Nginx Stream · SNI"}
    S -->|REALITY / TCP TLS| X["Xray"]
    S -->|PROXY protocol| H["Nginx HTTPS · 7443"]
    H -->|WebSocket / gRPC / XHTTP| X
    H --> P["3x-ui panel"]
    H --> U["Subscriptions and JSON"]
    H -->|Unix socket| D["Fail2ban Dashboard"]
    H --> W["Decoy sites"]
    X -.->|REALITY target| T["Nginx HTTPS · 9443"]
    T --> W
    classDef router fill:#143353,stroke:#539bf5,color:#fff
    classDef service fill:#124637,stroke:#3fb950,color:#fff
    class S,H,T router
    class X,P,U,D,W service
```

<a id="requirements"></a>

## 🖥️ System requirements

| OS | Supported versions |
|---|---|
| Debian | 12 · 13 |
| Ubuntu LTS | 22.04 · 24.04 · 26.04 |

- **Server** — dedicated VPS with systemd, public IPv4, interactive SSH and root access. xpro uses SQLite. Installation disables IPv6 across the host.
- **DNS** — main and fallback domains with A records pointing to the server IPv4 address. Prepare additional names for dedicated SNI routes.
- **Ports** — keep SSH accessible, reserve TCP 443 for Nginx and allow inbound TCP 80 during HTTP-01 certificate issuance and renewal.

## 🔄 Updates

**xpro** · Open **[5] → [1]** and choose a source for this check.

- **[1] Latest Release** · press Enter for the latest stable release. The asset size and SHA-256 digest are verified.
- **[2] Main** · current code from the main branch. The file size and Git blob ID are verified.

Before replacing the command, xpro checks Bash syntax and shows the SHA-256 digest. A different file with the same version can overwrite local fixes. The previous command is saved as `/usr/local/bin/xpro.bak`.

If the installed version is newer than the published release, choose **Latest Release** and type `yes` to switch to stable. Incompatible state or backup failure cancels the replacement. The terminal shows the backup path under `/root/xpro-downgrade.*`. The panel version stays unchanged.

**3x-ui and Xray** · **[5] → [3]** installs **3x-ui v3.13.0 + Xray-core v26.12.22**. Plan for VPN downtime during the panel update.

> [!WARNING]
> A clean reinstall deletes the existing database, including clients and connections. Before updating, take a VPS snapshot and [back up SQLite](docs/OPERATIONS.md).

## 🧪 Testing

**v1.7.2** · Menu and update checks completed. [Results and limitations](docs/SERVER_TEST.md)

| v1.7.1 check | Result |
|---|---|
| Python unittest · Debian 12 | **21/21** |
| Xray `run -test` | **17/17** configurations |
| Component checks in QEMU | **5/5** Debian and Ubuntu environments |

Xray configuration checks do not establish client VPN sessions. Coverage varies by OS. See the [test matrix](docs/SERVER_TEST.md) for details.

## 📚 Documentation

- [Operations and recovery](docs/OPERATIONS.md) · [Audit](docs/AUDIT.md) · [Server tests](docs/SERVER_TEST.md)
- [Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md)

## ❤️ Built with

[3x-ui](https://github.com/MHSanaei/3x-ui) · [Xray-core](https://github.com/XTLS/Xray-core) · [Nginx](https://nginx.org/) · [SQLite](https://sqlite.org/) · [Fail2ban](https://github.com/fail2ban/fail2ban) · [Certbot](https://certbot.eff.org/) · [Let’s Encrypt](https://letsencrypt.org/) · [Apache ECharts](https://echarts.apache.org/) · [DB-IP Country Lite](https://db-ip.com/db/download/ip-to-country-lite) (CC BY 4.0)

## 📄 License

[GNU General Public License v3.0](LICENSE)

If xpro has been useful, [give the project a star on GitHub ⭐](https://github.com/sheijuro/xpro-deploy).
