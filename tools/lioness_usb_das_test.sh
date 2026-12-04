#!/bin/bash
# SPDX-License-Identifier: (LGPL-2.1 OR LGPL-3.0)
# Copyright (C) SUSE LLC 2026, all rights reserved.

# unattended e-e run of cut/lioness_usb_das.sh. A fresh emulated SD card
# image is booted three times, each boot using a separately cut initramfs:
#   firstboot    - partition, setup.html flow, mkfs btrfs + exfat, expose LUN
#   unlock       - unlock.html flow, snapshot, exfat data from boot 1 persists
#   unlock-badpw - wrong password must be rejected
# Exits non-zero if any boot doesn't report "LIONESS_DAS_RESULT: PASS".
#
# Uses rapido.conf for the KERNEL_SRC, KERNEL_INSTALL_MOD_PATH and LIONESS_SRC
# settings. QEMU_EXTRA_ARGS and LIONESS_DAS_MODE are overridden per boot.
# Only files under LIONESS_DAS_OUT (default: $LIONESS_SRC/sim_disks) are written
# and no host root privileges are needed.
#
# Usage: tools/lioness_usb_das_test.sh [mode ...]

RAPIDO_DIR="$(realpath -e ${0%/*})/.."
. "${RAPIDO_DIR}/runtime.vars"

_rt_require_conf_dir LIONESS_SRC

out_dir="${LIONESS_DAS_OUT:-${LIONESS_SRC}/sim_disks}"
disk="${out_dir}/lioness_emmc.img"
# the sd-card emulation requires a power of two image size
disk_size="${LIONESS_DAS_DISK_SIZE:-2G}"
boot_tout="${LIONESS_DAS_BOOT_TIMEOUT:-600}"
modes=("$@")
((${#modes[@]})) || modes=(firstboot unlock unlock-badpw)

mkdir -p "$out_dir" || _fail "failed to create $out_dir"
rm -f "$disk"
truncate -s "$disk_size" "$disk" || _fail "failed to create $disk"

failed=0
for mode in "${modes[@]}"; do
	conf="${out_dir}/rapido.lioness_${mode}.conf"
	log="${out_dir}/lioness_${mode}.log"

	# later settings override earlier: append to the user's rapido.conf
	{
		[[ ! -f ${RAPIDO_DIR}/rapido.conf ]] \
			|| cat "${RAPIDO_DIR}/rapido.conf"
		echo
		echo "LIONESS_DAS_MODE=\"${mode}\""
		echo "QEMU_EXTRA_ARGS=\"-nographic -cpu host -device virtio-rng-pci \
-drive id=lioness,file=${disk},if=none,format=raw \
-device sdhci-pci -device sd-card,drive=lioness\""
	} > "$conf" || _fail "failed to write $conf"

	echo "=== lioness usb das: ${mode} ==="
	(cd "$RAPIDO_DIR" && RAPIDO_CONF="$conf" ./rapido cut -B lioness-usb-das) \
		|| _fail "cut failed for ${mode}"
	(cd "$RAPIDO_DIR" && RAPIDO_CONF="$conf" \
		timeout "$boot_tout" ./rapido boot < /dev/null) &> "$log"
	if grep -q "^LIONESS_DAS_RESULT: PASS (${mode})" "$log"; then
		echo "${mode}: PASS"
	else
		echo "${mode}: FAIL (see ${log})"
		grep -a "LIONESS_DAS_RESULT\|FATAL" "$log" | tail -n 3
		failed=1
		# later boots depend on earlier state
		break
	fi
done

exit "$failed"
