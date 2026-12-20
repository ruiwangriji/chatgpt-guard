#!/bin/sh
umask 077
RUN=/tmp/chatgpt-guard
CTL=/usr/libexec/chatgpt-guard/ctl
mkdir -p "$RUN"
case "$1" in
 watch)
	while :; do
		"$CTL" tick >/dev/null 2>&1 || logger -t chatgpt-guard -p daemon.err 'guard check failed'
		sleep 10
	done ;;
 monitor)
	# React to deletes (including a single chain or set flush), not just table loss.
	# Both readers are owned by this worker, never kill another plugin's monitor.
	raw="$RUN/raw.$$"; events="$RUN/events.$$"
	mkfifo "$raw" "$events" || exit 1
	nft -n monitor >"$raw" 2>/dev/null &
	reader=$!
	awk '/^(delete|flush|replace|insert|add) [^ ]+ inet chatgpt_guard( |$)/ { print "tick"; fflush() }' <"$raw" >"$events" &
	filter=$!
	cleanup() {
		trap - EXIT TERM INT
		kill "$reader" "$filter" 2>/dev/null
		wait "$reader" "$filter" 2>/dev/null
		rm -f "$raw" "$events"
	}
	trap 'exit 0' INT TERM
	trap cleanup EXIT
	while read -r event; do
		"$CTL" tick >/dev/null 2>&1
		# Coalesce a large transaction, including the changes caused by repair.
		dirty=0
		while read -r -t 1 more; do dirty=1; done
		if [ "$dirty" = 1 ]; then "$CTL" tick >/dev/null 2>&1; fi
	done < "$events" ;;
 refresh)
	last=0
	while :; do
		now=$(cut -d. -f1 /proc/uptime)
		min=$(uci -q get chatgpt_guard.main.refresh_minutes)
		case "$min" in ''|*[!0-9]*) min=30;; esac
		[ "$min" -ge 5 ] && [ "$min" -le 1440 ] || min=30
		if [ -e "$RUN/link-change" ]; then
			rm -f "$RUN/link-change"
			last=0
		fi
		if [ "$last" = 0 ] || [ $((now-last)) -ge $((min*60)) ]; then
			if [ "$(uci -q get chatgpt_guard.main.enabled)" != 0 ] && nft -t list table inet passwall >/dev/null 2>&1 && pidof xray sing-box >/dev/null; then
				if "$CTL" refresh >/dev/null 2>&1; then last=$now; else sleep 45; fi
			fi
		fi
		sleep 15
	done ;;
esac
