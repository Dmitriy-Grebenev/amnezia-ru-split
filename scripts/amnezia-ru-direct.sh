#!/bin/bash
# Keep Russian IPv4 subnets outside the AmneziaWG VPN.
#
# Installed as /usr/local/bin/amnezia-ru-direct.sh and run periodically by
# amnezia-ru-direct.timer. Idempotent: exits quickly when everything is done.
#
#   amnezia-ru-direct.sh             apply now
#   amnezia-ru-direct.sh --cleanup   remove our routes / nft rule / marker
#
set -u

STATE_DIR="/run/amnezia-ru-split"
MARKER="$STATE_DIR/applied"

CLEANUP=0
case "${1:-}" in
    --cleanup) CLEANUP=1 ;;
    --apply|"") ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
esac

if [ "$CLEANUP" -eq 1 ]; then
    if command -v nft >/dev/null 2>&1; then
        CHAIN="$(nft list table ip filter 2>/dev/null \
            | sed -n 's/.*chain \(.*allowNets\).*/\1/p' | head -n1)"
        if [ -z "${CHAIN:-}" ] && nft list chain ip filter amnvpn.anchors >/dev/null 2>&1; then
            CHAIN="amnvpn.anchors"
        fi
        if [ -n "${CHAIN:-}" ]; then
            nft -a list chain ip filter "$CHAIN" 2>/dev/null \
                | awk '/ru_direct/ {for (i=1; i<=NF; i++) if ($i=="handle") print $(i+1)}' \
                | while read -r handle; do
                    [ -n "$handle" ] && nft delete rule ip filter "$CHAIN" handle "$handle" 2>/dev/null || true
                done
        fi
        nft delete set ip filter ru_direct 2>/dev/null || true
    fi
    if [ -r /etc/amnezia-ru-cidrs.txt ] && command -v ip >/dev/null 2>&1; then
        awk '{print "route del " $1}' /etc/amnezia-ru-cidrs.txt \
            | ip -force -batch - >/dev/null 2>&1 || true
    fi
    rm -f "$MARKER"
    exit 0
fi

# ---- 1) direct routes for RU subnets ----
# The VPN installs 0.0.0.0/1 + 128.0.0.0/1 via amn0. More specific routes via the
# physical gateway take precedence and keep RU traffic outside the tunnel.
if [ -d /sys/class/net/amn0 ]; then
    read -r GW DEV <<<"$(ip route show default 2>/dev/null | awk '/via/ {print $3, $5; exit}')"
    if [ -n "${GW:-}" ] && [ -n "${DEV:-}" ]; then
        if ! ip route get 103.58.41.1 2>/dev/null | grep -q "via $GW"; then
            if [ -r /etc/amnezia-ru-cidrs.txt ]; then
                awk -v gw="$GW" -v dev="$DEV" \
                    '{print "route replace " $1 " via " gw " dev " dev}' \
                    /etc/amnezia-ru-cidrs.txt | ip -force -batch - >/dev/null 2>&1
            fi
        fi
    fi
fi

# ---- 2) allow those subnets through Amnezia's kill-switch firewall ----
# Amnezia's split tunneling may leave allowNets nearly empty and then blockAll
# rejects direct traffic. Add an nft set + accept rule into the allowNets chain.
if command -v nft >/dev/null 2>&1; then
    CHAIN="$(nft list table ip filter 2>/dev/null \
        | sed -n 's/.*chain \(amnvpn\.110\.allowNets\).*/\1/p' | head -n1)"
    if [ -z "${CHAIN:-}" ]; then
        CHAIN="$(nft list table ip filter 2>/dev/null \
            | sed -n 's/.*chain \(.*allowNets\).*/\1/p' | head -n1)"
    fi
    if [ -z "${CHAIN:-}" ]; then
        if nft list chain ip filter amnvpn.anchors >/dev/null 2>&1; then
            CHAIN=amnvpn.anchors
        fi
    fi
    if [ -n "${CHAIN:-}" ]; then
        if ! nft get element ip filter ru_direct '{ 2.56.24.0/22 }' >/dev/null 2>&1; then
            [ -r /etc/amnezia-ru-direct.nft ] && nft -exist -f /etc/amnezia-ru-direct.nft >/dev/null 2>&1
        fi
        if ! nft list chain ip filter "$CHAIN" 2>/dev/null | grep -q 'ru_direct'; then
            nft insert rule ip filter "$CHAIN" ip daddr @ru_direct accept >/dev/null 2>&1
        fi
    fi
fi

# ---- 3) DNS fallback ----
# Amnezia may fail to configure DNS ("No suitable DNS manager found") when
# systemd-resolved is not running. Its kill-switch then blocks DNS to the LAN
# router / public resolvers and allows only the VPN DNS (1.1.1.1 / 1.0.0.1).
# If DNS is broken and /etc/resolv.conf is a plain file, point it at the VPN DNS.
if [ -d /sys/class/net/amn0 ] && [ -f /etc/resolv.conf ] && [ ! -L /etc/resolv.conf ]; then
    if ! timeout 3 getent hosts example.com >/dev/null 2>&1; then
        if ! grep -q '^nameserver 1\.1\.1\.1' /etc/resolv.conf 2>/dev/null; then
            if [ ! -f /etc/resolv.conf.amnezia-ru-split.bak ]; then
                cp -a /etc/resolv.conf /etc/resolv.conf.amnezia-ru-split.bak 2>/dev/null || true
            fi
            printf 'nameserver 1.1.1.1\nnameserver 1.0.0.1\n' > /etc/resolv.conf
        fi
    fi
fi

if [ -d /sys/class/net/amn0 ]; then
    mkdir -p "$STATE_DIR" 2>/dev/null || true
    date +%s > "$MARKER" 2>/dev/null || true
fi

exit 0
