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
RUNTIME_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
QEMU_COMPONENT_DIR="${RUNTIME_DIR}/components/qemu"
# shellcheck disable=SC1091
source "${RUNTIME_DIR}/versions.env"

WORK_DIR="${WORK_DIR:-}"
OUT_DIR="${OUT_DIR:-${SCRIPT_DIR}/out}"
SKIP_QEMU=0
VERIFY_REFERENCE=0
REMOVE_WORK_DIR=0

fail() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "INFO: $*"; }
require_cmd() { command -v "$1" >/dev/null 2>&1 || fail "missing required command: $1"; }

usage() {
  cat <<'EOF'
Usage: build.sh [options]

Build td-shim and the QEMU direct-boot adaptation used by CoCo.

Options:
  --work-dir DIR       Reusable source/build directory (default: /tmp/coco-tdshim-build)
  --out-dir DIR        Artifact output directory (default: ./out)
  --skip-qemu          Build only final-linux.bin
  --verify-reference   Require artifacts to match the validated SHA256
  -h, --help           Show help
EOF
}

prepare_work_dir() {
  if [[ -z "${WORK_DIR}" ]]; then
    WORK_DIR="$(mktemp -d -t coco-tdshim-build.XXXXXX)"
    REMOVE_WORK_DIR=1
    trap 'rm -rf "${WORK_DIR}"' EXIT
  fi
  [[ ! -L "${WORK_DIR}" ]] || fail "work directory must not be a symlink: ${WORK_DIR}"
  mkdir -p "${WORK_DIR}"
  [[ "$(stat -c %u "${WORK_DIR}")" == "${EUID}" ]] || fail "work directory is not owned by the current user: ${WORK_DIR}"
  chmod 700 "${WORK_DIR}"
}

prepare_checkout() {
  local path="$1" commit="$2"
  [[ ! -L "${path}" ]] || fail "checkout must not be a symlink: ${path}"
  if [[ -e "${path}" ]]; then
    [[ -d "${path}/.git" ]] || fail "checkout is not a Git repository: ${path}"
    [[ "$(stat -c %u "${path}")" == "${EUID}" ]] || fail "checkout is not owned by the current user: ${path}"
  fi
  git -C "${path}" fetch origin "${commit}"
  git -C "${path}" checkout --detach "${commit}"
  git -C "${path}" reset --hard HEAD
  git -C "${path}" clean -ffdx
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --work-dir) WORK_DIR="${2:?--work-dir requires a path}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:?--out-dir requires a path}"; shift 2 ;;
    --skip-qemu) SKIP_QEMU=1; shift ;;
    --verify-reference) VERIFY_REFERENCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done

for cmd in git cargo rustup clang llvm-ar nasm python3 sha256sum; do
  require_cmd "$cmd"
done
if (( ! SKIP_QEMU )); then
  for cmd in ninja make pkg-config; do
    require_cmd "$cmd"
  done
fi

prepare_work_dir
mkdir -p "${OUT_DIR}"
TD_SRC="${WORK_DIR}/td-shim"
QEMU_SRC="${WORK_DIR}/qemu-${QEMU_VERSION}-fan"
QEMU_CONFIG_ID="tdshim-prefault-v2"

if [[ ! -d "${TD_SRC}/.git" ]]; then
  info "Cloning td-shim at ${TD_SHIM_COMMIT}"
  git clone "${TD_SHIM_REPOSITORY}" "${TD_SRC}"
fi
prepare_checkout "${TD_SRC}" "${TD_SHIM_COMMIT}"

TD_PATCH="${SCRIPT_DIR}/patches/0001-coco-linux-direct-boot.patch"
if git -C "${TD_SRC}" apply --check --reverse "${TD_PATCH}" >/dev/null 2>&1; then
  info "td-shim patch is already applied"
else
  git -C "${TD_SRC}" apply --check "${TD_PATCH}"
  git -C "${TD_SRC}" apply "${TD_PATCH}"
fi

if ! rustup toolchain list | grep -q "^${TD_SHIM_RUST_TOOLCHAIN}-"; then
  rustup toolchain install "${TD_SHIM_RUST_TOOLCHAIN}"
fi
if ! rustup target list --installed --toolchain "${TD_SHIM_RUST_TOOLCHAIN}" | grep -qx 'x86_64-unknown-none'; then
  rustup target add x86_64-unknown-none --toolchain "${TD_SHIM_RUST_TOOLCHAIN}"
fi
export CC=clang
export AR=llvm-ar
export CC_x86_64_unknown_none=clang
export AR_x86_64_unknown_none=llvm-ar

info "Building td-shim with features=${TD_SHIM_FEATURES} (lazy-accept disabled)"
pushd "${TD_SRC}" >/dev/null
./sh_script/preparation.sh
cargo "+${TD_SHIM_RUST_TOOLCHAIN}" build \
  -p td-shim \
  --target x86_64-unknown-none \
  --release \
  --features="${TD_SHIM_FEATURES}"
cargo "+${TD_SHIM_RUST_TOOLCHAIN}" run \
  -p td-shim-tools \
  --bin td-shim-ld \
  --features=linker -- \
  target/x86_64-unknown-none/release/ResetVector.bin \
  target/x86_64-unknown-none/release/td-shim \
  -t linux \
  -o "${OUT_DIR}/final-linux.bin"
popd >/dev/null

if (( ! SKIP_QEMU )); then
  if [[ ! -d "${QEMU_SRC}/.git" ]]; then
    info "Cloning QEMU ${QEMU_BRANCH}"
    git clone --branch "${QEMU_BRANCH}" --single-branch \
      "${QEMU_REPOSITORY}" "${QEMU_SRC}"
  fi
  prepare_checkout "${QEMU_SRC}" "${QEMU_COMMIT}"
  python3 "${QEMU_COMPONENT_DIR}/patch_qemu_tdshim.py" "${QEMU_SRC}"

  QEMU_PREFIX="${OUT_DIR}/qemu-tdshim-prefix"
  configured_prefix=""
  if [[ -f "${QEMU_SRC}/build/meson-private/cmd_line.txt" ]]; then
    configured_prefix="$(sed -n 's/^prefix = //p' "${QEMU_SRC}/build/meson-private/cmd_line.txt" | head -n 1)"
  fi
  if [[ ! -f "${QEMU_SRC}/build/build.ninja" ||
        ! -f "${QEMU_SRC}/build/Makefile" ||
        "${configured_prefix}" != "${QEMU_PREFIX}" ||
        "$(cat "${QEMU_SRC}/build/.tdshim-config-id" 2>/dev/null || true)" != "${QEMU_CONFIG_ID}" ]]; then
    rm -rf "${QEMU_SRC}/build"
    pushd "${QEMU_SRC}" >/dev/null
    ./configure \
      --target-list=x86_64-softmmu \
      --prefix="${QEMU_PREFIX}" \
      --enable-kvm \
      --enable-slirp \
      --disable-capstone \
      --disable-docs \
      --disable-gtk \
      --disable-sdl \
      --disable-sdl-image \
      --disable-vnc \
      --disable-spice \
      --disable-opengl \
      --disable-virglrenderer \
      --disable-libusb \
      --disable-usb-redir \
      --disable-libiscsi \
      --disable-libnfs \
      --disable-rbd \
      --disable-rdma \
      --disable-snappy \
      --disable-lzo \
      --disable-libpmem \
      --disable-linux-aio \
      --disable-linux-io-uring \
      --disable-pa \
      --disable-smartcard \
      --disable-curl \
      --disable-blkio \
      --disable-bpf \
      --disable-brlapi \
      --disable-curses \
      --disable-fdt \
      --disable-gnutls \
      --disable-libdw \
      --disable-libssh \
      --disable-libudev \
      --disable-numa \
      --disable-png \
      --disable-seccomp \
      --disable-zstd \
      --disable-tools \
      --disable-werror
    echo "${QEMU_CONFIG_ID}" > "${QEMU_SRC}/build/.tdshim-config-id"
    popd >/dev/null
  fi
  make -C "${QEMU_SRC}" -j"$(nproc)"
  make -C "${QEMU_SRC}" install
  "${QEMU_PREFIX}/bin/qemu-system-x86_64" --version
fi

actual_td_shim="$(sha256sum "${OUT_DIR}/final-linux.bin" | awk '{print $1}')"
info "td-shim SHA256: ${actual_td_shim} (validated: ${TD_SHIM_VALIDATED_SHA256})"
if (( VERIFY_REFERENCE )) && [[ "${actual_td_shim}" != "${TD_SHIM_VALIDATED_SHA256}" ]]; then
  fail "td-shim reference hash mismatch: expected ${TD_SHIM_VALIDATED_SHA256}, got ${actual_td_shim}"
fi
if (( ! SKIP_QEMU )); then
  actual_qemu="$(sha256sum "${OUT_DIR}/qemu-tdshim-prefix/bin/qemu-system-x86_64" | awk '{print $1}')"
  info "QEMU SHA256: ${actual_qemu} (validated: ${QEMU_VALIDATED_SHA256})"
  if (( VERIFY_REFERENCE )) && [[ "${actual_qemu}" != "${QEMU_VALIDATED_SHA256}" ]]; then
    fail "QEMU reference hash mismatch: expected ${QEMU_VALIDATED_SHA256}, got ${actual_qemu}"
  fi
fi

cat <<EOF
BUILD_OK
  firmware: ${OUT_DIR}/final-linux.bin
  qemu:     ${OUT_DIR}/qemu-tdshim-prefix/bin/qemu-system-x86_64
  features: ${TD_SHIM_FEATURES} (lazy-accept not enabled)
EOF
