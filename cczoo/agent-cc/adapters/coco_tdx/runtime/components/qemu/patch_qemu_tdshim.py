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

"""Teach the pinned qemu-fan QEMU 11 build to load a TD-shim Linux payload.

Upstream tdx_finalize_vm only accepts TDVF section types 0-3 and never copies
-kernel/-append/-initrd into guest private memory. TD-shim's Linux metadata
uses Payload (5) and PayloadParam (6) with RawDataSize 0; the VMM must fill
them and publish a payload-info GUID HOB.
"""

from pathlib import Path
import sys

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else "/work/qemu-11.0.3-fan")
PATCH_MARKER = ROOT / ".tdshim-patched"
TDX_SOURCE = ROOT / "target/i386/kvm/tdx.c"

if PATCH_MARKER.exists() or (
    TDX_SOURCE.exists()
    and "static void *tdx_extra_ptr;" in TDX_SOURCE.read_text()
    and "tdx_prefault_memory_enabled" in TDX_SOURCE.read_text()
    and "TDX_GUEST(obj)->prefault_memory = false;" in TDX_SOURCE.read_text()
):
    print("QEMU TD-shim patch already applied")
    sys.exit(0)


def replace(path: Path, old: str, new: str) -> None:
    text = path.read_text()
    if new in text:
        print(f"already patched: {path}")
        return
    if old not in text:
        raise SystemExit(f"pattern not found in {path}:\n{old[:180]}")
    path.write_text(text.replace(old, new, 1))
    print(f"patched {path}")


replace(
    ROOT / "include/hw/i386/tdvf.h",
    """#define TDVF_SECTION_TYPE_TEMP_MEM          3

#define TDVF_SECTION_ATTRIBUTES_MR_EXTEND   (1U << 0)
""",
    """#define TDVF_SECTION_TYPE_TEMP_MEM          3
#define TDVF_SECTION_TYPE_PERM_MEM          4
#define TDVF_SECTION_TYPE_PAYLOAD           5
#define TDVF_SECTION_TYPE_PAYLOAD_PARAM     6

#define TDVF_SECTION_ATTRIBUTES_MR_EXTEND   (1U << 0)
""",
)

replace(
    ROOT / "hw/i386/tdvf.c",
    """    case TDVF_SECTION_TYPE_TD_HOB:
    case TDVF_SECTION_TYPE_TEMP_MEM:
        /* The sections that no need to be copied from firmware image */
        if (entry->data_len != 0) {
            error_report("%d section with RawDataSize 0x%x != 0",
                         entry->type, entry->data_len);
            return -1;
        }
        break;
    default:
        error_report("TDVF contains unsupported section type %d", entry->type);
        return -1;
    }
""",
    """    case TDVF_SECTION_TYPE_TD_HOB:
    case TDVF_SECTION_TYPE_TEMP_MEM:
        /* The sections that no need to be copied from firmware image */
        if (entry->data_len != 0) {
            error_report("%d section with RawDataSize 0x%x != 0",
                         entry->type, entry->data_len);
            return -1;
        }
        break;
    case TDVF_SECTION_TYPE_PERM_MEM:
    case TDVF_SECTION_TYPE_PAYLOAD_PARAM:
        /* VMM-owned private memory. Raw data stays in the firmware image only
         * when the section is not supplied by -kernel/-append. */
        if (entry->data_len != 0) {
            error_report("%d section with RawDataSize 0x%x != 0",
                         entry->type, entry->data_len);
            return -1;
        }
        break;
    case TDVF_SECTION_TYPE_PAYLOAD:
        /* RawDataSize == 0: VMM copies -kernel. Non-zero: payload is embedded. */
        if (entry->data_len != 0 &&
            entry->data_offset + entry->data_len > entry->size) {
            error_report("Payload section exceeds its own size");
            return -1;
        }
        break;
    default:
        error_report("TDVF contains unsupported section type %d", entry->type);
        return -1;
    }
""",
)

replace(
    ROOT / "target/i386/kvm/tdx.c",
    "static TdxGuest *tdx_guest;\n",
    """static TdxGuest *tdx_guest;
static void *tdx_extra_ptr;
static uint64_t tdx_extra_gpa;
static uint64_t tdx_extra_len;
static uint64_t tdx_extra_map_size;
""",
)

replace(
    ROOT / "target/i386/kvm/tdx.c",
    "static void tdx_guest_init(Object *obj)\n{\n",
    """static void tdx_guest_init(Object *obj)
{
    TDX_GUEST(obj)->prefault_memory = false;
""",
)

replace(
    ROOT / "target/i386/kvm/tdx.h",
    """#ifdef CONFIG_TDX
bool is_tdx_vm(void);
#else
#define is_tdx_vm() 0
#endif /* CONFIG_TDX */
""",
    """#ifdef CONFIG_TDX
bool is_tdx_vm(void);
bool tdx_prefault_memory_enabled(void);
#else
#define is_tdx_vm() 0
#define tdx_prefault_memory_enabled() false
#endif /* CONFIG_TDX */
""",
)

replace(
    ROOT / "target/i386/kvm/tdx.c",
    """bool is_tdx_vm(void)
{
    return !!tdx_guest;
}
""",
    """bool is_tdx_vm(void)
{
    return !!tdx_guest;
}

bool tdx_prefault_memory_enabled(void)
{
    return is_tdx_vm() && tdx_guest->prefault_memory;
}
""",
)

replace(
    ROOT / "target/i386/kvm/kvm.c",
    """    ret = kvm_convert_memory(gpa, size, attributes & KVM_MAP_GPA_RANGE_ENCRYPTED);
    if (ret || !kvm_pre_fault_memory_supported) {
        return ret;
    }
""",
    """    ret = kvm_convert_memory(gpa, size, attributes & KVM_MAP_GPA_RANGE_ENCRYPTED);
    if (ret || !kvm_pre_fault_memory_supported ||
        (is_tdx_vm() && !tdx_prefault_memory_enabled())) {
        return ret;
    }
""",
)

HELPERS = r'''
static void tdx_load_file(const char *path, void *dest, uint64_t dest_size,
                          const char *what, bool check_bzimage)
{
    g_autofree char *buf = NULL;
    gsize len = 0;
    GError *err = NULL;

    if (!path) {
        error_report("TD-shim %s section requires %s", what,
                     check_bzimage ? "-kernel" : "a file");
        exit(1);
    }
    if (!g_file_get_contents(path, &buf, &len, &err)) {
        error_report("Cannot read %s %s: %s", what, path, err->message);
        exit(1);
    }
    if (len > dest_size) {
        error_report("%s %s is 0x%zx bytes, section is 0x%" PRIx64,
                     what, path, len, dest_size);
        exit(1);
    }
    if (check_bzimage) {
        if (len < 0x206 || ldl_p(buf + 0x202) != 0x53726448) {
            error_report("%s is not a Linux bzImage", path);
            exit(1);
        }
    }
    memcpy(dest, buf, len);
}

static void tdx_prepare_initrd(void)
{
    MachineState *ms = MACHINE(qdev_get_machine());
    TdxFirmwareEntry *entry, *payload = NULL;
    g_autofree char *buf = NULL;
    gsize len = 0;
    GError *err = NULL;
    uint64_t gpa, map_size;

    if (!ms->initrd_filename) {
        return;
    }
    for_each_tdx_fw_entry(&tdx_guest->tdvf, entry) {
        if (entry->type == TDVF_SECTION_TYPE_PAYLOAD) {
            payload = entry;
            break;
        }
    }
    if (!payload) {
        return;
    }
    if (!g_file_get_contents(ms->initrd_filename, &buf, &len, &err)) {
        error_report("Cannot read initrd %s: %s", ms->initrd_filename,
                     err->message);
        exit(1);
    }
    map_size = QEMU_ALIGN_UP(len, 4096);
    gpa = QEMU_ALIGN_DOWN(ms->ram_size / 2, 0x200000);
    if (map_size > ms->ram_size - gpa ||
        tdx_accept_ram_range(gpa, map_size)) {
        error_report("Failed to accept initrd GPA 0x%" PRIx64 " size 0x%" PRIx64,
                     gpa, map_size);
        exit(1);
    }
    tdx_extra_ptr = qemu_ram_mmap(-1, map_size, qemu_real_host_page_size(), 0, 0);
    if (tdx_extra_ptr == MAP_FAILED) {
        error_report("Failed to mmap initrd");
        exit(1);
    }
    memset(tdx_extra_ptr, 0, map_size);
    memcpy(tdx_extra_ptr, buf, len);
    tdx_extra_gpa = gpa;
    tdx_extra_len = len;
    tdx_extra_map_size = map_size;
    info_report("TD-shim initrd at GPA 0x%" PRIx64 " size 0x%zx", gpa, len);
}

static void tdx_load_kernel_payload(TdxFirmwareEntry *entry)
{
    MachineState *ms = MACHINE(qdev_get_machine());

    if (entry->data_len) {
        memcpy(entry->mem_ptr, tdx_guest->tdvf.mem_ptr + entry->data_offset,
               entry->data_len);
        return;
    }
    tdx_load_file(ms->kernel_filename, entry->mem_ptr, entry->size,
                  "kernel", true);
    info_report("TD-shim kernel copied to GPA 0x%" PRIx64, entry->address);
}

static void tdx_load_kernel_cmdline(TdxFirmwareEntry *entry)
{
    MachineState *ms = MACHINE(qdev_get_machine());
    const char *cmd = ms->kernel_cmdline ? ms->kernel_cmdline : "";
    g_autofree char *extra = NULL;
    size_t len;

    if (tdx_extra_gpa) {
        extra = g_strdup_printf(
            "%s%s tdshim_initrd_addr=0x%" PRIx64 " tdshim_initrd_size=0x%" PRIx64,
            cmd, *cmd ? "" : "", tdx_extra_gpa, tdx_extra_len);
        cmd = extra;
    }
    len = strlen(cmd);
    if (len + 1 > entry->size) {
        error_report("kernel cmdline (%zu bytes) does not fit PayloadParam", len);
        exit(1);
    }
    memcpy(entry->mem_ptr, cmd, len);
}

'''

replace(
    ROOT / "target/i386/kvm/tdx.c",
    "static void tdx_finalize_vm(Notifier *notifier, void *unused)\n{",
    HELPERS + "static void tdx_finalize_vm(Notifier *notifier, void *unused)\n{",
)

replace(
    ROOT / "target/i386/kvm/tdx.c",
    """    tdx_init_ram_entries();

    for_each_tdx_fw_entry(tdvf, entry) {
        switch (entry->type) {
        case TDVF_SECTION_TYPE_BFV:
        case TDVF_SECTION_TYPE_CFV:
            entry->mem_ptr = tdvf->mem_ptr + entry->data_offset;
            break;
        case TDVF_SECTION_TYPE_TD_HOB:
        case TDVF_SECTION_TYPE_TEMP_MEM:
            entry->mem_ptr = qemu_ram_mmap(-1, entry->size,
                                           qemu_real_host_page_size(), 0, 0);
            if (entry->mem_ptr == MAP_FAILED) {
                error_report("Failed to mmap memory for TDVF section %d",
                             entry->type);
                exit(1);
            }
            if (tdx_accept_ram_range(entry->address, entry->size)) {
                error_report("Failed to accept memory for TDVF section %d",
                             entry->type);
                qemu_ram_munmap(-1, entry->mem_ptr, entry->size);
                exit(1);
            }
            break;
        default:
            error_report("Unsupported TDVF section %d", entry->type);
            exit(1);
        }
    }
""",
    """    tdx_init_ram_entries();
    tdx_prepare_initrd();

    for_each_tdx_fw_entry(tdvf, entry) {
        switch (entry->type) {
        case TDVF_SECTION_TYPE_BFV:
        case TDVF_SECTION_TYPE_CFV:
            entry->mem_ptr = tdvf->mem_ptr + entry->data_offset;
            /*
             * DRAM BFV (AP mailbox) must be marked accepted. Firmware-hole
             * BFV/CFV are not E820 RAM; that failure is expected.
             */
            tdx_accept_ram_range(entry->address, entry->size);
            break;
        case TDVF_SECTION_TYPE_PERM_MEM:
            /* Left unaccepted. No private-page source buffer. */
            break;
        case TDVF_SECTION_TYPE_TD_HOB:
        case TDVF_SECTION_TYPE_TEMP_MEM:
        case TDVF_SECTION_TYPE_PAYLOAD:
        case TDVF_SECTION_TYPE_PAYLOAD_PARAM:
            entry->mem_ptr = qemu_ram_mmap(-1, entry->size,
                                           qemu_real_host_page_size(), 0, 0);
            if (entry->mem_ptr == MAP_FAILED) {
                error_report("Failed to mmap memory for TDVF section %d",
                             entry->type);
                exit(1);
            }
            memset(entry->mem_ptr, 0, entry->size);
            if (tdx_accept_ram_range(entry->address, entry->size)) {
                error_report("Failed to accept memory for TDVF section %d"
                             " at 0x%" PRIx64 " size 0x%" PRIx64,
                             entry->type, entry->address, entry->size);
                qemu_ram_munmap(-1, entry->mem_ptr, entry->size);
                exit(1);
            }
            if (entry->type == TDVF_SECTION_TYPE_PAYLOAD) {
                tdx_load_kernel_payload(entry);
            } else if (entry->type == TDVF_SECTION_TYPE_PAYLOAD_PARAM) {
                tdx_load_kernel_cmdline(entry);
            }
            break;
        default:
            error_report("Unsupported TDVF section %d", entry->type);
            exit(1);
        }
    }
""",
)

replace(
    ROOT / "target/i386/kvm/tdx.c",
    """    for_each_tdx_fw_entry(tdvf, entry) {
        struct kvm_tdx_init_mem_region region;
        uint32_t flags;
""",
    """    for_each_tdx_fw_entry(tdvf, entry) {
        struct kvm_tdx_init_mem_region region;
        uint32_t flags;

        if (entry->type == TDVF_SECTION_TYPE_PERM_MEM || !entry->mem_ptr) {
            continue;
        }
""",
)

replace(
    ROOT / "target/i386/kvm/tdx.c",
    """        if (entry->type == TDVF_SECTION_TYPE_TD_HOB ||
            entry->type == TDVF_SECTION_TYPE_TEMP_MEM) {
            qemu_ram_munmap(-1, entry->mem_ptr, entry->size);
            entry->mem_ptr = NULL;
        }
    }
""",
    """        if (entry->type == TDVF_SECTION_TYPE_TD_HOB ||
            entry->type == TDVF_SECTION_TYPE_TEMP_MEM ||
            entry->type == TDVF_SECTION_TYPE_PAYLOAD ||
            entry->type == TDVF_SECTION_TYPE_PAYLOAD_PARAM) {
            qemu_ram_munmap(-1, entry->mem_ptr, entry->size);
            entry->mem_ptr = NULL;
        }
    }

    if (tdx_extra_ptr) {
        struct kvm_tdx_init_mem_region region = {
            .source_addr = (uintptr_t)tdx_extra_ptr,
            .gpa = tdx_extra_gpa,
            .nr_pages = tdx_extra_map_size >> 12,
        };

        do {
            error_free(local_err);
            local_err = NULL;
            r = tdx_vcpu_ioctl(first_cpu, KVM_TDX_INIT_MEM_REGION,
                               KVM_TDX_MEASURE_MEMORY_REGION, &region,
                               &local_err);
        } while (r == -EAGAIN || r == -EINTR);
        if (r < 0) {
            error_report_err(local_err);
            exit(1);
        }
        qemu_ram_munmap(-1, tdx_extra_ptr, tdx_extra_map_size);
        tdx_extra_ptr = NULL;
    }
""",
)

replace(
    ROOT / "hw/i386/tdvf-hob.c",
    """#include "qemu/osdep.h"
#include "qemu/error-report.h"
#include "standard-headers/uefi/uefi.h"
#include "hw/pci/pcie_host.h"
#include "tdvf-hob.h"
""",
    """#include "qemu/osdep.h"
#include "qemu/error-report.h"
#include "standard-headers/uefi/uefi.h"
#include "hw/pci/pcie_host.h"
#include "hw/i386/tdvf.h"
#include "tdvf-hob.h"
""",
)

replace(
    ROOT / "hw/i386/tdvf-hob.c",
    """    tdvf_hob_add_memory_resources(tdx, &hob);

    last_hob = tdvf_get_area(&hob, sizeof(*last_hob));
""",
    r"""    tdvf_hob_add_memory_resources(tdx, &hob);

    /*
     * TD-shim boots a VMM-supplied bzImage only when this GUID HOB is present.
     * ImageType 1 is BzImage. The entry point is ignored for bzImage; td-shim
     * uses the setup header's code32_start + 0x200.
     */
    {
        TdxFirmwareEntry *payload = NULL, *entry;

        for_each_tdx_fw_entry(&tdx->tdvf, entry) {
            if (entry->type == TDVF_SECTION_TYPE_PAYLOAD && entry->data_len == 0) {
                payload = entry;
                break;
            }
        }
        if (payload) {
            struct {
                EFI_HOB_GENERIC_HEADER header;
                EFI_GUID name;
                uint32_t image_type;
                uint32_t reserved;
                uint64_t entry_point;
            } *info;
            QEMU_BUILD_BUG_ON(sizeof(*info) != 40);

            info = tdvf_get_area(&hob, sizeof(*info));
            memset(info, 0, sizeof(*info));
            info->header.HobType = cpu_to_le16(EFI_HOB_TYPE_GUID_EXTENSION);
            info->header.HobLength = cpu_to_le16(sizeof(*info));
            info->name = (EFI_GUID) {
                .Data1 = cpu_to_le32(0xb96fa412),
                .Data2 = cpu_to_le16(0x461f),
                .Data3 = cpu_to_le16(0x4be3),
                .Data4 = { 0x8c, 0x0d, 0xad, 0x80, 0x5a, 0x49, 0x7a, 0xc0 },
            };
            info->image_type = cpu_to_le32(1); /* TdPayloadInfoHobType::BzImage */
            info->entry_point = cpu_to_le64(payload->address);
        }
    }

    last_hob = tdvf_get_area(&hob, sizeof(*last_hob));
""",
)

print("QEMU TD-shim patch applied")
