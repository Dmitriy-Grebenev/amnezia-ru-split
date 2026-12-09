# Changelog

## 0.2.0 — 2026-12-09

- Windows support. `windows/install.ps1` installs a PowerShell module, a helper
  and the `AmneziaRuSplit` scheduled task (SYSTEM, at startup).
- Windows routes use Amnezia's exclusion metric (`24178` / `0x5E72`, protocol
  `NetMgmt`) so Amnezia's route monitor leaves them alone.
- Windows kill-switch bypass through a dedicated WFP sublayer (weight `0xFFFF`,
  terminating permits at weight `15`) for ALE connect and receive/accept layers.
- CIDRs are merged into ranges and installed in WFP transactions.
- DNS fallback for Windows: point the physical adapter at `1.1.1.1`/`1.0.0.1`
  when resolution is broken; restore the original servers on uninstall.
- `windows/tests/Run-Tests.ps1`: unit tests plus opt-in route/WFP integration
  tests using `203.0.113.0/24`.
- CI: PowerShell parser check and Windows unit tests.

## 0.1.0 — 2026-12-08

- Initial release.
- Linux installer: routes + nftables allow-rule + systemd timer.
- Russian IPv4 subnet list (`data/ru_cidrs.txt`).
- `tools/update-ru-cidrs.sh` to refresh the list.
- CI: shellcheck, syntax check, CIDR validation, installer dry-run.
- Windows support: planned (see `windows/README.md`).
