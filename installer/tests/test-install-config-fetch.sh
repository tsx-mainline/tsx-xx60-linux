#!/bin/bash
# Host test: the installer gets tsx-config by itself (tsx_config_stage in
# installer/lib/tsx-config-prompt.sh). A stub curl stands for GitHub, so the
# test needs no network, no panel and no checkout of tsx-linux-common.
set -uo pipefail
TOP=$(cd "$(dirname "$0")/../.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
N=0 F=0
ok() { echo "  ok: $*"; N=$((N+1)); }
bad() { echo "  FAIL: $*"; F=$((F+1)); }
unset TSX_COMMON TSX_CONFIG_BIN
REF=$(grep -v -e '^#' -e '^$' "$TOP/COMMON_REF")
R=$W/repo; mkdir -p "$R/installer/lib" "$R/rootfs/overlay/usr/local/lib" "$W/bin"
cp "$TOP/COMMON_REF" "$R/"; cp "$TOP/installer/lib/tsx-config-prompt.sh" "$R/installer/lib/"
cp -r "$TOP/rootfs/overlay/usr/local/lib/tsx" "$R/rootfs/overlay/usr/local/lib/"
cat > "$W/bin/curl" <<'STUB'
#!/bin/sh
echo "$*" >> "$CALLS"
while [ $# -gt 1 ]; do [ "$1" != -o ] || out=$2; shift; done
case "$MODE" in
good) printf '#!/bin/sh\necho stub-config\n' > "$out";;
html) echo '<html>log in</html>' > "$out";;
*) exit 22;;
esac
STUB
chmod +x "$W/bin/curl"
export CALLS=$W/calls
CACHE=$R/installer/out/tsx-config-$REF
go() {  # go MODE: source the file in a fresh shell and run the tsx-config it finds
	: > "$CALLS"
	OUT=$(MODE=$1 TMPDIR=$W PATH="$W/bin:$PATH" bash -c '. "$1"; "$TSX_CONFIG_BIN"; rm -rf "$TSX_CONFIG_STAGE"' _ "$R/installer/lib/tsx-config-prompt.sh" 2>&1); RC=$?
}
go fail
[ $RC = 2 ] && case "$OUT" in *"could not download"*"--common DIR"*) true;; *) false;; esac && ok "no internet: a clear stop" || bad "offline: rc $RC: $OUT"
go html
[ $RC = 2 ] && [ ! -e "$CACHE" ] && ok "a login page is refused and not kept" || bad "html: rc $RC: $OUT"
ls -d "$W"/tmp.* >/dev/null 2>&1 && bad "a temporary folder is left after a failure" || ok "no temporary folder is left after a failure"
go good
[ $RC = 0 ] && case "$OUT" in *stub-config) true;; *) false;; esac && ok "the download is used" || bad "download: rc $RC: $OUT"
grep -q "/tsx-mainline/tsx-linux-common/$REF/base/usr/local/sbin/tsx-config" "$CALLS" && ok "the URL has the tag of COMMON_REF ($REF)" || bad "URL: $(cat "$CALLS")"
go fail
[ $RC = 0 ] && [ ! -s "$CALLS" ] && ok "the next run uses the kept copy, with no download" || bad "cache: rc $RC: $OUT"
echo v9.9.9 > "$R/COMMON_REF"
go good
grep -q /v9.9.9/ "$CALLS" && ok "a new tag in COMMON_REF downloads again" || bad "new tag: $(cat "$CALLS")"
mkdir -p "$W/common/base/usr/local/sbin"; printf '#!/bin/sh\necho from-checkout\n' > "$W/common/base/usr/local/sbin/tsx-config"; chmod +x "$W/common/base/usr/local/sbin/tsx-config"
export TSX_COMMON=$W/common; go fail
[ "$OUT" = from-checkout ] && [ ! -s "$CALLS" ] && ok "TSX_COMMON uses the checkout, with no download" || bad "TSX_COMMON: $OUT"
echo "== $N ok, $F failed"
[ $F = 0 ] && echo PASS test-install-config-fetch || echo FAIL test-install-config-fetch
exit $F
