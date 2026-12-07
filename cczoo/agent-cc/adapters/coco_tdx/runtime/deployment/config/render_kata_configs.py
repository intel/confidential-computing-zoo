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

"""Render complete Kata configurations for QEMU/CLH + td-shim."""

from __future__ import annotations

import argparse
import json
import os
import re
from pathlib import Path
from urllib.parse import urlsplit


def replace_key(text: str, key: str, value: str) -> str:
    pattern = re.compile(rf"^(?P<indent>\s*){re.escape(key)}\s*=.*$", re.MULTILINE)
    updated, count = pattern.subn(lambda match: f"{match.group('indent')}{key} = {value}", text, count=1)
    if count != 1:
        raise ValueError(f"expected exactly one {key!r} assignment, found {count}")
    return updated


def quoted(value: str) -> str:
    return json.dumps(value)


def validate_network_args(proxy: str, no_proxy: str) -> None:
    if proxy:
        parsed = urlsplit(proxy)
        if (
            parsed.scheme not in {"http", "https"}
            or not parsed.hostname
            or parsed.username is not None
            or parsed.password is not None
            or any(character.isspace() for character in proxy)
        ):
            raise ValueError("agent proxy must be an HTTP(S) URL without credentials or whitespace")
    if any(character.isspace() for character in no_proxy):
        raise ValueError("agent no_proxy must not contain whitespace")


def tune_kernel_params(params: str, target: str, proxy: str, no_proxy: str) -> str:
    tokens = params.split()
    filtered = []
    for token in tokens:
        if token == "console=ttyS0":
            continue
        if token.startswith("agent.https_proxy=") or token.startswith("agent.no_proxy="):
            continue
        if token.startswith("loglevel=") or token == "quiet":
            continue
        filtered.append(token)

    if target == "qemu" and not any(token == "ip=dhcp" for token in filtered):
        filtered.insert(0, "ip=dhcp")
    if target == "clh":
        filtered = [token for token in filtered if token != "ip=dhcp"]
    filtered.extend(("loglevel=0", "quiet"))
    if proxy:
        filtered.append(f"agent.https_proxy={proxy}")
    if no_proxy:
        filtered.append(f"agent.no_proxy={no_proxy}")
    return " ".join(dict.fromkeys(filtered))


def extract_kernel_params(text: str) -> str:
    match = re.search(r'^\s*kernel_params\s*=\s*"([^"]*)"', text, re.MULTILINE)
    if not match:
        raise ValueError("kernel_params assignment not found")
    return match.group(1)


def render(base: str, target: str, args: argparse.Namespace) -> str:
    text = base
    if target == "qemu":
        text = replace_key(text, "path", quoted(args.qemu_path))
        text = replace_key(text, "initrd", quoted(args.qemu_initrd))
        text = replace_key(text, "firmware", quoted(args.firmware))
        text = replace_key(text, "use_legacy_serial", "false")
        text = replace_key(text, "disable_vhost_net", "false")
        text = replace_key(text, "internetworking_model", quoted("none"))
        text = replace_key(text, "disable_new_netns", "true")
        text = replace_key(text, "use_qemu_user_net", "true")
    else:
        text = text.replace("[hypervisor.qemu]", "[hypervisor.clh]", 1)
        text = replace_key(text, "path", quoted(args.clh_path))
        text = replace_key(text, "initrd", quoted(args.clh_initrd))
        text = replace_key(text, "firmware", quoted(args.firmware))
        text = replace_key(text, "use_legacy_serial", "false")
        text = replace_key(text, "disable_vhost_net", "true")
        text = replace_key(text, "internetworking_model", quoted("tcfilter"))
        text = replace_key(text, "disable_new_netns", "false")
        text = replace_key(text, "use_qemu_user_net", "false")

    text = replace_key(text, "kernel", quoted(args.kernel))
    text = replace_key(text, "image", quoted(""))
    text = replace_key(text, "firmware_volume", quoted(""))
    text = replace_key(text, "default_vcpus", str(args.default_vcpus))
    text = replace_key(text, "default_maxvcpus", str(args.default_vcpus))
    text = replace_key(text, "default_memory", str(args.default_memory))
    text = replace_key(text, "shared_fs", quoted("none"))

    kernel_params = tune_kernel_params(
        extract_kernel_params(text), target, args.agent_proxy, args.agent_no_proxy
    )
    return replace_key(text, "kernel_params", quoted(kernel_params))


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-config", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--firmware", required=True)
    parser.add_argument("--kernel", required=True)
    parser.add_argument("--qemu-path", required=True)
    parser.add_argument("--clh-path", required=True)
    parser.add_argument("--qemu-initrd", required=True)
    parser.add_argument("--clh-initrd", required=True)
    parser.add_argument("--default-vcpus", type=int, default=1)
    parser.add_argument("--default-memory", type=int, default=8192)
    parser.add_argument("--agent-proxy", default=os.environ.get("TDSHIM_AGENT_PROXY", ""))
    parser.add_argument("--agent-no-proxy", default=os.environ.get("TDSHIM_AGENT_NO_PROXY", ""))
    args = parser.parse_args()
    validate_network_args(args.agent_proxy, args.agent_no_proxy)

    base = args.base_config.read_text(encoding="utf-8")
    args.out_dir.mkdir(parents=True, exist_ok=True)
    (args.out_dir / "configuration-qemu-tdx-tdshim.toml").write_text(
        render(base, "qemu", args), encoding="utf-8"
    )
    (args.out_dir / "configuration-clh-tdx-tdshim.toml").write_text(
        render(base, "clh", args), encoding="utf-8"
    )
    print(f"Rendered td-shim Kata configurations under {args.out_dir}")


if __name__ == "__main__":
    main()
