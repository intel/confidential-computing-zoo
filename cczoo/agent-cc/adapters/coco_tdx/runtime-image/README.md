# Selectable CoCo TDX Runtime Image

This directory builds a self-contained development image from the official
Kata 4.4.0 static release. It does not use or consume a downstream guest image.
The image installs containerd, kubeadm, kubelet, kubectl, CNI plugins, and a
selected Kata TDX runtime.

## Build choices

- `VMM=qemu` or `VMM=clh`
- `BOOT_MODE=tdvm` or `BOOT_MODE=td-shim`

`tdvm` uses the stock TDX firmware from the Kata release with the pinned,
optimized QEMU or Cloud Hypervisor build. `td-shim` additionally builds and
installs the compatibility firmware and applies the matching VMM patch.
Build arguments for source commits are exposed for controlled upgrades.

Run builds from the repository root so the two local compatibility patches are
available in the Docker build context:

```bash
# QEMU + standard TD boot
docker build \
  -f cczoo/agent-cc/adapters/coco_tdx/runtime-image/Dockerfile \
  --build-arg VMM=qemu \
  --build-arg BOOT_MODE=tdvm \
  -t coco-tdx:qemu-tdvm .

# Cloud Hypervisor + td-shim
docker build \
  -f cczoo/agent-cc/adapters/coco_tdx/runtime-image/Dockerfile \
  --build-arg VMM=clh \
  --build-arg BOOT_MODE=td-shim \
  -t coco-tdx:clh-td-shim .
```

The same arguments produce the other two combinations.

## Build inputs

`KATA_VERSION`, `KATA_PACKAGE_SHA256`, `TD_SHIM_COMMIT`, `QEMU_COMMIT`, and
`CLH_COMMIT` are build arguments. Kubernetes, CNI, and rustup artifacts also
have SHA256 build arguments. Keep every corresponding checksum pinned when
changing a release version; the build fails closed on a mismatch. The default
Kata release asset is:

```text
kata-static-4.4.0-amd64.tar.zst
SHA256 ccbc0cbc591089d0c57012b78da64b23ef43e0bac0f869dc7bfebe8588c33986
```

The final container keeps the complete Kata package under `/opt/kata` and
writes the selected runtime configuration to:

```text
/opt/coco/config/configuration.toml
/etc/containerd/conf.d/50-selected-runtime.toml
```

Kubernetes should register that containerd configuration with runtime handler
`kata-selected`. The image defaults to an interactive shell because cluster
bootstrap depends on the host's cgroup layout, networking, `/dev/kvm`, and
`/dev/vhost-vsock` setup.

## Host launch

```bash
docker run --rm -it \
  --privileged \
  --cgroupns host \
  --device /dev/kvm \
  --device /dev/vhost-vsock \
  --tmpfs /var/lib/containerd/tmpmounts:rw,size=8g \
  coco-tdx:qemu-tdvm
```

Inside the container, inspect the pinned selection with:

```bash
cat /opt/coco/metadata/runtime.env
cat /opt/kata/share/selected-runtime.env
selected-vmm --version
```

After registering `kata-selected` and bootstrapping the cluster, run the
smoke test installed in the runtime image:

```bash
verify-selected
```

The smoke test proves container creation, workload execution, and visibility of
the TDX guest interface. It is not a remote-attestation, Quote, image-policy, or
end-to-end Agent-CC service test.

## Adding another VMM

Add its release binary path and compatibility build branch to
`build-selected.sh`, then add its configuration translation to
`configure-runtime.py`. Keep the accepted `VMM` values explicit so a typo cannot
silently build a different runtime.
