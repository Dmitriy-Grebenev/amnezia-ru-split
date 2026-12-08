#!/usr/bin/env bash
# Refresh data/ru_cidrs.txt from the ipverse RIR aggregation.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$DIR/data/ru_cidrs.txt"
URL="https://raw.githubusercontent.com/ipverse/rir-ip/master/country/ru/ipv4-aggregated.txt"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

curl -fsSL "$URL" \
    | grep -vE '^[[:space:]]*#|^[[:space:]]*$' \
    | grep -E '^[0-9]' > "$tmp"

count="$(wc -l < "$tmp")"
if [ "$count" -lt 1000 ]; then
    echo "Suspiciously few CIDRs: $count" >&2
    exit 1
fi

if awk '{print $1}' "$tmp" | grep -vqE '^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$'; then
    echo "CIDR format check failed" >&2
    exit 1
fi

mv "$tmp" "$OUT"
echo "Updated $OUT: $count CIDRs"
