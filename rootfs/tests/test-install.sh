#!/bin/bash
# Host end-to-end test of install.sh / uninstall.sh on a loop device with the
# exact Crestron MBR (tests/crestron-mbr.sfdisk, from the 2026-09-25 backup).
# Needs docker --privileged (losetup). Uses a sparse 3.7 GiB file in $TMPDIR.
# The --url checks use small stand-in roots. Without a built rootfs
# (rootfs/out/rootfs.tar.gz), the whole test runs on a stand-in root.
# Usage: tests/test-install.sh
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
W=${TMPDIR:-/tmp}/tsx-install-test; rm -rf "$W"; mkdir -p "$W"
trap 'rm -rf "$W"' EXIT
# stand-in roots: full, short (comments only), defaults (no user file), console (no kiosk)
for c in full short defaults console; do
	R=$W/r-$c; mkdir -p "$R/sbin" "$R/etc" "$R/var/lib/kiosk"
	printf '#!/bin/sh\n' > "$R/sbin/init"; chmod 755 "$R/sbin/init"; : > "$R/etc/fstab"
done
printf 'KIOSK_URL=""\n' > "$W/r-full/etc/kiosk.conf"
printf '# kiosk.conf: your changes\nBLANK_TIMEOUT=60' > "$W/r-short/etc/kiosk.conf"   # no newline at the end
mkdir -p "$W/r-defaults/usr/local/share/tsx/defaults"; echo 'KIOSK_URL=""' > "$W/r-defaults/usr/local/share/tsx/defaults/kiosk.conf"
for c in full short defaults console; do tar -C "$W/r-$c" -czf "$W/$c.tar.gz" .; done
TARBALL=$HERE/out/rootfs.tar.gz
[ -f "$TARBALL" ] || { echo "no built rootfs: the test runs on a stand-in root"; TARBALL=$W/full.tar.gz; }
. "$(dirname "$0")/../../ci/loopcheck.sh"; loop_mark "$W/loops0"
rc=0
docker run --rm --privileged --platform linux/amd64 -v "$HERE:/rootfs:ro" -v "$W:/w" -v "$TARBALL:/tarball:ro" alpine:3.24 sh -euc '
apk add -q --no-cache sfdisk e2fsprogs e2fsprogs-extra dosfstools blkid util-linux-misc losetup >/dev/null
for i in $(seq 0 63); do [ -b /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
truncate -s $((7774208 * 512)) /w/disk.img
sfdisk -q /w/disk.img < /rootfs/tests/crestron-mbr.sfdisk
L=$(losetup -P -f --show /w/disk.img); n=${L#/dev/}
trap "umount /mnt/p1 /mnt/tsxroot 2>/dev/null || true; losetup -d $L" EXIT   # || true: set -e would stop the trap
sleep 1
for p in /sys/block/$n/${n}p*; do b=${p##*/}; [ -b /dev/$b ] || mknod /dev/$b b $(cut -d: -f1 $p/dev) $(cut -d: -f2 $p/dev); done
mkfs.vfat -F 16 /dev/${n}p1 >/dev/null
mkdir -p /mnt/p1; mount /dev/${n}p1 /mnt/p1; head -c 8700000 /dev/urandom > /mnt/p1/boot.img; G=$(sha256sum < /mnt/p1/boot.img); umount /mnt/p1
mkfs.ext2 -q -F -L sdcard -U 2bf7e68f-89fa-40d2-9929-eb4a022e01b3 -b 4096 /dev/${n}p5
export TSX_DISK_GLOB=/sys/block/$n
I=/rootfs/install.sh; U=/rootfs/uninstall.sh
ok() { echo "  ok: $*"; }
fail() { echo "  FAIL: $*"; exit 1; }

echo "== check"; $I check
echo "== layout mismatch is refused"
TSX_DISK_GLOB=/sys/block/loopnone $I check 2>/dev/null && fail "accepted a missing disk" || ok "missing disk refused"

$I backup-p5head > /w/p5head.img; P5SHA=$(sha256sum < /w/p5head.img | cut -d" " -f1)
[ $(stat -c %s /w/p5head.img) = 1048576 ] && ok "p5 head backup 1 MiB"
SHA=$(sha256sum < /tarball | cut -d" " -f1)
head -c 18000000 /dev/urandom > /w/boot.img; BSHA=$(sha256sum < /w/boot.img | cut -d" " -f1)
echo "eyJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJ0ZXN0In0.c2lnbmF0dXJlX3Rlc3Q" > /w/token

echo "== wrong p5 backup sha is refused"
$I install --rootfs - --sha256 $SHA --p5-backup-sha256 0000 < /tarball 2>/dev/null && fail "accepted" || ok refused
blkid /dev/${n}p5 | grep -q sdcard && ok "p5 untouched"

echo "== install"
time $I install --rootfs - --sha256 $SHA --p5-backup-sha256 $P5SHA --url "https://example.test:8123/lovelace/0?a=1&b=2|3" \
	--token-file /w/token --bootimg /w/boot.img --bootimg-sha256 $BSHA < /tarball
blkid /dev/${n}p5 | grep -q "LABEL=\"tsxroot\"" && ok "p5 label tsxroot"
F=$(dumpe2fs -h /dev/${n}p5 2>/dev/null | sed -n "s/^Filesystem features: *//p"); echo "    p5 features: $F"
[ -n "$F" ] || fail "no ext4 feature list (dumpe2fs)"
echo " $F " | grep -qE " (metadata_csum_seed|orphan_file) " && fail "p5 has metadata_csum_seed/orphan_file" || ok "p5 without metadata_csum_seed/orphan_file"
mkdir -p /mnt/tsxroot; mount /dev/${n}p5 /mnt/tsxroot
[ -L /mnt/tsxroot/sbin/init ] || [ -x /mnt/tsxroot/sbin/init ] && ok "/sbin/init present"
[ "$(grep "^KIOSK_URL=" /mnt/tsxroot/etc/kiosk.conf)" = "KIOSK_URL=\"https://example.test:8123/lovelace/0?a=1&b=2|3\"" ] && ok "URL set" || fail "URL not set"
[ "$(stat -c %a /mnt/tsxroot/var/lib/kiosk/pending-token)" = 600 ] && ok "token staged (0600)"
grep -q "/media/bootfat" /mnt/tsxroot/etc/fstab && ok "fstab has p1"
cat /mnt/tsxroot/var/lib/tsx/install.info | sed "s/^/    /"
df -m /mnt/tsxroot | awk "NR==2{print \"    p5 used \" \$3 \" MiB of \" \$2 \" MiB\"}"
umount /mnt/tsxroot
mount /dev/${n}p1 /mnt/p1
[ "$(sha256sum < /mnt/p1/tsxboot.img | cut -d" " -f1)" = $BSHA ] && ok "p1:tsxboot.img written"
[ "$(sha256sum < /mnt/p1/boot.img)" = "$G" ] && ok "golden boot.img unchanged"
umount /mnt/p1

echo "== --url with a short, a missing and no kiosk.conf"
url="https://example.test/?a=1&b=2|3"
urlinstall() {  # CASE
	p=$($I backup-p5head | sha256sum | cut -d" " -f1)
	$I install --rootfs /w/$1.tar.gz --sha256 $(sha256sum < /w/$1.tar.gz | cut -d" " -f1) --p5-backup-sha256 $p --url "$url"
}
for c in short defaults; do
	urlinstall $c >/w/$c.log 2>&1 || { cat /w/$c.log; fail "$c: install"; }
	mount /dev/${n}p5 /mnt/tsxroot
	[ "$(grep "^KIOSK_URL=" /mnt/tsxroot/etc/kiosk.conf)" = "KIOSK_URL=\"$url\"" ] && ok "$c: one KIOSK_URL line with the URL" || fail "$c: $(cat /mnt/tsxroot/etc/kiosk.conf)"
	[ $c != short ] || grep -qx "BLANK_TIMEOUT=60" /mnt/tsxroot/etc/kiosk.conf && ok "$c: the other lines stay" || fail "$c: lost a line"
	umount /mnt/tsxroot
done
urlinstall console >/w/console.log 2>&1 && fail "console: --url accepted"
grep -q "cannot set KIOSK_URL: the rootfs has no kiosk" /w/console.log && ok "console: a clear error" || fail "console: $(cat /w/console.log)"
# the failed install leaves p5 mounted, as each error after the extract does
[ ! -e /mnt/tsxroot/etc/kiosk.conf ] && ok "console: no kiosk.conf" || fail "console: a kiosk.conf was made"; umount /mnt/tsxroot

echo "== corrupt tarball hash leaves the fs unbootable (rescue)"
$I install --rootfs - --sha256 deadbeef --p5-backup-sha256 $($I backup-p5head | sha256sum | cut -d" " -f1) < /tarball 2>/dev/null && fail "accepted bad sha" || true
mount /dev/${n}p5 /mnt/tsxroot; [ ! -e /mnt/tsxroot/sbin/init ] && ok "/sbin/init removed"; umount /mnt/tsxroot

echo "== uninstall --p5-mkfs"
$U --p5-mkfs
blkid /dev/${n}p5 | grep -q "LABEL=\"sdcard\"" && blkid /dev/${n}p5 | grep -q 2bf7e68f && ok "p5 is ext2 sdcard with original UUID"
mount /dev/${n}p1 /mnt/p1; [ ! -e /mnt/p1/tsxboot.img ] && ok "tsxboot.img removed"; [ "$(sha256sum < /mnt/p1/boot.img)" = "$G" ] && ok "golden intact"; umount /mnt/p1
echo "== uninstall --p5-image (restore the saved head into a full image)"
dd if=/dev/zero of=/w/p5full.img bs=512 count=0 seek=3055616 2>/dev/null; dd if=/w/p5head.img of=/w/p5full.img conv=notrunc 2>/dev/null
$U --p5-image /w/p5full.img
[ "$(dd if=/dev/${n}p5 bs=1M count=1 2>/dev/null | sha256sum | cut -d" " -f1)" = $P5SHA ] && ok "p5 restored byte-exact (head)"
echo "PASS install/uninstall"
' || rc=$?
leak=$(loop_new "$W/loops0")
[ -z "$leak" ] || { echo "FAIL: loop devices left attached: $leak"; exit 1; }
echo "  ok: no loop device left attached"
exit $rc
