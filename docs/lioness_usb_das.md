lioness USB DAS VM test
=======================

Boots a QEMU/KVM guest which plays both the lioness board (dummy_hcd UDC +
configfs mass-storage gadget, emulated SD card as `/dev/mmcblk0`) and the USB
host. The autorun emulates `setup.html` / `unlock.html`: it writes
`lioness.txt` with a PBKDF2-SHA256 key and SHA-256 digest, then checks that
dm-crypt, btrfs, snapshots and the exFAT LUN all behave.

Setup
-----
1. Kernel with `CONFIG_USB_DUMMY_HCD` (absent from distro kernels):

        # rapido.conf
        KERNEL_SRC=/path/to/linux
        KERNEL_INSTALL_MOD_PATH=${KERNEL_SRC}/mods
        LIONESS_SRC=/path/to/lioness

        tools/lioness_usb_das_kernel.sh

2. Run firstboot, unlock and unlock-badpw back to back:

        tools/lioness_usb_das_test.sh

   Logs and the 2G sparse SD image live in `$LIONESS_SRC/sim_disks/`.

Manual run
----------
Set `LIONESS_DAS_MODE` (auto|firstboot|unlock|unlock-badpw),
`LIONESS_DAS_PASSWORD`, `LIONESS_DAS_IMG_SIZE` (default 256M) and
`LIONESS_DAS_SHELL` (drop to a shell) in rapido.conf, add
`-device sdhci-pci -device sd-card,drive=lioness` and a matching `-drive` to
`QEMU_EXTRA_ARGS`, then `./rapido cut -B lioness-usb-das && ./rapido boot`.
