#!/bin/sh
# Install from a checked-out tree. No package installs or network restarts.
set -eu
umask 077
cd "$(dirname "$0")"
HERE=$(pwd)
D=/usr/libexec/chatgpt-guard
R=/tmp/chatgpt-guard
P=/etc/chatgpt-guard
CFG=/etc/config/chatgpt_guard
INIT=/etc/init.d/chatgpt-guard
DELAY=300
DNS=0
PREVIEW=0
while [ "$#" -gt 0 ]; do
	case "$1" in
		--deadman) DELAY=$2; shift;;
		--dnsmasq) DNS=1;;
		--dry-run) PREVIEW=1;;
		*) echo "Unknown option: $1" >&2; exit 1;;
	esac
	shift
done
case "$DELAY" in ''|*[!0-9]*) exit 2;; esac
[ "$DELAY" -ge 30 ] && [ "$DELAY" -le 1800 ] || exit 2
for c in nft lua uci flock timeout setsid sha256sum mktemp; do command -v "$c" >/dev/null || { echo "Missing: $c"; exit 1; }; done
sha256sum -c payload.sha256 >/dev/null || { echo "Payload checksum mismatch"; exit 1; }
lua -e 'require "uci"; require "luci.jsonc"; require "nixio"; require "nixio.fs"; for _,file in ipairs({"guard","dashboard","node"}) do assert(loadfile("files/usr/libexec/chatgpt-guard/"..file..".lua")) end'
for f in files"$D"/*.sh files"$D"/ctl files"$INIT" files/etc/hotplug.d/iface/16-chatgpt-guard; do sh -n "$f"; done
[ ! -L "$R" ] && [ ! -L "$P" ] || exit 1
mkdir -p "$R"
chmod 700 "$R"
exec 7>"$R/install.lock"
flock -n 7 || { echo 'Another installation is active'; exit 1; }
if [ -s "$R/pending" ]; then echo "Confirm or roll back the previous install first"; exit 1; fi
if [ ! -f "$P/manifest" ]; then
	if nft list table inet chatgpt_guard >/dev/null 2>&1 || [ -e "$INIT" ] || [ -e "$D/ctl" ]; then
		echo "Unmanaged chatgpt_guard installation or table exists"; exit 1
	fi
fi
test -z "$(uci -q changes chatgpt_guard)" || { echo "Pending UCI changes"; exit 1; }
nft -c -f files/usr/share/chatgpt-guard/fallback.nft
lua "$HERE/files$D/guard.lua" dry-run
if [ "$DNS" = 1 ]; then
	[ -f /etc/dnsmasq.conf ] && [ ! -L /etc/dnsmasq.conf ] || exit 1
	dnsmasq -v | grep -qw nftset || exit 1
	cp -p /etc/dnsmasq.conf "$R/dns.preview"
	if ! grep -Fqx "$(cat files/usr/share/chatgpt-guard/dnsmasq.line)" /etc/dnsmasq.conf; then
		printf '\n# chatgpt-guard: learn public destinations\n' >> "$R/dns.preview"
		cat files/usr/share/chatgpt-guard/dnsmasq.line >> "$R/dns.preview"
	fi
	dnsmasq --test -C "$R/dns.preview"
fi
[ "$PREVIEW" = 0 ] || exit 0
mkdir -p "$P/backup"
B=$(mktemp -d "$P/backup/pre-$(date +%Y%m%d-%H%M%S)-XXXXXX")
echo "BACKUP=$B"
cp "$HERE/files$D/rollback.sh" "$B/rollback.sh"
awk '{ sub(/^files/,"",$2); print $2 }' payload.sha256 > "$B/paths"
printf '%s\n' "$P/manifest" "$P/cache.json" "$P/learn.json" >> "$B/paths"
mkdir -p "$B/saved"
while read -r f; do
	[ ! -L "$f" ] || { echo "Symlink: $f"; exit 1; }
	if [ -f "$f" ]; then
		mkdir -p "$B/saved$(dirname "$f")"
		cp -p "$f" "$B/saved$f"
	fi
done < "$B/paths"
if [ -x "$INIT" ]; then
	"$INIT" enabled && touch "$B/enabled"
	"$INIT" running && touch "$B/running"
	nft list table inet chatgpt_guard > "$B/table.nft" 2>/dev/null || :
fi
if [ "$DNS" = 1 ]; then
	cp -p /etc/dnsmasq.conf "$B/dns.before"
	cp -p "$R/dns.preview" "$B/dns.after"
fi
echo "$B" > "$R/pending"
# The timer owns no SSH session or installation lock.
setsid sh -c 'sleep "$1"; exec sh "$2/rollback.sh" timer "$2"' sh "$DELAY" "$B" 7>&- </dev/null >"$B/timer.log" 2>&1 &
echo "$!" > "$B/timer.pid"
trap 'rc=$?; if [ "$rc" != 0 ]; then sh "$B/rollback.sh" timer "$B" || :; fi' EXIT
if [ -x "$INIT" ]; then "$INIT" stop; fi
# Do not start a worker before all files have been verified.
while read -r f; do
	[ -f "$HERE/files$f" ] || continue
	if [ "$f" = "$CFG" ] && [ -f "$CFG" ]; then continue; fi
	# Place public assets in traversable directories, keep service state private.
	(umask 022; mkdir -p "$(dirname "$f")")
	cp "$HERE/files$f" "$f.new-tgg"
	case "$f" in
		"$INIT"|"$D"/*.sh|"$D"/ctl|/etc/hotplug.d/*) chmod 755 "$f.new-tgg";;
		"$CFG") chmod 600 "$f.new-tgg";;
		*) chmod 644 "$f.new-tgg";;
	esac
	mv "$f.new-tgg" "$f"
done < "$B/paths"
cp "$B/paths" "$P/manifest"
if [ "$DNS" = 1 ] && ! cmp -s "$B/dns.after" "$B/dns.before"; then
	cmp -s /etc/dnsmasq.conf "$B/dns.before" || exit 1
	pidof dnsmasq > "$R/dns.preexisting" || :
	cp -p "$B/dns.after" /etc/dnsmasq.conf.new-tgg
	mv /etc/dnsmasq.conf.new-tgg /etc/dnsmasq.conf
fi
"$INIT" enable
"$INIT" start 7>&-
rm -f /tmp/luci-indexcache*
/etc/init.d/rpcd reload
"$D/ctl" selftest > "$R/install-check.json"
lua -e 'local j=require("luci.jsonc").parse(io.read("*a")); assert(j and (j.ok or j.enabled==false),"self-test failed")' < "$R/install-check.json"
echo "Confirm within $DELAY seconds: $D/ctl confirm"
