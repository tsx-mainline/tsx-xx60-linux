#!/bin/sh
# Host test of the command tsx-als of the xx60 board and of the light sensor
# entities of tsx-mqtt (dry-run mode) of tsx-linux-common. The daemon
# tsx-sensors has its own test in tsx-linux-common, and test-brightness-xx60.sh
# runs it with the board files. No compiler needed. busybox/dash sh.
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
mkdir -p "$T/bl/mp3309c" "$T/run" "$T/bin"; : > "$T/cmds"
printf '#!/bin/sh\necho "tsx-config $*" >> "%s/cmds"\n[ ! -e "%s/config-fails" ]\n' "$T" "$T" > "$T/bin/tsx-config"; chmod +x "$T/bin/tsx-config"
echo 17 > "$T/bl/mp3309c/brightness"; echo "on 17" > "$T/idled"
fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
als() { PATH=$T/bin:$PATH TSX_RUN_DIR=$T/run sh "$ALS" "$@"; }

# 1. the command
als status | grep -qx 'tsx-sensors not running' && ok "status without the daemon" || bad "status without als.state"
als lux >/dev/null 2>&1 && bad "lux without a reading: exit 0" || ok "lux without a reading fails"
printf 'raw 250.00\nreport 248.0\nauto on\n' > "$T/run/als.state"; echo 9 > "$T/run/brightness"
[ "$(als lux)" = 250.00 ] && ok "lux: the last reading" || bad "lux: $(als lux)"
als status | grep -qx 'manual override 9' && ok "status shows a manual level" || bad "status"
echo 3 > "$T/run/brightness-offset"
[ "$(als auto off)" = "auto off" ] && [ "$(tr '\n' '|' < "$T/cmds")" = "tsx-config set AUTO_BRIGHTNESS off|tsx-config apply|" ] && ok "auto off: saves and applies AUTO_BRIGHTNESS" || bad "auto off: $(cat "$T/cmds")"
[ "$(cat "$T/run/brightness")" = 9 ] && ok "auto off keeps the manual level" || bad "auto off removed the level"
als auto on >/dev/null && [ ! -e "$T/run/brightness" ] && [ ! -e "$T/run/brightness-offset" ] && ok "auto on drops the manual level and offset" || bad "auto on left a manual level"
: > "$T/config-fails"; als auto on >/dev/null 2>&1 && bad "a failure of tsx-config: exit 0" || ok "a failure of tsx-config: exit 1"; rm -f "$T/config-fails"
als auto >/dev/null 2>&1 && bad "auto without a value: exit 0" || ok "auto without a value fails"
rm -f "$T/run/"*; : > "$T/cmds"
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
printf 'raw 250.00\nreport 248.0\nauto on\nscale 1.00\nlearned 0\n' > "$T/run/als.state"
echo 'tsx/tsx-kiosk/als_auto/set OFF' | PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T/run \
	TSX_IDLED_STATE=$T/idled TSX_BUTTONS_CONF=$T/buttons.conf TSX_KIOSK_CONF=$O/etc/kiosk.conf TSX_ALS_CONF=$O/etc/tsx/als.conf \
	TSX_BACKLIGHT_DIR=$T/bl PATH=$O/usr/local/sbin:$T/bin:$PATH sh "$O/usr/local/sbin/tsx-mqtt" > "$T/mq" 2>&1 || true
json_ok "$T/mq" "mqtt"
grep -q 'homeassistant/sensor/tsx-kiosk/illuminance/config .*"dev_cla":"illuminance"' "$T/mq" && ok "mqtt: illuminance discovery" || bad "mqtt discovery sensor"
grep -q 'homeassistant/switch/tsx-kiosk/als_auto/config' "$T/mq" && ok "mqtt: auto brightness discovery" || bad "mqtt discovery switch"
grep -q 'tsx/tsx-kiosk/als/lux 248.0$' "$T/mq" && grep -q 'tsx/tsx-kiosk/als_auto/state ON' "$T/mq" && ok "mqtt: lux 248, auto ON published" || bad "mqtt state"
sleep 0.5   # the daemon runs the command a moment after tsx-mqtt sent it
grep -qx 'tsx-config set AUTO_BRIGHTNESS off' "$T/cmds" && grep -qx 'tsx-config apply' "$T/cmds" && ok "mqtt: als_auto/set OFF -> tsx-panelctl -> tsx-als auto off" || bad "mqtt als_auto command"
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
[ $fail = 0 ] && echo "PASS tsx-als" || { exit 1; }
