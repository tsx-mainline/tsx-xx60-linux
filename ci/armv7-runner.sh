#!/bin/sh
# Stop at once when this CI host cannot run armv7 containers.
# Most arm64 runner hosts run armv7 natively. Some hosts (Neoverse-V3) have
# no AArch32 and fail with "exec format error". The check runs one armv7
# Alpine container, logs the CPU, and exits 1 with a GitHub error annotation
# when the container does not run. The workflow armv7-retry.yml then re-runs
# the job, which gets another host. No emulation is used.
# Env: ALPINE_IMAGE (default alpine:3.24, the image of the build scripts).
set -u
IMAGE=${ALPINE_IMAGE:-alpine:3.24}
t0=$(date +%s)
model=$(lscpu 2>/dev/null | sed -n 's/^Model name: *//p' | head -n1)
part=$(sed -n 's/^CPU part[ \t]*: *//p' /proc/cpuinfo 2>/dev/null | head -n1)
mode=$(lscpu 2>/dev/null | sed -n 's/^CPU op-mode(s): *//p' | head -n1)
cpu="${model:-unknown}, CPU part ${part:-unknown}, op-mode ${mode:-unknown}"
echo "host: $(uname -m), $cpu"
out=$(docker run --rm --platform linux/arm/v7 "$IMAGE" apk --print-arch 2>&1)
arch=$(printf '%s\n' "$out" | tail -n1)
secs=$(($(date +%s) - t0))
if [ "$arch" = armv7 ]; then
	echo "armv7 container: runs natively (apk --print-arch = $arch, $secs s)"
	exit 0
fi
printf '%s\n' "$out"
echo "::error title=no AArch32::this runner host ($cpu) cannot run armv7; the armv7-retry workflow re-runs this job"
echo "armv7 container: failed after $secs s"
exit 1
