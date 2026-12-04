#!/usr/bin/env python3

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

from __future__ import annotations

import os
import re
from pathlib import Path


VMM = os.environ.get("VMM", "qemu")
BOOT_MODE = os.environ.get("BOOT_MODE", "tdvm")
KATA_ROOT = Path("/opt/kata")
DEFAULTS = KATA_ROOT / "share" / "defaults" / "kata-containers"
COCO_CONFIG = Path("/opt/coco/config/configuration.toml")


def first_existing(paths: list[Path], description: str) -> Path:
    for path in paths:
        if path.is_file():
            return path
    raise SystemExit(f"{description} not found; checked: {', '.join(map(str, paths))}")


def replace_one(text: str, key: str, value: str) -> str:
    pattern = re.compile(rf"^(?P<indent>\s*){re.escape(key)}\s*=.*$", re.MULTILINE)
    updated, count = pattern.subn(
        lambda match: f"{match.group('indent')}{key} = {value}", text, count=1
    )
    if count != 1:
        raise SystemExit(f"expected exactly one {key!r} assignment")
    return updated


def quoted(value: Path | str) -> str:
    text = str(value).replace("\\", "\\\\").replace('"', '\\"')
    return f'"{text}"'


def main() -> None:
    if VMM not in {"qemu", "clh"}:
        raise SystemExit(f"unsupported VMM: {VMM}")
    if BOOT_MODE not in {"tdvm", "td-shim"}:
        raise SystemExit(f"unsupported BOOT_MODE: {BOOT_MODE}")

    if VMM == "clh":
        config_candidates = [
            DEFAULTS / "configuration-clh-tdx.toml",
            DEFAULTS / "configuration-clh.toml",
            DEFAULTS / "configuration-qemu-tdx.toml",
            DEFAULTS / "configuration-qemu.toml",
        ]
    else:
        config_candidates = [
            DEFAULTS / "configuration-qemu-tdx.toml",
            DEFAULTS / "configuration-qemu.toml",
        ]
    base_config = first_existing(config_candidates, f"base {VMM} TDX configuration")
    text = base_config.read_text(encoding="utf-8")

    vmm_path = KATA_ROOT / "bin" / (
        "qemu-system-x86_64" if VMM == "qemu" else "cloud-hypervisor"
    )
    if not vmm_path.is_file():
        raise SystemExit(f"selected VMM binary not found: {vmm_path}")

    text = replace_one(text, "path", quoted(vmm_path))
    if VMM == "clh":
        if "[hypervisor.qemu]" in text:
            text = text.replace("[hypervisor.qemu]", "[hypervisor.clh]", 1)
        text = replace_one(text, "disable_vhost_net", "true")
        text = replace_one(text, "internetworking_model", quoted("tcfilter"))
        text = replace_one(text, "disable_new_netns", "false")

    if BOOT_MODE == "td-shim":
        firmware = KATA_ROOT / "share" / "td-shim" / "td-shim.bin"
        if not firmware.is_file():
            raise SystemExit(f"selected firmware not found: {firmware}")
        text = replace_one(text, "firmware", quoted(firmware))
        text = replace_one(text, "use_legacy_serial", "false")

    COCO_CONFIG.parent.mkdir(parents=True, exist_ok=True)
    COCO_CONFIG.write_text(text, encoding="utf-8")


if __name__ == "__main__":
    main()
