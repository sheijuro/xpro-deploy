# Xpro 1.7.1 · Reliability Update

[Русский](README.md) · **English**

![Xpro](https://img.shields.io/badge/Xpro-1.7.1-2563eb) ![3x-ui](https://img.shields.io/badge/3x--ui-3.13.0-0d766e) ![Xray](https://img.shields.io/badge/Xray-26.12.22-334155) [![GPL](https://img.shields.io/badge/license-GPL--3.0-555)](LICENSE)

Xpro installs and maintains 3x-ui, Xray and Nginx through a bilingual Bash menu. Use the CLI to manage connections, users, certificates, admin access and service diagnostics.

## Requirements

- Dedicated VPS running Debian 12/13 or Ubuntu 22.04/24.04/26.04, systemd, root and interactive IPv4 SSH. Installation disables host IPv6. Prepare a VPS snapshot and provider console access first.
- Main and fallback domains with A records pointing to the VPS. Additional SNI routes need their own names. Allow inbound TCP 443 and TCP 80 during HTTP-01. Check UFW rule order and the upstream firewall.
- SQLite is required. PostgreSQL installations and management of remote nodes through Xpro are unsupported.

## Install and update

Download the file from the intended revision of the [repository](https://github.com/sheijuro/xpro-deploy). Review its version and contents before use. For manual installation run the local file.

```bash
grep '^XPRO_VERSION=' ./xpro.sh
bash -n ./xpro.sh && sudo bash ./xpro.sh
sudo xpro
```

On a fresh VPS select [1]. On an existing installation run the file and confirm replacement if a same-version copy differs. Compare with `sudo cmp ./xpro.sh /usr/local/bin/xpro`. A clean reinstall removes the database.

[5] → [1] checks main, which may differ from the local file. [5] → [3] installs the pinned [3x-ui v3.13.0](https://github.com/MHSanaei/3x-ui/releases/tag/v3.13.0) and [Xray-core v26.12.22](https://github.com/XTLS/Xray-core/releases/tag/v26.12.22) pair. Size, SHA-256, archive structure, architecture and versions are checked. Schedule VPN downtime.

## Routing

Nginx stream reads SNI on TCP 443 and passes the client address via PROXY protocol. Dedicated SNI routes go to Xray. For the main domain Nginx terminates TLS and separates panel, subscriptions, Dashboard and transport paths. Other requests reach the decoy site.

| Protocol | Transport | Security |
|---|---|---|
| VLESS, Trojan | TCP, gRPC, XHTTP | REALITY · Xray |
| VLESS, Trojan | TCP | TLS · Xray |
| VLESS, Trojan, Shadowsocks 2022 | WebSocket, gRPC, XHTTP | TLS · Nginx |

Update REALITY clients that lack X25519MLKEM768. Refresh subscriptions after transport changes. The panel generates Trojan and Shadowsocks JSON and migrates multiplex and XHTTP settings. With custom Hosts, verify public address, SNI, port 443 and ALPN.

## Access and Fail2ban

[3] → [11] restricts the panel and Dashboard. Standard removes the IP filter. GeoIP allows selected countries (e.g. `RU, KZ`) and trusted addresses. Legacy settings default to RU. Whitelist only accepts explicit IPv4 addresses and CIDRs. Local only requires an [SSH tunnel](docs/OPERATIONS.md). Keep a second session open. SSH and browser addresses can differ. Subscription and VPN routes remain separate.

The admin list does not change Fail2ban exclusions. [3] → [10] manages Dashboard. It has a separate login, expiring sessions, charts, ban lists and unban controls. Save newly displayed terminal passwords in a password manager.

## Backups and diagnostics

Snapshot the server before updates. Use SQLite .backup to include the WAL and check `PRAGMA integrity_check`. The most recent retained copy may be at `/root/.xpro-rollback/last.sqlite`. Stop x-ui before restoring and match the database to the panel version, configuration and certificates.

- Lock busy — inspect `sudo lslocks`. Do not unlink the lock.
- Access failure — check DNS, SNI, access mode, `sudo nginx -t` and [4] Service status.
- Download failure — check connectivity, GitHub availability and disk space. Keep SHA-256 checks enabled.

[Operations](docs/OPERATIONS.md) · [Tests](docs/SERVER_TEST.md) · [Audit](docs/AUDIT.md) · [Changes](CHANGELOG.md) · [Security](SECURITY.md)

[sheijuro/xpro-deploy](https://github.com/sheijuro/xpro-deploy) · [GPL-3.0](LICENSE) · [DB-IP Country Lite](https://db-ip.com/db/download/ip-to-country-lite) (CC BY 4.0) · [Apache ECharts](https://echarts.apache.org/)
