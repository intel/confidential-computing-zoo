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

# Clone (if needed), patch, and build Cloud Hypervisor with Intel TDX and CoCo
# support (upstream KVM TDX ioctls + firmware/kernel/initramfs boot).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="${SCRIPT_DIR}/patches"
RUNTIME_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck disable=SC1091
source "${RUNTIME_DIR}/versions.env"

CLH_REPO="${CLH_REPO:-https://github.com/fengyuleidian0615/cloud-hypervisor.git}"
CLH_BRANCH="${CLH_BRANCH:-align-tdx-support-with-Linux-v6.16-v2-prefault}"
CLH_COMMIT="${CLH_COMMIT:-e376782030684f086979113fb36960708e105ad2}"
CLH_SRC_DIR="${CLH_SRC_DIR:-}"
CLH_OUT_DIR="${CLH_OUT_DIR:-}"
CLH_FEATURES="${CLH_FEATURES:-tdx}"
CLH_JOBS="${CLH_JOBS:-}"
SKIP_CLONE=0
SKIP_PATCH=0
REMOVE_SRC_DIR=0
VERIFY_REFERENCE=0

fail() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "INFO: $*"; }

usage() {
  cat <<'EOF'
Usage: build_clh.sh [options]

Clone, patch, and build Cloud Hypervisor for CoCo + Intel TDX.

Options:
  --src-dir DIR       Source checkout directory (default: /tmp/cloud-hypervisor-src)
  --out-dir DIR       Optional directory to copy built cloud-hypervisor binary
  --repo URL          Cloud Hypervisor git URL (default: fengyuleidian0615 fork)
  --branch BRANCH     Source branch name for reference in build output
  --commit COMMIT     Exact source revision to fetch (default: e376782030684...)
  --tag REVISION      Backward-compatible alias for --commit
  --features LIST     Cargo features to enable (default: tdx)
  --jobs N            Parallel jobs for cargo build
  --skip-clone        Reuse existing --src-dir without cloning
  --skip-patch        Skip applying patches
  --verify-reference  Require the binary to match the validated SHA256
  -h, --help          Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --src-dir) CLH_SRC_DIR="${2:?--src-dir requires a path}"; shift 2 ;;
    --out-dir) CLH_OUT_DIR="${2:?--out-dir requires a path}"; shift 2 ;;
    --repo) CLH_REPO="${2:?--repo requires a URL}"; shift 2 ;;
    --branch) CLH_BRANCH="${2:?--branch requires a branch}"; shift 2 ;;
    --commit) CLH_COMMIT="${2:?--commit requires a revision}"; shift 2 ;;
    --tag) CLH_COMMIT="${2:?--tag requires a revision}"; shift 2 ;;
    --features) CLH_FEATURES="${2:?--features requires a list}"; shift 2 ;;
    --jobs) CLH_JOBS="${2:?--jobs requires a number}"; shift 2 ;;
    --skip-clone) SKIP_CLONE=1; shift ;;
    --skip-patch) SKIP_PATCH=1; shift ;;
    --verify-reference) VERIFY_REFERENCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done

command -v git >/dev/null 2>&1 || fail "git is required"
command -v cargo >/dev/null 2>&1 || fail "cargo (Rust toolchain) is required"

if [[ -z "$CLH_SRC_DIR" ]]; then
  CLH_SRC_DIR="$(mktemp -d -t cloud-hypervisor-src.XXXXXX)"
  REMOVE_SRC_DIR=1
  trap 'rm -rf "${CLH_SRC_DIR}"' EXIT
fi
[[ ! -L "$CLH_SRC_DIR" ]] || fail "source directory must not be a symlink: $CLH_SRC_DIR"
mkdir -p -m 700 "$CLH_SRC_DIR"
[[ "$(stat -c %u "$CLH_SRC_DIR")" == "${EUID}" ]] || fail "source directory is not owned by the current user: $CLH_SRC_DIR"
chmod 700 "$CLH_SRC_DIR"

if [[ ! -d "$CLH_SRC_DIR/.git" ]]; then
  (( SKIP_CLONE == 0 )) || fail "--skip-clone set, but $CLH_SRC_DIR does not exist"
  info "Fetching Cloud Hypervisor $CLH_COMMIT from $CLH_BRANCH into $CLH_SRC_DIR..."
  git init --quiet "$CLH_SRC_DIR"
  git -C "$CLH_SRC_DIR" remote add origin "$CLH_REPO"
  git -C "$CLH_SRC_DIR" fetch --depth 1 origin "$CLH_COMMIT"
  git -C "$CLH_SRC_DIR" checkout --quiet --detach FETCH_HEAD
else
  info "Using existing source directory: $CLH_SRC_DIR"
fi

git -C "$CLH_SRC_DIR" fetch origin "$CLH_COMMIT"
git -C "$CLH_SRC_DIR" checkout --quiet --detach "$CLH_COMMIT"
git -C "$CLH_SRC_DIR" reset --hard HEAD
git -C "$CLH_SRC_DIR" clean -ffdx
actual_commit="$(git -C "$CLH_SRC_DIR" rev-parse HEAD)"
[[ "$actual_commit" == "$CLH_COMMIT" ]] || \
  fail "source commit mismatch: expected $CLH_COMMIT, got $actual_commit"

if (( SKIP_PATCH == 0 )); then
  shopt -s nullglob
  patches=("$PATCH_DIR"/*.patch)
  shopt -u nullglob
  (( ${#patches[@]} > 0 )) || fail "no patches found in $PATCH_DIR"

  for patch in "${patches[@]}"; do
    patch_name="$(basename "$patch")"
    if git -C "$CLH_SRC_DIR" apply --check --reverse "$patch" >/dev/null 2>&1; then
      info "Patch already applied, skipping: $patch_name"
    else
      info "Applying patch: $patch_name"
      git -C "$CLH_SRC_DIR" apply "$patch"
    fi
  done
fi

cargo_args=(
  build
  --manifest-path "$CLH_SRC_DIR/Cargo.toml"
  --release
  --features "$CLH_FEATURES"
)
if [[ -n "$CLH_JOBS" ]]; then
  cargo_args+=(--jobs "$CLH_JOBS")
fi

info "Building cloud-hypervisor (--release --features $CLH_FEATURES)..."
cargo "${cargo_args[@]}"

BIN_PATH="$CLH_SRC_DIR/target/release/cloud-hypervisor"
[[ -x "$BIN_PATH" ]] || fail "expected binary not found: $BIN_PATH"
actual_clh="$(sha256sum "$BIN_PATH" | awk '{print $1}')"
info "Cloud Hypervisor SHA256: ${actual_clh} (validated: ${CLH_VALIDATED_SHA256})"
if (( VERIFY_REFERENCE )) && [[ "${actual_clh}" != "${CLH_VALIDATED_SHA256}" ]]; then
  fail "Cloud Hypervisor reference hash mismatch: expected ${CLH_VALIDATED_SHA256}, got ${actual_clh}"
fi

if [[ -n "$CLH_OUT_DIR" ]]; then
  mkdir -p "$CLH_OUT_DIR"
  cp -f "$BIN_PATH" "$CLH_OUT_DIR/cloud-hypervisor"
  info "Copied binary to: $CLH_OUT_DIR/cloud-hypervisor"
fi

info "Build succeeded: $BIN_PATH"
