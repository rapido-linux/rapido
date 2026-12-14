#!/bin/bash
# SPDX-License-Identifier: (LGPL-2.1 OR LGPL-3.0)
# Copyright (C) SUSE LLC 2026, all rights reserved.

# Boot the lioness (https://github.com/ddiss/lioness) USB direct-attached
# storage flow in a VM, without any USB hardware:
#
#  - dummy_hcd provides a virtual USB device controller (UDC) whose gadget is
#    looped back to the VM's own USB host stack. The VM therefore plays both
#    the lioness board and the computer that it's plugged into.
#  - an emulated SD card (-device sdhci-pci -device sd-card) provides the
#    /dev/mmcblk0p2 dm-crypt backing partition that lioness currently hardcodes.
#
# See autorun/lioness_usb_das.sh for the flow and docs/lioness_usb_das.md for
# setup. tools/lioness_usb_das_test.sh drives the whole thing unattended.
#
# rapido.conf requirements:
#  LIONESS_SRC: path to a lioness git checkout
#  KERNEL_SRC + KERNEL_INSTALL_MOD_PATH: kernel with dummy_hcd. The distro
#		kernel lacks it. See tools/lioness_usb_das_kernel.sh
#  QEMU_EXTRA_ARGS: must attach the SD card, ex:
#	"-nographic -device virtio-rng-pci \
#	 -drive id=lioness,file=/path/to/emmc.img,if=none,format=raw \
#	 -device sdhci-pci -device sd-card,drive=lioness"
#  LIONESS_DAS_* (optional): see autorun/lioness_usb_das.sh

RAPIDO_DIR="$(realpath -e ${0%/*})/.."
. "${RAPIDO_DIR}/runtime.vars"

_rt_require_conf_dir LIONESS_SRC KERNEL_SRC
_rt_require_conf_setting KERNEL_INSTALL_MOD_PATH
[[ $QEMU_EXTRA_ARGS == *sd-card* ]] \
	|| _fail "QEMU_EXTRA_ARGS must attach an emulated SD card (sd-card)"
# kernel configs may be modular or builtin; only dummy_hcd is a hard requirement
grep -qE '^CONFIG_USB_DUMMY_HCD=[ym]$' "${KERNEL_SRC}/.config" \
	|| _fail "$KERNEL_SRC lacks CONFIG_USB_DUMMY_HCD. Use kernel/lioness_usb_das.config"

lioness_pkg="${LIONESS_SRC}/buildroot-external/package/lioness/src"
[[ -f "${lioness_pkg}/Cargo.toml" ]] \
	|| _fail "no lioness cargo package at ${lioness_pkg}"
lioness_bin="${RAPIDO_DIR}/target/lioness/release/lioness"

# MUSB_UDC is a build-time setting. dummy_hcd registers "dummy_udc.0".
# Enter the package dir so that its vendored .cargo/config.toml is used.
(cd "$lioness_pkg" && MUSB_UDC="dummy_udc.0" \
	cargo build --offline --release \
		--target-dir "${RAPIDO_DIR}/target/lioness") \
	|| _fail "lioness build failed"

req_inst=()
_rt_require_btrfs_progs req_inst
_rt_require_exfat_progs req_inst
printf -v req_inst_bins 'bin %s\n' "${req_inst[@]}"

PATH="target/release:${PATH}"
rapido-cut --manifest /dev/stdin <<EOF
file /rapido-rsc/mem/1G

autorun autorun/lioness_usb_das.sh $*

file /usr/bin/lioness ${lioness_bin}
dir /etc
bin dmesg
bin dmsetup
bin openssl
bin blkid
bin sfdisk
bin uuidgen
bin sha256sum
bin truncate
bin sync
bin umount
bin date
bin od
bin tr
bin sed
bin grep
bin cat
bin cp
bin ls
bin mkdir
bin rm
bin sleep
bin tail
bin kill
$req_inst_bins

kmod dummy_hcd
kmod libcomposite
kmod usb_f_mass_storage
kmod usb-storage
kmod sdhci-pci
kmod mmc_block
kmod dm-crypt
kmod btrfs
kmod exfat
kmod vfat
EOF
