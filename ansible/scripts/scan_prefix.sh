#!/usr/bin/env bash
# Read-only: where is the LAN prefix ($1, three octets) wired into this host?
# Prints file paths and counts only, never the matched lines.
set -u
P="$1"
RX="${P//./\\.}\\.[0-9]{1,3}([^0-9]|$)"
SUDO=""; sudo -n true 2>/dev/null && SUDO="sudo -n"
echo "## host $(hostname)"
echo "## net: addr=$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $2"="$4}' | sed -E "s/${P//./\\.}\./<P>./g" | tr '\n' ' ')"
echo "## net: route-default=$(ip -4 route show default 2>/dev/null | sed -E "s/${P//./\\.}\./<P>./g" | head -1)"
echo "## net: dns=$(resolvectl dns 2>/dev/null | sed -E "s/${P//./\\.}\./<P>./g" | tr '\n' ' ' | head -c 200)"
echo "## net: netplan-dhcp4=$($SUDO grep -rhoE 'dhcp4: *(true|yes|false|no)' /etc/netplan 2>/dev/null | tr '\n' ' ')"
echo "## files in /etc:"
$SUDO timeout 60 grep -rIlE "$RX" /etc 2>/dev/null | grep -vE '^/etc/(ssl|ca-certificates|alternatives)/' | sed 's/^/  /'
echo "## files in home (bounded):"
timeout 90 grep -rIlE "$RX" "$HOME" \
  --exclude-dir=.cache --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=.venv \
  --exclude-dir=venv --exclude-dir=.local --exclude-dir=.npm --exclude-dir=.cargo \
  --exclude-dir=.rustup --exclude-dir=data --exclude-dir=.docker --exclude-dir=__pycache__ \
  --exclude-dir=.mypy_cache --exclude-dir=.ruff_cache --exclude-dir=.pytest_cache \
  --exclude-dir=logs --exclude-dir=sessions --exclude-dir=projects-history \
  --exclude='*.log' --exclude='*.jsonl' --exclude='*.db' --exclude='*.sqlite*' \
  2>/dev/null | sed "s#^$HOME#  ~#" | head -80
echo "## crontab lines: $(crontab -l 2>/dev/null | grep -cE "$RX")"
echo "## listeners bound to a LAN address: $(ss -ltnH 2>/dev/null | awk '{print $4}' | grep -E "^$RX" | sed -E "s/${P//./\\.}\./<P>./g" | tr '\n' ' ')"
echo "## ufw rules naming the prefix: $($SUDO ufw status 2>/dev/null | grep -cE "${P//./\\.}")"
echo "## docker containers: $(docker ps -q 2>/dev/null | wc -l)"
