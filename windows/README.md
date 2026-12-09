# Windows support

Status: **supported** — PowerShell 5.1, Windows 10/11, AmneziaWG (Wintun).

Keeps Russian IPv4 subnets outside the AmneziaWG VPN on Windows: RU traffic goes
directly through the physical gateway, everything else goes through the tunnel.

## Requirements

- Windows 10/11 with Windows PowerShell 5.1 (built in, no extra runtimes);
- AmneziaVPN connected over **AmneziaWG** (the `AmneziaVPN` / Wintun adapter);
- an elevated prompt (Administrator) for install and verify.

OpenVPN / plain WireGuard use different adapters and are not detected.

## Install

```powershell
git clone https://github.com/Dmitriy-Grebenev/amnezia-ru-split.git
cd amnezia-ru-split
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
```

Run it from an **elevated** PowerShell. The installer:

1. copies `AmneziaRuSplit.psm1`, `amnezia-ru-direct.ps1`, the GUI and its
   `.cmd` launcher to `%ProgramFiles%\amnezia-ru-split`;
2. writes the CIDR list, state and log to `%ProgramData%\amnezia-ru-split`;
3. registers the **AmneziaRuSplit** scheduled task (runs as `SYSTEM` at startup);
4. creates an **Amnezia RU Split** shortcut in the Start Menu;
5. applies the split immediately, unless the VPN is currently down (the watcher
   will apply it on the next reconnect).

If `data/ru_cidrs.txt` is missing, the installer downloads the current list.

Preview without changing anything (no Administrator needed):

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -DryRun
```

## Typical workflow

1. Install once (previous section).
2. Open AmneziaVPN and connect to a server.
3. Wait up to 15 seconds. The `AmneziaRuSplit` task adds the routes and WFP
   permits automatically; Russian sites go directly, everything else through
   the tunnel.
4. Nothing else is required every day. The GUI is optional (see below).

Do **not** enable AmneziaVPN's own split-tunneling toggle. The addresses are
written into its settings only so they are visible; Amnezia cannot process
thousands of exclusions and freezes. Enforcement is done by our task.

### Verify

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Verify
Find-NetRoute -RemoteIPAddress 5.255.255.242 | Select-Object -First 1
Find-NetRoute -RemoteIPAddress 1.1.1.1       | Select-Object -First 1
```

With the VPN connected, `5.255.255.242` (ya.ru) must resolve through the
physical interface/gateway, while `1.1.1.1` uses the AmneziaVPN adapter. The
split routes show up in `route print` as `NetMgmt` with metric `24178`.
`-Verify` exits non-zero when the expected routes or WFP filters are missing.

## How it works

1. **Routes.** For every Russian IPv4 subnet the helper adds a route via the
   physical gateway:

   - protocol `NETMGMT` (3), metric `24178` (`0x5E72`, Amnezia's own
     `EXCLUSION_ROUTE_METRIC`) — this keeps Amnezia's `WindowsRouteMonitor`
     from treating the routes as foreign and removing them;
   - more specific than the VPN's `0.0.0.0/1` + `128.0.0.0/1`, so they win.

   Routes are added in one native batch (`CreateIpForwardEntry2`), which takes
   a few seconds for the ~8700 prefixes instead of minutes with cmdlets.

2. **Kill-switch.** Amnezia's Windows kill-switch is implemented with the
   Windows Filtering Platform (WFP), not Windows Firewall, so firewall rules do
   not help. The helper adds terminating `PERMIT` filters at weight `15` for:

   - `ALE_AUTH_CONNECT_V4` (outbound connections);
   - `ALE_AUTH_RECV_ACCEPT_V4` (inbound connections).

   Windows user-mode code cannot create a sublayer heavier than `0xFFE7`
   (`0xFFE8`–`0xFFFF` are reserved for kernel-mode components), while Amnezia's
   driver creates its `Amnezia-SplitTunnel-Sublayer` at `0xFFFF`. A separate
   sublayer would therefore be evaluated after Amnezia's `Block Internet`
   filter and never reached. The helper detects Amnezia's sublayer by name and
   installs its permits **into that sublayer**, where weight `15` wins over
   Amnezia's block filters (weights `0`/`7`). If the kill-switch is off and
   Amnezia's sublayer does not exist, it falls back to its own sublayer
   (`Amnezia RU Split`, weight `0xFFE7`).

   Adjacent CIDRs are merged into ranges first (8698 prefixes → 7433 ranges),
   so one filter covers a whole range instead of one filter per prefix. Filters
   are installed inside WFP transactions in batches. A marker filter (checked in
   the active sublayer) is used to skip rebuilding when nothing changed; when
   Amnezia reconnects and recreates its sublayer, the marker disappears and the
   helper rebuilds automatically. All filters are named `AmneziaRU-Split *`, so
   cleanup can remove them from either sublayer without touching Amnezia's own
   filters.

3. **DNS fallback.** Amnezia's kill-switch may allow only the VPN DNS. If name
   resolution fails but `1.1.1.1` answers, the helper points the physical
   adapter at `1.1.1.1`/`1.0.0.1`, remembers the previous servers in the state
   file and clears the DNS cache. The override is restored when the VPN goes
   down and on uninstall. WFP permits DNS (`:53`) to `1.1.1.1`, `1.0.0.1` and
   the current physical DNS servers.

4. **Watcher.** The scheduled task runs

   ```
   powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden ^
       -File "%ProgramFiles%\amnezia-ru-split\amnezia-ru-direct.ps1" ^
       -Watch -IntervalSeconds 15
   ```

   as `SYSTEM` at startup. Every 15 seconds it re-checks the adapter, routes
   and filters, so a VPN reconnect or DHCP change is handled automatically.
   When the VPN is down it removes the routes, filters and DNS override. The
   task restarts itself up to 3 times if it crashes.

5. **AmneziaVPN's split-tunneling list.** The helper also writes the CIDR list
   into Amnezia's `Conf/ExceptSites` setting (`REG_BINARY`, QSettings
   `@Variant` payload), so the addresses are visible under *Settings → Split
   tunneling*. The built-in toggle is kept **off** on purpose: Amnezia tries to
   install every entry itself and becomes unresponsive with thousands of
   routes. The previous values are backed up to
   `%ProgramData%\amnezia-ru-split\amnezia-settings-backup.json` and restored
   on `-Uninstall` (or by the GUI's "Отключить разделение"). Restart AmneziaVPN
   after the first sync to see the list.

## GUI

After installation open **Amnezia RU Split** from the Start Menu, or run:

```powershell
%ProgramFiles%\amnezia-ru-split\AmneziaRuSplit.GUI.cmd
```

The GUI self-elevates (UAC) and shows a single window with:

- VPN, route and WFP-filter status in the header;
- one toggle button: **Включить разделение** (apply) or **Отключить разделение**
  (remove routes, filters and the DNS override) depending on the current state;
- a live process log with timestamps.

All heavy work runs in a background runspace, so the window stays responsive.
The GUI is only a front end: it calls the same module and the scheduled task
continues to keep the split applied after the window is closed.

Closing the window hides it to the notification area. The tray menu has
**Открыть**, **Включить разделение**, **Отключить разделение** and **Выход**;
double-clicking the tray icon reopens the window. The global hotkey
**Ctrl+Alt+R** toggles the split from any application (if another program
already owns that combination, the GUI logs a warning and the tray menu still
works).

## Helper CLI

The installed helper can also be used directly (elevated):

```powershell
powershell -ExecutionPolicy Bypass -File `
  "$env:ProgramFiles\amnezia-ru-split\amnezia-ru-direct.ps1" [options]
```

| Option | Meaning |
| --- | --- |
| *(none)* | apply once |
| `-Watch` | run the re-apply loop (used by the task) |
| `-Status` | print VPN/physical adapter, route and filter counts, DNS |
| `-Cleanup` | remove routes, WFP filters and the DNS override |
| `-Force` | apply even when the AmneziaWG adapter is not detected |
| `-SkipDns` | do not touch DNS |
| `-SkipFirewall` | routes only, no WFP permits |
| `-IntervalSeconds N` | watcher poll interval (default 15) |
| `-CidrFile` / `-StateFile` / `-LogFile` | override paths |

Logs: `%ProgramData%\amnezia-ru-split\amnezia-ru-direct.log` (rotated at 1 MB).

## Update the subnet list

```powershell
# from the repository, any shell with git bash/WSL:
./tools/update-ru-cidrs.sh
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
```

Re-running the installer is safe: it updates files, refreshes the task and
re-applies the split. The watcher rebuilds the WFP filters automatically when
the CIDR hash changes.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Uninstall
```

This stops and removes the scheduled task, deletes the routes and WFP filters,
restores the DNS servers saved in the state file, and removes the installed
files and logs. Routes added by Amnezia itself or by other tools are untouched.

## Tests

```powershell
# unit tests (no Administrator needed)
powershell -ExecutionPolicy Bypass -File .\windows\tests\Run-Tests.ps1

# plus route + WFP integration using harmless 203.0.113.0/24 traffic
powershell -ExecutionPolicy Bypass -File .\windows\tests\Run-Tests.ps1 -Integration
```

The integration test creates and removes one route and one WFP sublayer; it
needs an elevated prompt.

## Limitations and troubleshooting

- **IPv4 only**, and IP-based (not domain-based), like the Linux version.
- Route/filter re-application is poll-based (15 s). A reconnect is handled at
  the next tick, not instantly.
- The first apply takes roughly 30–60 s (thousands of routes and filters).
  Later runs are cheap and only fix diffs.
- The kill-switch part looks for Amnezia's `Amnezia-SplitTunnel-Sublayer` by
  display name. If a future Amnezia version renames it, the helper falls back to
  its own sublayer and direct traffic may be blocked again — update
  `FindAmneziaSubLayer` in `windows/AmneziaRuSplit.psm1`.
- If `-Verify` reports missing routes while the VPN is connected, check the log
  and the task state:

  ```powershell
  Get-ScheduledTaskInfo -TaskName AmneziaRuSplit
  Get-Content "$env:ProgramData\amnezia-ru-split\amnezia-ru-direct.log" -Tail 50
  ```

- Third-party firewalls/VPN clients that install their own WFP filters may
  interfere; the log will show `FwpmFilterAdd0 failed: 0x...` in that case.
