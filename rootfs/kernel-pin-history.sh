#!/bin/sh
# Print the kernel pins of the history of this checkout: one line
# "<flavor> <revision> <commit>" for each commit that changed
# kernel/KERNEL_REV.<flavor>, for lts and then for stable. The newest commit of
# each flavor comes first. The revision is the pin that the commit wrote.
#
# The rootfs build uses the list when TSX_PIN_OLDER_OK=1
# (rootfs/build-rootfs.sh): a kernel package with the pin of an older commit of
# this history comes from the last release. The kernel packages of the next
# release carry the new pin, so check-boot-images.py then gives a warning and
# not an error.
#
# Usage: kernel-pin-history.sh [REV]   (default HEAD)
# Needs git and the full history (a shallow clone gives an error).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REV=${1:-HEAD}
TOP=$(git -C "$HERE" rev-parse --show-toplevel)
cd "$TOP"
if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
	echo "kernel-pin-history.sh: the clone is shallow, so the history is not complete (git fetch --unshallow, or actions/checkout with fetch-depth: 0)" >&2
	exit 1
fi
for fl in lts stable; do
	git log --format=%H "$REV" -- "kernel/KERNEL_REV.$fl" |
	while read -r c; do
		pin=$(git show "$c:kernel/KERNEL_REV.$fl" 2>/dev/null | grep -v '^#' | grep -E '^[0-9a-f]{40}$' | head -n1) || true
		if [ -n "$pin" ]; then printf '%s %s %s\n' "$fl" "$pin" "$c"; fi
	done
done
exit 0
