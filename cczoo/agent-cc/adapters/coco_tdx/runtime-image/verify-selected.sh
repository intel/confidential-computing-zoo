#!/usr/bin/env bash

# Copyright (c) 2026 Intel Corporation
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG:-/etc/kubernetes/super-admin.conf}"
RUNTIME_CLASS="${RUNTIME_CLASS:-kata-selected}"
POD_NAME="${POD_NAME:-verify-kata-selected}"
MEMORY_MIB="${MEMORY_MIB:-2048}"
VCPU_COUNT="${VCPU_COUNT:-1}"
IMAGE="${VERIFY_IMAGE:-docker.io/library/alpine:3.22}"
TIMEOUT="${VERIFY_TIMEOUT:-300}"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

cleanup() {
    kubectl delete pod "${POD_NAME}" --force --grace-period=0 \
        --ignore-not-found --wait=false >/dev/null 2>&1 || true
}

[[ -f "${KUBECONFIG_PATH}" ]] || fail "KUBECONFIG not found: ${KUBECONFIG_PATH}"
[[ "${MEMORY_MIB}" =~ ^[1-9][0-9]*$ ]] || fail "MEMORY_MIB must be a positive integer"
[[ "${VCPU_COUNT}" =~ ^[1-9][0-9]*$ ]] || fail "VCPU_COUNT must be a positive integer"
export KUBECONFIG="${KUBECONFIG_PATH}"

kubectl get runtimeclass "${RUNTIME_CLASS}" >/dev/null
cleanup
trap cleanup EXIT

cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${POD_NAME}
  annotations:
    io.katacontainers.config.hypervisor.default_memory: "${MEMORY_MIB}"
    io.katacontainers.config.hypervisor.default_vcpus: "${VCPU_COUNT}"
spec:
  runtimeClassName: ${RUNTIME_CLASS}
  restartPolicy: Never
  containers:
  - name: workload
    image: ${IMAGE}
    imagePullPolicy: IfNotPresent
    command: ["/bin/sh", "-ec", "echo AGENTCC_WORKLOAD_READY=1; exec sleep 3600"]
    resources:
      requests:
        cpu: "100m"
        memory: "64Mi"
EOF

if ! kubectl wait --for=condition=Ready "pod/${POD_NAME}" --timeout="${TIMEOUT}s" >/dev/null; then
    kubectl describe pod "${POD_NAME}" | tail -n 80 >&2
    fail "${RUNTIME_CLASS} failed to reach Ready"
fi

kernel="$(kubectl exec "${POD_NAME}" -- uname -r)"
probe="$(kubectl exec "${POD_NAME}" -- /bin/sh -ec '
    test "$(cat /proc/1/comm)" = sleep
    if test -e /dev/tdx_guest || test -d /sys/module/tdx_guest || grep -qw tdx_guest /proc/modules; then
        echo tdx-guest-visible
    else
        echo tdx-guest-interface-not-visible
        exit 1
    fi
')"

printf 'VERIFY_OK runtime=%s kernel=%s probe=%s memory_mib=%s vcpus=%s\n' \
    "${RUNTIME_CLASS}" "${kernel}" "${probe}" "${MEMORY_MIB}" "${VCPU_COUNT}"
