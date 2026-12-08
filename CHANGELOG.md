# Changelog

## 0.1.0 — 2026-12-08

- Initial release.
- Linux installer: routes + nftables allow-rule + systemd timer.
- Russian IPv4 subnet list (`data/ru_cidrs.txt`).
- `tools/update-ru-cidrs.sh` to refresh the list.
- CI: shellcheck, syntax check, CIDR validation, installer dry-run.
- Windows support: planned (see `windows/README.md`).
