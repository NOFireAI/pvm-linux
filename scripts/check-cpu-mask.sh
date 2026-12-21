#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
#
# Boots a PVM host kernel in a QEMU VM with VMX/SVM and a set of CPU features
# masked, loads kvm-pvm there, and boots a PVM guest on it with
# cloud-hypervisor. This checks a CPU model before you build a PVM host
# kernel into an image for it.
#
#   L0: this machine, with KVM.
#   L1: QEMU VM, -cpu host minus VMX/SVM minus $MASK, PVM host kernel.
#   L2: PVM guest on L1's /dev/kvm (kvm-pvm), booted with and without vdso=0.
#
# usage: scripts/check-cpu-mask.sh <host-out-dir> <guest-vmlinux> [profile] [l2-cpus]
#   host-out-dir   kbuild output of `scripts/build.sh <linux> host`
#   guest-vmlinux  vmlinux from `scripts/build.sh <linux> guest`
#   profile        full | masked (default) | masked-pti
#
# Needs qemu-system-x86_64, a static busybox (BUSYBOX, default
# /usr/bin/busybox), cpio, gzip, curl and a C compiler with static glibc.
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
HOST_O=$(cd "${1:?host kbuild out dir}" && pwd)
GUEST=$(cd "$(dirname "${2:?guest vmlinux}")" && pwd)/$(basename "$2")
PROFILE=${3:-masked}
L2CPUS=${4:-1}
MASK=${MASK:--rdtscp,-rdpid,-smep,-smap,-pku,-la57}
BUSYBOX=${BUSYBOX:-/usr/bin/busybox}
CH_VERSION=v37.0
WORK=${WORK:-$PWD/check-$PROFILE-c$L2CPUS}

case $PROFILE in
	full)       CPU="host,-vmx,-svm";       L1APPEND="pti=off" ;;
	masked)     CPU="host,-vmx,-svm,$MASK"; L1APPEND="pti=off" ;;
	# kvm-pvm refuses to load under host PTI; this profile shows that.
	masked-pti) CPU="host,-vmx,-svm,$MASK"; L1APPEND="pti=on" ;;
	*) echo "unknown profile $PROFILE" >&2; exit 2 ;;
esac

for f in "$HOST_O/arch/x86/boot/bzImage" "$GUEST" "$BUSYBOX"; do
	[ -e "$f" ] || { echo "missing $f" >&2; exit 1; }
done
KREL=$(cat "$HOST_O/include/config/kernel.release")

rm -rf "$WORK"
mkdir -p "$WORK"/l1fs/{bin,proc,sys,dev,pvm} "$WORK/l1fs/lib/modules/$KREL" "$WORK"/l2fs/{bin,proc,sys}
cd "$WORK"

curl -fsSL -o cloud-hypervisor \
	"https://github.com/cloud-hypervisor/cloud-hypervisor/releases/download/$CH_VERSION/cloud-hypervisor-static"
chmod +x cloud-hypervisor
cc -static -O2 -o getcpu "$HERE/tools/getcpu.c"

for m in irqbypass.ko kvm.ko kvm-pvm.ko; do
	f=$(find "$HOST_O" -name "$m" | head -1)
	if [ -n "$f" ]; then
		cp "$f" "l1fs/lib/modules/$KREL/"
	fi
done

# L2: print the CPU features the guest sees, probe getcpu, power off.
cp "$BUSYBOX" l2fs/bin/busybox
cp getcpu l2fs/bin/getcpu
cat > l2fs/init <<'EOF'
#!/bin/busybox sh
/bin/busybox --install -s /bin
mount -t proc proc /proc
echo "L2 USERSPACE $(uname -r) nproc=$(grep -c ^processor /proc/cpuinfo)"
echo "L2 flags: $(grep -m1 ^flags /proc/cpuinfo | tr ' ' '\n' | grep -x -E 'rdtscp|rdpid|smep|smap|fsgsbase' | tr '\n' ' ')"
/bin/getcpu
# glibc takes the CPU number from rseq when it can; turn rseq off so that
# sched_getcpu() goes through the vDSO.
echo "L2 getcpu with rseq off:"
GLIBC_TUNABLES=glibc.pthread.rseq=0 /bin/getcpu
echo "L2 DONE"
poweroff -f
EOF
chmod +x l2fs/init
(cd l2fs && find . | cpio -o -H newc --quiet | gzip > ../l1fs/pvm/l2.cpio.gz)

cp "$BUSYBOX" l1fs/bin/busybox
cp cloud-hypervisor l1fs/bin/cloud-hypervisor
cp "$GUEST" l1fs/pvm/guest-vmlinux
cat > l1fs/init <<EOF
#!/bin/busybox sh
/bin/busybox --install -s /bin
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs dev /dev 2>/dev/null
echo "L1 cmdline: \$(cat /proc/cmdline)"
echo "L1 flags: \$(grep -m1 ^flags /proc/cpuinfo | tr ' ' '\n' | grep -x -E 'vmx|svm|rdtscp|rdpid|smep|smap|pku|fsgsbase|cx16' | tr '\n' ' ')"
cd /lib/modules/\$(uname -r)
[ -e irqbypass.ko ] && insmod irqbypass.ko
insmod kvm.ko
if insmod kvm-pvm.ko; then echo "L1 kvm-pvm LOADED"; else echo "L1 kvm-pvm LOAD FAILED"; fi
dmesg | grep -i -E 'pvm|rdtscp|fsgsbase' | tail -5
if [ -e /dev/kvm ]; then
	for extra in "" "vdso=0"; do
		echo "L2 LAUNCH cmdline-extra='\$extra'"
		timeout 180 /bin/cloud-hypervisor --kernel /pvm/guest-vmlinux \\
			--initramfs /pvm/l2.cpio.gz --cmdline "console=ttyS0 panic=-1 \$extra" \\
			--serial tty --console off --cpus boot=$L2CPUS --memory size=512M < /dev/null
		echo "L2 EXIT rc=\$? cmdline-extra='\$extra'"
	done
fi
poweroff -f
EOF
chmod +x l1fs/init
(cd l1fs && find . | cpio -o -H newc --quiet | gzip > ../l1.cpio.gz)

LOG=$WORK/log.txt
echo "profile=$PROFILE cpu=$CPU l1-append=$L1APPEND l2-cpus=$L2CPUS kernel=$KREL" | tee "$LOG"
timeout 900 qemu-system-x86_64 -enable-kvm -cpu "$CPU" -m 3072 -smp 2 \
	-nographic -no-reboot -kernel "$HOST_O/arch/x86/boot/bzImage" \
	-initrd l1.cpio.gz -append "console=ttyS0 panic=-1 $L1APPEND" \
	2>&1 | tee -a "$LOG" || true

echo
echo "summary ($LOG):"
grep -a -E '^L1 kvm-pvm|^L2 (USERSPACE|LAUNCH|EXIT|DONE|getcpu)|^GETCPU' "$LOG" | tr -d '\r'
