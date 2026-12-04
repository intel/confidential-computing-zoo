# CoCo + Cloud Hypervisor (CLH) Build & Patch

This directory builds Cloud Hypervisor `v54.0.0` from the
`align-tdx-support-with-Linux-v6.16-v2-prefault` fork for CoCo on Intel TDX.

## Contents

- [build_clh.sh](build_clh.sh) fetches commit
  `e376782030684f086979113fb36960708e105ad2`, applies the active compatibility
  patch, and builds `cloud-hypervisor --release --features tdx`.
- [patches/0001-tdx-initramfs-and-pit-compat.patch](patches/0001-tdx-initramfs-and-pit-compat.patch)
  completes the direct-boot handoff for the v54 fork: it copies the initramfs
  into private guest RAM, writes bzImage `ramdisk_image` / `ramdisk_size`, adds
  that memory to the TD, and keeps legacy PIT reads compatible with td-shim's
  early Linux boot.

The fork already supplies the Linux 6.16 KVM TDX ABI, TDX guest_memfd support,
firmware/kernel direct boot, and optional TDX private-memory prefaulting. The
remaining patch is still required for initramfs handoff and td-shim boot
compatibility on the pinned commit.

## Prerequisites

- `git`
- Rust toolchain (`cargo` / `rustc`) supported by Cloud Hypervisor v54

## Build

```bash
cd cczoo/agent-cc/adapters/coco_tdx/runtime/components/clh
./build_clh.sh
```

By default, the script uses `/tmp/cloud-hypervisor-src` and produces
`/tmp/cloud-hypervisor-src/target/release/cloud-hypervisor`.

To copy the resulting binary to a custom output directory:

```bash
./build_clh.sh --out-dir /opt/coco/bin
```

## CLH + td-shim CoCo path

`build_clh.sh` supplies only the VMM binary. The complete CoCo runtime also needs:

- td-shim firmware from [td-shim](../td-shim) and the QEMU adaptation from [qemu](../qemu)
- a Kata 4.4+ initrd, whose agent already implements the networking operations
  used by CLH `tcfilter` mode

Build the complete CLH and QEMU td-shim artifact set with:

```bash
cd cczoo/agent-cc/adapters/coco_tdx
./runtime/build_all.sh \
  --out-dir ./runtime/dist \
  --base-initrd /opt/kata/share/kata-containers/kata-containers-initrd.img
```

The installer and verification workflow are documented in
[`../../README.md`](../../README.md).
