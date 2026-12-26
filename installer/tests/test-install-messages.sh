#!/bin/bash
# Host test: the messages of the install path name the real source of the root
# image, and the readback shows live progress. No docker, no root, no panel.
#   1. tsx-rescue-install check/run (a copy with the device and card lookups
#      replaced by plain files, run under busybox sh like the rescue):
#      - push (--root-via push, or no option and no running staged install):
#        the texts say that the host streams over this ssh connection
#      - stage and stick (--root-via stage|stick, or no option while
#        tsx-rescue-staged is running): the texts say that the image comes from
#        root.img.gz in RAM, and they do not name the host or an ssh connection
#      - the bundle check runs once: the run step does not read the files
#        again after the check step, unless a file changed
#   2. the readback (tsx_write_verify, tsx_read_sha) shows live progress lines
#      and the bar file of the rescue screen, and sets the state of the screen
#   3. the ledstock line, the end line of the installer and the root login note
#   4. KIOSK_URL of kiosk-url.txt goes into a full, a short or a missing
#      kiosk.conf (the lines of the script run on a plain folder)
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
LIB="$HERE/lib/tsx-rescue.sh"
for t in busybox python3 sha256sum gzip; do
	command -v "$t" >/dev/null 2>&1 || { echo "SKIPPED test-install-messages: no $t on this host"; exit 0; }
done
busybox mkfifo --help >/dev/null 2>&1 || { echo "SKIPPED test-install-messages: busybox has no mkfifo"; exit 0; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
N=0 F=0
ok() { echo "  ok: $*"; N=$((N+1)); }
bad() { echo "  FAIL: $*"; F=$((F+1)); }
MIB=1048576

# ---- a payload and a bundle ------------------------------------------------
B=$W/b; mkdir -p "$B"
head -c $((8 * MIB)) /dev/urandom > "$W/root.img"
head -c 300000 /dev/urandom > "$B/boot.img"
ROOT_SHA=$(sha256sum < "$W/root.img" | cut -d' ' -f1); BOOT_SHA=$(sha256sum < "$B/boot.img" | cut -d' ' -f1)
printf 'format=tsx-rescue-install-1\nroot_bytes=%s\nroot_sha256=%s\nboot_sha256=%s\nkernel_flavor=lts\n' \
	"$(stat -c %s "$W/root.img")" "$ROOT_SHA" "$BOOT_SHA" > "$B/manifest"
cp "$LIB" "$B/tsx-rescue.sh"
head -c $((16 * MIB)) /dev/zero > "$W/emmcp7"; head -c $((16 * MIB)) /dev/zero > "$W/emmcp8"; : > "$W/emmcboot0"

# ---- a copy of tsx-rescue-install that runs on plain files ------------------
# The real script needs block devices, /sys and the card. The copy reads
# plain files instead. Everything that prints a message stays as it is.
cat > "$W/fake-lib.sh" <<EOF
tsx_find_disk() { WHOLE=$W/card P1=$W/card1 P4=$W/card4 TSX_DISK_LAYOUT=card; return 0; }
EOF
sed -e "s#/usr/share/tsx/tsx-lib.sh#$W/fake-lib.sh#" \
	-e 's#\[ -b "\$EBOOT" \] && \[ -b "\$EROOT" \]#[ -e "$EBOOT" ] \&\& [ -e "$EROOT" ]#' \
	-e 's#^GOT_ROOT_SECT=.*#GOT_ROOT_SECT=$(( $(stat -c %s "$EROOT") / 512 ))#' \
	"$HERE/steps/tsx-rescue-install" > "$W/rescue-install"
grep -q "$W/fake-lib.sh" "$W/rescue-install" && grep -q 'stat -c %s "\$EROOT"' "$W/rescue-install" && grep -q '\[ -e "\$EBOOT" \]' "$W/rescue-install" \
	&& ok "the test copy of tsx-rescue-install is made (3 replacements)" || bad "the sed did not match: the script changed"
mkdir -p "$W/stub"
printf '#!/bin/sh\nexit 0\n' > "$W/stub/blkdiscard"; chmod +x "$W/stub/blkdiscard"
ri() {  # RUNDIR ARGS...: run the copy under busybox sh, output on stdout
	local rd=$1; shift
	mkdir -p "$rd"
	PATH="$W/stub:$PATH" TSX_RUN=$rd TSX_STATUS=$rd/state TSX_EMMC=$W/emmc TSX_BOOT0=$W/emmcboot0 \
		TSX_PROGRESS_FILE=$rd/progress TSX_PR_DD_TICK=1 busybox sh "$W/rescue-install" "$@" 2>&1
}
nohost() {  # TEXT: no mention of the host or of an ssh connection
	case "$1" in *"from the host"*|*"ssh connection"*|*"streams"*) return 1;; *) return 0;; esac
}

echo "== 1. tsx-rescue-install check: the text of each mode"
OUT=$(ri "$W/r1" check "$B" --root-from - --root-via push)
case "$OUT" in *"The run step receives root.img from the host over this ssh connection"*"bundle OK"*"check OK"*) ok "push: the host sends root.img over this ssh connection";; *) bad "push: $OUT";; esac
OUT=$(ri "$W/r2" check "$B" --root-from - --root-via stage)
case "$OUT" in *"The run step unpacks root.img.gz from RAM"*"bundle OK"*"check OK"*) ok "stage: root.img.gz from RAM";; *) bad "stage: $OUT";; esac
nohost "$OUT" && ok "stage: no host, no ssh connection, no streams in the output" || bad "stage names the host: $OUT"
OUT=$(ri "$W/r3" check "$B" --root-from - --root-via stick)
case "$OUT" in *"unpacks root.img.gz from RAM"*"check OK"*) nohost "$OUT" && ok "stick: root.img.gz from RAM, no host" || bad "stick names the host: $OUT";; *) bad "stick: $OUT";; esac
OUT=$(ri "$W/r4" check "$B" --root-from -)
case "$OUT" in *"receives root.img from the host"*) ok "no --root-via and no staged run: push";; *) bad "default: $OUT";; esac
mkdir -p "$W/r5"; echo running > "$W/r5/tsx-staged.state"
OUT=$(ri "$W/r5" check "$B" --root-from -)
case "$OUT" in *"unpacks root.img.gz from RAM"*) nohost "$OUT" && ok "no --root-via while tsx-rescue-staged runs (an older rescue): stage" || bad "names the host: $OUT";; *) bad "staged default: $OUT";; esac
OUT=$(ri "$W/r6" check "$B" --root-from - --root-via bogus)
case "$OUT" in *"--root-via needs push, stage or stick, not bogus"*) ok "a bad --root-via value is refused";; *) bad "bogus: $OUT";; esac
OUT=$(ri "$W/r7" check "$B" --root-from "$W/root.img")
case "$OUT" in *"checking the bundle (sha256 of $W/root.img and boot.img)"*) nohost "$OUT" && ok "a root FILE on the panel: the text names the file, not the host" || bad "file mode names the host: $OUT";; *) bad "file: $OUT";; esac

echo "== 2. tsx-rescue-install run: the root source line in each mode"
for via in push stage stick; do
	rm -f "$W/emmcp8"; head -c $((16 * MIB)) /dev/zero > "$W/emmcp8"
	OUT=$(ri "$W/r8$via" check "$B" --root-from - --root-via $via; cat "$W/root.img" | ri "$W/r8$via" run "$B" --yes --root-from - --root-via $via)
	case "$via" in
	push) case "$OUT" in *"receiving root.img from the host over this ssh connection"*) ok "push: receiving root.img from the host over this ssh connection";; *) bad "push run: $OUT";; esac;;
	stage) case "$OUT" in *"writing root.img from root.img.gz in RAM (unpacked on the panel)"*) nohost "$OUT" && ok "stage: writing root.img from root.img.gz in RAM, no host" || bad "stage run names the host: $OUT";; *) bad "stage run: $OUT";; esac;;
	stick) case "$OUT" in *"the stage came from the USB stick"*) nohost "$OUT" && ok "stick: the stage came from the USB stick, no host" || bad "stick run names the host: $OUT";; *) bad "stick run: $OUT";; esac;;
	esac
	case "$OUT" in *"WRITE-RESULT name=root "*"sha256=$ROOT_SHA ok=1"*) ok "$via: the root was written and read back";; *) bad "$via: no good WRITE-RESULT: $OUT";; esac
done

echo "== 3. the bundle check runs once"
OUT=$(ri "$W/r9" check "$B" --root-from "$W/root.img"; ri "$W/r9" run "$B" --yes --root-from "$W/root.img")
[ "$(printf '%s\n' "$OUT" | grep -c 'checking the bundle')" = 1 ] && ok "check, then run: one \"checking the bundle\" line" || bad "checks: $(printf '%s\n' "$OUT" | grep 'checking the bundle')"
case "$OUT" in *"the check step verified the bundle"*"did not change: not read again"*) ok "the run step says why it does not read the files again";; *) bad "no reason line: $OUT";; esac
cp "$B/boot.img" "$W/boot.keep"; head -c 100 /dev/urandom | dd of="$B/boot.img" bs=1 seek=50 conv=notrunc 2>/dev/null; touch -d '2030-01-01' "$B/boot.img"
OUT=$(ri "$W/r9" run "$B" --yes --root-from "$W/root.img")
case "$OUT" in *"boot.img sha256 mismatch"*) ok "a file that changed after the check is checked again (and refused)";; *) bad "changed boot.img: $OUT";; esac
cp "$W/boot.keep" "$B/boot.img"
OUT=$(ri "$W/r10" run "$B" --yes --root-from "$W/root.img")
case "$OUT" in *"checking the bundle (sha256 of"*"bundle OK"*) ok "a run with no check step before it checks the bundle itself";; *) bad "run alone: $OUT";; esac

echo "== 4. the readback shows live progress"
# A slow sha256sum (one MiB each 0.4 s) makes the readback long enough to see.
mkdir -p "$W/slow"
cat > "$W/slow/sha256sum" <<'EOF'
#!/bin/sh
exec python3 -I -c 'import hashlib, sys, time
h = hashlib.sha256()
while True:
    b = sys.stdin.buffer.read(1048576)
    if not b: break
    h.update(b); time.sleep(0.4)
print(h.hexdigest() + "  -")'
EOF
chmod +x "$W/slow/sha256sum"
mkdir -p "$W/run4"; : > "$W/dev4"
echo "stale" > "$W/run4/progress"
(
	export PHASEF=$W/run4/phase PATH="$W/slow:$PATH" TSX_RUN=$W/run4 TSX_PROGRESS_FILE=$W/run4/progress TSX_PR_DD_TICK=1
	busybox sh -c '. "$1"; tsx_wv_phase() { echo "$1" > "$PHASEF"; }; tsx_write_verify "$2" "$3" "$4" "$5" root "eMMC root"' \
		sh "$LIB" "$W/dev4" "$W/root.img" "$((8 * MIB))" "$ROOT_SHA" > "$W/rb.out" 2>&1
) &
SP=$!
n=0; SEEN=
while kill -0 $SP 2>/dev/null && [ $n -lt 100 ]; do
	P=$(cat "$W/run4/progress" 2>/dev/null)
	case "$P" in *"eMMC root readback") SEEN="$SEEN|$P";; esac
	sleep 0.1; n=$((n + 1))
done
wait $SP; OUT=$(cat "$W/rb.out")
case "$OUT" in *"reading back eMMC root to check the sha256 (8 MiB)"*) ok "a line says that the readback starts";; *) bad "no start line: $OUT";; esac
printf '%s\n' "$OUT" | grep -Eq '^  eMMC root readback: [1-7]/8 MiB \([0-9]+%\)' && ok "progress line of the readback: $(printf '%s\n' "$OUT" | grep -m1 'readback: ' | sed 's/^ *//')" || bad "no readback progress line: $OUT"
case "$SEEN" in *"0 0 $((8 * MIB)) eMMC root readback"*) ok "the rescue screen bar file shows the readback from 0%";; *) bad "bar file during readback: '$SEEN'";; esac
case "$SEEN" in *"|"[1-9]*" 0 $((8 * MIB)) eMMC root readback"*) ok "the bar file moves during the readback";; *) bad "bar file did not move: '$SEEN'";; esac
[ ! -e "$W/run4/progress" ] && [ ! -e "$W/run4/tsx-readback.fifo" ] && ok "the bar file and the fifo are gone afterwards" || bad "files left: $(ls "$W/run4")"
[ "$(cat "$W/run4/phase" 2>/dev/null)" = "verifying eMMC root (readback)" ] && ok "the status screen state says: verifying eMMC root (readback)" || bad "phase: '$(cat "$W/run4/phase" 2>/dev/null)'"
case "$OUT" in *"WRITE-RESULT name=root bytes=$((8 * MIB)) sha256=$ROOT_SHA ok=1"*) ok "the result line is the same as before (ok=1, sha256 equal)";; *) bad "result: $OUT";; esac
# a wrong image: the readback finds it and the result says ok=0
head -c $((8 * MIB)) /dev/urandom > "$W/other.img"
OUT=$(PATH="$W/slow:$PATH" TSX_RUN=$W/run4 TSX_PROGRESS_FILE=$W/run4/progress TSX_PR_DD_TICK=1 busybox sh -c '. "$1"; tsx_write_verify "$2" "$3" "$4" "$5" root "eMMC root"' sh "$LIB" "$W/dev4" "$W/other.img" "$((8 * MIB))" "$ROOT_SHA" 2>&1); rc=$?
[ $rc != 0 ] && case "$OUT" in *"WRITE-RESULT name=root "*" ok=0"*) true;; *) false;; esac && ok "a wrong image still fails the readback (rc $rc, ok=0)" || bad "wrong image: rc $rc $OUT"
# a short image (bytes smaller than a whole MiB multiple): head -c cuts, no hang
head -c $((3 * MIB + 5)) "$W/root.img" > "$W/short.img"; SSHA=$(sha256sum < "$W/short.img" | cut -d' ' -f1)
OUT=$(TSX_RUN=$W/run4 TSX_PROGRESS_FILE=$W/run4/progress busybox sh -c '. "$1"; tsx_write_verify "$2" "$3" "$4" "$5" root' sh "$LIB" "$W/dev4" "$W/short.img" "$((3 * MIB + 5))" "$SSHA" 2>&1); rc=$?
[ $rc = 0 ] && ok "a size that is not a whole MiB verifies too" || bad "short size: rc $rc $OUT"

echo "== 5. the staged runner passes the source to tsx-rescue-install"
grep -q 'VIA=stage; \[ "\$FROM" = stick \] && VIA=stick' "$HERE/steps/tsx-rescue-staged" \
	&& [ "$(grep -c -- '--root-via "\$VIA"' "$HERE/steps/tsx-rescue-staged")" = 2 ] \
	&& ok "check and run both get --root-via stage (stick for a USB stick)" || bad "the runner does not pass --root-via"

echo "== 6. the other texts"
grep -q 'ledstock: the stock system of this panel has no LED bar firmware image (.*). The install checks the copy on tsxdata next' "$HERE/lib/tsx-ledstock.sh" \
	&& ok "ledstock: the stock system has none, the copy on tsxdata is checked next" || bad "ledstock text"
# the end line: the case block of tsx-install-mainline, for each source
BLK=$(sed -n '/^case "\$ROOT_LOGIN_SRC" in$/,/^esac$/p' "$HERE/tsx-install-mainline")
for src in given kept none; do
	T=$(ROOT_LOGIN_SRC=$src bash -c "$BLK"$'\necho "$LOGIN_TXT"')
	case "$src:$T" in
	given:"the root password or SSH key that you gave") ok "end line, login given in this run: $T";;
	kept:"the root password or SSH key in the panel.conf of the panel") ok "end line, panel.conf kept: $T";;
	none:"the root login that the panel has") ok "end line, no panel.conf: $T";;
	*) bad "end line $src: '$T'";;
	esac
done
grep -q 'ssh root@\$PANEL (\$LOGIN_TXT)' "$HERE/tsx-install-mainline" && ! grep -q 'the root password that you gave, or your SSH key' "$HERE/tsx-install-mainline" \
	&& ok "the end line uses the text of the run" || bad "the end line is fixed text"
. "$HERE/lib/tsx-config-prompt.sh"
export TSX_CONFIG_BIN=${TSX_CONFIG_BIN:-}
if [ -z "$TSX_CONFIG_BIN" ] && [ -x "${TSX_COMMON:-/nonexistent}/tsx-config/tsx-config" ]; then TSX_CONFIG_BIN=$TSX_COMMON/tsx-config/tsx-config; fi
printf 'ROOT_PASSWORD_HASH="x"\n' > "$W/pc.conf"
if [ -n "$TSX_CONFIG_BIN" ] && TSX_CONF="$W/pc.conf" "$TSX_CONFIG_BIN" get ROOT_PASSWORD_HASH >/dev/null 2>&1; then
	OUT=$(tsx_config_print_root_login "$W/pc.conf" given 2>&1)
	case "$OUT" in *"the password that you gave is set"*) ok "root login note, given: that you gave";; *) bad "note given: $OUT";; esac
	OUT=$(tsx_config_print_root_login "$W/pc.conf" kept 2>&1)
	case "$OUT" in *"the password in the panel.conf of the panel is set"*) case "$OUT" in *"you gave"*) bad "kept note says you gave: $OUT";; *) ok "root login note, kept: no \"you gave\"";; esac;; *) bad "note kept: $OUT";; esac
else
	echo "  SKIPPED: no tsx-config for the root login note (set TSX_COMMON)"
fi

echo "== 4. tsx-rescue-install: KIOSK_URL in the new root"
STEP=$(sed -n '/^if \[ -f "\$B\/kiosk-url.txt" \]/,/^fi$/p' "$HERE/steps/tsx-rescue-install")
[ -n "$STEP" ] && ok "the KIOSK_URL lines of tsx-rescue-install are in the test" || bad "cannot cut the KIOSK_URL lines"
URL='https://ha.example.org/lovelace/0?a=1&b=2|3'
printf '%s\n' "$URL" > "$B/kiosk-url.txt"
kurl() {  # MNT: run the lines on the root folder MNT
	B=$B MNT=$1 busybox sh -euc 'say() { echo "$*"; }
'"$STEP" 2>&1
}
for c in full short defaults console; do mkdir -p "$W/k-$c/etc"; done
printf 'KIOSK_URL=""\nBLANK_TIMEOUT=60\n' > "$W/k-full/etc/kiosk.conf"
printf '# kiosk.conf: your changes\nBLANK_TIMEOUT=60' > "$W/k-short/etc/kiosk.conf"   # no newline at the end
mkdir -p "$W/k-defaults/usr/local/share/tsx/defaults"; echo 'KIOSK_URL=""' > "$W/k-defaults/usr/local/share/tsx/defaults/kiosk.conf"
chmod 600 "$W/k-short/etc/kiosk.conf"
for c in full short defaults; do
	OUT=$(kurl "$W/k-$c")
	[ "$(grep '^KIOSK_URL=' "$W/k-$c/etc/kiosk.conf" 2>/dev/null)" = "KIOSK_URL=\"$URL\"" ] && ok "$c: one KIOSK_URL line with the URL" || bad "$c: $(cat "$W/k-$c/etc/kiosk.conf" 2>/dev/null): $OUT"
done
grep -qx 'BLANK_TIMEOUT=60' "$W/k-short/etc/kiosk.conf" && [ "$(stat -c %a "$W/k-short/etc/kiosk.conf")" = 600 ] \
	&& ok "short: the other line and the mode stay" || bad "short: $(stat -c %a "$W/k-short/etc/kiosk.conf") $(cat "$W/k-short/etc/kiosk.conf")"
OUT=$(kurl "$W/k-console")
[ ! -e "$W/k-console/etc/kiosk.conf" ] && case "$OUT" in *"WARNING: the new root has no kiosk"*) ok "console: a warning, no kiosk.conf";; *) bad "console: $OUT";; esac || bad "console: a kiosk.conf was made"

echo "== $N ok, $F failed"
[ $F = 0 ] && echo PASS test-install-messages || echo FAIL test-install-messages
exit $F
