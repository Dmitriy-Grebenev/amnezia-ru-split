# amnezia-ru-split

[![CI](https://github.com/Dmitriy-Grebenev/amnezia-ru-split/actions/workflows/ci.yml/badge.svg)](https://github.com/Dmitriy-Grebenev/amnezia-ru-split/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**Russian IPv4 subnets bypass your AmneziaWG VPN on Linux — everything else
goes through the VPN.** No more routing Russian sites through a foreign server.

[Русская версия](README.ru.md)

## Why

AmneziaVPN's built-in site split-tunneling on Linux can fail with:

```
LinuxRouteMonitor : No default gateway available, skipping exclusion route
```

After that, its kill-switch (`blockAll`) blocks direct traffic, so excluded
sites stay unreachable. This project applies the exclusions itself:

- adds more-specific routes for Russian subnets via the physical gateway;
- allows those subnets through Amnezia's kill-switch firewall;
- keeps everything applied with a small systemd timer (idempotent).

It does **not** touch your Amnezia config or VPN keys.

## Supported platforms

| Platform | Status |
| --- | --- |
| Linux (systemd + nftables + AmneziaWG, interface `amn0`) | ✅ |
| Windows (AmneziaWG) | 🚧 planned — see [`windows/README.md`](windows/README.md) |
| Android | ⏳ later |

## How it works

1. `ip route replace <cidr> via <physical-gateway>` for every Russian IPv4
   subnet. These routes are more specific than the VPN's `0.0.0.0/1` /
   `128.0.0.0/1`, so RU traffic leaves directly.
2. An nftables set `ru_direct` and an `accept` rule in Amnezia's `*allowNets`
   chain, so the kill-switch does not drop direct traffic.
3. `amnezia-ru-direct.timer` runs the helper every 15 seconds and re-applies
   both after a reconnect or reboot. It exits immediately when all is in place.
4. If Amnezia's DNS manager is unavailable and DNS is broken (its kill-switch
   allows only the VPN DNS), the helper points `/etc/resolv.conf` at
   `1.1.1.1`/`1.0.0.1`. A backup is kept as
   `/etc/resolv.conf.amnezia-ru-split.bak`.

## Requirements

- Linux with **systemd** and **nftables**;
- AmneziaVPN connected over **AmneziaWG** (interface `amn0`);
- root (`sudo`).

OpenVPN / plain WireGuard use a different interface name and are not supported
by this installer as-is.

## Install

```bash
git clone https://github.com/Dmitriy-Grebenev/amnezia-ru-split.git
cd amnezia-ru-split
sudo ./install.sh
```

If `data/ru_cidrs.txt` is missing, the installer downloads the current list.

### Verify

```bash
ip route get 5.255.255.242   # ya.ru  -> via <gateway> (direct), not amn0
ip route get 1.1.1.1         #        -> dev amn0 (through VPN)
curl -s ifconfig.me          # VPN exit IP
```

## Update the subnet list

```bash
./tools/update-ru-cidrs.sh
sudo ./install.sh
```

## Uninstall

```bash
sudo ./install.sh --uninstall
```

Kernel routes already added disappear after a reconnect/reboot.

## Limitations

- **Client-side by design.** In WireGuard/AmneziaWG the client decides routing
  via `AllowedIPs`; a VPN server cannot force a client to bypass the tunnel.
  Install this on every device you want split on.
- **IP-based, not domain-based.** `.ru`/`.рф` sites hosted in Russia go direct;
  a `.ru` site behind a foreign CDN goes through the VPN; a foreign site hosted
  in Russia goes direct. This is how Amnezia's own site split works too.
- The firewall part looks for an `*allowNets` chain in the `ip filter` table.
  If a future Amnezia version renames it, routes keep working but direct traffic
  may be blocked again — update the chain pattern in
  `scripts/amnezia-ru-direct.sh`.
- If Amnezia cannot configure DNS (e.g. `systemd-resolved` is not running), the
  helper may rewrite `/etc/resolv.conf` to `1.1.1.1`/`1.0.0.1`. A backup is kept.
- The subnet list covers **IPv4** only.

## Contributing

Issues and PRs are welcome. Windows support is the next milestone — see
[`windows/README.md`](windows/README.md).

## License

MIT — see [LICENSE](LICENSE).
