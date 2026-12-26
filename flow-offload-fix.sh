#!/bin/sh
# Delay fw4 flowtable offload until nfqws2 connbytes windows have passed NFQUEUE.
set -eu

template=/usr/share/firewall4/templates/ruleset.uc
plain='meta l4proto { tcp, udp } flow offload @ft;'
patched='meta l4proto { tcp, udp } ct original packets ge 128 flow offload @ft;'

if [ ! -f "$template" ]; then
	echo "missing $template" >&2
	exit 1
fi
if grep -qF "$patched" "$template"; then
	echo "flow offload fix already applied"
	exit 0
fi
if ! grep -qF "$plain" "$template"; then
	echo "expected flow offload rule not found in $template" >&2
	exit 1
fi
sed -i "s/meta l4proto { tcp, udp } flow offload @ft;/meta l4proto { tcp, udp } ct original packets ge 128 flow offload @ft;/" "$template"
/etc/init.d/firewall restart
echo "flow offload fix applied; firewall restarted"
