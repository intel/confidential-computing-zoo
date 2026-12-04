# Reproduce CoCo + td-shim

This directory contains the source-level inputs needed to reproduce the two
validated Intel TDX paths:

- `kata-qemu-tdx-tdshim`: qemu-fan QEMU 11.0.3 + td-shim + Kata agent
- `kata-clh-tdx-tdshim`: patched Cloud Hypervisor v54.0.0 + td-shim + Kata agent

The baseline is a Kata 4.4+ runtime image. It supplies Kubernetes, containerd,
the Kata shim, the TDX guest kernel, and the standard guest initrd. This
repository supplies the VMM/firmware adaptations and runtime registration.

## Compatibility model

The configurations do not depend on stock `main` compatibility:

- **td-shim:** [components/td-shim](components/td-shim) contains the firmware
  build entrypoint and the Linux payload handoff patch.
- **QEMU:** [components/qemu](components/qemu) patches QEMU TDX section types,
  private-memory payload loading, initrd handoff, and payload-info HOB creation.
- **CLH:** [components/clh](components/clh) pins the Linux-6.16 TDX fork at
  v54.0.0 and completes initramfs/PIT compatibility for td-shim direct boot.
- **Kata:** the release initrd is reused directly. Kata 4.4 already implements
  the agent networking operations required by CLH `tcfilter` mode.

The firmware is built with `--features=main,tdx`. **`lazy-accept` is deliberately
not enabled.** QEMU prefault-memory is enabled by default for TDX guests, pre-mapping
unaccepted guest RAM before vCPU start. This is separate from firmware lazy-accept
and shortens eager guest memory acceptance. No prebuilt firmware or VMM binary is
committed to this repo.

## Prerequisites

Build on a Linux x86_64 host with network access and Docker. Required tools:

- `git`, `curl`, `tar`, `make`, `ninja`, `pkg-config`, `sha256sum`
- `clang`, `llvm-ar`, `nasm`
- `rustup`, Rust toolchain `1.99.1`, target `x86_64-unknown-none`
- Python 3 and cargo

The target host or CoCo container must have Intel TDX-enabled KVM and a Kata
4.4+ initrd at the selected `--base-initrd` path.

The QEMU build is intentionally narrow: optional graphics, USB, storage, RDMA,
BPF, disassembly, audio, and debug backends are disabled. This prevents the QEMU
binary from acquiring runtime-only dependencies that are absent from the CoCo
container. KVM and slirp remain enabled for Kata networking.

## Build all artifacts

From inside the CoCo container or another build host with the Kata initrd
available:

```bash
cd cczoo/agent-cc/adapters/coco_tdx
./runtime/build_all.sh \
  --work-dir /tmp/coco-tdshim-all-build \
  --out-dir ./runtime/dist \
  --base-initrd /opt/kata/share/kata-containers/kata-containers-initrd.img
```

Output layout:

```text
runtime/dist/qemu/final-linux.bin
runtime/dist/qemu/qemu-tdshim-prefix/bin/qemu-system-x86_64
runtime/dist/clh/cloud-hypervisor
runtime/dist/clh/kata-containers-initrd-clh.img
```

Add `--verify-reference` to print a match/difference diagnostic for the
validated hashes. Rust and QEMU binaries can embed build paths and compiler
metadata, so a hash difference is not treated as a functional build failure.

## Install and register runtimes

Run inside the CoCo runtime container:

```bash
cd cczoo/agent-cc/adapters/coco_tdx
./runtime/deployment/install.sh \
  --artifact-dir ./runtime/dist \
  --agent-proxy "$HTTPS_PROXY" \
  --agent-no-proxy 'localhost,127.0.0.1,::1,10.96.0.0/12,10.244.0.0/16,10.88.0.0/16' \
  --restart-containerd
```

The installer renders complete Kata TOMLs from the installed base QEMU TDX TOML,
installs both containerd drop-ins, and creates these RuntimeClasses:

- `kata-qemu-tdx-tdshim`
- `kata-clh-tdx-tdshim`

The QEMU and CLH runtimes use the Kata 4.4+ initrd; no guest-agent source
patch or initrd repack is performed.

## Verify

```bash
./runtime/deployment/verify.sh
```

The smoke test creates one 2 GiB, 1-vCPU Pod for each runtime and checks that the
expected QEMU or CLH process is running. The default test image is
`docker.io/library/pause:3.10.1`.

## Source pins

Source revisions and validated artifact hashes are recorded in `versions.env`.
Current pins include td-shim commit `ae20b828267cf5b2593d9e5afe3d85e81dfc7a95`,
qemu-fan QEMU `11.0.3` commit `d63423b0f2c0497ef350bcd1c33932b3268b0fe7`,
Cloud Hypervisor `v54.0.0` commit `e376782030684f086979113fb36960708e105ad2`,
and Kata `4.4.0` runtime artifacts.

## Important path notes

- Do not enable `use_legacy_serial` for td-shim. The tested ACPI table has no
  IOAPIC; the Kata agent must use virtio-console (`hvc0`) instead of `ttyS0`.
- QEMU uses `internetworking_model=none` and QEMU user networking.
- CLH uses `internetworking_model=tcfilter`, `disable_new_netns=false`, and the
  patched Kata agent initrd.
- Switching firmware changes MRTD/RTMR measurements. Do not reuse TDVF policy,
  reference values, or `cc_init_data` unchanged for td-shim.
