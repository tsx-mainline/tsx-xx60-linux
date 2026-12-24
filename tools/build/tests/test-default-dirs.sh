#!/bin/sh
# Host test: the default folders of tools/build/kbuild.sh have the family name,
# so that the builds of two board repos next to each other do not share a
# folder. It needs no kernel tree, no docker and no network: stubs take the
# place of docker and git, and the kernel checkout holds only the config
# fragment. The git stub fails, so kbuild.sh cannot clone a kernel when it
# looks for another folder.
set -u
HERE=$(cd "$(dirname "$0")/../../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
N=0 F=0
ok()  { N=$((N + 1)); echo "  ok: $*"; }
bad() { F=$((F + 1)); echo "  FAIL: $*"; }

mkdir -p "$T/repo/tools/build" "$T/repo/kernel" "$T/bin"
cp "$HERE/tools/build/kbuild.sh" "$T/repo/tools/build/"
cp "$HERE/kernel/KERNEL_REV.lts" "$HERE/kernel/KERNEL_REV.stable" "$T/repo/kernel/"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/docker"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/git"
chmod 755 "$T/bin/docker" "$T/bin/git"

for f in lts stable; do
	mkdir -p "$T/linux-xx60-$f/arch/arm/configs"
	: > "$T/linux-xx60-$f/arch/arm/configs/tsx-xx60.config"
	out=$(env -u LINUX_DIR -u BUILD_DIR -u OUT_DIR -u FLAVOR -u CCACHE PATH="$T/bin:$PATH" bash "$T/repo/tools/build/kbuild.sh" -f $f cmd help 2>&1); rc=$?
	[ $rc = 0 ] && ok "$f: kbuild.sh finds ../linux-xx60-$f" || bad "$f: kbuild.sh (rc $rc): $out"
	[ -d "$T/build-xx60-$f" ] && ok "$f: the build folder is ../build-xx60-$f" || bad "$f: no ../build-xx60-$f"
	[ -d "$T/out-xx60-$f" ] && ok "$f: the output folder is ../out-xx60-$f" || bad "$f: no ../out-xx60-$f"
	[ ! -e "$T/build-$f" ] && [ ! -e "$T/out-$f" ] && ok "$f: no folder without the family name" || bad "$f: ../build-$f or ../out-$f exists"
done

echo "$N passed, $F failed"
[ "$F" = 0 ]
