#!/bin/sh
# Test of the Chromium patch tools on a small made-up binary:
#   rootfs/src/chromium-es2/patch-chromium.py (build side)
#   rootfs/overlay/usr/local/sbin/tsx-chromium-es2 (panel side)
# The binary has an ES2 site and one extra site, like the known build.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }
# is NAME WANT GOT
is() { [ "$2" = "$3" ] && ok "$1" || bad "$1: wanted '$2', got '$3'"; }
sha() { sha256sum "$1" | cut -d' ' -f1; }

# The tool reads the sigs.json next to it.
cp "$ROOT/rootfs/src/chromium-es2/patch-chromium.py" "$T/"
PATCH="python3 $T/patch-chromium.py"
printf '%064d\001\002\003\004\140\320%064d\005\006\007\010\143\371\357\152%064d' 0 0 0 > "$T/orig"
printf '%064d\001\002\003\004\000\277%064d\005\006\007\010\143\371\357\152%064d' 0 0 0 > "$T/es2"
printf '%064d\001\002\003\004\000\277%064d\005\006\007\010\143\371\317\152%064d' 0 0 0 > "$T/full"
cat > "$T/sigs.json" <<EOF
{"test": {"sha256_orig": "$(sha "$T/orig")", "sha256_patched": "$(sha "$T/full")", "sha256_es2_only": "$(sha "$T/es2")",
 "offset": "0x44", "context_before": "01020304", "orig": "60d0", "patched": "00bf",
 "extra_sites": [{"offset": "0x8a", "context_before": "05060708", "orig": "63f9ef6a", "patched": "63f9cf6a"}]}}
EOF

echo "== patch-chromium.py"
check() { $PATCH --check "$1" >/dev/null 2>&1; echo $?; }
is "--check: original" 1 "$(check "$T/orig")"
is "--check: ES2 patch alone (older package)" 0 "$(check "$T/es2")"
is "--check: all sites" 0 "$(check "$T/full")"
cp "$T/orig" "$T/other"; printf x >> "$T/other"
is "--check: unknown" 2 "$(check "$T/other")"
for from in orig es2; do
	cp "$T/$from" "$T/bin"
	$PATCH --sidecar "$T/record" "$T/bin" >/dev/null
	is "patch from $from" "$(sha "$T/full")" "$(sha "$T/bin")"
done
for from in es2 full; do
	cp "$T/$from" "$T/bin"
	$PATCH --revert --sidecar "$T/none" "$T/bin" >/dev/null
	is "--revert from $from" "$(sha "$T/orig")" "$(sha "$T/bin")"
done

echo "== tsx-chromium-es2"
# A pidof that finds nothing: the test must not depend on a running Chromium.
mkdir "$T/path"; printf '#!/bin/sh\nexit 1\n' > "$T/path/pidof"; chmod +x "$T/path/pidof"
tool() { PATH="$T/path:$PATH" TSX_ES2_MARKER="$T/$1" TSX_ES2_BINARY="$T/bin" sh "$ROOT/rootfs/overlay/usr/local/sbin/tsx-chromium-es2" "$2" >/dev/null 2>&1; echo $?; }
cp "$T/full" "$T/bin"
is "check" 0 "$(tool record check)"
is "status" 0 "$(tool record status)"
is "revert: exit" 0 "$(tool record revert)"
is "revert: all sites" "$(sha "$T/orig")" "$(sha "$T/bin")"
is "check after revert" 1 "$(tool record check)"
is "apply: exit" 0 "$(tool record apply)"
is "apply: all sites" "$(sha "$T/full")" "$(sha "$T/bin")"
cp "$T/es2" "$T/bin"
is "revert with an extra site in the wrong state: exit" 1 "$(tool record revert)"
is "revert with an extra site in the wrong state: nothing written" "$(sha "$T/es2")" "$(sha "$T/bin")"
# The record of an older package has no EXTRA_SITES.
grep -v '^EXTRA_SITES=' "$T/record" | sed "s/^SHA256_PATCHED=.*/SHA256_PATCHED='$(sha "$T/es2")'/" > "$T/record-old"
is "older record: revert" 0 "$(tool record-old revert)"
is "older record: original" "$(sha "$T/orig")" "$(sha "$T/bin")"
is "older record: apply" 0 "$(tool record-old apply)"
is "older record: ES2 patch" "$(sha "$T/es2")" "$(sha "$T/bin")"

[ $fail = 0 ] && echo "PASS test-chromium-es2" || { echo "FAIL test-chromium-es2"; exit 1; }
