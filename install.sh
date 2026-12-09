#!/usr/bin/env bash
#
# amnezia-ru-split — Linux installer
#
# Russian IPv4 subnets bypass the AmneziaWG VPN (direct via the physical
# gateway); everything else goes through the VPN.
#
# Workaround for the Amnezia Linux bug:
#   "No default gateway available, skipping exclusion route"
# which leaves the kill-switch blocking direct traffic.
#
# Usage:
#   sudo ./install.sh              # install / update
#   sudo ./install.sh --uninstall  # remove
#   ./install.sh --dry-run         # show what would be done (no root needed)
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIST_SRC="$SCRIPT_DIR/data/ru_cidrs.txt"
HELPER_SRC="$SCRIPT_DIR/scripts/amnezia-ru-direct.sh"
GUI_SRC="$SCRIPT_DIR/scripts/amnezia-ru-split-gui.py"
SERVICE_SRC="$SCRIPT_DIR/systemd/amnezia-ru-direct.service"
TIMER_SRC="$SCRIPT_DIR/systemd/amnezia-ru-direct.timer"

LIST_DST="/etc/amnezia-ru-cidrs.txt"
NFT_DST="/etc/amnezia-ru-direct.nft"
BIN_DST="/usr/local/bin/amnezia-ru-direct.sh"
GUI_DST="/usr/local/bin/amnezia-ru-split-gui"
DESKTOP_DST="/usr/share/applications/amnezia-ru-split.desktop"
UNIT_DIR="/etc/systemd/system"
SERVICE="$UNIT_DIR/amnezia-ru-direct.service"
TIMER="$UNIT_DIR/amnezia-ru-direct.timer"
URL="https://raw.githubusercontent.com/ipverse/rir-ip/master/country/ru/ipv4-aggregated.txt"

DRY_RUN=0
UNINSTALL=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --uninstall|-u) UNINSTALL=1 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

if [ "$UNINSTALL" -eq 1 ]; then
    [ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo $0 --uninstall" >&2; exit 1; }
    systemctl disable --now amnezia-ru-direct.timer 2>/dev/null || true
    systemctl stop amnezia-ru-direct.service 2>/dev/null || true
    rm -f "$SERVICE" "$TIMER" "$BIN_DST" "$LIST_DST" "$NFT_DST" "$GUI_DST" "$DESKTOP_DST"
    rm -rf /run/amnezia-ru-split
    systemctl daemon-reload 2>/dev/null || true
    echo "Removed. Kernel routes already added will disappear after reconnect/reboot."
    exit 0
fi

if [ "$DRY_RUN" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
    echo "Run as root: sudo $0" >&2
    exit 1
fi

# ---- subnet list ----
TMP_LIST=""
if [ -s "$LIST_SRC" ]; then
    SRC="$LIST_SRC"
else
    echo "data/ru_cidrs.txt not found, downloading..."
    TMP_LIST="$(mktemp)"
    curl -fsSL "$URL" | grep -vE '^[[:space:]]*#|^[[:space:]]*$' | grep -E '^[0-9]' > "$TMP_LIST"
    [ -s "$TMP_LIST" ] || { echo "Failed to download the CIDR list." >&2; rm -f "$TMP_LIST"; exit 1; }
    SRC="$TMP_LIST"
fi
COUNT="$(wc -l < "$SRC")"

if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] CIDRs: $COUNT"
    echo "[dry-run] would install: $LIST_DST"
    echo "[dry-run] would generate: $NFT_DST"
    echo "[dry-run] would install: $BIN_DST"
    echo "[dry-run] would install: $GUI_DST"
    echo "[dry-run] would install: $DESKTOP_DST"
    echo "[dry-run] would install: $SERVICE"
    echo "[dry-run] would install: $TIMER"
    if [ -n "$TMP_LIST" ]; then rm -f "$TMP_LIST"; fi
    exit 0
fi

command -v systemctl >/dev/null 2>&1 || { echo "systemd is required." >&2; exit 1; }
command -v nft >/dev/null 2>&1 || { echo "nftables (nft) is required." >&2; exit 1; }
[ -f "$HELPER_SRC" ] || { echo "Missing $HELPER_SRC" >&2; exit 1; }
[ -f "$SERVICE_SRC" ] || { echo "Missing $SERVICE_SRC" >&2; exit 1; }
[ -f "$TIMER_SRC" ] || { echo "Missing $TIMER_SRC" >&2; exit 1; }

install -m 0644 "$SRC" "$LIST_DST"
if [ -n "$TMP_LIST" ]; then rm -f "$TMP_LIST"; fi

# nft set file: one `add element` with all CIDRs
awk 'BEGIN{printf "add set ip filter ru_direct { type ipv4_addr; flags interval; auto-merge; }\nadd element ip filter ru_direct { "}
     {printf "%s%s", (NR>1?", ":""), $1}
     END{print " }"}' "$LIST_DST" > "$NFT_DST"
chmod 0644 "$NFT_DST"

install -m 0755 "$HELPER_SRC" "$BIN_DST"
install -m 0644 "$SERVICE_SRC" "$SERVICE"
install -m 0644 "$TIMER_SRC" "$TIMER"

if [ -f "$GUI_SRC" ]; then
    install -m 0755 "$GUI_SRC" "$GUI_DST"
    mkdir -p "$(dirname "$DESKTOP_DST")"
    cat > "$DESKTOP_DST" <<'EOF'
[Desktop Entry]
Type=Application
Name=Amnezia RU Split
Comment=Russian IPv4 subnets bypass the AmneziaWG VPN
Exec=/usr/local/bin/amnezia-ru-split-gui
Icon=network-vpn
Terminal=false
Categories=Network;Utility;
StartupNotify=true
EOF
    chmod 0644 "$DESKTOP_DST"
fi

systemctl daemon-reload
systemctl enable --now amnezia-ru-direct.timer >/dev/null 2>&1
systemctl start amnezia-ru-direct.service 2>/dev/null || true

echo "Installed $COUNT Russian IPv4 CIDRs."
echo "timer: $(systemctl is-active amnezia-ru-direct.timer) / $(systemctl is-enabled amnezia-ru-direct.timer)"
echo "verify: ip route get 5.255.255.242   # should go via the physical gateway, not amn0"
if [ -f "$GUI_SRC" ]; then
    echo "gui:    amnezia-ru-split-gui   (also in the application menu)"
    if ! python3 -c 'import tkinter' >/dev/null 2>&1; then
        echo "note:   the GUI needs tkinter. Arch/Manjaro: sudo pacman -S tk; Debian/Ubuntu: sudo apt install python3-tk"
    fi
    command -v pkexec >/dev/null 2>&1 || echo "note:   pkexec (polkit) is needed to run the GUI actions as root"
fi
