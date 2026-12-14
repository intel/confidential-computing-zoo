#!/usr/bin/env bash

# Copyright (c) 2026 Intel Corporation
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Time a bare QEMU + td-shim boot. This does not create a Kubernetes Pod and
# does not talk to Kata. Do not compare its /init time with Pod Ready time.
# See README.md in this directory.

set -euo pipefail

CONTAINER="${TDSHIM_CONTAINER:-coco-tdshim}"
MEMORY="${TDSHIM_MEMORY:-2048}"
TIMEOUT="${TDSHIM_TIMEOUT:-25}"
GUEST_QEMU="${TDSHIM_QEMU:-/work/qemu-tdshim-prefix/bin/qemu-system-x86_64}"
GUEST_BIOS="${TDSHIM_BIOS:-/work/final-linux.bin}"
GUEST_KERNEL="${TDSHIM_KERNEL:-/work/linux-coco-tdx/vmlinuz-6.16.0-vsock-net-tdxguest-builtin}"
GUEST_INITRD="${TDSHIM_INITRD:-/work/kata-containers-initrd.img}"
GUEST_SERIAL="${TDSHIM_SERIAL:-/work/tdshim-measure-serial.log}"
HOST_SERIAL="${TDSHIM_HOST_SERIAL:-${HOME:-/tmp}/tdshim-work/tdshim-measure-serial.log}"

fail() { echo "ERROR: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: measure_tdshim_bare.sh [options]

Time patched QEMU from process start until serial milestones. The guest is
expected to halt after /init because no Kata shim is attached.

Options:
  --container NAME     Container with /dev/kvm (default: coco-tdshim)
  --memory MIB         Guest RAM (default: 2048; 512 is not a valid sample)
  --timeout SECONDS    Kill QEMU after this long (default: 25)
  --host-serial PATH   Host path of the bind-mounted serial log
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --container) CONTAINER="${2:?--container requires a name}"; shift 2 ;;
    --memory) MEMORY="${2:?--memory requires MiB}"; shift 2 ;;
    --timeout) TIMEOUT="${2:?--timeout requires seconds}"; shift 2 ;;
    --host-serial) HOST_SERIAL="${2:?--host-serial requires a path}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done

[[ "$MEMORY" =~ ^[1-9][0-9]*$ ]] || fail "--memory must be MiB"
(( MEMORY >= 2048 )) || fail "memory below 2048 MiB is not a valid sample on this guest"
docker container inspect "$CONTAINER" >/dev/null 2>&1 || fail "container not found: $CONTAINER"
docker exec "$CONTAINER" test -x "$GUEST_QEMU" || fail "missing $GUEST_QEMU in $CONTAINER"
docker exec "$CONTAINER" test -f "$GUEST_BIOS" || fail "missing $GUEST_BIOS in $CONTAINER"
docker exec "$CONTAINER" test -f "$GUEST_KERNEL" || fail "missing $GUEST_KERNEL in $CONTAINER"
docker exec "$CONTAINER" test -f "$GUEST_INITRD" || fail "missing $GUEST_INITRD in $CONTAINER"

echo "METRIC=bare_qemu_tdshim_serial"
echo "NOT_A_POD=1"
echo "CONTAINER=$CONTAINER MEMORY=$MEMORY"
echo "BIOS=$GUEST_BIOS QEMU=$GUEST_QEMU"

docker exec "$CONTAINER" pkill -f "$GUEST_QEMU" >/dev/null 2>&1 || true
rm -f "$HOST_SERIAL"
docker exec "$CONTAINER" rm -f "$GUEST_SERIAL"

start="$(date +%s%N)"
docker exec -d "$CONTAINER" "$GUEST_QEMU" \
  -accel kvm \
  -machine q35,kernel_irqchip=split,confidential-guest-support=tdx \
  -object tdx-guest,id=tdx \
  -cpu host,pmu=off \
  -smp 1 \
  -m "$MEMORY" \
  -bios "$GUEST_BIOS" \
  -kernel "$GUEST_KERNEL" \
  -initrd "$GUEST_INITRD" \
  -append "console=ttyS0 earlyprintk=serial,ttyS0,115200 loglevel=8" \
  -nodefaults \
  -serial "file:${GUEST_SERIAL}" \
  -display none \
  -no-reboot

python3 - "$HOST_SERIAL" "$TIMEOUT" "$start" <<'PY'
import sys, time
path, timeout_s, start_ns = sys.argv[1:]
timeout_s = float(timeout_s)
start = int(start_ns) / 1e9
need = ["Starting RUST", "Linux version", "Freeing initrd", "Run /init", "EFI stub"]
seen = {}
deadline = time.time() + timeout_s
while time.time() < deadline:
    try:
        text = open(path, "rb").read().decode("utf-8", "replace")
    except FileNotFoundError:
        text = ""
    now = time.time() - start
    for marker in need:
        if marker not in seen and marker in text:
            seen[marker] = now
            print(f"MARK {marker} {now:.3f}", flush=True)
    if "Run /init" in seen:
        break
    time.sleep(0.05)
print("EFI_STUB_PRESENT", "yes" if "EFI stub" in seen else "no")
for marker in ("Starting RUST", "Linux version", "Freeing initrd", "Run /init"):
    print(f"RESULT {marker} {seen.get(marker, -1)}")
PY

docker exec "$CONTAINER" pkill -f "$GUEST_QEMU" >/dev/null 2>&1 || true
echo MEASURE_DONE
