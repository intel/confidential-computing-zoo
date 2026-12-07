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
RUNTIME_DIR="${SCRIPT_DIR}"
WORK_DIR="${WORK_DIR:-}"
OUT_DIR="${OUT_DIR:-${RUNTIME_DIR}/dist}"
BASE_INITRD="${BASE_INITRD:-/opt/kata/share/kata-containers/kata-containers-initrd.img}"
VERIFY_ARGS=()
REMOVE_WORK_DIR=0

fail() { echo "ERROR: $*" >&2; exit 1; }
usage() {
  cat <<'EOF'
Usage: build_all.sh [options]

Build all VMM and guest firmware artifacts needed for both td-shim runtimes.

Options:
  --work-dir DIR       Reusable source/build directory
  --out-dir DIR        Artifact directory (default: ./dist)
  --base-initrd FILE   Kata 4.4+ initrd copied for the CLH runtime
  --verify-reference   Require validated binary hashes for all artifacts
  -h, --help
EOF
}

prepare_work_dir() {
  if [[ -z "${WORK_DIR}" ]]; then
    WORK_DIR="$(mktemp -d -t coco-tdshim-all-build.XXXXXX)"
    REMOVE_WORK_DIR=1
    trap 'rm -rf "${WORK_DIR}"' EXIT
  fi
  [[ ! -L "${WORK_DIR}" ]] || fail "work directory must not be a symlink: ${WORK_DIR}"
  mkdir -p "${WORK_DIR}"
  [[ "$(stat -c %u "${WORK_DIR}")" == "${EUID}" ]] || fail "work directory is not owned by the current user: ${WORK_DIR}"
  chmod 700 "${WORK_DIR}"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --work-dir) WORK_DIR="${2:?--work-dir requires a path}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:?--out-dir requires a path}"; shift 2 ;;
    --base-initrd) BASE_INITRD="${2:?--base-initrd requires a file}"; shift 2 ;;
    --verify-reference) VERIFY_ARGS=(--verify-reference); shift ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done

prepare_work_dir
mkdir -p "${OUT_DIR}/qemu" "${OUT_DIR}/clh"

"${RUNTIME_DIR}/components/td-shim/build.sh" \
  --work-dir "${WORK_DIR}/qemu-tdshim" \
  --out-dir "${OUT_DIR}/qemu" \
  "${VERIFY_ARGS[@]}"

"${RUNTIME_DIR}/components/clh/build_clh.sh" \
  --src-dir "${WORK_DIR}/cloud-hypervisor" \
  --out-dir "${OUT_DIR}/clh" \
  "${VERIFY_ARGS[@]}"

[[ -f "${BASE_INITRD}" ]] || fail "Kata initrd not found: ${BASE_INITRD}"
install -m 0644 "${BASE_INITRD}" \
  "${OUT_DIR}/clh/kata-containers-initrd-clh.img"

cat <<EOF
BUILD_ALL_OK
  td-shim:    ${OUT_DIR}/qemu/final-linux.bin
  QEMU:       ${OUT_DIR}/qemu/qemu-tdshim-prefix/bin/qemu-system-x86_64
  CLH:        ${OUT_DIR}/clh/cloud-hypervisor
  CLH initrd: ${OUT_DIR}/clh/kata-containers-initrd-clh.img
EOF
