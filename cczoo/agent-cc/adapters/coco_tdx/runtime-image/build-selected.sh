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

VMM="${VMM:-qemu}"
BOOT_MODE="${BOOT_MODE:-tdvm}"
KATA_PREFIX="${KATA_PREFIX:-/opt/kata}"
WORK_DIR="${WORK_DIR:-}"

td_shim_commit_override="${TD_SHIM_COMMIT:-}"
td_shim_toolchain_override="${TD_SHIM_TOOLCHAIN:-}"
qemu_commit_override="${QEMU_COMMIT:-}"
clh_commit_override="${CLH_COMMIT:-}"

# shellcheck disable=SC1091
source "${VERSIONS_FILE:-/src/versions.env}"
TD_SHIM_COMMIT="${td_shim_commit_override:-${TD_SHIM_COMMIT}}"
TD_SHIM_TOOLCHAIN="${td_shim_toolchain_override:-${TD_SHIM_RUST_TOOLCHAIN}}"
QEMU_COMMIT="${qemu_commit_override:-${QEMU_COMMIT}}"
CLH_COMMIT="${clh_commit_override:-${CLH_COMMIT}}"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

case "${VMM}" in
    qemu|clh) ;;
    *) fail "VMM must be qemu or clh" ;;
esac

case "${BOOT_MODE}" in
    tdvm|td-shim) ;;
    *) fail "BOOT_MODE must be tdvm or td-shim" ;;
esac

if [[ -z "${WORK_DIR}" ]]; then
    WORK_DIR="$(mktemp -d -t coco-selected-build.XXXXXX)"
    trap 'rm -rf "${WORK_DIR}"' EXIT
fi
[[ ! -L "${WORK_DIR}" ]] || fail "WORK_DIR must not be a symlink"
mkdir -p "${WORK_DIR}"
[[ "$(stat -c %u "${WORK_DIR}")" == "${EUID}" ]] || fail "WORK_DIR is not owned by the current user"
chmod 700 "${WORK_DIR}"

if [[ "${BOOT_MODE}" == "td-shim" || "${VMM}" == "clh" ]]; then
    rustup toolchain install "${TD_SHIM_TOOLCHAIN}" --profile minimal
    rustup default "${TD_SHIM_TOOLCHAIN}"
fi

if [[ "${BOOT_MODE}" == "td-shim" ]]; then
    mkdir -p "${KATA_PREFIX}/share/td-shim"
    rustup target add x86_64-unknown-none --toolchain "${TD_SHIM_TOOLCHAIN}"
    export CC=clang
    export AR=llvm-ar
    export CC_x86_64_unknown_none=clang
    export AR_x86_64_unknown_none=llvm-ar

    td_shim_src="${WORK_DIR}/td-shim"
    if [[ ! -d "${td_shim_src}/.git" ]]; then
        git clone "${TD_SHIM_REPOSITORY}" "${td_shim_src}"
    fi
    git -C "${td_shim_src}" fetch origin "${TD_SHIM_COMMIT}"
    git -C "${td_shim_src}" checkout --detach "${TD_SHIM_COMMIT}"
    git -C "${td_shim_src}" apply /src/patches/td-shim.patch

    pushd "${td_shim_src}" >/dev/null
    ./sh_script/preparation.sh
    cargo "+${TD_SHIM_TOOLCHAIN}" build \
        -p td-shim \
        --target x86_64-unknown-none \
        --release \
        --features=main,tdx
    cargo "+${TD_SHIM_TOOLCHAIN}" run \
        -p td-shim-tools \
        --bin td-shim-ld \
        --features=linker -- \
        target/x86_64-unknown-none/release/ResetVector.bin \
        target/x86_64-unknown-none/release/td-shim \
        -t linux \
        -o "${KATA_PREFIX}/share/td-shim/td-shim.bin"
    popd >/dev/null
fi

if [[ "${VMM}" == "qemu" ]]; then
    qemu_src="${WORK_DIR}/qemu"
    if [[ ! -d "${qemu_src}/.git" ]]; then
        git clone "${QEMU_REPOSITORY}" "${qemu_src}"
    fi
    git -C "${qemu_src}" fetch origin "${QEMU_COMMIT}"
    git -C "${qemu_src}" checkout --detach "${QEMU_COMMIT}"
    if [[ "${BOOT_MODE}" == "td-shim" ]]; then
        python3 /src/patch_qemu_tdshim.py "${qemu_src}"
    fi

    mkdir -p "${qemu_src}/build"
    pushd "${qemu_src}/build" >/dev/null
    ../configure \
        --target-list=x86_64-softmmu \
        --prefix="${KATA_PREFIX}" \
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
        --disable-tools \
        --disable-werror
    make -j"$(nproc)"
    make install
    popd >/dev/null
else
    clh_src="${WORK_DIR}/cloud-hypervisor"
    if [[ ! -d "${clh_src}/.git" ]]; then
        git clone "${CLH_REPOSITORY}" "${clh_src}"
    fi
    git -C "${clh_src}" fetch origin "${CLH_COMMIT}"
    git -C "${clh_src}" checkout --detach "${CLH_COMMIT}"
    git -C "${clh_src}" apply /src/patches/cloud-hypervisor.patch

    cargo build \
        --manifest-path "${clh_src}/Cargo.toml" \
        --release \
        --features tdx
    install -m 0755 "${clh_src}/target/release/cloud-hypervisor" \
        "${KATA_PREFIX}/bin/cloud-hypervisor"
fi

printf 'BOOT_MODE=%s\nVMM=%s\n' "${BOOT_MODE}" "${VMM}" \
    > "${KATA_PREFIX}/share/selected-runtime.env"
