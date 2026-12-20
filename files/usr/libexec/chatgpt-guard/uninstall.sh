#!/bin/sh
# Keep backups. Only remove the exact managed DNS line and plugin-owned files.
set -eu
umask 077
P=/etc/chatgpt-guard
R=/tmp/chatgpt-guard
D=/usr/libexec/chatgpt-guard
I=/etc/init.d/chatgpt-guard
[ -f "$P/manifest" ] || { echo "No managed installation"; exit 1; }
mkdir -p "$R"
exec 7>"$R/install.lock"
flock -n 7 || exit 1
[ ! -f "$R/pending" ] || { echo 'Installation awaiting confirmation'; exit 1; }
B=$(mktemp -d "$P/backup/remove-$(date +%Y%m%d-%H%M%S)-XXXXXX")
cp -p "$P/manifest" "$B/paths"
if [ -f /etc/dnsmasq.conf ]; then
	cp -p /etc/dnsmasq.conf "$B/dns.before"
	line=$(cat /usr/share/chatgpt-guard/dnsmasq.line)
	if grep -Fqx "$line" "$B/dns.before" && grep -Fqx '# chatgpt-guard: learn public destinations' "$B/dns.before"; then
		cp -p "$B/dns.before" "$B/dns.after"
		lua - "$B/dns.after" "$line" <<'LUA'
local f=require "nixio.fs"
local s=assert(f.readfile(arg[1]))
local i,j=s:find("\n# chatgpt-guard: learn public destinations\n"..arg[2].."\n",1,true)
assert(i,"DNS block changed. Inspect it before uninstalling.")
assert(f.writefile(arg[1],s:sub(1,i-1)..s:sub(j+1)))
LUA
		dnsmasq --test -C "$B/dns.after"
		cmp -s /etc/dnsmasq.conf "$B/dns.before" || exit 1
		cp -p "$B/dns.after" /etc/dnsmasq.conf.new-tgg
		mv /etc/dnsmasq.conf.new-tgg /etc/dnsmasq.conf
	fi
fi
"$I" stop
"$I" disable
if nft list table inet chatgpt_guard >/dev/null 2>&1; then nft delete table inet chatgpt_guard; fi
while read -r f; do
	case "$f" in
		/etc/config/chatgpt_guard|/etc/init.d/chatgpt-guard|/etc/hotplug.d/iface/16-chatgpt-guard|/lib/upgrade/keep.d/chatgpt-guard|/usr/share/luci/menu.d/luci-app-chatgpt-guard.json|/usr/share/rpcd/acl.d/luci-app-chatgpt-guard.json|/www/luci-static/resources/view/chatgpt-guard/*|/usr/share/chatgpt-guard/*|"$D"/*|"$P"/manifest|"$P"/cache.json|"$P"/learn.json) ;;
		*) echo "Skipped unknown file: $f"; continue;;
	esac
	case "$f" in *..*) exit 1;; esac
	if [ -f "$f" ]; then
		mkdir -p "$B/files$(dirname "$f")"
		mv "$f" "$B/files$f"
	fi
done < "$B/paths"
rm -f /tmp/luci-indexcache*
/etc/init.d/rpcd reload
mv "$R" "$R.removed.$$"
echo "Removed. Backup: $B. DNS processes pick up the change on next start."
