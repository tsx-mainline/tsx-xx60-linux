#!/bin/sh
# Runs inside an armv7 Alpine container (see ../build-rootfs.sh), as root.
# Env:
#   ALPINE         branch, for example v3.24
#   KVER           module dir name(s) under /modules/lib/modules, space-separated
#                  for more than one kernel, or empty. A release build stages the
#                  modules of the kernel that it builds there (build-rootfs.sh
#                  modules). The image takes such a tree only when no kernel
#                  package has it.
#   OUT            output dir
#   UIDGID         owner of the outputs
#   IMG_MB         ext4 size in MiB
#   TSX_APK_URL    base URL of the apk repository of this project. The script
#                  writes it into /etc/apk/repositories of the panel and never
#                  fetches it.
#   PROFILE        console, kiosk or ha (default ha). What the image holds:
#                  profiles/*.list, profile.sh and docs/rootfs.md "Profiles".
#   TSX_DEV_ROOT_HASH  optional. A crypt(3) hash that becomes the root password
#                  of the image. For our own test builds only. Without it, the
#                  image has no root password (docs/rootfs.md "Root login").
#   TSX_SKIP_BOOT_CHECK  1 skips the check of the kernel packages against the
#                  kernel pins and the initramfs stamp. For a comparison build
#                  only. Never use it for an image that goes on a panel.
#   TSX_STAMP_OLDER  stamps of older commits of the initramfs sources
#                  ("<stamp>:<commit>" words, build-rootfs.sh with
#                  TSX_STAMP_OLDER_OK=1). check-boot-images.py gives a warning
#                  for a kernel package with one of these stamps.
#   TSX_PIN_OLDER  kernel pins of older commits ("<flavor>:<revision>:<commit>"
#                  words, build-rootfs.sh with TSX_PIN_OLDER_OK=1).
#                  check-boot-images.py gives a warning for a kernel package
#                  with one of these pins.
#   TSX_APK_LOCAL  required. A local copy of the published tree of the apk
#                  repository of this project, <ALPINE>/common and
#                  <ALPINE>/xx60. The image installs the profile meta package
#                  (tsx-xx60-console, tsx-xx60-kiosk or tsx-xx60-ha) and the
#                  packages of packages-tsx.txt from it. The script compiles
#                  nothing. It copies only the files of profiles/image.list
#                  (docs/rootfs.md "Build the image").
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
R=/build/rootfs; mkdir -p /build
MIRROR=${MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
log() { echo "== $*"; }

# The profile of the image. has KIND NAME asks the lists in profiles/.
PROFILE=${PROFILE:-ha}
sh "$HERE/profile.sh" includes "$PROFILE" >/dev/null || exit 1
has() { sh "$HERE/profile.sh" has "$PROFILE" "$1" "$2"; }
log "profile $PROFILE"
[ -n "${TSX_APK_LOCAL:-}" ] || { echo "TSX_APK_LOCAL is required (a tsx-aports published tree with $ALPINE/common and $ALPINE/xx60)"; exit 1; }
log "build from packages: tsx-xx60-$PROFILE"

printf '%s/%s/main\n%s/%s/community\n' "$MIRROR" "$ALPINE" "$MIRROR" "$ALPINE" > /etc/apk/repositories
apk update -q

# The apk repository of this project (tsx-aports). The panel lists it first in
# /etc/apk/repositories at TSX_APK_URL. On the panel, panel.conf APK_URL
# overrides that URL (tsx-config apply). The image gets the packages of the
# repository (the meta package and packages-tsx.txt) only from a local copy of
# the published tree (TSX_APK_LOCAL). The build never depends on a reachable
# TSX_APK_URL.
TSX_APK_URL=${TSX_APK_URL:-https://tsx-aports.unexceptional.net}; TSX_APK_URL=${TSX_APK_URL%/}
for c in common xx60; do
	[ -r "$TSX_APK_LOCAL/$ALPINE/$c/armv7/APKINDEX.tar.gz" ] || { echo "TSX_APK_LOCAL: no $ALPINE/$c/armv7/APKINDEX.tar.gz under $TSX_APK_LOCAL"; exit 1; }
done
apk add -q --no-cache e2fsprogs tar gzip >/dev/null

log "install packages ($ALPINE, armv7)"
rm -rf $R; mkdir -p $R/etc/apk/keys
# Trust the signing key of this project (the same .pub that the tsx-keys package ships).
cp "$HERE"/overlay/etc/apk/keys/*.rsa.pub /etc/apk/keys/
cp -a /etc/apk/keys/. $R/etc/apk/keys/
# The profile picks the packages (profiles/*.list). The lines keep the order and
# the pins of packages.txt and packages-tsx.txt.
TSXPKGS=$(sh "$HERE/profile.sh" packages "$PROFILE" "$HERE/packages-tsx.txt" | tr '\n' ' ')
# The profile meta package pulls the packages that hold the panel software.
TSXPKGS="$TSXPKGS tsx-xx60-$PROFILE"
log "tsx-aports packages from $TSX_APK_LOCAL: $TSXPKGS"
# tsx-xx60-chromium provides chromium and tsx-xx60-wlroots0.20 provides
# wlroots0.20, so the Alpine lines for these two are dropped.
PKGS="$(sh "$HERE/profile.sh" packages "$PROFILE" "$HERE/packages.txt" | grep -v -e '^chromium=' -e '^wlroots0.20$' | tr '\n' ' ') $TSXPKGS"
printf '%s/%s/common\n%s/%s/xx60\n' "$TSX_APK_LOCAL" "$ALPINE" "$TSX_APK_LOCAL" "$ALPINE" > /build/repositories
cat /etc/apk/repositories >> /build/repositories
apk add --root $R --initdb --no-cache -q --keys-dir /etc/apk/keys \
	--repositories-file /build/repositories $PKGS
cp -a /etc/apk/keys $R/etc/apk/
# The panel list has the two repositories of this project first. That way
# tsx-xx60-chromium wins the tie with the Alpine chromium (tsx-aports README
# "Use the repositories on a panel"). tsx-config apply writes this block, marker line
# included.
{
	echo "# tsx-aports (tsx-config apply. panel.conf APK_URL)"
	echo "$TSX_APK_URL/$ALPINE/common"
	echo "$TSX_APK_URL/$ALPINE/xx60"
	cat /etc/apk/repositories
} > $R/etc/apk/repositories

log "image files ($PROFILE)"
# The packages own the files of the panel software. The image keeps only its
# own files (profiles/image.list).
sh "$HERE/profile.sh" stage "$PROFILE" $R
# The repository URL of the build. tsx-config apply uses it when panel.conf
# has no APK_URL.
printf '%s\n' "$TSX_APK_URL" > $R/etc/tsx/apk-url.default
# The build id for tsx-autoupdate and the HA update entity (installed_version).
printf '%s\n' "${TSX_BUILD_ID:-$(date -u +%Y%m%d%H%M)}" > $R/etc/tsx/build-id
# The floor of the boot clock (the panel has no RTC). swclock sets the clock
# from the mtime of this file, so a new image never boots earlier than its
# build time. /etc/periodic/15min/tsx-savetime keeps the mtime current while
# NTP has the time.
mkdir -p $R/var/lib/misc && touch $R/var/lib/misc/openrc-shutdowntime
# Sendspin player. The sendspin-cli package installs /usr/bin/sendspin-cli
# (tsx-sendspin prefers it).
# voice: the Assist voice satellite linux-voice-assistant (pinned, see
# install-lva.sh of the tsx-ha package below)
SENDSPIN_BIN=
if has step sendspin; then
	[ -x $R/usr/bin/sendspin-cli ] || { echo "sendspin-cli package did not install /usr/bin/sendspin-cli"; exit 1; }
	SENDSPIN_BIN=/usr/bin/sendspin-cli
fi
if has step lva; then
	log "linux-voice-assistant"
	# TensorFlow Lite C for the wakeword models comes from the tensorflow-lite-c
	# package (tsx-aports). The package tsx-ha ships install-lva.sh and the
	# ESPHome shim. The script copies the shim from the directory next to it,
	# and it first deletes /opt/lva. So run it from a copy of both.
	[ -x $R/usr/share/tsx/install-lva.sh ] || { echo "the tsx-ha package did not install /usr/share/tsx/install-lva.sh"; exit 1; }
	rm -rf /build/lva-src; mkdir -p /build/lva-src
	cp $R/usr/share/tsx/install-lva.sh /build/lva-src/
	cp -a $R/opt/lva/shim /build/lva-src/shim
	TFLITE_SO=/usr/lib/libtensorflowlite_c.so sh /build/lva-src/install-lva.sh $R
fi
chown -R 0:0 $R/etc $R/usr/local

# DSP: TFA9890 CoolFlux DSP tuning containers (.cnt). These are proprietary
# Jabil/NXP binaries (speaker model, patch, presets). Do not copy them into
# the overlay or publish them anywhere. Install them only at build time, from
# the local Android vendor tree, straight into the rootfs image.
# A missing container gives a warning, not a build failure. tsx-tfa-dsp checks
# for the file at load time and does nothing if the file is absent.
TFA_VENDOR_LOCAL=${TFA_VENDOR_LOCAL:-"$HERE/vendor-local/tfa9890"}
TFA_VENDOR_SRC=${TFA_VENDOR_SRC:-}   # required, no default: path to the device_amlogic_common/audio/tfa9890 tree of the vendor
TFA_VENDOR_FETCH=${TFA_VENDOR_FETCH:-yes}
log "TFA9890 DSP containers: $TFA_VENDOR_LOCAL first, then $TFA_VENDOR_SRC (proprietary, not published)"
if [ "$TFA_VENDOR_FETCH" != no ]; then
	tfa_missing=0
	for name in settings_yushan settings_yushan_2nd settings_yushan_3rd; do
		[ -r "$TFA_VENDOR_LOCAL/$name/stereo.cnt" ] || tfa_missing=1
	done
	if [ "$tfa_missing" = 1 ]; then
		log "vendor-local/tfa9890 incomplete. Fetching from Crestron's public firmware .puf (see ../vendor-fetch.sh)"
		sh "$HERE/vendor-fetch.sh" || echo "WARNING: vendor-fetch.sh failed (no network in the build container?). Falling back to $TFA_VENDOR_SRC or leaving the variant absent (set TFA_VENDOR_FETCH=no to skip this step)"
	fi
fi
tfa_found=0
for name in settings_yushan settings_yushan_2nd settings_yushan_3rd; do
	cnt="$TFA_VENDOR_LOCAL/$name/stereo.cnt"
	[ -r "$cnt" ] || cnt="$TFA_VENDOR_SRC/$name/stereo.cnt"
	if [ -r "$cnt" ]; then
		mkdir -p "$R/usr/local/share/tsx/tfa9890/$name"
		install -m 644 "$cnt" "$R/usr/local/share/tsx/tfa9890/$name/stereo.cnt"
		tfa_found=$((tfa_found + 1))
	else
		echo "WARNING: missing $name/stereo.cnt in $TFA_VENDOR_LOCAL or $TFA_VENDOR_SRC (TFA9890 DSP variant $name will not be available on the panel)"
	fi
done
[ "$tfa_found" -gt 0 ] || echo "WARNING: no TFA9890 .cnt containers found in $TFA_VENDOR_LOCAL or $TFA_VENDOR_SRC (tsx-tfa-dsp will have nothing to load. Set TFA_VENDOR_LOCAL/TFA_VENDOR_SRC to override)"

# browser: the Chromium ES 3.0 to 2.0 context fallback needs a 2-byte patch
# (src/chromium-es2/). The package tsx-xx60-chromium has the patch built in,
# and the record is /etc/tsx/chromium-es2-patched. The build only verifies the
# patch. To undo the patch on a panel, run tsx-chromium-es2 revert or apk fix
# chromium.
ES2_RESULT="none (profile $PROFILE has no browser)"
if has step chromium-es2; then
	log "chromium: tsx-xx60-chromium (ES2 patch built into the package)"
	apk add -q --no-cache python3 >/dev/null || echo "WARNING: python3 for the patch tool not installed"
	if [ -r $R/etc/tsx/chromium-es2-patched ] && python3 "$HERE/src/chromium-es2/patch-chromium.py" --check $R/usr/lib/chromium/chromium >/dev/null; then
		. $R/etc/tsx/chromium-es2-patched
		ES2_RESULT="tsx-xx60-chromium: $BUILD, patched (verified), sha256 $SHA256_PATCHED"
	else
		ES2_RESULT="tsx-xx60-chromium: patch NOT verified (software rendering?)"
		echo "WARNING: $ES2_RESULT"
	fi
fi
echo "chromium-es2-patch: $ES2_RESULT"

# Every binary of the packages must find its shared libraries in the image.
# Otherwise a package missing from packages.txt (for example libusb for
# tsx-ledbar) only shows up on the panel: "Error loading shared library".
log "shared library check"
BINS="/usr/local/sbin/tsx-idled /usr/local/sbin/tsx-buttons /usr/local/bin/tsx-ledbar /usr/local/bin/tsx-peak /usr/local/bin/tsx-splash"
has svc kiosk && BINS="$BINS /usr/local/bin/tsx-overlay /usr/bin/cage"
BINS="$BINS $SENDSPIN_BIN"
for bin in $BINS; do
	out=$(chroot $R /lib/ld-musl-armhf.so.1 --list "$bin" 2>&1) || true
	if printf '%s\n' "$out" | grep -qE 'Error (loading|relocating)|not found'; then
		printf '%s\n' "$out" | head -n 5
		echo "ERROR: $bin: missing shared libraries (add the package to packages.txt)"; exit 1
	fi
done

log "users, services"
# The profile decides which services start and which users exist. The lists
# are in profiles/*.list. The chroot shell reads them from its environment.
TSX_SVC_BOOT=$(sh "$HERE/profile.sh" entries "$PROFILE" svc | awk '$1 == "boot" { print $2 }' | tr '\n' ' ')
TSX_SVC_DEFAULT=$(sh "$HERE/profile.sh" entries "$PROFILE" svc | awk '$1 == "default" { print $2 }' | tr '\n' ' ')
TSX_USERS=$(sh "$HERE/profile.sh" entries "$PROFILE" user | tr '\n' ' ')
case "$PROFILE" in console) TSX_HOSTNAME=tsx-console;; *) TSX_HOSTNAME=tsx-kiosk;; esac
export TSX_SVC_BOOT TSX_SVC_DEFAULT TSX_USERS TSX_HOSTNAME
chroot $R /bin/sh -e <<'CH'
case " $TSX_USERS " in *" kiosk "*)
	addgroup -S seat 2>/dev/null || true
	addgroup -S render 2>/dev/null || true
	# The package tsx-kiosk makes this user in its pre-install script.
	getent passwd kiosk >/dev/null || adduser -D -H -h /var/lib/kiosk -s /sbin/nologin -g "kiosk browser" kiosk
	for g in video input seat render audio; do addgroup kiosk $g 2>/dev/null || true; done
	mkdir -p /var/lib/kiosk && chown kiosk:kiosk /var/lib/kiosk;;
esac
# The on-panel setup page (docs/rootfs.md "Setup page") deliberately has its
# own unprivileged user, not "kiosk". The page parses HTTP from the LAN before
# any pairing has happened. That is a smaller and different trust boundary
# than the browser, which always runs unsandboxed. The page also does not need
# the video, input and audio groups of kiosk. It has no home directory. It
# talks to root only through the FIFOs of tsx-setup-helper (group tsx-setup,
# which that service creates).
case " $TSX_USERS " in *" tsx-setup "*)
	getent passwd tsx-setup >/dev/null || adduser -D -H -s /sbin/nologin -g "on-panel setup page" tsx-setup;;
esac
for s in devfs dmesg udev udev-trigger udev-settle; do rc-update add $s sysinit; done
for s in root localmount modules sysctl hostname bootmisc syslog swclock seedrng udev-postmount machine-id $TSX_SVC_BOOT; do
	[ -e /etc/init.d/$s ] && rc-update add $s boot || { echo "MISSING boot service $s"; exit 1; }
done
for s in $TSX_SVC_DEFAULT; do
	# A board package before 0.3.16 has its own light service, tsx-als, and does
	# not bring tsx-sensors. The upgrade to 0.3.16 changes the runlevel.
	[ "$s" = tsx-sensors ] && [ -e /etc/init.d/tsx-als ] && s=tsx-als
	[ -e /etc/init.d/$s ] && rc-update add $s default || { echo "MISSING service $s"; exit 1; }
done
for s in mount-ro killprocs savecache; do rc-update add $s shutdown; done
echo "$TSX_HOSTNAME" > /etc/hostname
printf '127.0.0.1\tlocalhost %s\n::1\t\tlocalhost\n' "$TSX_HOSTNAME" > /etc/hosts
mkdir -p /etc/crontabs && touch /etc/crontabs/root
# ssh: root logs in with a password or a key (the same as the rescue image).
# Change this on deploy.
sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config
# Allow ssh -L (the DevTools tunnel for the first HA login). Alpine ships "no".
sed -i 's/^AllowTcpForwarding.*/AllowTcpForwarding local/' /etc/ssh/sshd_config
grep -q '^PermitRootLogin' /etc/ssh/sshd_config || echo 'PermitRootLogin yes' >> /etc/ssh/sshd_config
# U-Boot env tool: never use the Android /dev/mmcblk0 copy by accident.
rm -f /etc/fw_env.config
CH
# Root password (docs/rootfs.md "Root login"). A public image has none: the
# field in /etc/shadow is locked ("*"), never empty. The installer stops unless
# it gets a root password or an SSH key. It puts the hash of the password and
# the key in panel.conf, and the first boot applies them (tsx-config apply).
# With a key only, the password stays locked until a person sets one over ssh.
# Only a test build sets a fixed password: TSX_DEV_ROOT_HASH, a crypt(3) hash.
if [ -n "${TSX_DEV_ROOT_HASH:-}" ]; then
	case "$TSX_DEV_ROOT_HASH" in \$6\$*) ;; *) echo "TSX_DEV_ROOT_HASH is not a sha-512 crypt hash (\$6\$...)"; exit 1;; esac
	sed -i "s|^root:[^:]*:|root:$TSX_DEV_ROOT_HASH:|" $R/etc/shadow
	ROOT_PW_RESULT="TSX_DEV_ROOT_HASH (test build, do not publish)"
else
	sed -i "s|^root:[^:]*:|root:*:|" $R/etc/shadow
	ROOT_PW_RESULT="none (locked until the installer or ssh sets one)"
fi
echo "root password: $ROOT_PW_RESULT"
if [ -s "$HERE/authorized_keys" ]; then
	mkdir -p $R/root/.ssh; cp "$HERE/authorized_keys" $R/root/.ssh/; chmod 700 $R/root/.ssh; chmod 600 $R/root/.ssh/authorized_keys
fi

log "trim"
# /etc/machine-id: the post-install trigger of the dbus apk package runs
# dbus-uuidgen (or equivalent) against this build container when `apk add`
# installs the package. That bakes one fixed id into the image. Every panel
# flashed from the same rootfs.tar.gz would then share that id until the next
# rebuild. Ship the file empty instead. The OpenRC script /etc/init.d/machine-id
# (part of the openrc package, and added to the boot runlevel above) fills it
# in only when it is empty or missing, in this check:
# `if [ -s /etc/machine-id ]; then return 0; fi`
# So the first real boot of each unit generates its own id once, straight onto
# the root fs of that unit.
: > $R/etc/machine-id
# Chromium UI locales: keep only en-US.
[ -d $R/usr/lib/chromium/locales ] && find $R/usr/lib/chromium/locales -name '*.pak' ! -name 'en-US.pak' -delete
# Man pages, docs and info: nobody reads them on a headless kiosk.
rm -rf $R/usr/share/man $R/usr/share/doc $R/usr/share/info
# The apk index cache (APKINDEX*.tar.gz, ~3 MiB). The apk info calls in the
# manifest step below fill it again, so the build clears it a second time
# just before it makes the tarball.
rm -rf $R/var/cache/apk/* $R/lib/apk/db/scripts.tar
# Locale data (gettext .mo files). Nothing in this package set ships
# /usr/share/locale now. If that changes, keep only en and C.
[ -d $R/usr/share/locale ] && find $R/usr/share/locale -mindepth 1 -maxdepth 1 -type d ! -name 'en*' ! -name C -exec rm -rf {} +
# py3-numpy-tests (~13 MiB): the install_if rule of apk binds it to py3-numpy.
# So `apk del --root $R py3-numpy-tests` fails ("not removed due to:
# py3-numpy-tests: py3-numpy") while py3-numpy stays installed (verified
# against this Alpine release). Remove the test trees directly.
[ -d $R/usr/lib/python3*/site-packages/numpy ] && find $R/usr/lib/python3*/site-packages/numpy -depth -type d -name tests -exec rm -rf {} +
# sway-wallpapers (~5 MiB, /usr/share/backgrounds/sway): the same install_if
# binding to sway blocks `apk del`. The image does not use it. The sway config
# that the kiosk generates uses the boot splash as its only background
# (usr/local/bin/kiosk-session), so nothing reads a wallpaper path.
rm -rf $R/usr/share/backgrounds/sway
# Python .pyc bytecode caches (~25 MiB combined). The split -pyc subpackages
# of apk (python3-pycache-pyc0, py3-numpy-pyc) have an install_if binding to
# python3 and py3-numpy, as py3-numpy-tests has above. So `apk del` fails
# there too. The interpreter compiles the bytecode again on the first import
# of each file (a few ms), so dropping the caches is safe.
find $R/usr/lib/python3* -depth \( -type d -name '__pycache__' -o -type f -name '*.pyc' \) -exec rm -rf {} +

# Kernel modules. The kernel packages own the trees in /lib/modules. A release
# build (.github/workflows/release.yml) also stages the modules of the kernel
# that it builds, and the build copies such a tree when no package has it.
copied=0
for kv in ${KVER:-}; do
	if [ -d "$R/lib/modules/$kv" ]; then
		# The package tsx-xx60-kernel-<flavor> installs and owns this tree. Keep it.
		log "kernel modules $kv: from its tsx-xx60-kernel package"
		copied=$((copied + 1))
	elif [ -d "/modules/lib/modules/$kv" ]; then
		echo "WARNING: kernel modules $kv: no tsx-xx60-kernel package in $TSX_APK_LOCAL has them. Copied as unowned files"
		mkdir -p $R/lib/modules
		cp -a "/modules/lib/modules/$kv" $R/lib/modules/
		rm -f "$R/lib/modules/$kv/build" "$R/lib/modules/$kv/source"
		depmod -b $R "$kv" 2>/dev/null || true
		copied=$((copied + 1))
	else
		echo "WARNING: no modules for $kv at /modules/lib/modules/$kv"
	fi
done
[ "$copied" -gt 0 ] || log "no kernel modules staged (KVER=${KVER:-unset}), the kernel packages have them"
# The image owns the module trees, whatever the package or the CI archive had:
# root, and no write bit for the group or for others.
if [ -d $R/lib/modules ]; then
	chown -hR 0:0 $R/lib/modules
	find $R/lib/modules ! -type l -exec chmod go-w {} +
fi

# The kernel packages must carry the pinned kernels (kernel/KERNEL_REV.*) and
# the initramfs of this checkout. An old package in the local tree would put an
# old /boot/tsxboot-emmc-<flavor>.img in the image, and tsx-kernel-flavor would
# boot it.
if [ "${TSX_SKIP_BOOT_CHECK:-0}" = 1 ]; then
	echo "WARNING: TSX_SKIP_BOOT_CHECK=1: the kernel packages are not checked against the kernel pins and the initramfs stamp"
else
	log "check the kernel packages against kernel/KERNEL_REV.* and the initramfs"
	apk add -q --no-cache python3 >/dev/null
	python3 "$HERE/check-boot-images.py" "$R" "$HERE/../kernel" || { echo "ERROR: the kernel packages in $TSX_APK_LOCAL do not match the kernel pins or the initramfs of this checkout"; exit 1; }
fi

# The owner and the modes of the files that this build owns.
sh "$HERE/check-image-modes.sh" $R || { echo "ERROR: the image has files with a wrong owner or mode"; exit 1; }

log "manifest and sizes"
mkdir -p "$OUT"
apk info --root $R -v 2>/dev/null | sort > "$OUT/rootfs.manifest"
{
	echo "rootfs total: $(du -sm $R | cut -f1) MiB"
	echo "largest packages (installed size):"
	apk info --root $R -s $(apk info --root $R 2>/dev/null) 2>/dev/null | awk '
		/ installed size:$/ {p=$1; sub(/-[0-9].*$/, "", p); next}
		NF==2 && p != "" {v=$1; u=$2; if (u=="KiB") v/=1024; if (u=="GiB") v*=1024; if (u=="B") v/=1048576; printf "%8.1f MiB  %s\n", v, p; p=""}' | sort -rn | head -25
	echo "largest directories:"
	du -xm -d 3 $R/usr $R/lib 2>/dev/null | sort -rn | head -15 | sed "s|$R||"
	echo "chromium-es2-patch: $ES2_RESULT"
	echo "profile: $PROFILE"
	echo "image source: packages (tsx-xx60-$PROFILE)"
	echo "root password: $ROOT_PW_RESULT"
	echo "tsx-aports: installed from a local tree: $TSXPKGS"
	echo "tsx-aports: panel repository URL $TSX_APK_URL/$ALPINE/{common,xx60}"
	ls $R/lib/modules 2>/dev/null | sed 's/^/kernel modules: /'
} > "$OUT/rootfs.sizes"
cat "$OUT/rootfs.sizes"

# The apk info calls above fill $R/var/cache/apk with the index cache again,
# after the "trim" step cleared it. Clear it once more so it does not ship in
# the image.
rm -rf $R/var/cache/apk/*

log "tarball"
tar -C $R --numeric-owner -cpf - . | gzip -6 > "$OUT/rootfs.tar.gz"
log "ext4 image (${IMG_MB} MiB, label tsxroot)"
rm -f "$OUT/rootfs.ext4"
# Do not use metadata_csum_seed or orphan_file. The vendor 3.10 kernel
# (Android on the same p5) rejects them.
mke2fs -q -t ext4 -O ^metadata_csum_seed,^orphan_file -L tsxroot -m 1 -d $R "$OUT/rootfs.ext4" "${IMG_MB}M"
e2fsck -fn "$OUT/rootfs.ext4" >/dev/null && echo "e2fsck clean"
(cd "$OUT" && sha256sum rootfs.tar.gz rootfs.ext4 > rootfs.sha256)
chown "$UIDGID" "$OUT"/rootfs.*
ls -ls "$OUT"/rootfs.*
