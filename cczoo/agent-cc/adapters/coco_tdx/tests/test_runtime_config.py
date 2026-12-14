from __future__ import annotations

import argparse
import importlib.util
from pathlib import Path
import tempfile
import unittest


COCO_ROOT = Path(__file__).resolve().parents[1]


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


configure_runtime = load_module(
    "configure_runtime",
    COCO_ROOT / "runtime-image" / "configure-runtime.py",
)
render_kata_configs = load_module(
    "render_kata_configs",
    COCO_ROOT / "runtime" / "deployment" / "config" / "render_kata_configs.py",
)


BASE_CONFIG = '''
[hypervisor.qemu]
path = "/old/qemu"
firmware = "/old/firmware"
kernel = "/old/kernel"
image = "/old/image"
# initrd = "/old/initrd"
use_legacy_serial = true
disable_vhost_net = true
internetworking_model = "tcfilter"
disable_new_netns = false
use_qemu_user_net = false
firmware_volume = "/old/volume"
default_vcpus = 2
default_maxvcpus = 4
default_memory = 4096
shared_fs = "virtio-fs"
kernel_params = "agent.log=debug console=ttyS0"

[runtime]
experimental = []
'''


class ConfigureRuntimeTests(unittest.TestCase):
    def test_tdshim_preserves_base_kernel_parameters(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            kata_root = Path(temporary_directory) / "kata"
            defaults = kata_root / "share" / "defaults" / "kata-containers" / "runtime-rs"
            defaults.mkdir(parents=True)
            (defaults / "configuration-qemu-tdx-runtime-rs.toml").write_text(
                BASE_CONFIG, encoding="utf-8"
            )

            for relative_path in (
                "bin/qemu-system-x86_64",
                "share/td-shim/td-shim.bin",
                "share/kata-containers/vmlinuz.container",
                "share/kata-containers/kata-containers-initrd-confidential.img",
            ):
                path = kata_root / relative_path
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"asset")

            output = Path(temporary_directory) / "config" / "configuration.toml"
            configure_runtime.VMM = "qemu"
            configure_runtime.BOOT_MODE = "td-shim"
            configure_runtime.KATA_ROOT = kata_root
            configure_runtime.DEFAULTS = kata_root / "share" / "defaults" / "kata-containers"
            configure_runtime.COCO_CONFIG = output

            configure_runtime.main()

            rendered = output.read_text(encoding="utf-8")
            self.assertIn('experimental = ["force_guest_pull"]', rendered)
            self.assertIn(
                'kernel_params = "agent.log=debug console=ttyS0 '
                'cgroup_no_v1=all systemd.unified_cgroup_hierarchy=1"',
                rendered,
            )
            self.assertEqual(rendered.count("console=ttyS0"), 1)
            self.assertIn('image = ""', rendered)
            self.assertIn('initrd = "', rendered)

    def test_tdshim_replaces_conflicting_kernel_parameters(self) -> None:
        params = configure_runtime.tune_kernel_params(
            "agent.log=debug console=hvc0 cgroup_no_v1=none "
            "systemd.unified_cgroup_hierarchy=0"
        )
        self.assertEqual(
            params,
            "agent.log=debug console=ttyS0 cgroup_no_v1=all "
            "systemd.unified_cgroup_hierarchy=1",
        )


class RenderKataConfigsTests(unittest.TestCase):
    def test_qemu_render_preserves_required_base_parameters(self) -> None:
        args = argparse.Namespace(
            qemu_path="/new/qemu",
            clh_path="/new/clh",
            qemu_initrd="/new/qemu-initrd",
            clh_initrd="/new/clh-initrd",
            firmware="/new/firmware",
            kernel="/new/kernel",
            default_vcpus=1,
            default_memory=2048,
            agent_proxy="https://proxy.example:8443",
            agent_no_proxy="localhost,127.0.0.1,10.0.0.0/8",
        )

        base_config = BASE_CONFIG.replace("# initrd =", "initrd =")
        rendered = render_kata_configs.render(base_config, "qemu", args)

        self.assertIn("agent.log=debug", rendered)
        self.assertIn("ip=dhcp", rendered)
        self.assertIn("agent.https_proxy=https://proxy.example:8443", rendered)
        self.assertIn("loglevel=0 quiet", rendered)
        self.assertNotIn("console=ttyS0", rendered)
        self.assertIn("use_qemu_user_net = true", rendered)
        self.assertIn("default_memory = 2048", rendered)

    def test_duplicate_kernel_parameters_are_removed(self) -> None:
        params = render_kata_configs.tune_kernel_params(
            "ip=dhcp loglevel=4 quiet console=ttyS0 agent.log=debug",
            "qemu",
            "",
            "",
        )
        self.assertEqual(params, "ip=dhcp agent.log=debug loglevel=0 quiet")


if __name__ == "__main__":
    unittest.main()
