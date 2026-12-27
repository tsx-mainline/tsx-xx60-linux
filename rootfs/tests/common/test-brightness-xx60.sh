#!/bin/bash
# Host test: the sensor daemon tsx-sensors of tsx-linux-common with the real
# xx60 board files. The daemon has no built-in numbers. The xx60 gets them from
# rootfs/overlay/etc/tsx/als.conf (the start curve ALS_CURVE) and from
# panel-board.conf (BACKLIGHT_MAX 23, BACKLIGHT_MIN 1). The xx60 backlight
# device (mp3309c) allows 0 to 31, so the board value is the limit. It needs no
# panel. The daemon part needs cargo, or a binary in TSX_SENSORS_BIN.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
ALS=$XX60/rootfs/overlay/etc/tsx/als.conf
PID=
T=$(mktemp -d); trap '[ -z "$PID" ] || kill $PID 2>/dev/null; rm -rf "$T"' EXIT
N=0 F=0
ok()  { N=$((N + 1)); echo "  ok: $*"; }
bad() { F=$((F + 1)); echo "  FAIL: $*"; }
eq() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (got '$1', want '$2')"; fi; }

echo "== the xx60 board files =="
eq "$(sed -n 's/^ALS_CURVE=//p' "$ALS" | tr -d '"')" "0:3 5:5 20:8 80:12 300:17 1000:21 3000:23" "als.conf: the xx60 start curve"
eq "$(sed -n 's/^BACKLIGHT_MAX=//p' "$XX60_PANEL_BOARD")" 23 "panel-board.conf: BACKLIGHT_MAX 23"
eq "$(sed -n 's/^BACKLIGHT_MIN=//p' "$XX60_PANEL_BOARD")" 1 "panel-board.conf: BACKLIGHT_MIN 1"
eq "$(sed -n 's/^BRIGHTNESS_DAY=//p' "$XX60_PANEL_BOARD")" 17 "panel-board.conf: BRIGHTNESS_DAY 17"

eq "$(sed -n 's/^ALS_WATCH=//p' "$XX60_PANEL_BOARD")" 1 "panel-board.conf: ALS_WATCH 1"
eq "$(sed -n 's/^RAMP_AUTO_STEP_MS=//p' "$XX60_PANEL_BOARD")" 60 "panel-board.conf: RAMP_AUTO_STEP_MS 60"
eq "$(sh -c '. "$1"; echo "$TSX_CONFIG_RELOAD"' sh "$TSX_BOARD_CONF")" tsx-sensors "board.sh: tsx-config reloads tsx-sensors"

BIN=${TSX_SENSORS_BIN:-} why=
if [ -z "$BIN" ]; then
	if why=$(cd "$COMMON" && . tests/lib/rust.sh && rust_ok); then
		CARGO_TARGET_DIR=$T/target cargo build --quiet --release --locked --offline --manifest-path "$COMMON/sensors/Cargo.toml" || bad "cargo build"
		BIN=$T/target/release/tsx-sensors
	fi
fi
if [ -n "$BIN" ]; then
echo "== the daemon with the xx60 files =="
R=$T/run DEV=$T/iio/iio:device0; mkdir -p "$R" "$DEV" "$T/bl/dev"
echo max44009 > "$DEV/name"; echo 150 > "$DEV/in_illuminance_input"
: > "$T/kiosk.conf"; echo "on 12" > "$T/idled.state"
printf 'level 12\nbase 14\noffset -2\noverride 0\n' > "$R/brightness.state"
echo 12 > "$T/bl/dev/brightness"; echo 31 > "$T/bl/dev/max_brightness"
export TSX_RUN_DIR=$R TSX_ALS_CONF=$ALS TSX_KIOSK_CONF=$T/kiosk.conf TSX_PANEL_BOARD_CONF=$XX60_PANEL_BOARD \
	TSX_IIO_DIR=$T/iio TSX_SYS_INPUT=$T/none TSX_BACKLIGHT_DIR=$T/bl TSX_IDLED_STATE=$T/idled.state \
	TSX_LEARN_FILE=$T/learn.json TSX_STATE_DIR=$T TSX_LEARN_HOLD_S=0.5 TSX_LEARN_GRACE_S=0.3 TSX_BLANK=true
eq "$("$BIN" --levels 0 5 20 80 300 1000 3000 90000 | awk '{ printf "%d ", $2 + 0.5 }')" "3 5 8 12 17 21 23 23 " "the levels of the xx60 curve, and never above 23"
TSX_PROC=$T/none sh "$XX60_HW" detect >/dev/null
eq "$(sed -n 's/^LIGHT=//p' "$R/hw.conf")" yes "tsx-hw: LIGHT=yes"
mv "$DEV" "$T/late"
"$BIN" --probe && ok "a light sensor that is not there yet: the daemon starts and waits" || bad "probe without the sensor: exit $?"
mv "$T/late" "$DEV"
"$BIN" 2> "$T/daemon.log" &
PID=$!
for _ in $(seq 1 50); do [ -s "$R/als-level" ] && break; sleep 0.1; done
eq "$(cat "$R/als-level" 2>/dev/null)" 14 "150 lux: level 14 at the start"
sleep 0.5; echo -2 > "$R/brightness-offset"
for _ in $(seq 1 80); do [ -s "$T/learn.json" ] && break; sleep 0.1; done
eq "$("$BIN" --levels 150)" "150 12.000" "a held offset becomes a point: level 12 at 150 lux"
for _ in $(seq 1 30); do [ "$(cat "$R/als-level")" = 12 ] && break; sleep 0.1; done
eq "$(cat "$R/als-level")" 12 "the daemon uses the learned level"
kill $PID; wait $PID 2>/dev/null; PID=
else
	echo "  SKIPPED the daemon part: $why"
fi

echo "== $N ok, $F failed =="
[ "$F" = 0 ] && echo "PASS common/test-brightness-xx60" || { echo "FAIL common/test-brightness-xx60"; exit 1; }
