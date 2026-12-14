#!/bin/bash
# SPDX-License-Identifier: (LGPL-2.1 OR LGPL-3.0)
# Copyright (C) SUSE LLC 2026, all rights reserved.

# Build the linux kernel used by cut/lioness_usb_das.sh. The distro kernel lacks
# dummy_hcd, so this configures + builds the tree at rapido.conf:KERNEL_SRC with
# kernel/lioness_usb_das.config merged over defconfig + kvm_guest.config.
# Modules are installed to KERNEL_INSTALL_MOD_PATH.
#
# Usage: tools/lioness_usb_das_kernel.sh [make-jobs]

RAPIDO_DIR="$(realpath -e ${0%/*})/.."
. "${RAPIDO_DIR}/runtime.vars"

_rt_require_conf_dir KERNEL_SRC
_rt_require_conf_setting KERNEL_INSTALL_MOD_PATH

jobs="${1:-$(nproc)}"
frag="${RAPIDO_DIR}/kernel/lioness_usb_das.config"

cd "$KERNEL_SRC" || _fail "failed to enter $KERNEL_SRC"
[[ -f scripts/kconfig/merge_config.sh ]] \
	|| _fail "$KERNEL_SRC doesn't look like a kernel source tree"

make defconfig kvm_guest.config || _fail "defconfig failed"
scripts/kconfig/merge_config.sh -m .config "$frag" || _fail "merge failed"
make olddefconfig || _fail "olddefconfig failed"

# kconfig silently drops unmet symbols, so verify what we really depend on
for sym in USB_DUMMY_HCD=m USB_LIBCOMPOSITE=m USB_CONFIGFS_MASS_STORAGE=y \
	   DM_CRYPT=m BTRFS_FS=m EXFAT_FS=m MMC_SDHCI_PCI=m MMC_BLOCK=m; do
	grep -q "^CONFIG_${sym}\$" .config \
		|| _fail "CONFIG_${sym} missing from resulting .config"
done

make -j"$jobs" bzImage modules || _fail "kernel build failed"
# usrmerged ./scripts/depmod.sh searches $INSTALL_MOD_PATH/usr/lib/modules, whereas rapido
# expects $KERNEL_INSTALL_MOD_PATH/lib/modules. Alias the former to the latter.
mkdir -p "$KERNEL_INSTALL_MOD_PATH/lib" "$KERNEL_INSTALL_MOD_PATH/usr" \
	|| _fail "failed to create modules dir"
[[ -e "$KERNEL_INSTALL_MOD_PATH/usr/lib" ]] \
	|| ln -s ../lib "$KERNEL_INSTALL_MOD_PATH/usr/lib" \
	|| _fail "failed to create usr/lib symlink"
make INSTALL_MOD_PATH="$KERNEL_INSTALL_MOD_PATH" modules_install \
	|| _fail "modules_install failed"
echo "kernel $(cat include/config/kernel.release) ready"
