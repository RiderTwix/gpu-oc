#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -Eeuo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077
# shellcheck source=installer_common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../installer_common.sh"
if (( EUID != 0 )); then
    echo 'Run with sudo (root ownership checks).'
    exit 1
fi
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
etc="$work/etc"
run="$work/run"
unit="$etc/gpu-oc.service"
link="$etc/multi-user.target.wants/gpu-oc.service"
mkdir -p "$etc/multi-user.target.wants" "$run"
check() { _check_service_enablement_links "$unit" "$etc" "$run"; }
expect() { [[ "$(check)" == "$1" ]]; echo "PASS: $2"; }
reject() { if check >/dev/null 2>&1; then echo "FAIL: $1"; exit 1; fi; echo "PASS: $1"; }
expect disabled 'no links'
ln -s "$unit" "$link"
expect enabled 'canonical link'
ln -s "$unit" "$etc/alias.service"
reject 'alias'
rm "$etc/alias.service" "$link"
ln -s /wrong "$link"
reject 'wrong target'
rm "$link"
ln -s "$unit" "$run/gpu-oc.service"
reject 'runtime link'
rm "$run/gpu-oc.service"
mkdir "$etc/other.target.wants" "$etc/other.target.requires"
for dir in "$etc/other.target.wants" "$etc/other.target.requires"; do
    ln -s "$unit" "$dir/gpu-oc.service"
    reject "extra dependency: ${dir##*/}"
    rm "$dir/gpu-oc.service"
done
ln -s "$unit" "$link"
chmod 0777 "${link%/*}"
reject 'unsafe parent'
chmod 0700 "${link%/*}"
rm "$link"
# Reject non-canonical representations of the unit path.
ln -s "../gpu-oc.service" "$link"
reject 'relative canonical link'
rm "$link"

ln -s "$unit/" "$etc/alias.service"
reject 'alias with trailing slash'
rm "$etc/alias.service"

# Reject an indirect alias through an intermediate link.
ln -s "$unit" "$work/intermediate"
ln -s "$work/intermediate" "$etc/alias.service"
reject 'indirect alias'
rm "$etc/alias.service" "$work/intermediate"

# Reject an alias using an intermediate directory symlink.
ln -s "$etc" "$work/unit-directory"
ln -s "$work/unit-directory/gpu-oc.service" "$etc/alias.service"
reject 'alias through directory symlink'
rm "$etc/alias.service" "$work/unit-directory"

# Reject competing regular unit files.
touch "$run/gpu-oc.service"
reject 'competing runtime unit file'
rm "$run/gpu-oc.service"

# Reject a competing unit represented by a directory.
mkdir "$run/gpu-oc.service"
reject 'competing unit directory'
rmdir "$run/gpu-oc.service"

# Accept the regular unit at its canonical location.
touch "$unit"
expect disabled 'canonical regular unit'
ln -s "$unit" "$link"
expect enabled 'canonical unit with enablement link'
rm "$link" "$unit"
# Reject insecure permissions on the canonical unit.
touch "$unit"
chmod 0666 "$unit"
reject 'world-writable canonical unit'
chmod 0644 "$unit"
expect disabled 'secure canonical unit'
rm "$unit"

# Reject a dangling symlink at the canonical unit path.
ln -s "$work/nonexistent" "$unit"
reject 'dangling canonical unit'
rm "$unit"

# Reject a dangling competing unit.
ln -s "$work/nonexistent" "$run/gpu-oc.service"
reject 'dangling competing unit'
rm "$run/gpu-oc.service"

# Reject an unsupported filesystem object.
mkfifo "$unit"
reject 'canonical unit is a FIFO'
rm "$unit"
# The scan must not depend on the caller's TMPDIR.
(
    export TMPDIR="$work/nonexistent-temp-directory"
    expect disabled 'ignore invalid TMPDIR'
)
# Reject a self-referencing gpu-oc unit.
ln -s gpu-oc.service "$unit"
reject 'self-referencing canonical unit'
rm "$unit"

# Reject a cyclic enablement link.
ln -s gpu-oc.service "$link"
reject 'cyclic enablement link'
rm "$link"

# Reject an alias cycle involving the canonical unit.
ln -s alias.service "$unit"
ln -s gpu-oc.service "$etc/alias.service"
reject 'canonical unit alias cycle'
rm "$unit" "$etc/alias.service"

# Ignore unrelated symbolic link cycles.
ln -s alias-b.service "$etc/alias-a.service"
ln -s alias-a.service "$etc/alias-b.service"
expect disabled 'unrelated alias cycle'
rm "$etc/alias-a.service" "$etc/alias-b.service"
# Simulate a filesystem scan failure.
# shellcheck disable=SC2317
find() { return 1; }
reject 'scan failure'
unset -f find
expect disabled 'final clean state'
