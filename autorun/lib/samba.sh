#!/bin/bash
# SPDX-License-Identifier: (LGPL-2.1 OR LGPL-3.0)
# Copyright (C) SUSE S.A. 2023-2026, all rights reserved.

_samba_paths_init() {
	local conf_file="$1" state="search" key dir
	[ -n "$SAMBA_SRC" ] && export PATH="${SAMBA_SRC}/bin/:${PATH}"

	while [[ $state != "end" ]] && read -r key dir; do
		if [[ $key == "Paths:" ]]; then
			state="paths"
			continue
		fi
		[[ $state == "paths" ]] || continue;
		case "$key" in
		"")
			state="end"
			;;
		LOGFILEBASE:)
			echo "Log at: ${dir}/log.smbd"
			mkdir -p "$dir"
			;;
		*DIR:)
			mkdir -p "$dir"
			if [[ $key == "MODULESDIR:" && -d "$SAMBA_SRC" ]]; then
			    ln -s "${SAMBA_SRC}/bin/modules/vfs/" "${dir}/vfs" \
				|| _fatal "failed to symlink vfs modules"
			fi
			;;
		esac
	done < <(smbd -b -s "$conf_file") \
		|| _fatal "failed to get smbd build options"
}

_samba_etc_passwd_group_init() {
	local samba_user="$1"
	local samba_xid="$2"

	cat > /etc/passwd <<EOF
root:x:0:0:root:/root:/bin/bash
daemon:x:2:2:daemon:/:/enoent
nobody:x:65534:65534:nobody:/:/enoent
${samba_user}:x:${samba_xid}:${samba_xid}:Samba user:/:/enoent
EOF
	cat > /etc/group << EOF
root:x:0:
daemon:x:2:
nobody:x:65534:
${samba_user}:x:${samba_xid}:
EOF
}
