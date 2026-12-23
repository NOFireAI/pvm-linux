# pvm-linux

PVM (Pagetable-based Virtual Machine) lets KVM run guests on an x86-64 host
without VMX or SVM. A cloud VM with no nested virtualization is the usual
case. The host side is a KVM module, `kvm-pvm`, and the guest is a Linux
kernel built with `CONFIG_PVM_GUEST`.

PVM lives out of tree in [virt-pvm/linux](https://github.com/virt-pvm/linux).
Its host and guest series (`pvm-612`) is on Linux 6.12. This repo carries
that series forward-ported to Linux 6.18.68, plus a fix so that `kvm-pvm`
loads on a CPU without RDTSCP. It is a patch series with config fragments and
a few scripts, not a kernel tree.

## Contents

- `patches/6.18.68/`: 117 patches, `git format-patch` against `v6.18.68`.
  - 0001-0112: virt-pvm's `pvm-612` series up to
    [f157a4af83](https://github.com/virt-pvm/linux/commit/f157a4af83471636664d26457b048cf63ead7c43),
    cherry-picked. Patches that needed changes for 6.18 carry an
    `[ananos: v6.18: ...]` note above the `(cherry picked from ...)` line.
  - 0113-0114: the 6.18 adaptations that did not fit in a single
    cherry-pick (KVM interface changes, BPF per-CPU accesses under PIE).
  - 0115: lets `kvm-pvm` load without RDTSCP (see below).
  - 0116: moves the guest's early event entry out of `.head.text`, which
    6.18 no longer has. Without it, a guest build with `CONFIG_WERROR`
    fails to link.
  - 0117: keeps a guest that faults before it registers its PVM vcpu
    struct from triggering a host warning in `__kvm_gpc_refresh()`.
- `configs/`: Kconfig fragments for the host and the guest.
- `scripts/apply.sh`: clones linux-stable at `v6.18.68` and applies the
  series.
- `scripts/build.sh`: builds a host or guest kernel from
  `x86_64_defconfig` plus a fragment.
- `scripts/check-cpu-mask.sh`: boots the host kernel in a QEMU VM with some
  CPU features masked, and a PVM guest on top of it.
- `tools/getcpu.c`: a small probe the check script runs in the guest.

## Quick start

```sh
scripts/apply.sh linux
scripts/build.sh linux host  out-host
scripts/build.sh linux guest out-guest
scripts/check-cpu-mask.sh out-host out-guest/vmlinux masked
```

`apply.sh` checks the resulting tree hash, so a partial apply fails loudly.
`build.sh` starts from `x86_64_defconfig`. To build into an existing config,
merge the fragment instead:

```sh
scripts/kconfig/merge_config.sh -m .config /path/to/configs/pvm-host.fragment
make olddefconfig
```

## Host requirements

The host kernel needs `CONFIG_KVM_PVM`, with KASAN and `RANDOMIZE_MEMORY`
off (patch 0111 places the guest address range in the KASAN shadow hole).
`kvm-pvm` checks the rest when it loads:

- **No KPTI.** Boot the host with `pti=off`. A CPU that reports the Meltdown
  bug (`cpu_meltdown` in `/proc/cpuinfo`) gets KPTI by default.
- **No FRED.** Boot with `fred=off` on a CPU that has it.
- **FSGSBASE** and **CMPXCHG16B** in the CPU.
- `kvm-pvm` and `kvm-intel`/`kvm-amd` are exclusive. Load only one of them.

## Hosts without RDTSCP

Upstream `kvm-pvm` refuses to load when the CPU lacks RDTSCP. Some virtual
CPUs hide it. Patch 0115 lets the module load there and prints a warning
instead.

The guest's vDSO `getcpu` uses RDTSCP, so it faults with SIGILL on such a
host. Boot the guest with `vdso=0`, and `getcpu` goes through the syscall.

## Guest requirements

The guest kernel needs `CONFIG_PVM_GUEST`, which builds a PIE kernel
(`CONFIG_X86_PIE`).

Boot the guest as an ELF `vmlinux`. A bzImage starts in its decompressor,
which is not PVM-aware. It faults before the guest registers its PVM vcpu
struct, and the guest resets.

We boot guests with [cloud-hypervisor](https://github.com/cloud-hypervisor/cloud-hypervisor)
v37, which needs no changes for PVM.

## Upstream status

The series stops at `pvm-612` commit f157a4af83 (October 2026). virt-pvm has
added 39 commits on `pvm-612` since then, most of them KVM/PVM fixes. They
are not in this series yet, and we plan to pick them up next.

virt-pvm also has guest-only branches for 6.18 and 7.3
(`pvm-guest-6.18-for-kata`, `pvm-guest-7.3-for-kata`). This series covers
both the host and the guest side.

## Testing

We ran the quick start above from scratch: a fresh clone of `v6.18.68`,
both kernels built from the fragments, then `check-cpu-mask.sh`. The L0 host
was an Intel Core Ultra 5 235H with QEMU 8.2.2, GCC 13.3 and binutils 2.42.
The masked profile hides VMX, SVM, RDTSCP, RDPID, SMEP, SMAP, PKU and LA57
from L1.

| Profile | L2 vCPUs | `kvm-pvm` | L2 boots | vDSO `getcpu` |
|---|---|---|---|---|
| `full` | 1 | loads | yes | works |
| `masked` | 1, 2 | loads, warns about RDTSCP | yes | SIGILL; works with `vdso=0` |
| `masked-pti` | 1 | refuses ("host KPTI") | no | - |

This is a boot test. We have not run a stress or performance suite on this
series yet.

## Credits and license

PVM is the work of Lai Jiangshan, Hou Wenlong and the other virt-pvm
contributors at Ant Group. The PIE patches build on work by Ard Biesheuvel.
Every patch keeps its original author.

The patches and scripts are GPL-2.0, like the kernel they apply to. See
`LICENSE`.
