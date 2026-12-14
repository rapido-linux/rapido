#!/bin/bash
# SPDX-License-Identifier: (LGPL-2.1 OR LGPL-3.0)
# Copyright (C) SUSE LLC 2026, all rights reserved.

# Exercise the lioness USB DAS flow end to end, with this VM acting as both the
# lioness board and the USB host that it's plugged into:
#
#  1. partition the emulated SD card (/dev/mmcblk0), mimicking u-boot's GPT
#     layout, and generate the lioness.parts kernel cmdline equivalent
#  2. load dummy_hcd + gadget modules and start lioness, which exposes a FAT
#     image carrying setup.html / unlock.html via configfs mass-storage
#  3. as the USB host: wait for the FAT disk, mount it, and write lioness.txt
#     exactly as setup.js.template would (PBKDF2 key + SHA-256 digest)
#  4. lioness validates the digest, dm-crypt unlocks mmcblk0p2, mounts btrfs,
#     snapshots, and exposes the exfat disk image as a second LUN
#  5. as the USB host: mount the exfat disk and check data persistence
#
# Variables (set in rapido.conf):
#  LIONESS_DAS_MODE: firstboot | unlock | unlock-badpw | auto (default).
#	auto uses firstboot if mmcblk0 is not yet partitioned. unlock-badpw
#	expects the wrong password to be rejected (currently only detected by
#	btrfs mount failure, see two-step unlock project goal).
#  LIONESS_DAS_PASSWORD: unlock password (default: this is good)
#  LIONESS_DAS_IMG_SIZE: exposed disk.img bytes (default 256M)
#  LIONESS_DAS_SHELL: if set, drop to a shell instead of shutting down

_vm_ar_env_check || exit 1

mode="${LIONESS_DAS_MODE:-auto}"
password="${LIONESS_DAS_PASSWORD:-this is good}"
img_size="${LIONESS_DAS_IMG_SIZE:-268435456}"
blk="/dev/mmcblk0"
configfs="/sys/kernel/config"
conf_log="/tmp/lioness.log"
marker="lioness-das-marker"

_lioness_result() {
	echo "LIONESS_DAS_RESULT: $*"
}

_lioness_fail() {
	cat "$conf_log" 2>/dev/null
	dmesg | tail -n 40
	_lioness_result "FAIL: $*"
	[[ -z $LIONESS_DAS_SHELL ]] || return 1
	_fatal
}

# _lioness_wait <timeout-secs> <cmd...>
_lioness_wait() {
	local i tout="$1"
	shift
	for ((i = 0; i < tout; i++)); do
		"$@" &> /dev/null && return 0
		sleep 1
	done
	return 1
}

# print the first USB (sd*) block device with a filesystem of type $1
_lioness_usb_blk() {
	local want="$1" d t
	for d in /sys/block/sd*; do
		d="${d##*/}"
		[[ -b /dev/$d ]] || continue
		t="$(blkid -s TYPE -o value "/dev/$d")" || continue
		[[ $t == "$want" ]] || continue
		echo "/dev/$d"
		return 0
	done
	return 1
}

_lioness_usb_blk_present() {
	_lioness_usb_blk "$1" > /dev/null
}

# emulate u-boot's randomised GPT: 32M boot + user partition for the remainder
_lioness_partition() {
	local disk_uuid boot_uuid user_uuid
	disk_uuid="$(uuidgen)" && boot_uuid="$(uuidgen)" \
		&& user_uuid="$(uuidgen)" || return 1
	sfdisk --quiet "$blk" <<EOF || return 1
label: gpt
label-id: $disk_uuid
unit: sectors

start=2048, size=65536, name=boot, uuid=$boot_uuid
size=+, name=user, uuid=$user_uuid
EOF
	_lioness_wait 10 test -b "${blk}p2"
}

# salt_hex (stdout): hex of boot + user partition uuids, as lioness uuid_to_salt
# cmdline_file: kernel cmdline in the form lioness expects
_lioness_cmdline_gen() {
	local cmdline_file="$1" firstboot="$2"
	local ptuuid p start size uuid parts="" salt=""

	ptuuid="$(blkid -s PTUUID -o value "$blk")" || return 1
	for p in 1 2; do
		start="$(< "/sys/class/block/mmcblk0p${p}/start")" || return 1
		size="$(< "/sys/class/block/mmcblk0p${p}/size")" || return 1
		uuid="$(blkid -s PARTUUID -o value "${blk}p${p}")" || return 1
		parts+="$(printf 'name=%s,start=0x%x,size=0x%x,uuid=%s;' \
			"$([[ $p == 1 ]] && echo boot || echo user)" \
			"$((start * 512))" "$((size * 512))" "$uuid")"
		salt+="${uuid//-/}"
	done
	# user partition size in bytes, for the setup config
	user_part_bytes="$((size * 512))"
	expected_salt="${salt,,}"

	printf '%slioness.parts=uuid_disk=%s;%s' \
		"$([[ -n $firstboot ]] && echo 'lioness.firstboot ')" \
		"$ptuuid" "$parts" > "$cmdline_file"
}

# derive the dm-crypt key as setup.js.template genKey() does:
# PBKDF2-HMAC-SHA256, 600000 iterations, 256-bit output, hex encoded
_lioness_key_derive() {
	local pw="$1" salt_hex="$2"
	# chrome's window.crypto.subtle.deriveKey runs PBKDF2
	openssl kdf -keylen 32 -binary \
		-kdfopt digest:SHA256 -kdfopt "pass:${pw}" \
		-kdfopt "hexsalt:${salt_hex}" -kdfopt iter:600000 PBKDF2 \
		| od -An -vtx1 | tr -d ' \n'
}

# write a lioness.txt in the format that setup.js.template submitIni() emits
_lioness_conf_write() {
	local out="$1" firstboot="$2" key_hex="$3" salt_hex="$4" date_str="$5"
	local sha

	{
		if [[ -n $firstboot ]]; then
			printf 'payload = LionessFirstboot1\n'
		else
			printf 'payload = LionessUnlock1\n'
		fi
		printf 'key = %s\nsalt = %s\ndate = %s\n' \
			"$key_hex" "$salt_hex" "$date_str"
		if [[ -n $firstboot ]]; then
			printf 'img_size = %s\nsnapshot = true\n' "$img_size"
			printf 'compression = false\nformat = true\n'
		else
			printf 'manage = false\n'
		fi
	} > "${out}.body" || return 1
	sha="$(sha256sum "${out}.body")" || return 1
	{
		cat "${out}.body"
		# the digest line carries no trailing newline
		printf 'digest = SHA-256:%s' "${sha%% *}"
	} > "$out"
}

set -x

_vm_ar_hosts_create
mkdir -p /tmp /mnt/usb /mnt/exfat /mnt/crypt
modprobe -a sdhci-pci mmc_block dm-crypt btrfs exfat vfat || _fatal "modprobe failed"
_vm_ar_configfs_mount
_lioness_wait 15 test -b "$blk" || _lioness_fail "no emulated SD card at $blk"

if [[ $mode == "auto" ]]; then
	[[ -b ${blk}p2 ]] && mode="unlock" || mode="firstboot"
fi
firstboot=""
[[ $mode == "firstboot" ]] && firstboot="y"
case "$mode" in
firstboot|unlock|unlock-badpw) ;;
*) _lioness_fail "invalid LIONESS_DAS_MODE: $mode" ;;
esac

[[ -z $firstboot ]] || _lioness_partition \
	|| _lioness_fail "failed to partition $blk"
[[ -b ${blk}p2 ]] || _lioness_fail "no ${blk}p2: nothing to unlock"
_lioness_cmdline_gen /tmp/lioness.cmdline "$firstboot" \
	|| _lioness_fail "cmdline generation failed"
cat /tmp/lioness.cmdline; echo

# virtual USB device controller + mass-storage gadget + host-side driver
modprobe -a libcomposite usb_f_mass_storage dummy_hcd usb-storage \
	|| _lioness_fail "USB gadget module load failed"
_vm_ar_dyn_debug_enable

# lioness daemon: <fatfs-image> <configfs> <cmdline>. It blocks until a valid
# lioness.txt is found, so run it in the background. See S20lioness.
truncate -s 4M /tmp/img
lioness /tmp/img "$configfs" /tmp/lioness.cmdline &> "$conf_log" &
lioness_pid="$!"
tail -f "$conf_log" &
tail_pid="$!"

# --- the VM now plays the USB host: find the config LUN and "save" lioness.txt
cfg_dev="$(_lioness_wait 60 _lioness_usb_blk_present vfat && _lioness_usb_blk vfat)" \
	|| _lioness_fail "USB config disk (vfat) never appeared"
mount -t vfat "$cfg_dev" /mnt/usb || _lioness_fail "failed to mount $cfg_dev"
ls -l /mnt/usb
html="/mnt/usb/unlock.html"
[[ -z $firstboot ]] || html="/mnt/usb/setup.html"
[[ -f $html ]] || _lioness_fail "$html missing from config disk"

# lioness embeds the salt in the page: use it rather than our own copy, as the
# browser would. It must match the concatenated partition UUIDs.
salt_hex="$(sed -n 's/^const template_uboot_salt = new Uint8Array(\[\(.*\)\]);$/\1/p' \
	"$html" | sed 's/0x//g; s/,//g')"
[[ -n $salt_hex && $salt_hex == "$expected_salt" ]] \
	|| _lioness_fail "html salt '$salt_hex' != partition uuid salt '$expected_salt'"

use_pw="$password"
[[ $mode != "unlock-badpw" ]] || use_pw="not the ${password}"
date_str="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
key_hex="$(_lioness_key_derive "$use_pw" "$salt_hex")" \
	|| _lioness_fail "key derivation failed"
[[ ${#key_hex} == 64 ]] || _lioness_fail "bad derived key length ${#key_hex}"

_lioness_conf_write /tmp/lioness.txt "$firstboot" "$key_hex" "$salt_hex" \
	"$date_str" || _lioness_fail "failed to create lioness.txt"
cp /tmp/lioness.txt /mnt/usb/lioness.txt || _lioness_fail "lioness.txt copy failed"
sync
umount /mnt/usb || _lioness_fail "failed to unmount config disk"

# wait for lioness to finish: it exits after exposing the disk image LUN
for ((i = 0; i < 120; i++)); do
	kill -0 "$lioness_pid" 2> /dev/null || break
	sleep 1
done
kill "$tail_pid" 2> /dev/null
if kill -0 "$lioness_pid" 2> /dev/null; then
	_lioness_fail "lioness still running after config submission"
fi
wait "$lioness_pid"
lioness_rc="$?"

if [[ $mode == "unlock-badpw" ]]; then
	# dm-crypt happily maps a wrong key; today only the btrfs mount fails.
	[[ $lioness_rc != 0 ]] \
		|| _lioness_fail "lioness accepted a wrong password"
	grep -q ' /mnt/crypt btrfs ' /proc/mounts \
		&& _lioness_fail "btrfs mounted with wrong password"
	_lioness_result "PASS ($mode)"
	[[ -z $LIONESS_DAS_SHELL ]] || return 0
	shutdown
	sleep 2
	return 0
fi

[[ $lioness_rc == 0 ]] || _lioness_fail "lioness exited with status $lioness_rc"
grep -q ' /mnt/crypt btrfs ' /proc/mounts \
	|| _lioness_fail "btrfs not mounted at /mnt/crypt"
btrfs subvolume list /mnt/crypt
if [[ -z $firstboot ]]; then
	[[ -d /mnt/crypt/vol/snaps/$date_str ]] \
		|| _lioness_fail "no snapshot for $date_str"
fi

# --- USB host again: the exfat disk image should now be exposed
img_dev="$(_lioness_wait 60 _lioness_usb_blk_present exfat && _lioness_usb_blk exfat)" \
	|| _lioness_fail "USB exfat disk never appeared"
mount -t exfat "$img_dev" /mnt/exfat \
	|| _lioness_fail "failed to mount exfat disk $img_dev"
if [[ -n $firstboot ]]; then
	echo "$marker" > /mnt/exfat/marker.txt || _lioness_fail "marker write failed"
else
	[[ "$(< /mnt/exfat/marker.txt)" == "$marker" ]] \
		|| _lioness_fail "data from previous boot missing"
fi
sync
umount /mnt/exfat || _lioness_fail "failed to unmount exfat disk"

_lioness_result "PASS ($mode)"
set +x
[[ -z $LIONESS_DAS_SHELL ]] || return 0
shutdown
sleep 2
