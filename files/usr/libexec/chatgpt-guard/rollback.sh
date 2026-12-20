#!/bin/sh
# Only rollback files listed by this installation. Never restore proxy or firewall configuration.
set -eu
umask 077
R=/tmp/chatgpt-guard
INIT=/etc/init.d/chatgpt-guard
P=/etc/chatgpt-guard
mkdir -p "$R"
exec 6>"$R/rollback.lock"
flock 6
case "$1" in
 confirm)
	B=$(cat "$R/pending") || exit 1
	test -d "$B" || exit 1
	mv "$R/pending" "$B/confirmed"
	echo '{"ok":true}'; exit 0;;
 timer)
	B=$2
	[ "$(cat "$R/pending" 2>/dev/null)" = "$B" ] || exit 0;;
 restore)
	B=$(cd "$(dirname "$0")" && pwd);;
 *) echo 'Use a saved rollback.sh with restore'; exit 2;;
esac
case "$B" in "$P"/backup/pre-*) ;; *) exit 1;; esac
test -f "$B/paths" || exit 1
if [ -x "$INIT" ]; then "$INIT" stop 6>&- || :; "$INIT" disable || :; fi
if [ -f "$B/dns.before" ] && cmp -s /etc/dnsmasq.conf "$B/dns.after"; then
	cp -p "$B/dns.before" /etc/dnsmasq.conf.new-tgg
	mv /etc/dnsmasq.conf.new-tgg /etc/dnsmasq.conf
	if ! cmp -s "$B/dns.before" "$B/dns.after"; then rm -f "$R/dns.preexisting"; fi
fi
while read -r f; do
	if [ -f "$B/saved$f" ]; then cp -p "$B/saved$f" "$f"; else rm -f "$f"; fi
	rm -f "$f.new-tgg"
done < "$B/paths"
rm -f "$R/learn.json" "$R/cache.json" "$R/shape" "$R/mode" "$R/probe" "$R/base" "$R/history" "$R/trace" "$R/pending" "$R/dns.json" "$R/last.nft"
if [ -f "$B/running" ] && [ -x "$INIT" ]; then
	"$INIT" start 6>&-
elif [ -s "$B/table.nft" ]; then
	{ echo 'table inet chatgpt_guard'; echo 'delete table inet chatgpt_guard'; cat "$B/table.nft"; } | nft -f -
else
	nft delete table inet chatgpt_guard 2>/dev/null || :
fi
if [ -f "$B/enabled" ]; then "$INIT" enable; fi
rm -f /tmp/luci-indexcache*
/etc/init.d/rpcd reload
date > "$B/restored"
logger -t chatgpt-guard -p daemon.warn "Rolled back: $B"
