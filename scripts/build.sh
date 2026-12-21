#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
#
# Builds a PVM host or guest kernel from x86_64_defconfig plus the matching
# fragment in configs/. To use your own config instead, merge the fragment
# into it with scripts/kconfig/merge_config.sh.
#
# usage: scripts/build.sh <linux-dir> <host|guest> [out-dir]
#   host:  bzImage and modules (kvm.ko, kvm-pvm.ko)
#   guest: vmlinux, which cloud-hypervisor boots directly
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
SRC=$(cd "${1:?linux dir}" && pwd)
KIND=${2:?host or guest}
OUT=${3:-$PWD/out-$KIND}

case $KIND in
	host)  FRAG=$HERE/configs/pvm-host.fragment;  TARGETS="bzImage modules" ;;
	guest) FRAG=$HERE/configs/pvm-guest.fragment; TARGETS="vmlinux" ;;
	*) echo "unknown kind $KIND (host or guest)" >&2; exit 2 ;;
esac

mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
make -C "$SRC" O="$OUT" x86_64_defconfig
"$SRC/scripts/kconfig/merge_config.sh" -m -O "$OUT" "$OUT/.config" "$FRAG"
make -C "$SRC" O="$OUT" olddefconfig

# merge_config.sh warns but goes on when Kconfig drops a requested option.
for opt in $(grep -E '^CONFIG_[A-Z0-9_]+=' "$FRAG" | cut -d= -f1); do
	if ! grep -q "^$opt=" "$OUT/.config"; then
		echo "$opt did not survive olddefconfig" >&2
		exit 1
	fi
done

# shellcheck disable=SC2086
make -C "$SRC" O="$OUT" -j"$(nproc)" $TARGETS
echo "built $KIND kernel in $OUT"
