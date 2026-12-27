#!/bin/sh
# Host test of tsx-als of the xx60 board (fake IIO + backlight sysfs) and of the
# tsx-mqtt ALS entities (dry-run mode) of tsx-linux-common. No compiler needed.
# busybox/dash sh.
set -eu
. "$(dirname "$0")/lib.sh"
T=$(mktemp -d); PCPID=; trap '[ -z "$PCPID" ] || kill "$PCPID" 2>/dev/null; rm -rf "$T"' EXIT
# O has the layout of a panel: the board files of this repository and the
# shared software of tsx-linux-common, side by side.
O=$T/o
mkdir -p "$O/usr/local/sbin" "$O/etc/tsx"
ln -s "$XX60/rootfs/overlay/usr/local/sbin/tsx-als" "$O/usr/local/sbin/tsx-als"
ln -s "$XX60/rootfs/overlay/etc/tsx/als.conf" "$O/etc/tsx/als.conf"
ln -s "$(P usr/local/sbin/tsx-mqtt)" "$O/usr/local/sbin/tsx-mqtt"
ln -s "$(P usr/local/sbin/tsx-panelctl)" "$O/usr/local/sbin/tsx-panelctl"
ln -s "$KIOSK_USER" "$O/etc/kiosk.conf"
ALS=$O/usr/local/sbin/tsx-als
mkdir -p "$T/iio/iio:device0" "$T/bl/mp3309c" "$T/run" "$T/bin"
printf '#!/bin/sh\n:\n' > "$T/bin/usleep"; chmod +x "$T/bin/usleep"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/tsx-config"; chmod +x "$T/bin/tsx-config"
echo max44009 > "$T/iio/iio:device0/name"
echo 17 > "$T/bl/mp3309c/brightness"; echo "on 17" > "$T/idled"
fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
lux() { echo "$1" > "$T/iio/iio:device0/in_illuminance_input"; }
run() {  # run LOOPS [extra conf lines]
	printf 'AUTO_BRIGHTEN_S=0\nAUTO_DARKEN_S=0\nALS_RAMP_MS=10\nALS_START_WAIT=0\n%s\n' "${2:-}" > "$T/als.conf"
	PATH=$T/bin:$PATH TSX_ALS_CONF=$T/als.conf TSX_KIOSK_CONF=$O/etc/kiosk.conf TSX_RUN_DIR=$T/run \
	TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_LOOPS=$1 TSX_ALS_NOW=1000 TSX_ALS_NAP=usleep \
		sh "$ALS" >> "$T/log" 2>&1
}
st() { sed -n "s/^$1 //p" "$T/run/als.state"; }
bl() { cat "$T/bl/mp3309c/brightness"; }

# 1. curve points and interpolation (default curve 0:3 5:5 20:8 80:12 300:17 1000:21 3000:23)
for c in "0.000000 3" "5.000000 5" "12.500000 7" "300.000000 17" "650.000000 19" "3000.000000 23" "90000.000000 23"; do
	set -- $c; rm -f "$T/run/"*; lux "$1"; run 1
	[ "$(cat "$T/run/als-level")" = "$2" ] && ok "curve $1 lx -> $2" || bad "curve $1 lx -> $(cat "$T/run/als-level"), want $2"
done
# 2. ramp: screen lit, backlight moved to the level
[ "$(bl)" = 23 ] && ok "ramp wrote backlight 23" || bad "backlight $(bl), want 23"
# 2b. start: 0 lx before the sensor's first conversion is not a level yet
rm -f "$T/run/"*; echo 13 > "$T/bl/mp3309c/brightness"; lux 0.000000; run 3 "ALS_START_WAIT=3"
[ ! -e "$T/run/als-level" ] && [ "$(bl)" = 13 ] && ok "start: 0 lx waits (no level, backlight kept)" || bad "start 0 lx: level $(cat "$T/run/als-level" 2>/dev/null), bl $(bl)"
rm -f "$T/run/"*; run 4 "ALS_START_WAIT=3"
[ "$(cat "$T/run/als-level" 2>/dev/null)" = 3 ] && ok "start: still 0 lx after ALS_START_WAIT: dark room level 3" || bad "start wait over: level $(cat "$T/run/als-level" 2>/dev/null)"
rm -f "$T/run/"*; echo 13 > "$T/bl/mp3309c/brightness"; lux 135.000000; run 1 "ALS_START_WAIT=3"
[ "$(cat "$T/run/als-level")" = 13 ] && ok "start: a real reading is used at once" || bad "start 135 lx: level $(cat "$T/run/als-level")"
# 3. hysteresis: 300 lx -> 17. 340 lx (+13 %) stays 17. 450 lx (+50 %) moves.
# The values come from a sequence file: the stub of usleep (the sleep between
# two readings) writes the next one. It also logs the level after each loop.
# With the times at 0 the held light is the reading itself.
SEQ=$T/seq SEQN=$T/seqn LV=$T/lv
cat > "$T/bin2-usleep" <<'STUB'
#!/bin/sh
n=$(cat "$SEQN" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$SEQN"
cat "$RUNDIR/als-level" >> "$LV" 2>/dev/null || echo none >> "$LV"
v=$(sed -n "$((n + 1))p" "$SEQ"); [ -z "$v" ] || echo "$v" > "$IIODEV"
STUB
mkdir -p "$T/bin2"; cp "$T/bin2-usleep" "$T/bin2/usleep"; chmod +x "$T/bin2/usleep"
# seqrun LOOPS [extra conf]: the readings are in $SEQ, one per loop
seqrun() {
	rm -f "$T/run/"* "$SEQN" "$LV"; head -n 1 "$SEQ" > "$T/iio/iio:device0/in_illuminance_input"
	printf 'ALS_RAMP_MS=0\nALS_START_WAIT=0\n%s\n' "${2:-}" > "$T/als.conf"
	echo 17 > "$T/bl/mp3309c/brightness"
	SEQ=$SEQ SEQN=$SEQN LV=$LV RUNDIR=$T/run IIODEV=$T/iio/iio:device0/in_illuminance_input PATH=$T/bin2:$T/bin:$PATH \
		TSX_ALS_CONF=$T/als.conf TSX_KIOSK_CONF=$O/etc/kiosk.conf TSX_RUN_DIR=$T/run TSX_PANEL_BOARD_CONF=${TSX_PANEL_BOARD_CONF:-$T/none} \
		TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_LOOPS=$1 TSX_ALS_NOW=1000 TSX_ALS_NAP=usleep sh "$ALS" >> "$T/log" 2>&1
}
printf '300.0\n340.0\n340.0\n450.0\n450.0\n' > "$SEQ"
ZERO='AUTO_BRIGHTEN_S=0
AUTO_DARKEN_S=0'
seqrun 5 "$ZERO"
l=$(tr '\n' ' ' < "$LV")
[ "$l" = "17 17 17 18 18 " ] && ok "hysteresis 300->340 keeps 17, 450 -> 18" || bad "hysteresis levels $l, want 17 17 17 18 18"
# 3a. response to a step of the light (0.8 s per loop on the fake clock). The
# default times: brighter after 1.5 s, darker after 5 s.
steps() { # steps N1 LUX1 N2 LUX2: LUX1 for N1 loops, then LUX2 for N2 loops
	awk -v n1="$1" -v a="$2" -v n2="$3" -v b="$4" 'BEGIN{for(i=0;i<n1;i++)printf "%s\n", a; for(i=0;i<n2;i++)printf "%s\n", b}'
}
# reaction N: loops after loop N until the level is the final level, in ms
reaction() {
	awk -v n="$1" '{l[NR]=$1} END{f=l[NR]; for(i=n+1;i<=NR;i++) if (l[i]==f) {printf "%d", (i-n-1)*800; exit}}' "$LV"
}
changes() { awk 'NR>1 && $1!=p {c++} {p=$1} END{print c+0}' "$LV"; }
steps 40 20.0 30 400.0 > "$SEQ"; seqrun 70
ms=$(reaction 40); jumps=$(changes); fin=$(tail -n 1 "$LV")
[ -n "$ms" ] && [ "$ms" -le 2000 ] && ok "brighter (20 -> 400 lx): level $fin after $ms ms" || bad "brighter reaction '$ms' ms"
[ "$jumps" -le 1 ] && ok "brighter: one change of the level, no stepping ($jumps)" || bad "brighter: $jumps changes"
steps 40 400.0 30 20.0 > "$SEQ"; seqrun 70
ms_dn=$(reaction 40); jumps=$(changes); fin=$(tail -n 1 "$LV")
[ -n "$ms_dn" ] && [ "$ms_dn" -le 6000 ] && [ "$ms_dn" -ge 3000 ] && ok "darker (400 -> 20 lx): level $fin after $ms_dn ms" || bad "darker reaction '$ms_dn' ms"
[ "$jumps" -le 1 ] && ok "darker: one change of the level ($jumps)" || bad "darker: $jumps changes"
[ "$ms" -lt "$ms_dn" ] && ok "brighter is faster than darker ($ms ms, $ms_dn ms)" || bad "brighter $ms ms, darker $ms_dn ms"
steps 40 100.0 30 130.0 > "$SEQ"; seqrun 70
ms=$(reaction 40); [ -n "$ms" ] && [ "$ms" -le 2000 ] && ok "a small step up (100 -> 130 lx, 2 steps): $ms ms" || bad "small step reaction '$ms'"
# noise: 8 percent around 3 levels of light, 300 loops (4 minutes): at most one change
for base in 8 50 300 1500; do
	awk -v b=$base 'BEGIN{srand(7); for(i=0;i<300;i++) printf "%.1f\n", b*(1+0.16*(rand()-0.5))}' > "$SEQ"; seqrun 300
	c=$(changes); [ "$c" -le 1 ] && ok "noise of 8 percent at $base lx: $c changes of the level in 4 minutes" || bad "noise at $base lx: $c changes"
done
# a flash and a shadow shorter than the times change nothing
{ steps 40 20.0 1 3000.0; steps 40 20.0 0 0; } > "$SEQ"; seqrun 80
[ "$(sort -u "$LV" | wc -l)" = 1 ] && ok "a flash of 1 reading (0.8 s) changes nothing" || bad "the flash moved the level: $(sort -u "$LV" | tr '\n' ' ')"
{ steps 40 300.0 3 5.0; steps 40 300.0 0 0; } > "$SEQ"; seqrun 83
[ "$(sort -u "$LV" | wc -l)" = 1 ] && ok "a shadow of 3 readings (2.4 s) changes nothing" || bad "the shadow moved the level: $(sort -u "$LV" | tr '\n' ' ')"
# one step on the 24 step scale: a light that swings by 13 percent around a step does not toggle
awk 'BEGIN{for(i=0;i<300;i++) printf "%.1f\n", (int(i/3)%2) ? 108 : 87}' > "$SEQ"; seqrun 300
c=$(changes); [ "$c" -le 1 ] && ok "a swing of 25 percent around a step: $c change(s), no toggling" || bad "toggling: $c changes"
# the board file (no rebuild): AUTO_BRIGHTEN_S=4, and ALS_PERIOD_S below the sensor time is raised
printf 'AUTO_BRIGHTEN_S=4\nALS_PERIOD_S=0.2\n' > "$T/board-timing.conf"
: > "$T/log"; steps 40 20.0 30 400.0 > "$SEQ"; TSX_PANEL_BOARD_CONF=$T/board-timing.conf seqrun 70
ms=$(reaction 40); [ -n "$ms" ] && [ "$ms" -ge 3000 ] && ok "the board file sets AUTO_BRIGHTEN_S=4: reaction $ms ms" || bad "board value not used: $ms ms"
grep -q 'reading every 800 ms' "$T/log" && ok "ALS_PERIOD_S=0.2 is raised to the sensor time (800 ms)" || bad "period floor: $(grep response "$T/log" | tail -n 1)"
printf 'AUTO_DARKEN_S=abc\n' > "$T/board-bad.conf"; : > "$T/log"
steps 5 20.0 5 20.0 > "$SEQ"; TSX_PANEL_BOARD_CONF=$T/board-bad.conf seqrun 10
grep -q 'darker after 5.0 s' "$T/log" && ok "a bad value falls back to the default" || bad "bad value: $(grep response "$T/log" | tail -n 1)"
# the user file wins over the board file, for the response values and for the floor
printf 'AUTO_BRIGHTEN_S=2\nBACKLIGHT_MIN=7\n' > "$T/user.conf"; printf 'AUTO_BRIGHTEN_S=4\nBACKLIGHT_MIN=5\n' > "$T/board-user.conf"
rm -f "$T/run/"*; : > "$T/log"; lux 0.000000
PATH=$T/bin:$PATH TSX_ALS_CONF=$T/als.conf TSX_KIOSK_CONF=$T/user.conf TSX_PANEL_BOARD_CONF=$T/board-user.conf TSX_RUN_DIR=$T/run \
	TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_LOOPS=1 TSX_ALS_NAP=usleep sh "$ALS" >>"$T/log" 2>&1
grep -q 'brighter after 2.0 s' "$T/log" && ok "the user file wins over the board file: AUTO_BRIGHTEN_S=2" || bad "user over board: $(grep response "$T/log" | tail -n 1)"
[ "$(cat "$T/run/als-level")" = 7 ] && ok "the user file wins over the board file: BACKLIGHT_MIN=7" || bad "user floor: $(cat "$T/run/als-level")"
# 3b. a learned curve (als-curve of tsx_brightness.py) replaces ALS_CURVE. A bad file is ignored.
rm -f "$T/run/"*; echo "0:3 100:9 3000:23" > "$T/run/als-curve"; lux 100.000000; run 1
[ "$(cat "$T/run/als-level")" = 9 ] && ok "learned curve: 100 lx -> 9 (the default curve gives 13)" || bad "learned curve: $(cat "$T/run/als-level")"
rm -f "$T/run/"*; echo "not a curve" > "$T/run/als-curve"; lux 300.000000; run 1
[ "$(cat "$T/run/als-level")" = 17 ] && ok "a bad als-curve file is ignored" || bad "bad als-curve: $(cat "$T/run/als-level")"
# 3c. the floor: BACKLIGHT_MIN of the board file
rm -f "$T/run/"*; printf 'BACKLIGHT_MIN=5\n' > "$T/board.conf"; lux 0.000000
TSX_PANEL_BOARD_CONF=$T/board.conf run 1
[ "$(cat "$T/run/als-level")" = 5 ] && ok "floor: 0 lx gives 5 (BACKLIGHT_MIN), not 3" || bad "floor: $(cat "$T/run/als-level")"
# 4. blank: no backlight writes
rm -f "$T/run/"*; echo 0 > "$T/bl/mp3309c/brightness"; echo blank > "$T/idled"; lux 3000.0; run 1
[ "$(bl)" = 0 ] && ok "blank: backlight untouched" || bad "blank: backlight $(bl)"
echo "on 17" > "$T/idled"; echo 17 > "$T/bl/mp3309c/brightness"
# 5. manual override: level file written, backlight untouched
rm -f "$T/run/"*; echo 10 > "$T/run/brightness"; lux 3000.0; run 1
[ "$(bl)" = 17 ] && [ "$(cat "$T/run/als-level")" = 23 ] && ok "manual override: backlight untouched, level 23 offered" || bad "override: bl $(bl)"
# 5b. manual offset (key-strip slide / overlay): ramp to level + offset, clamped
rm -f "$T/run/"*; echo 17 > "$T/bl/mp3309c/brightness"; echo -4 > "$T/run/brightness-offset"; lux 300.0; run 1
[ "$(bl)" = 13 ] && [ "$(cat "$T/run/als-level")" = 17 ] && ok "offset -4: level 17 offered, backlight ramped to 13" || bad "offset -4: bl $(bl), level $(cat "$T/run/als-level")"
echo 9 > "$T/run/brightness-offset"; lux 3000.0; run 1
[ "$(bl)" = 23 ] && ok "offset +9 on level 23: clamped to BACKLIGHT_MAX 23" || bad "offset +9: bl $(bl)"
echo 'x;y' > "$T/run/brightness-offset"; lux 300.0; run 1
[ "$(bl)" = 17 ] && ok "garbage offset ignored" || bad "garbage offset: bl $(bl)"
TSX_RUN_DIR=$T/run sh "$ALS" status | grep -q '^manual offset x;y' && ok "status shows the offset file" || bad "status without offset"
# 6. auto off (config and runtime switch)
rm -f "$T/run/"*; run 1 "ALS_AUTO=0"
[ ! -e "$T/run/als-level" ] && [ "$(st auto)" = off ] && ok "ALS_AUTO=0: no als-level, auto off" || bad "ALS_AUTO=0"
TSX_RUN_DIR=$T/run sh "$ALS" auto on >/dev/null; [ ! -e "$T/run/brightness" ] || bad "auto on kept override"
run 1 "ALS_AUTO=0"; [ -e "$T/run/als-level" ] && ok "runtime auto on beats ALS_AUTO=0" || bad "runtime auto on"
TSX_RUN_DIR=$T/run sh "$ALS" auto off >/dev/null; run 1; [ ! -e "$T/run/als-level" ] && ok "runtime auto off" || bad "runtime auto off"
# the state file follows "auto on|off" at once, with no new loop of the daemon
TSX_RUN_DIR=$T/run sh "$ALS" auto on >/dev/null; [ "$(st auto)" = on ] && ok "auto on: als.state says on at once" || bad "als.state stays at '$(st auto)' after auto on"
TSX_RUN_DIR=$T/run sh "$ALS" auto off >/dev/null; [ "$(st auto)" = off ] && ok "auto off: als.state says off at once" || bad "als.state stays at '$(st auto)' after auto off"
rm -f "$T/run/als-auto"
# 6b. auto off keeps the level on the glass (fixed level), auto on clears the manual settings
rm -f "$T/run/"*; printf 'level 9\nbase 5\noffset 4\n' > "$T/run/brightness.state"; echo 4 > "$T/run/brightness-offset"
TSX_RUN_DIR=$T/run TSX_IDLED_STATE=$T/idled sh "$ALS" auto off >/dev/null
[ "$(cat "$T/run/brightness" 2>/dev/null)" = 9 ] && [ ! -e "$T/run/brightness-offset" ] && ok "auto off: level 9 kept as a fixed level, offset dropped" || bad "auto off: brightness '$(cat "$T/run/brightness" 2>/dev/null)'"
echo 3 > "$T/run/brightness-offset"
TSX_RUN_DIR=$T/run TSX_IDLED_STATE=$T/idled sh "$ALS" auto on >/dev/null
[ ! -e "$T/run/brightness" ] && [ ! -e "$T/run/brightness-offset" ] && ok "auto on: fixed level and offset dropped" || bad "auto on left a manual setting"
echo blank > "$T/idled"; rm -f "$T/run/"*; printf 'level 9\n' > "$T/run/brightness.state"
TSX_RUN_DIR=$T/run TSX_IDLED_STATE=$T/idled sh "$ALS" auto off >/dev/null
[ ! -e "$T/run/brightness" ] && ok "auto off while blank: no fixed level" || bad "auto off while blank wrote a level"
echo "on 17" > "$T/idled"; rm -f "$T/run/"*
# 7. backlight compensation: 20 lx raw at step 17 with 0.5 lx/step -> 11.5 lx -> between 5:5 and 20:8
rm -f "$T/run/"*; echo 17 > "$T/bl/mp3309c/brightness"; lux 20.0; run 1 "ALS_BL_COMP=5"
[ "$(st lux)" = 12 ] && ok "compensation 20 - 17*0.5 = 11.5 lx (reported 12)" || bad "compensation lux $(st lux)"
# 8. night cap
rm -f "$T/run/"*; lux 3000.0
printf 'NIGHT_START=0\nNIGHT_END=0\nBACKLIGHT_MAX=23\n' > "$T/k0"; printf 'NIGHT_START=%s\nNIGHT_END=%s\n' "$(date +%H | sed 's/^0//')" $(( ($(date +%H | sed 's/^0//') + 1) % 24 )) > "$T/k1"
printf 'AUTO_BRIGHTEN_S=0\nAUTO_DARKEN_S=0\nALS_NIGHT_CAP=8\n' > "$T/als.conf"
TSX_ALS_CONF=$T/als.conf TSX_KIOSK_CONF=$T/k1 TSX_RUN_DIR=$T/run TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_LOOPS=1 TSX_ALS_NAP=usleep PATH=$T/bin:$PATH sh "$ALS" >>"$T/log" 2>&1
[ "$(cat "$T/run/als-level")" = 8 ] && ok "night cap 8" || bad "night cap level $(cat "$T/run/als-level")"
# 9. status / lux CLI
TSX_IIO_DIR=$T/iio sh "$ALS" lux | grep -qx '3000.0' && ok "tsx-als lux" || bad "tsx-als lux"
TSX_RUN_DIR=$T/run sh "$ALS" status | grep -q '^level 8' && ok "tsx-als status" || bad "status"
# 9b. ALS_SCALE: lux = sensor lux x scale, before the curve. The panel value
# (/run/tsx/als.panel) wins over als.conf. Empty = 1.0.
PAN=$T/run/als.panel
srun() { TSX_ALS_PANEL=$PAN run "$@"; }
rm -f "$T/run/"*; lux 100.0; srun 1
[ "$(st lux)" = 100 ] && ok "no scale: factor 1.0" || bad "default scale: lux $(st lux)"
rm -f "$T/run/"*; srun 1 "ALS_SCALE=2.5"
[ "$(st lux)" = 250 ] && [ "$(st raw)" = 100 ] && ok "als.conf ALS_SCALE=2.5: 250 lx, raw stays 100" || bad "conf scale: lux $(st lux) raw $(st raw)"
rm -f "$T/run/"*; printf 'ALS_SCALE="4"\n' > "$PAN"; srun 1 "ALS_SCALE=2.5"
[ "$(st lux)" = 400 ] && [ "$(cat "$T/run/als-level")" = 18 ] && ok "als.panel ALS_SCALE=4 wins over als.conf: 400 lx, level 18" || bad "panel scale: lux $(st lux)"
rm -f "$T/run/"*; printf 'ALS_SCALE="0.5"\n' > "$PAN"; srun 1
[ "$(st lux)" = 50 ] && ok "ALS_SCALE=0.5 -> 50 lx" || bad "scale 0.5: lux $(st lux)"
rm -f "$T/run/"*; printf 'ALS_SCALE="abc"\n' > "$PAN"; srun 1
[ "$(st lux)" = 100 ] || bad "bad scale: lux $(st lux)"
rm -f "$T/run/"*; printf 'ALS_SCALE="5000"\n' > "$PAN"; srun 1
[ "$(st lux)" = 100 ] && ok "a bad or out-of-range scale: 1.0" || bad "range: lux $(st lux)"
rm -f "$T/run/"*; printf 'ALS_SCALE="2"\n' > "$PAN"
[ "$(TSX_ALS_PANEL=$PAN TSX_ALS_CONF=$T/als.conf TSX_IIO_DIR=$T/iio sh "$ALS" lux)" = 200.0 ] && ok "tsx-als lux applies the scale" || bad "lux CLI scale"
# 9c. panel.conf link: AUTO_BRIGHTNESS from als.panel, and "auto on|off" saves it
rm -f "$T/run/"* "$PAN"; lux 300.0; srun 1
[ "$(st auto)" = on ] && ok "no AUTO_BRIGHTNESS: als.conf ALS_AUTO (default on)" || bad "default auto $(st auto)"
printf 'ALS_AUTO="0"\n' > "$PAN"; srun 1
[ "$(st auto)" = off ] && [ ! -e "$T/run/als-level" ] && ok "AUTO_BRIGHTNESS=off in als.panel: auto off" || bad "panel auto off"
printf 'ALS_AUTO="1"\n' > "$PAN"; srun 1 "ALS_AUTO=0"
[ "$(st auto)" = on ] && ok "AUTO_BRIGHTNESS=on in als.panel wins over ALS_AUTO=0" || bad "panel auto on"
cat > "$T/bin/tsx-config" <<'STUB'
#!/bin/sh
echo "tsx-config $*" >> "$TSX_TEST_CMDS"
STUB
chmod +x "$T/bin/tsx-config"; : > "$T/cmds.log"
rm -f "$T/run/"*; TSX_TEST_CMDS=$T/cmds.log TSX_CONFIG_BIN=$T/bin/tsx-config TSX_RUN_DIR=$T/run sh "$ALS" auto off >/dev/null
TSX_TEST_CMDS=$T/cmds.log TSX_CONFIG_BIN=$T/bin/tsx-config TSX_RUN_DIR=$T/run sh "$ALS" auto on >/dev/null
[ "$(cat "$T/cmds.log")" = "$(printf 'tsx-config set AUTO_BRIGHTNESS off\ntsx-config apply\ntsx-config set AUTO_BRIGHTNESS on\ntsx-config apply')" ] \
	&& ok "auto on/off: tsx-config set AUTO_BRIGHTNESS + apply" || bad "auto cmds: $(cat "$T/cmds.log")"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/tsx-config"; rm -f "$PAN" "$T/run/"*
# 9d. a change of AUTO_BRIGHTNESS in als.panel while the daemon runs (setup page) acts like "auto off"
printf 'AUTO_BRIGHTEN_S=0\nAUTO_DARKEN_S=0\nALS_RAMP_MS=0\n' > "$T/als.conf"; lux 300.0; echo "on 17" > "$T/idled"
printf 'ALS_AUTO="1"\n' > "$PAN"; rm -f "$T/run/"*
( i=0; while [ $i -lt 40 ]; do [ -e "$T/run/als.state" ] && break; sleep 0.05; i=$((i+1)); done; printf 'ALS_AUTO="0"\n' > "$PAN" ) &
PATH=$T/bin:$PATH TSX_ALS_CONF=$T/als.conf TSX_ALS_PANEL=$PAN TSX_KIOSK_CONF=$O/etc/kiosk.conf TSX_RUN_DIR=$T/run \
	TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_NOW=1000 TSX_ALS_NAP=usleep \
	sh -c 'trap "exit 0" TERM; exec sh "$0"' "$ALS" >> "$T/log" 2>&1 &
P=$!; sleep 1.5; kill $P 2>/dev/null; wait $P 2>/dev/null || true; wait
[ "$(cat "$T/run/als-auto" 2>/dev/null)" = off ] && ok "als.panel AUTO_BRIGHTNESS change while running: auto off" || bad "panel change not taken: $(cat "$T/run/als-auto" 2>/dev/null)"
rm -f "$PAN" "$T/run/"*; echo "on 17" > "$T/idled"
# 9e. Process starts. A steady light starts no helper process in the loop: no
# cat, grep, sed, awk, date, tail, head, sleep or usleep. The files change only
# when the content changes: als-level and als.state are written again every
# 15 s and 60 s of the clock (tsx-idled needs a level file that is less than
# 30 s old), and at once when the light moves the level.
CNT=$T/cnt; mkdir -p "$CNT"; : > "$T/cnt.log"
for u in cat grep sed awk date tail head sleep usleep mv rm mkfifo; do
	r=$(command -v "$u" 2>/dev/null) || continue
	printf '#!/bin/sh\necho %s >> "%s/cnt.log"\nexec "%s" "$@"\n' "$u" "$T" "$r" > "$CNT/$u"; chmod +x "$CNT/$u"
done
crun() {  # crun LOOPS: the counting wrappers first in PATH, the nap stub is the usleep of $T/bin
	printf 'AUTO_BRIGHTEN_S=0\nAUTO_DARKEN_S=0\nALS_RAMP_MS=10\nALS_START_WAIT=0\n' > "$T/als.conf"
	PATH=$CNT:$T/bin:$PATH TSX_ALS_CONF=$T/als.conf TSX_KIOSK_CONF=$O/etc/kiosk.conf TSX_RUN_DIR=$T/run \
	TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_LOOPS=$1 TSX_ALS_NOW=1000 \
	TSX_ALS_NAP=$T/bin/usleep sh "$ALS" >> "$T/log" 2>&1
}
rm -f "$T/run/"*; echo 17 > "$T/bl/mp3309c/brightness"; echo "on 17" > "$T/idled"; lux 300.0
# The start of the daemon runs a few helpers (the settings). One loop shows that
# part. 76 loops (60 s of the clock) must start no more.
: > "$T/cnt.log"; rm -f "$T/run/"*; crun 1
base=$(grep -vc '^mv$' "$T/cnt.log" || true)
: > "$T/cnt.log"; rm -f "$T/run/"*; crun 76
starts=$(grep -vc '^mv$' "$T/cnt.log" || true); mvs=$(grep -c '^mv$' "$T/cnt.log" || true)
[ "$starts" = "$base" ] && ok "steady light, 76 loops (60 s): no helper process in the loop (start: $base)" \
	|| bad "steady light: $starts helper process starts, $base at start: $(sort "$T/cnt.log" | uniq -c | tr '\n' ' ')"
# als-level: first write + one more every 15 s (4 refreshes); als.state: first + 1 refresh
[ "$mvs" -le 8 ] && [ "$mvs" -ge 4 ] && ok "steady light: $mvs file renames in 60 s (first write and the refreshes only)" || bad "steady light: $mvs renames in 60 s"
[ "$(cat "$T/run/als-level")" = 17 ] && [ "$(st lux)" = 300 ] && ok "steady light: level 17 and 300 lx in the files" || bad "steady light files"
# a new reading changes the state file in the same loop (the report has a 10 % deadband, raw and level are exact)
: > "$T/cnt.log"
cat > "$T/bin2/usleep" <<'STUB'
#!/bin/sh
n=$(cat "$SEQN" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$SEQN"
[ "$n" != 3 ] || echo 2000.0 > "$IIODEV"
STUB
rm -f "$T/run/"* "$SEQN"; lux 300.0
SEQN=$SEQN IIODEV=$T/iio/iio:device0/in_illuminance_input PATH=$T/bin2:$T/bin:$PATH TSX_ALS_CONF=$T/als.conf TSX_KIOSK_CONF=$O/etc/kiosk.conf \
	TSX_RUN_DIR=$T/run TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_LOOPS=4 TSX_ALS_NOW=1000 TSX_ALS_NAP=usleep \
	sh "$ALS" >> "$T/log" 2>&1
[ "$(st raw)" = 2000 ] && [ "$(st level)" = 22 ] && [ "$(cat "$T/run/als-level")" = 22 ] && ok "a new reading is in als.state and als-level in the same loop" || bad "new reading: raw $(st raw) level $(st level)"
lux 300.0
# a file that was removed comes back at the next loop
rm -f "$T/run/"*; crun 2; rm -f "$T/run/als-level" "$T/run/als.state"; crun 1
[ -e "$T/run/als-level" ] && [ -e "$T/run/als.state" ] && ok "removed als-level and als.state come back" || bad "files did not come back"
# ALS_SCALE changes in als.panel while the daemon runs: the next reload uses it (5 loops later)
cat > "$T/bin2/usleep" <<'STUB'
#!/bin/sh
n=$(cat "$SEQN" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$SEQN"
[ "$n" != 2 ] || printf 'ALS_SCALE="2"\n' > "$PAN"
STUB
rm -f "$T/run/"* "$SEQN" "$PAN"; lux 100.0
SEQN=$SEQN PAN=$PAN PATH=$T/bin2:$T/bin:$PATH TSX_ALS_CONF=$T/als.conf TSX_ALS_PANEL=$PAN TSX_KIOSK_CONF=$O/etc/kiosk.conf \
	TSX_RUN_DIR=$T/run TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_LOOPS=8 TSX_ALS_NOW=1000 TSX_ALS_NAP=usleep \
	sh "$ALS" >> "$T/log" 2>&1
[ "$(st lux)" = 200 ] && ok "ALS_SCALE change in als.panel is used within 5 loops (200 lx)" || bad "scale change: lux $(st lux)"
rm -f "$PAN" "$T/run/"*
# a change in kiosk.conf (a copy) while the daemon runs: AUTO_BRIGHTEN_S, taken at the next reload
cp "$O/etc/kiosk.conf" "$T/kc.conf"
cat > "$T/bin2/usleep" <<'STUB'
#!/bin/sh
n=$(cat "$SEQN" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$SEQN"
[ "$n" != 2 ] || printf 'AUTO_BRIGHTEN_S=3\n' >> "$KC"
STUB
rm -f "$T/run/"* "$SEQN"; : > "$T/log"; lux 100.0
printf 'AUTO_BRIGHTEN_S=0\nAUTO_DARKEN_S=0\nALS_START_WAIT=0\n' > "$T/als.conf"
SEQN=$SEQN KC=$T/kc.conf PATH=$T/bin2:$T/bin:$PATH TSX_ALS_CONF=$T/als.conf TSX_KIOSK_CONF=$T/kc.conf \
	TSX_RUN_DIR=$T/run TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_LOOPS=8 TSX_ALS_NOW=1000 TSX_ALS_NAP=usleep \
	sh "$ALS" >> "$T/log" 2>&1
grep -q 'brighter after 3.0 s' "$T/log" && ok "a change in kiosk.conf while running is used within 5 loops" || bad "kiosk.conf change: $(grep response "$T/log" | tr '\n' ' ')"
# The real wait: no TSX_ALS_NAP. The loop waits with read -t and starts no sleep or
# usleep. A TERM ends it at once (the wait does not delay the trap).
: > "$T/cnt.log"; rm -f "$T/run/"*
PATH=$CNT:$T/bin:$PATH TSX_ALS_CONF=$T/als.conf TSX_KIOSK_CONF=$O/etc/kiosk.conf TSX_RUN_DIR=$T/run \
	TSX_IIO_DIR=$T/iio TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled TSX_ALS_NOW=1000 \
	sh -c 'trap "exit 0" TERM; exec sh "$0"' "$ALS" >> "$T/log" 2>&1 &
P=$!; sleep 2.2; t0=$(date +%s%N 2>/dev/null || echo 0); kill $P 2>/dev/null; wait $P 2>/dev/null || true
t1=$(date +%s%N 2>/dev/null || echo 0)
[ -e "$T/run/als.state" ] && ok "real wait: the daemon runs (als.state written)" || bad "real wait: no als.state"
grep -qE '^(sleep|usleep)$' "$T/cnt.log" && bad "real wait: started $(grep -E '^(sleep|usleep)$' "$T/cnt.log" | sort | uniq -c | tr '\n' ' ')" \
	|| ok "real wait: no sleep or usleep process"
[ $(( (t1 - t0) / 1000000 )) -lt 500 ] && ok "real wait: TERM ends the daemon in $(( (t1 - t0) / 1000000 )) ms" || bad "real wait: TERM took $(( (t1 - t0) / 1000000 )) ms"
[ ! -e "$T/run/als-level" ] && ok "real wait: als-level removed at the end" || bad "real wait: als-level stays"
echo 17 > "$T/bl/mp3309c/brightness"; echo "on 17" > "$T/idled"; rm -f "$T/run/"*
# Every discovery payload is valid JSON. An empty payload clears the topic
# of an absent part (for example the LED bar), so it is skipped.
json_ok() {
	n=$(grep '/config ' "$1" | while read -r _ _ t j; do
		[ -n "$j" ] || continue
		echo "$j" | jq -e . >/dev/null 2>&1 || echo "$t"
	done)
	[ -z "$n" ] && ok "$2: discovery payloads are valid JSON" || bad "$2: bad JSON: $n"
}
# 10. MQTT entities (dry run). tsx-mqtt does not touch the hardware: its
# commands go to tsx-panelctl, so a real panelctl daemon runs the (real
# tsx-als, stub amixer) tools here.
mkdir -p "$T/asound/TSW1060"
printf '#!/bin/sh\nexec sh "%s/usr/local/sbin/tsx-panelctl" "$@"\n' "$O" > "$T/bin/tsx-panelctl"; chmod +x "$T/bin/tsx-panelctl"
printf '#!/bin/sh\ncase "$*" in *sget*) echo "  Front Left: 128 [42%%]";; *) echo "AMIXER $*" >&2;; esac\n' > "$T/bin/amixer"; chmod +x "$T/bin/amixer"
PATH=$O/usr/local/sbin:$T/bin:$PATH TSX_RUN_DIR=$T/run TSX_IDLED_STATE=$T/idled TSX_ALS_CONF=$O/etc/tsx/als.conf \
	TSX_ASOUND_DIR=$T/asound TSX_BUTTONS_CONF=$T/buttons.conf TSX_BACKLIGHT_DIR=$T/bl sh "$O/usr/local/sbin/tsx-panelctl" > "$T/pc.log" 2>&1 &
PCPID=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do grep -q "listening on" "$T/pc.log" 2>/dev/null && break; sleep 0.1; done
printf 'NODE_ID=tsx-kiosk\n' > "$T/mqtt.conf"; : > "$T/buttons.conf"
printf 'lux 250\nraw 250\nreport 248\nlevel 16\nauto on\n' > "$T/run/als.state"
echo 'tsx/tsx-kiosk/als_auto/set OFF' | PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T/run \
	TSX_IDLED_STATE=$T/idled TSX_BUTTONS_CONF=$T/buttons.conf TSX_KIOSK_CONF=$O/etc/kiosk.conf TSX_ALS_CONF=$O/etc/tsx/als.conf \
	TSX_BACKLIGHT_DIR=$T/bl PATH=$O/usr/local/sbin:$T/bin:$PATH sh "$O/usr/local/sbin/tsx-mqtt" > "$T/mq" 2>&1 || true
json_ok "$T/mq" "mqtt"
grep -q 'homeassistant/sensor/tsx-kiosk/illuminance/config .*"dev_cla":"illuminance"' "$T/mq" && ok "mqtt: illuminance discovery" || bad "mqtt discovery sensor"
grep -q 'homeassistant/switch/tsx-kiosk/als_auto/config' "$T/mq" && ok "mqtt: auto brightness discovery" || bad "mqtt discovery switch"
grep -q 'tsx/tsx-kiosk/als/lux 248' "$T/mq" && grep -q 'tsx/tsx-kiosk/als_auto/state ON' "$T/mq" && ok "mqtt: lux 248, auto ON published" || bad "mqtt state"
sleep 0.5   # the daemon runs the command a moment after tsx-mqtt sent it
[ "$(cat "$T/run/als-auto" 2>/dev/null)" = off ] && ok "mqtt: als_auto/set OFF -> tsx-panelctl -> tsx-als auto off" || bad "mqtt als_auto command"
# 11. MQTT volume number (fake sound card + amixer stub)
echo 'tsx/tsx-kiosk/volume/set 55' | PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T/run \
	TSX_IDLED_STATE=$T/idled TSX_BUTTONS_CONF=$T/buttons.conf TSX_KIOSK_CONF=$O/etc/kiosk.conf TSX_ASOUND_DIR=$T/asound \
	TSX_BACKLIGHT_DIR=$T/bl sh "$O/usr/local/sbin/tsx-mqtt" > "$T/mv" 2>&1 || true
json_ok "$T/mv" "mqtt volume"
sleep 0.5
grep -q 'homeassistant/number/tsx-kiosk/volume/config' "$T/mv" && grep -q 'tsx/tsx-kiosk/volume/state 42' "$T/mv" && grep -q 'AMIXER -q -c TSW1060 sset Master 55%' "$T/pc.log" \
	&& ok "mqtt: volume number (discovery, state 42 %, set 55 %)" || { bad "mqtt volume"; cat "$T/mv"; }
PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T/run TSX_IDLED_STATE=$T/idled TSX_BUTTONS_CONF=$T/buttons.conf \
	TSX_KIOSK_CONF=$O/etc/kiosk.conf TSX_ASOUND_DIR=$T/none sh "$O/usr/local/sbin/tsx-mqtt" < /dev/null 2>&1 | grep -q volume \
	&& bad "volume published without a sound card" || ok "mqtt: no volume entity without the sound card"
[ $fail = 0 ] && echo "PASS tsx-als" || { echo "--- log"; cat "$T/log"; exit 1; }
