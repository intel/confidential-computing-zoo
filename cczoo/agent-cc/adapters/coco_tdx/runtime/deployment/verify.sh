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

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG:-/etc/kubernetes/super-admin.conf}"
MEMORY_MIB="${TDSHIM_MEMORY_MIB:-2048}"
TIMEOUT="${TDSHIM_TIMEOUT:-180}"

fail() { echo "ERROR: $*" >&2; exit 1; }
[[ -f "${KUBECONFIG_PATH}" ]] || fail "KUBECONFIG not found: ${KUBECONFIG_PATH}"
export KUBECONFIG="${KUBECONFIG_PATH}"

for runtime in kata-qemu-tdx-tdshim kata-clh-tdx-tdshim; do
  kubectl get runtimeclass "${runtime}" >/dev/null
  name="verify-${runtime##kata-}"
  kubectl delete pod "${name}" --force --grace-period=0 --ignore-not-found >/dev/null 2>&1 || true

  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${name}
  annotations:
    io.katacontainers.config.hypervisor.default_memory: "${MEMORY_MIB}"
spec:
  runtimeClassName: ${runtime}
  restartPolicy: Never
  containers:
  - name: pause
    image: docker.io/library/pause:3.10.1
    imagePullPolicy: IfNotPresent
EOF

  start_ns="$(date +%s%N)"
  if ! kubectl wait --for=condition=Ready "pod/${name}" --timeout="${TIMEOUT}s" >/dev/null; then
    kubectl describe pod "${name}" | tail -n 80 >&2
    fail "${runtime} failed to reach Ready"
  fi
  elapsed="$(awk -v start="${start_ns}" -v end="$(date +%s%N)" 'BEGIN { printf "%.3f", (end-start)/1000000000 }')"

  if [[ "${runtime}" == kata-qemu-tdx-tdshim ]]; then
    pgrep -af '/opt/coco/prebuilt/qemu-tdshim-prefix/bin/qemu-system-x86_64.*final-linux.bin' >/dev/null ||
      fail "QEMU process does not use final-linux.bin"
  else
    pgrep -af '/opt/coco/prebuilt/clh/cloud-hypervisor' >/dev/null ||
      fail "Cloud Hypervisor process is not running"
  fi

  echo "VERIFY_OK runtime=${runtime} ready_s=${elapsed} memory_mib=${MEMORY_MIB}"
  kubectl delete pod "${name}" --force --grace-period=0 --wait=true >/dev/null
  for _ in $(seq 1 100); do
    [[ ! -n "$(kubectl get pod "${name}" -o name 2>/dev/null || true)" ]] && break
    sleep 0.2
  done
done
