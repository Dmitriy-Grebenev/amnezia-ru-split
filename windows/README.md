# Windows support (planned)

Status: **not implemented yet**. Contributions welcome.

## Goal

On Windows, AmneziaVPN uses AmneziaWG over WinTun. The task is the same as on
Linux: keep Russian IPv4 subnets outside the VPN, everything else inside.

## Proposed approach

1. A PowerShell script (`windows/install.ps1`), run **as Administrator**.
2. Detect the physical default gateway and interface index, excluding the
   Amnezia/WinTun adapter.
3. Add routes for every CIDR from `../data/ru_cidrs.txt`:

   ```powershell
   New-NetRoute -DestinationPrefix $cidr -NextHop $gateway -InterfaceIndex $ifIndex
   ```

   Routes must be more specific than the VPN routes (`0.0.0.0/1`,
   `128.0.0.0/1`).
4. Re-apply after VPN reconnect / reboot, e.g. via a Scheduled Task or a
   service that watches the VPN adapter.
5. Amnezia's kill-switch may block direct traffic on Windows as well. Options:
   - disable the kill-switch, or
   - add firewall allow rules for the RU subnets
     (`New-NetFirewallRule -Direction Outbound -RemoteAddress ... -Action Allow`).

## Notes

- Share the IPv4 list with Linux (`../data/ru_cidrs.txt`).
- Do not ship untested code. Test on a real Windows machine with AmneziaWG and
  a US/EU server; verify that `route print` shows RU subnets via the physical
  gateway and that `.ru` sites work while other sites use the VPN.
- Android is a separate task (VpnService + per-app/IP routing).
