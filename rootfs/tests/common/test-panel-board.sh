#!/bin/bash
# Host test: the board layer of kiosk.conf in kiosk-session and in the kiosk
# service of tsx-linux-common, with the xx60 panel-board.conf of this
# repository. A later layer wins. With split settings files (SPLIT of lib.sh)
# the order is: package defaults, /etc/tsx/panel-board.conf, the user file
# /etc/kiosk.conf, then /run/tsx/kiosk.conf (panel.conf). Without them the order
# is /etc/kiosk.conf, the board file, then /run/tsx/kiosk.conf. The test
# runs the head of the real script with the file paths moved into a temporary
# directory. It needs no panel and no compiler.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
command -v busybox >/dev/null 2>&1 || { echo "SKIPPED common/test-panel-board: no busybox on this host"; exit 0; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
N=0 F=0
ok()  { N=$((N + 1)); echo "  ok: $*"; }
bad() { F=$((F + 1)); echo "  FAIL: $*"; }
eq() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (got '$1', want '$2')"; fi; }
KS=$(P usr/local/bin/kiosk-session)
KSVC=$(P etc/init.d/kiosk)
mkdir -p "$T/etc/tsx" "$T/run"

# The head of kiosk-session, up to the three config files and the defaults.
# The URL helper is a separate script (tsx-kiosk-url), so the line is cut.
sed -n '1,/^ROLE=/p' "$KS" | grep -v 'tsx-kiosk-url' \
	| sed -e "s|/etc/kiosk.conf|$T/etc/kiosk.conf|g" -e "s|/etc/tsx/panel-board.conf|$T/etc/tsx/panel-board.conf|g" \
	      -e "s|/run/tsx/|$T/run/|g" -e 's|^\. "\${TSX_BOARD_CONF[^"]*"|:|' > "$T/head.sh"
[ "$(wc -l < "$T/head.sh")" -gt 15 ] && ok "the head of kiosk-session is in the test" || bad "cannot cut the head of kiosk-session"
grep -q "$T/etc/tsx/panel-board.conf" "$T/head.sh" && ok "kiosk-session reads panel-board.conf" || bad "kiosk-session does not read panel-board.conf"

show() { # prints the values of the layers
	env -i PATH="$PATH" TSX_DEFAULTS_DIR="${TSX_DEFAULTS_DIR:-}" TSX_CONF_SH="${TSX_CONF_SH:-}" sh -c ". '$T/head.sh'; echo \"gpu=\$KIOSK_GPU max=\${BACKLIGHT_MAX:-} day=\${BRIGHTNESS_DAY:-} gov=\${CPUFREQ_AWAKE:-} ovl=\${OVERLAY_GESTURE:-}\"" 2>&1; }
# showmore: more values of the board file
showmore() {
	env -i PATH="$PATH" TSX_DEFAULTS_DIR="${TSX_DEFAULTS_DIR:-}" TSX_CONF_SH="${TSX_CONF_SH:-}" sh -c ". '$T/head.sh'; echo \"night=\${BRIGHTNESS_NIGHT:-} min=\${BACKLIGHT_MIN:-} blank=\${CPUFREQ_BLANK:-}\"" 2>&1; }

rm -f "$T/etc/kiosk.conf" "$T/etc/tsx/panel-board.conf" "$T/run/kiosk.conf"
# without split files, /etc/kiosk.conf is the full file of the package
[ -n "$SPLIT" ] || cp "$KIOSK_FULL" "$T/etc/kiosk.conf"
eq "$(show)" "gpu=auto max= day= gov=off ovl=fivefinger" "no board file: the neutral values of the package"

[ -r "$XX60_PANEL_BOARD" ] && ok "the xx60 panel-board.conf exists" || bad "no $XX60_PANEL_BOARD"
cp "$XX60_PANEL_BOARD" "$T/etc/tsx/panel-board.conf"
eq "$(show)" "gpu=browser max=23 day=17 gov=performance ovl=fivefinger" "the xx60 board file sets GPU, backlight range and governor"
eq "$(showmore)" "night=8 min=1 blank=schedutil" "the xx60 board file sets the night level, the lowest level and the blank governor"

printf 'KIOSK_GPU="off"\nBRIGHTNESS_DAY=5\n' > "$T/run/kiosk.conf"
eq "$(show)" "gpu=off max=23 day=5 gov=performance ovl=fivefinger" "panel.conf (/run/tsx/kiosk.conf) wins over the xx60 board file"
rm -f "$T/run/kiosk.conf"

if [ -n "$SPLIT" ]; then
	# the user file wins over the xx60 board file, and panel.conf wins over both
	printf 'BRIGHTNESS_DAY=9\n' > "$T/etc/kiosk.conf"
	eq "$(show)" "gpu=browser max=23 day=9 gov=performance ovl=fivefinger" "the user file /etc/kiosk.conf wins over the xx60 board file"
	printf 'BRIGHTNESS_DAY=5\n' > "$T/run/kiosk.conf"
	eq "$(show)" "gpu=browser max=23 day=5 gov=performance ovl=fivefinger" "panel.conf wins over the user file"
	rm -f "$T/etc/kiosk.conf" "$T/run/kiosk.conf"
fi

printf 'KIOSK_GPU=on\n' > "$T/etc/tsx/panel-board.conf"
eq "$(show)" "gpu=on max= day= gov=off ovl=fivefinger" "a board file wins over the values of the package"

# The kiosk service reads the same layers in the same order.
if [ -n "$SPLIT" ]; then
	want='tsx_conf_load kiosk.conf /etc/kiosk.conf /etc/tsx/panel-board.conf /run/tsx/kiosk.conf'
	grep -q "$want" "$KSVC" && grep -q "$want" "$KS" \
		&& ok "the kiosk service and kiosk-session read the same layers" || bad "kiosk service layers"
	# tsx-idled adds the defaults and the board file itself
	grep -q 'command_args="-c /etc/kiosk.conf"' "$(P etc/init.d/tsx-idled)" \
		&& ok "tsx-idled gets the user file kiosk.conf" || bad "tsx-idled init: other options"
else
	l1=$(grep -n '^[[:space:]]*\. /etc/kiosk.conf' "$KSVC" | head -n 1 | cut -d: -f1)
	l2=$(grep -n 'panel-board.conf' "$KSVC" | head -n 1 | cut -d: -f1)
	l3=$(grep -n '/run/tsx/kiosk.conf' "$KSVC" | head -n 1 | cut -d: -f1)
	[ -n "$l1" ] && [ -n "$l2" ] && [ -n "$l3" ] && [ "$l1" -lt "$l2" ] && [ "$l2" -lt "$l3" ] \
		&& ok "the kiosk service reads kiosk.conf, panel-board.conf, then panel.conf" || bad "kiosk service order: $l1 $l2 $l3"
	# tsx-idled reads the board file as the second config file.
	grep -q 'command_args="-c /etc/kiosk.conf -c /etc/tsx/panel-board.conf"' "$(P etc/init.d/tsx-idled)" \
		&& ok "tsx-idled gets kiosk.conf and panel-board.conf" || bad "tsx-idled init: no board file"
fi

echo "== $N ok, $F failed =="
[ "$F" = 0 ] && echo "PASS common/test-panel-board" || { echo "FAIL common/test-panel-board"; exit 1; }
