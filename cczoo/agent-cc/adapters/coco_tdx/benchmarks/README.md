# CoCo TDX Benchmarks

This directory contains benchmarks for three scopes. Keep the scopes separate when collecting and comparing results.

| Benchmark | Scope | Start | End |
|---|---|---|---|
| Node bootstrap | CoCo container and Kubernetes node | Before `docker run` | Node reports `Ready` |
| Confidential Pod startup | Kata, VMM, TDX guest, and container | `kubectl apply` | Container reports `Ready` |
| Bare QEMU + td-shim | Patched QEMU, td-shim, Linux, and initrd | QEMU process launch | Selected serial-log milestone |

## Prerequisites

Run commands from the repository root unless noted otherwise.

- The host has Intel TDX-enabled KVM, `/dev/kvm`, `/dev/vhost-vsock`, and Docker.
- The CoCo image is available locally and the selected container has a `Ready` Kubernetes node.
- The workload image, by default `docker.io/library/pause:3.10.1`, is visible through the guest registry mirror.
- The target RuntimeClass and its Kata configuration are installed.
- No unrelated confidential VM is running in the measured CoCo container.
- The host background workload is idle or recorded with the benchmark result.

Verify the selected runtime before testing:

```bash
docker exec -e KUBECONFIG=/etc/kubernetes/super-admin.conf \
  <container> kubectl get runtimeclass <runtime>

docker exec <container> \
  grep -E '^(path|kernel|initrd|firmware|default_vcpus|default_maxvcpus|default_memory|use_legacy_serial)' \
  /opt/coco/config/configuration-<runtime>.toml
```

For startup comparisons, keep the vCPU count fixed and pass the memory size explicitly with `--memory`.

## 1. Node Bootstrap

Use `environment/start_coco_instances.sh` only to measure the outer container and Kubernetes bootstrap. It does not create a confidential Pod and must not be used as a TDX guest or firmware startup measurement.

```bash
./environment/start_coco_instances.sh up \
  --count 1 \
  --names coco-tdx-1 \
  --force
```

For concurrent bootstrap:

```bash
./environment/start_coco_instances.sh up \
  --count <N> \
  --jobs <parallel-jobs> \
  --force
```

Record the `TIMING` output for each instance and whether the container image was already local. Clean up after the run:

```bash
./environment/start_coco_instances.sh down --rm
```

## 2. Confidential Pod Startup

Use `measure_tdvf_pod.sh` to measure `kubectl apply` to container `Ready` on an already initialized node. Select the RuntimeClass to benchmark TDVF, QEMU + td-shim, or CLH + td-shim.

### Ready-Time Measurement

The default mode runs one warmup followed by the requested measured runs:

```bash
./benchmarks/measure_tdvf_pod.sh \
  --container <container> \
  --runtime <runtime> \
  --memory 2048 \
  --runs 5
```

Supported RuntimeClass names depend on the installed environment. Typical values are:

```text
kata-selected
kata-qemu-tdx-tdshim
kata-clh-tdx-tdshim
```

The script prints the VMM command line and these metrics:

- `wall_ready_s`: end-to-end Pod startup time
- `vmm_s`: time until the selected QEMU or Cloud Hypervisor process is observed
- `ready_s`: time until the container reports `Ready=true`
- TDX, firmware, kernel, memory, and serial arguments

Use identical image, registry mirror, memory, vCPU count, firmware, kernel, and Kata configuration across compared runs.

### Serial Diagnostic

Use serial mode to inspect firmware and guest boot progress:

```bash
./benchmarks/measure_tdvf_pod.sh \
  --container <container> \
  --runtime <runtime> \
  --memory 2048 \
  --mode serial
```

Serial mode starts one Pod and prints the serial-file size and a prefix of the serial output. Treat this as a diagnostic trace, not as a Pod Ready measurement.

## 3. Bare QEMU + td-shim

Use `measure_tdshim_bare.sh` to isolate patched QEMU, td-shim, Linux, and initrd startup without Kata or Kubernetes.

```bash
./benchmarks/measure_tdshim_bare.sh \
  --container <tdshim-container> \
  --memory 2048 \
  --timeout 25 \
  --host-serial <host-visible-log-path>
```

The script records serial milestones for td-shim, Linux, initrd release, and `/init`, and reports whether an EFI stub marker is present.

This test does not attach `containerd-shim-kata-v2`, kata-agent, or a Pod. Do not compare its final marker directly with Kubernetes `Ready` time.

## Recommended Procedure

1. Confirm the RuntimeClass, Kata TOML, VMM binary, firmware, kernel, and initrd paths.
2. Record host CPU, host memory, kernel version, TDX module state, CoCo image version, and benchmark script revision.
3. Confirm that the test image is cached or consistently available through the same mirror.
4. Run one warmup before measured Pod startup samples.
5. Run at least five samples for each configuration unless performing a fixed concurrency sweep.
6. Change one variable at a time, such as firmware, VMM, memory size, or concurrency.
7. Delete all benchmark Pods and wait for VMM processes to exit before the next run.
8. Report failures separately from successful latency samples.
9. Report raw samples plus mean, standard deviation, minimum, P50, P95, P99, and maximum when enough samples are available.

## Result Checklist

For each result, include:

- Benchmark scope and exact command
- RuntimeClass, VMM, firmware, kernel, and initrd
- Guest vCPU and memory configuration
- Container image and registry state
- Warmup and sample counts
- Raw samples and summary statistics
- Host CPU model, host memory, kernel, and TDX module version
- Failures, timeouts, and run-to-run variation

Keep these intervals separate:

- `apply -> Pod Ready`
- VMM process creation
- firmware and kernel serial milestones
- Pod API deletion
- VMM process exit

Combining these intervals without labels makes results ambiguous and prevents comparison across node bootstrap, Pod startup, and bare firmware tests.
