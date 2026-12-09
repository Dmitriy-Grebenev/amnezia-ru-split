# amnezia-ru-split

[![CI](https://github.com/Dmitriy-Grebenev/amnezia-ru-split/actions/workflows/ci.yml/badge.svg)](https://github.com/Dmitriy-Grebenev/amnezia-ru-split/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**Russian IPv4 subnets bypass your AmneziaWG VPN on Linux and Windows —
everything else goes through the VPN.** No more routing Russian sites through a
foreign server.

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
| Windows 10/11 (PowerShell 5.1 + WFP + AmneziaWG) | ✅ — see [`windows/README.md`](windows/README.md) |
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

On Windows the same idea is implemented differently: routes are added with
Amnezia's exclusion metric (`24178` / `0x5E72`, protocol `NetMgmt`), the
kill-switch is bypassed with permits in a dedicated high-weight WFP sublayer
(Windows Firewall rules are not enough), DNS is switched to
`1.1.1.1`/`1.0.0.1` only when it is broken, and a `SYSTEM` scheduled task
re-applies everything every 15 seconds. See [`windows/README.md`](windows/README.md)
for details.

## Requirements

- Linux with **systemd** and **nftables**, or Windows 10/11 with Windows
  PowerShell 5.1;
- AmneziaVPN connected over **AmneziaWG** (interface `amn0` on Linux, the
  `AmneziaVPN`/Wintun adapter on Windows);
- Administrator / root.

OpenVPN / plain WireGuard use different interface names and adapters and are
not detected by this installer as-is.

## Install

```bash
git clone https://github.com/Dmitriy-Grebenev/amnezia-ru-split.git
cd amnezia-ru-split
sudo ./install.sh
```

If `data/ru_cidrs.txt` is missing, the installer downloads the current list.

### Windows

In an **elevated** PowerShell:

```powershell
git clone https://github.com/Dmitriy-Grebenev/amnezia-ru-split.git
cd amnezia-ru-split
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
```

The installer copies the scripts to Program Files, stores the list and state in
ProgramData, registers the `AmneziaRuSplit` scheduled task (SYSTEM, at startup),
copies the GUI and creates a Start Menu shortcut.

## Typical usage

For an end user it is four steps, and only the first two are needed every time:

1. Install the project once (see above).
2. Open AmneziaVPN and connect to a server.
3. Wait about 15 seconds — the background task adds the routes and WFP permits
   automatically. Russian sites now go directly, everything else through VPN.
4. Nothing else is required. The GUI (below) is optional: it shows the current
   state and can toggle the split manually.

Do **not** enable AmneziaVPN's own split-tunneling toggle: the addresses are
listed there for visibility, but Amnezia cannot apply thousands of exclusions
without freezing. Our task enforces them instead.

### Windows GUI

Open **Amnezia RU Split** from the Start Menu (or run
`%ProgramFiles%\amnezia-ru-split\AmneziaRuSplit.GUI.cmd`). The window shows the
current VPN, route and WFP-filter status and has a single toggle button:

- **Включить разделение** — apply the routes, WFP permits and DNS fallback;
- **Отключить разделение** — remove everything the tool added.

The GUI asks for Administrator (UAC) on start, runs all work in the background
and streams progress into the log pane. Closing the window hides it to the
notification area; the tray menu can reopen it, enable or disable the split,
and exit. **Ctrl+Alt+R** toggles from any application.

The same installer also copies the CIDR list into AmneziaVPN's split-tunneling
settings, so the addresses are **visible** in Amnezia under *Settings → Split
tunneling*. Amnezia's own toggle is deliberately left **off** (it cannot handle
thousands of exclusions without freezing); routing and the kill-switch bypass
are done by our task. Previous Amnezia settings are backed up and restored on
uninstall.

### Linux GUI

`sudo ./install.sh` also installs `amnezia-ru-split-gui` to `/usr/local/bin`
and adds **Amnezia RU Split** to the application menu. It is a small Tkinter
window with one toggle button and a live log; privileged actions are executed
through `pkexec`.

```bash
amnezia-ru-split-gui
```

GUI dependencies: `python3` with `tkinter` (`sudo pacman -S tk` on
Arch/Manjaro, `sudo apt install python3-tk` on Debian/Ubuntu) and Polkit
(`pkexec`). The systemd timer works without the GUI.

For a global keyboard shortcut, bind your desktop's custom shortcut to:

```bash
amnezia-ru-split-gui --toggle
```

`amnezia-ru-split-gui --status` prints the current state without opening a
window.

### Verify

```bash
ip route get 5.255.255.242   # ya.ru  -> via <gateway> (direct), not amn0
ip route get 1.1.1.1         #        -> dev amn0 (through VPN)
curl -s ifconfig.me          # VPN exit IP
```

On Windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Verify
Find-NetRoute -RemoteIPAddress 5.255.255.242 | Select-Object -First 1
Find-NetRoute -RemoteIPAddress 1.1.1.1       | Select-Object -First 1
```

## Update the subnet list

```bash
./tools/update-ru-cidrs.sh
sudo ./install.sh
```

On Windows, run the same tools from git bash/WSL and re-run
`windows\install.ps1`.

## Uninstall

```bash
sudo ./install.sh --uninstall
```

Kernel routes already added disappear after a reconnect/reboot.

On Windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Uninstall
```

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
  `scripts/amnezia-ru-direct.sh`. On Windows the kill-switch is bypassed by
  installing permit filters into Amnezia's own WFP sublayer; if a future Amnezia
  version renames it, update `FindAmneziaSubLayer` in
  `windows/AmneziaRuSplit.psm1`.
- If Amnezia cannot configure DNS (e.g. `systemd-resolved` is not running), the
  Linux helper may rewrite `/etc/resolv.conf` to `1.1.1.1`/`1.0.0.1`. A backup
  is kept. The Windows helper changes the physical adapter's DNS servers and
  restores them on uninstall.
- The subnet list covers **IPv4** only.

## Contributing

Issues and PRs are welcome. Android support is the next milestone.

## License

MIT — see [LICENSE](LICENSE).
