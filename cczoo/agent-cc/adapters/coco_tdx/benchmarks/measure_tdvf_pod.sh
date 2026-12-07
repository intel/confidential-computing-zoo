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

# Measure a confidential pause Pod on an already Ready CoCo node.
# This is the Pod-create to container-Ready interval. It is not kubeadm time
# and it is not a td-shim measurement unless the runtime firmware has been
# changed. See README.md in this directory.

set -euo pipefail

CONTAINER="${COCO_CONTAINER:-}"
RUNTIME="${COCO_RUNTIME:-kata-selected}"
IMAGE="${COCO_PAUSE_IMAGE:-docker.io/library/pause:3.10.1}"
RUNS="${COCO_RUNS:-5}"
MEMORY="${COCO_MEMORY:-}"
MODE="${COCO_MEASURE_MODE:-ready}"
TIMEOUT="${COCO_POD_TIMEOUT:-180}"

fail() { echo "ERROR: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: measure_tdvf_pod.sh --container NAME [options]

Run from the host. The CoCo container must already have a Ready node.
The script creates and deletes only pods named coco-measure-*.

Options:
  --container NAME   CoCo container to measure (required)
  --runtime NAME     RuntimeClass (default: kata-selected)
  --image REF        Pause image (default: docker.io/library/pause:3.10.1)
  --runs N           Ready-mode samples after one warmup (default: 5)
  --memory MIB       Pod annotation default_memory; omit to use the toml
  --mode MODE        ready or serial (default: ready)
  --timeout SECONDS  Per-pod Ready timeout (default: 180)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --container) CONTAINER="${2:?--container requires a name}"; shift 2 ;;
    --runtime) RUNTIME="${2:?--runtime requires a name}"; shift 2 ;;
    --image) IMAGE="${2:?--image requires a reference}"; shift 2 ;;
    --runs) RUNS="${2:?--runs requires a number}"; shift 2 ;;
    --memory) MEMORY="${2:?--memory requires MiB}"; shift 2 ;;
    --mode) MODE="${2:?--mode requires ready or serial}"; shift 2 ;;
    --timeout) TIMEOUT="${2:?--timeout requires seconds}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done

[[ -n "$CONTAINER" ]] || { usage; fail "--container is required"; }
[[ "$RUNS" =~ ^[1-9][0-9]*$ ]] || fail "--runs must be a positive integer"
[[ "$TIMEOUT" =~ ^[1-9][0-9]*$ ]] || fail "--timeout must be a positive integer"
[[ "$MODE" == "ready" || "$MODE" == "serial" ]] || fail "--mode must be ready or serial"
[[ -z "$MEMORY" || "$MEMORY" =~ ^[1-9][0-9]*$ ]] || fail "--memory must be MiB"
docker container inspect "$CONTAINER" >/dev/null 2>&1 || fail "container not found: $CONTAINER"

inner="$(mktemp)"
cat >"$inner" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-/etc/kubernetes/super-admin.conf}"

fail() { echo "ERROR: $*" >&2; exit 1; }
yaml_string() { python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$1"; }
vmm_pids() { pgrep -f 'qemu-system-x86_64|cloud-hypervisor' || true; }

cleanup_name() {
  local name="$1"
  kubectl delete pod "$name" --force --grace-period=0 --ignore-not-found >/dev/null 2>&1 || true
  kubectl wait --for=delete "pod/$name" --timeout=90s >/dev/null 2>&1 || true
  local _pid
  for _ in $(seq 1 80); do
    _pid="$(vmm_pids)"
    [[ -z "$_pid" ]] && return 0
    sleep 0.25
  done
}

toml_path="/opt/coco/config/configuration.toml"
if [[ ! -f "$toml_path" ]]; then
  toml_path="/opt/coco/config/configuration-${RUNTIME#kata-}.toml"
fi
firmware="$(awk -F'"' '/^[[:space:]]*firmware[[:space:]]*=/{print $2; exit}' \
  "$toml_path" 2>/dev/null || true)"
echo "METRIC=pod_create_to_container_ready"
echo "RUNTIME=${RUNTIME}"
echo "IMAGE=${IMAGE}"
echo "FIRMWARE=${firmware:-unknown}"
echo "MODE=${MODE}"
if [[ "${firmware:-}" != *OVMF.fd && "${firmware:-}" != */td-shim.bin ]]; then
  echo "WARN: unrecognized firmware path; verify the selected boot mode"
fi
kubectl get runtimeclass "$RUNTIME" >/dev/null || fail "RuntimeClass $RUNTIME is missing"
kubectl get nodes >/dev/null || fail "Kubernetes API is not ready"
if [[ -n "$(vmm_pids)" ]]; then
  fail "a VMM process is already running; refuse to mix its clock with this pod"
fi

measure_one() {
  local name="$1"
  local mem_yaml=""
  if [[ -n "${MEMORY}" ]]; then
    mem_yaml="  annotations:
    io.katacontainers.config.hypervisor.default_memory: \"${MEMORY}\""
  fi
  cleanup_name "$name"
  local start end wall ready_ns vmm_ns phase pid serial=""
  start="$(date +%s%N)"
  kubectl apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: ${name}
  labels:
    app: coco-measure
${mem_yaml}
spec:
  runtimeClassName: $(yaml_string "$RUNTIME")
  restartPolicy: Never
  containers:
  - name: pause
    image: $(yaml_string "$IMAGE")
    imagePullPolicy: IfNotPresent
EOF
  vmm_ns=""
  ready_ns=""
  for _ in $(seq 1 $((TIMEOUT * 10))); do
    if [[ -z "$vmm_ns" ]]; then
      pid="$(vmm_pids | head -1 || true)"
      if [[ -n "$pid" ]]; then
        vmm_ns="$(date +%s%N)"
        echo "VMM_BINARY=$(readlink -f "/proc/${pid}/exe")"
        tr '\0' '\n' <"/proc/${pid}/cmdline" | awk '
          /confidential-guest-support=/ { print "TDX_FLAG="$0 }
          $0=="-bios" { getline; print "QEMU_BIOS="$0 }
          $0=="-drive" { getline; print "QEMU_DRIVE="$0 }
          $0=="-kernel" { getline; print "QEMU_KERNEL="$0 }
          $0=="-m" { getline; print "QEMU_MEM="$0 }
          $0=="-serial" { getline; print "QEMU_SERIAL="$0 }
        '
        serial="$(tr '\0' '\n' <"/proc/${pid}/cmdline" | awk '$0=="-serial"{getline; print; exit}')"
        serial="${serial#file:}"
      fi
    fi
    if kubectl get pod "$name" -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null | grep -qx true; then
      ready_ns="$(date +%s%N)"
      break
    fi
    phase="$(kubectl get pod "$name" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    if [[ "$phase" == "Failed" ]]; then
      break
    fi
    sleep 0.1
  done
  end="$(date +%s%N)"
  wall="$(awk -v s="$start" -v e="$end" 'BEGIN{printf "%.3f", (e-s)/1e9}')"
  if [[ -z "$ready_ns" ]]; then
    echo "FAIL name=$name wall_s=$wall"
    kubectl describe pod "$name" | sed -n '/Events:/,$p' || true
    cleanup_name "$name"
    return 1
  fi
  awk -v s="$start" -v v="${vmm_ns:-0}" -v r="$ready_ns" -v wall="$wall" -v name="$name" 'BEGIN{
    printf "OK name=%s wall_ready_s=%s vmm_s=%.3f ready_s=%.3f\n", name, wall, (v? (v-s)/1e9 : -1), (r-s)/1e9
  }'
  if [[ "${MODE}" == "serial" && -n "$serial" && -f "$serial" ]]; then
    echo "SERIAL_FILE=$serial"
    echo "SERIAL_BYTES=$(wc -c <"$serial")"
    echo "SERIAL_HEAD<<EOF"
    head -c 400 "$serial" || true
    echo
    echo "EOF"
  elif [[ "${MODE}" == "serial" ]]; then
    echo "SERIAL_FILE=missing"
  fi
  cleanup_name "$name"
}

if [[ "${MODE}" == "serial" ]]; then
  measure_one coco-measure-serial
else
  echo "WARMUP"
  measure_one coco-measure-warm
  echo "RUNS ${RUNS}"
  for i in $(seq 1 "$RUNS"); do
    measure_one "coco-measure-$i"
  done
fi
echo MEASURE_DONE
EOS

docker cp "$inner" "$CONTAINER:/tmp/measure_tdvf_pod_inner.sh"
rm -f "$inner"
docker exec \
  -e "RUNTIME=$RUNTIME" \
  -e "IMAGE=$IMAGE" \
  -e "RUNS=$RUNS" \
  -e "MEMORY=$MEMORY" \
  -e "MODE=$MODE" \
  -e "TIMEOUT=$TIMEOUT" \
  -e KUBECONFIG=/etc/kubernetes/super-admin.conf \
  "$CONTAINER" bash /tmp/measure_tdvf_pod_inner.sh
