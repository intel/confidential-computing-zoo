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

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNTIME_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ARTIFACT_DIR="${ARTIFACT_DIR:-${RUNTIME_DIR}/dist}"
COCO_ROOT="${COCO_ROOT:-/opt/coco}"
BASE_CONFIG="${BASE_CONFIG:-}"
KERNEL="${KERNEL:-}"
QEMU_INITRD="${QEMU_INITRD:-}"
CONTAINERD_CONF_DIR="${CONTAINERD_CONF_DIR:-/etc/containerd/conf.d}"
AGENT_PROXY="${TDSHIM_AGENT_PROXY:-}"
AGENT_NO_PROXY="${TDSHIM_AGENT_NO_PROXY:-localhost,127.0.0.1,::1,10.96.0.0/12,10.244.0.0/16,10.88.0.0/16}"
RESTART_CONTAINERD=0
APPLY_RUNTIMECLASSES=1

fail() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "INFO: $*"; }
usage() {
  cat <<'EOF'
Usage: install.sh [options]

Install built td-shim, QEMU, CLH, Kata, containerd, and RuntimeClass assets into
a CoCo runtime container.

Options:
  --artifact-dir DIR       build_all.sh output directory (default: ../dist)
  --coco-root DIR          CoCo installation root (default: /opt/coco)
  --base-config FILE       Base QEMU TDX Kata configuration
  --kernel FILE            Guest kernel path visible inside the CoCo container
  --qemu-initrd FILE       Base Kata initrd for QEMU
  --containerd-conf-dir DIR  containerd drop-in directory
  --agent-proxy URL        Guest agent HTTPS proxy
  --agent-no-proxy LIST    Guest agent no_proxy list
  --skip-runtimeclasses     Do not run kubectl apply
  --restart-containerd      Restart containerd after installing drop-ins
  -h, --help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --artifact-dir) ARTIFACT_DIR="${2:?--artifact-dir requires a path}"; shift 2 ;;
    --coco-root) COCO_ROOT="${2:?--coco-root requires a path}"; shift 2 ;;
    --base-config) BASE_CONFIG="${2:?--base-config requires a file}"; shift 2 ;;
    --kernel) KERNEL="${2:?--kernel requires a file}"; shift 2 ;;
    --qemu-initrd) QEMU_INITRD="${2:?--qemu-initrd requires a file}"; shift 2 ;;
    --containerd-conf-dir) CONTAINERD_CONF_DIR="${2:?--containerd-conf-dir requires a path}"; shift 2 ;;
    --agent-proxy) AGENT_PROXY="${2:?--agent-proxy requires a URL}"; shift 2 ;;
    --agent-no-proxy) AGENT_NO_PROXY="${2:?--agent-no-proxy requires a list}"; shift 2 ;;
    --skip-runtimeclasses) APPLY_RUNTIMECLASSES=0; shift ;;
    --restart-containerd) RESTART_CONTAINERD=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done

BASE_CONFIG="${BASE_CONFIG:-${COCO_ROOT}/config/configuration.toml}"
[[ -f "${BASE_CONFIG}" ]] || fail "base Kata config not found: ${BASE_CONFIG}"
read_toml_string() {
  local key="$1"
  sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*\"\([^\"]*\)\".*/\1/p" \
    "${BASE_CONFIG}" | head -n 1
}

KERNEL="${KERNEL:-$(read_toml_string kernel)}"
QEMU_INITRD="${QEMU_INITRD:-$(read_toml_string initrd)}"
FIRMWARE="${COCO_ROOT}/prebuilt/linux-coco-tdx/final-linux.bin"
QEMU_PREFIX="${COCO_ROOT}/prebuilt/qemu-tdshim-prefix"
CLH_PATH="${COCO_ROOT}/prebuilt/clh/cloud-hypervisor"
CLH_INITRD="${COCO_ROOT}/prebuilt/kata/kata-containers-initrd-clh.img"

[[ -f "${ARTIFACT_DIR}/qemu/final-linux.bin" ]] || fail "missing td-shim firmware"
[[ -x "${ARTIFACT_DIR}/qemu/qemu-tdshim-prefix/bin/qemu-system-x86_64" ]] || fail "missing patched QEMU"
[[ -x "${ARTIFACT_DIR}/clh/cloud-hypervisor" ]] || fail "missing patched CLH"
[[ -f "${ARTIFACT_DIR}/clh/kata-containers-initrd-clh.img" ]] || fail "missing CLH initrd"
[[ -f "${KERNEL}" ]] || fail "guest kernel not found: ${KERNEL}"
[[ -f "${QEMU_INITRD}" ]] || fail "QEMU initrd not found: ${QEMU_INITRD}"
[[ -z "$(find "${ARTIFACT_DIR}/qemu/qemu-tdshim-prefix" -type l -print -quit)" ]] || \
  fail "QEMU artifact prefix must not contain symlinks"
[[ "${EUID}" -eq 0 ]] || fail "install.sh must run as root"

mkdir -p "${COCO_ROOT}/prebuilt/linux-coco-tdx" \
  "${COCO_ROOT}/prebuilt/clh" \
  "${COCO_ROOT}/prebuilt/kata" \
  "${COCO_ROOT}/config" \
  "${CONTAINERD_CONF_DIR}"

install -m 0644 "${ARTIFACT_DIR}/qemu/final-linux.bin" "${FIRMWARE}"
rm -rf "${QEMU_PREFIX}"
cp -a --no-preserve=ownership "${ARTIFACT_DIR}/qemu/qemu-tdshim-prefix" "${QEMU_PREFIX}"
chown -R root:root "${QEMU_PREFIX}"
chmod -R go-w "${QEMU_PREFIX}"
install -m 0755 "${ARTIFACT_DIR}/clh/cloud-hypervisor" "${CLH_PATH}"
install -m 0644 "${ARTIFACT_DIR}/clh/kata-containers-initrd-clh.img" "${CLH_INITRD}"

TMP_CONFIG="$(mktemp -d)"
trap 'rm -rf "${TMP_CONFIG}"' EXIT
python3 "${SCRIPT_DIR}/config/render_kata_configs.py" \
  --base-config "${BASE_CONFIG}" \
  --out-dir "${TMP_CONFIG}" \
  --firmware "${FIRMWARE}" \
  --kernel "${KERNEL}" \
  --qemu-path "${QEMU_PREFIX}/bin/qemu-system-x86_64" \
  --clh-path "${CLH_PATH}" \
  --qemu-initrd "${QEMU_INITRD}" \
  --clh-initrd "${CLH_INITRD}" \
  --agent-proxy "${AGENT_PROXY}" \
  --agent-no-proxy "${AGENT_NO_PROXY}"
install -m 0600 "${TMP_CONFIG}/configuration-qemu-tdx-tdshim.toml" \
  "${COCO_ROOT}/config/configuration-qemu-tdx-tdshim.toml"
install -m 0600 "${TMP_CONFIG}/configuration-clh-tdx-tdshim.toml" \
  "${COCO_ROOT}/config/configuration-clh-tdx-tdshim.toml"
install -m 0644 "${SCRIPT_DIR}/config/62-kata-qemu-tdx-tdshim.toml" "${CONTAINERD_CONF_DIR}/"
install -m 0644 "${SCRIPT_DIR}/config/63-kata-clh-tdx-tdshim.toml" "${CONTAINERD_CONF_DIR}/"

if (( APPLY_RUNTIMECLASSES )) && command -v kubectl >/dev/null 2>&1; then
  KUBECONFIG_PATH="${KUBECONFIG:-/etc/kubernetes/super-admin.conf}"
  [[ -f "${KUBECONFIG_PATH}" ]] || fail "KUBECONFIG file not found: ${KUBECONFIG_PATH}"
  KUBECONFIG="${KUBECONFIG_PATH}" kubectl apply -f "${SCRIPT_DIR}/manifests/runtimeclass-kata-qemu-tdx-tdshim.yaml"
  KUBECONFIG="${KUBECONFIG_PATH}" kubectl apply -f "${SCRIPT_DIR}/manifests/runtimeclass-kata-clh-tdx-tdshim.yaml"
fi

if (( RESTART_CONTAINERD )); then
  info "Restarting containerd to load new runtime handlers"
  pkill -TERM -x containerd || true
  for _ in $(seq 1 50); do
    pgrep -x containerd >/dev/null || break
    sleep 0.1
  done
  nohup containerd >/tmp/containerd.log 2>&1 &
  for _ in $(seq 1 60); do
    [[ -S /run/containerd/containerd.sock ]] && break
    sleep 0.2
  done
  [[ -S /run/containerd/containerd.sock ]] || fail "containerd restart failed"
fi

"${QEMU_PREFIX}/bin/qemu-system-x86_64" --version
"${CLH_PATH}" --version
cat <<EOF
INSTALL_OK
  firmware:      ${FIRMWARE}
  QEMU runtime:  kata-qemu-tdx-tdshim
  CLH runtime:   kata-clh-tdx-tdshim
  lazy-accept:   disabled
EOF

if (( ! RESTART_CONTAINERD )); then
  echo "Restart the CoCo container or rerun with --restart-containerd before using the new runtimes."
fi
