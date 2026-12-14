# syntax=docker/dockerfile:1.7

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

ARG VMM=qemu
ARG BOOT_MODE=tdvm
ARG KATA_VERSION
ARG KATA_ARCH
ARG KATA_PACKAGE_SHA256
ARG K8S_VERSION=1.32.0
ARG KUBEADM_SHA256=8a10abe691a693d6deeeb1c992bc75da9d8c76718a22327688f7eb1d7c15f0d6
ARG KUBELET_SHA256=5ad4965598773d56a37a8e8429c3dc3d86b4c5c26d8417ab333ae345c053dae2
ARG KUBECTL_SHA256=646d58f6d98ee670a71d9cdffbf6625aeea2849d567f214bc43a35f8ccb7bf70
ARG CNI_VERSION=1.6.2
ARG CNI_SHA256=b8e811578fb66023f90d2e238d80cec3bdfca4b44049af74c374d4fae0f9c090
ARG RUSTUP_INIT_SHA256=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
ARG TD_SHIM_COMMIT
ARG QEMU_COMMIT
ARG CLH_COMMIT
ARG TD_SHIM_TOOLCHAIN

FROM ubuntu:24.04 AS release-assets

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

ARG KATA_VERSION
ARG KATA_ARCH
ARG KATA_PACKAGE_SHA256

COPY cczoo/agent-cc/adapters/coco_tdx/runtime/versions.env /src/versions.env

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        zstd \
    && rm -rf /var/lib/apt/lists/*

RUN kata_version_override="${KATA_VERSION-}" \
    && kata_arch_override="${KATA_ARCH-}" \
    && kata_sha_override="${KATA_PACKAGE_SHA256-}" \
    && source /src/versions.env \
    && KATA_VERSION="${kata_version_override:-${KATA_VERSION}}" \
    && KATA_ARCH="${kata_arch_override:-${KATA_PACKAGE_ARCH}}" \
    && KATA_PACKAGE_SHA256="${kata_sha_override:-${KATA_PACKAGE_SHA256}}" \
    && package="kata-static-${KATA_VERSION}-${KATA_ARCH}.tar.zst" \
    && url="https://github.com/kata-containers/kata-containers/releases/download/${KATA_VERSION}/${package}" \
    && curl --fail --location --retry 5 --output "/tmp/${package}" "${url}" \
    && echo "${KATA_PACKAGE_SHA256}  /tmp/${package}" | sha256sum --check --strict \
    && tar --zstd --extract --file "/tmp/${package}" --directory / \
    && rm -f "/tmp/${package}"

FROM release-assets AS selected-runtime

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

ARG VMM
ARG BOOT_MODE
ARG TD_SHIM_COMMIT
ARG QEMU_COMMIT
ARG CLH_COMMIT
ARG TD_SHIM_TOOLCHAIN
ARG RUSTUP_INIT_SHA256

RUN case "${VMM}" in qemu|clh) ;; *) echo "unsupported VMM: ${VMM}" >&2; exit 2;; esac \
    && case "${BOOT_MODE}" in tdvm|td-shim) ;; *) echo "unsupported BOOT_MODE: ${BOOT_MODE}" >&2; exit 2;; esac

COPY --chmod=0755 cczoo/agent-cc/adapters/coco_tdx/runtime-image/build-selected.sh /usr/local/bin/build-selected
COPY cczoo/agent-cc/adapters/coco_tdx/runtime/versions.env /src/versions.env
COPY cczoo/agent-cc/adapters/coco_tdx/runtime/components/td-shim/patches/0001-coco-linux-direct-boot.patch /src/patches/td-shim.patch
COPY cczoo/agent-cc/adapters/coco_tdx/runtime/components/qemu/patch_qemu_tdshim.py /src/patch_qemu_tdshim.py
COPY cczoo/agent-cc/adapters/coco_tdx/runtime/components/clh/patches/0001-tdx-initramfs-and-pit-compat.patch /src/patches/cloud-hypervisor.patch

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            build-essential \
            clang \
            curl \
            git \
            libcap-ng-dev \
            libglib2.0-dev \
            libpixman-1-dev \
            libseccomp-dev \
            libslirp-dev \
            llvm \
            meson \
            nasm \
            ninja-build \
            pkg-config \
            python3 \
    && rm -rf /var/lib/apt/lists/* \
    && if [[ "${BOOT_MODE}" == "td-shim" || "${VMM}" == "clh" ]]; then \
        curl --fail --location --retry 5 --output /tmp/rustup-init \
            https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init \
        && echo "${RUSTUP_INIT_SHA256}  /tmp/rustup-init" | sha256sum --check --strict \
        && chmod 0700 /tmp/rustup-init \
        && /tmp/rustup-init -y --profile minimal --no-modify-path --default-toolchain none \
        && rm -f /tmp/rustup-init; \
    fi \
    && PATH="/root/.cargo/bin:${PATH}" \
       VMM="${VMM}" \
       BOOT_MODE="${BOOT_MODE}" \
       TD_SHIM_COMMIT="${TD_SHIM_COMMIT-}" \
       QEMU_COMMIT="${QEMU_COMMIT-}" \
       CLH_COMMIT="${CLH_COMMIT-}" \
       TD_SHIM_TOOLCHAIN="${TD_SHIM_TOOLCHAIN-}" \
       /usr/local/bin/build-selected

FROM ubuntu:24.04 AS runtime

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

ARG VMM
ARG BOOT_MODE
ARG K8S_VERSION
ARG KUBEADM_SHA256
ARG KUBELET_SHA256
ARG KUBECTL_SHA256
ARG CNI_VERSION
ARG CNI_SHA256
ARG KATA_VERSION

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates \
        conntrack \
        containerd \
        cpio \
        curl \
        ebtables \
        ethtool \
        fuse3 \
        iproute2 \
        iptables \
        kmod \
        python3 \
        skopeo \
        socat \
        util-linux \
    && rm -rf /var/lib/apt/lists/*

RUN arch=amd64 \
    && install -d /opt/cni/bin /usr/local/bin \
    && for command in kubeadm kubelet kubectl; do \
        checksum_var="${command^^}_SHA256"; \
        curl --fail --location --retry 5 \
            --output "/usr/local/bin/${command}" \
            "https://dl.k8s.io/release/v${K8S_VERSION}/bin/linux/${arch}/${command}"; \
        echo "${!checksum_var}  /usr/local/bin/${command}" | sha256sum --check --strict; \
        chmod 0755 "/usr/local/bin/${command}"; \
    done \
    && curl --fail --location --retry 5 --output /tmp/cni.tgz \
        "https://github.com/containernetworking/plugins/releases/download/v${CNI_VERSION}/cni-plugins-linux-${arch}-v${CNI_VERSION}.tgz" \
    && echo "${CNI_SHA256}  /tmp/cni.tgz" | sha256sum --check --strict \
    && tar -xzf /tmp/cni.tgz -C /opt/cni/bin \
    && rm -f /tmp/cni.tgz \
    && find /opt/cni/bin -type f -exec chmod 0755 {} +

COPY --from=selected-runtime /opt/kata /opt/kata
COPY cczoo/agent-cc/adapters/coco_tdx/runtime/versions.env /src/versions.env
COPY cczoo/agent-cc/adapters/coco_tdx/runtime-image/configure-runtime.py /usr/local/bin/configure-runtime
COPY --chmod=0755 cczoo/agent-cc/adapters/coco_tdx/runtime-image/verify-selected.sh /usr/local/bin/verify-selected
COPY cczoo/agent-cc/adapters/coco_tdx/runtime-image/containerd-selected.toml /etc/containerd/conf.d/50-selected-runtime.toml

RUN kata_version_override="${KATA_VERSION-}" \
    && source /src/versions.env \
    && KATA_VERSION="${kata_version_override:-${KATA_VERSION}}" \
    && VMM="${VMM}" BOOT_MODE="${BOOT_MODE}" python3 /usr/local/bin/configure-runtime \
    && install -m 0755 /opt/kata/runtime-rs/bin/containerd-shim-kata-v2 /opt/kata/bin/containerd-shim-kata-v2 \
    && install -d /var/lib/containerd /var/lib/containerd/tmpmounts /run/containerd /opt/coco/metadata \
    && containerd config default > /etc/containerd/config.toml \
    && sed -i '1i imports = ["/etc/containerd/conf.d/*.toml"]' /etc/containerd/config.toml \
    && if [[ "${VMM}" == "qemu" ]]; then \
        ln -sf /opt/kata/bin/qemu-system-x86_64 /usr/local/bin/selected-vmm; \
    else \
        ln -sf /opt/kata/bin/cloud-hypervisor /usr/local/bin/selected-vmm; \
    fi \
    && printf 'KATA_VERSION=%s\nVMM=%s\nBOOT_MODE=%s\n' \
        "${KATA_VERSION}" "${VMM}" "${BOOT_MODE}" > /opt/coco/metadata/runtime.env \
    && test -x /usr/local/bin/kubeadm \
    && test -x /usr/local/bin/verify-selected \
    && test -x /opt/kata/bin/containerd-shim-kata-v2

ENV PATH="/opt/kata/bin:/usr/local/bin:${PATH}" \
    KUBECONFIG=/etc/kubernetes/super-admin.conf \
    VMM="${VMM}" \
    BOOT_MODE="${BOOT_MODE}"

WORKDIR /opt/coco
CMD ["/bin/bash"]
