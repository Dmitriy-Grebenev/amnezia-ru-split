# Changelog

## 0.2.0 — 2026-12-09

- Windows support. `windows/install.ps1` installs a PowerShell module, a helper
  and the `AmneziaRuSplit` scheduled task (SYSTEM, at startup).
- Windows routes use Amnezia's exclusion metric (`24178` / `0x5E72`, protocol
  `NetMgmt`) so Amnezia's route monitor leaves them alone.
- Windows kill-switch bypass through a dedicated WFP sublayer (weight `0xFFFF`,
  terminating permits at weight `15`) for ALE connect and receive/accept layers.
- Windows kill-switch permits are installed into Amnezia's own
  `Amnezia-SplitTunnel-Sublayer`: user-mode sublayers are capped at `0xFFE7`,
  so a separate sublayer would always lose to Amnezia's `0xFFFF` kill-switch.
  The helper falls back to its own sublayer when Amnezia's is absent.
- CIDRs are merged into ranges and installed in WFP transactions.
- DNS fallback for Windows: point the physical adapter at `1.1.1.1`/`1.0.0.1`
  when resolution is broken; restore the original servers on uninstall.
- `windows/tests/Run-Tests.ps1`: unit tests plus opt-in route/WFP integration
  tests using `203.0.113.0/24`.
- Windows watcher performance: native route-table snapshots, a cached CIDR list
  and a CIM-free fast path (no `Get-NetIPConfiguration` on every tick).
- Windows GUI: one window, a single apply/cleanup toggle button, live progress
  log, background execution and a Start Menu shortcut. Closing the window hides
  it to the notification area; the tray menu and the global `Ctrl+Alt+R` hotkey
  toggle the split.
- Windows: the CIDR list is written into AmneziaVPN's split-tunneling settings
  (visible in its UI) while Amnezia's own toggle is kept off, because applying
  thousands of entries there freezes the client. Previous settings are backed up
  and restored on uninstall.
- Linux GUI: `amnezia-ru-split-gui` (Tkinter, one toggle button and live log)
  installed with a desktop entry; privileged actions use `pkexec`. Supports
  `--toggle`/`--status` for desktop keyboard shortcuts.
- Linux helper: `--cleanup` mode and an applied marker used by the GUI.
- CI: PowerShell parser check and Windows unit tests.

## 0.1.0 — 2026-12-08

- Initial release.
- Linux installer: routes + nftables allow-rule + systemd timer.
- Russian IPv4 subnet list (`data/ru_cidrs.txt`).
- `tools/update-ru-cidrs.sh` to refresh the list.
- CI: shellcheck, syntax check, CIDR validation, installer dry-run.
- Windows support: planned (see `windows/README.md`).
