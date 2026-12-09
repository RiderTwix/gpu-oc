#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -Euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
umask 077
# shellcheck source=installer_common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../installer_common.sh"
(( EUID == 0 )) || { echo 'Run as root.' >&2; exit 1; }
acquire_installation_lock || exit 1
prepare_backup_directory || exit 1
passed=0 failed=0
fixture=''
transaction=''
cleanup() {
    local p
    for p in "$transaction" "$fixture"; do
        if [[ "$p" =~ ^/var/backups/gpu-oc/(transaction|gpu-oc-backup-test)\.[a-zA-Z0-9]{10}$ ]]; then
            rm -rf --one-file-system -- "$p" || return 1
        fi
    done
}
setup() {
    fixture=$(mktemp -d /var/backups/gpu-oc/gpu-oc-backup-test.XXXXXXXXXX) || return 1
    transaction=$(create_transaction_directory) || return 1
    sources=("$fixture/modules" "$fixture/launcher" "$fixture/config" "$fixture/service")
    mkdir -p "$fixture/modules/nested" || return 1
    printf 'module\n' > "$fixture/modules/nested/a file" || return 1
    printf 'launcher\n' > "${sources[1]}" || return 1
    printf 'config\n' > "${sources[2]}" || return 1
    printf 'service\n' > "${sources[3]}" || return 1
    chmod 0755 "${sources[1]}" || return 1
    cat > "$transaction/manifest" <<'MANIFEST'
manifest_version=1
install_dir_present=1
launcher_present=1
config_present=1
service_present=1
service_load_state=loaded
service_unit_file_state=enabled
service_active_state=active
service_sub_state=exited
MANIFEST
}
backend() { _backup_backend "$1" "$transaction" "${sources[@]}"; }
reject() { if "$@"; then echo 'Unexpected success' >&2; return 1; fi; }
run_case() {
    local name="$1" rc
    set +e
    (
        set -Eeuo pipefail
        trap cleanup EXIT
        setup
        "$name"
    )
    rc=$?
    set -e
    if (( rc == 0 )); then
        printf 'PASS: %s\n' "$name"; ((passed+=1))
    else
        printf 'FAIL: %s\n' "$name"; ((failed+=1))
    fi
}
full_backup() { backend create; backend verify; }
empty_backup() {
    rm -rf -- "${sources[@]}"
    sed -i -e 's/_present=1/_present=0/' -e 's/load_state=loaded/load_state=not-found/' -e 's/unit_file_state=enabled/unit_file_state=/' -e 's/active_state=active/active_state=inactive/' -e 's/sub_state=exited/sub_state=dead/' "$transaction/manifest"
    backend create; backend verify
    [[ -z $(ls -A "$transaction/backup") ]]
}
partial_backup() {
    rm -- "${sources[1]}"
    sed -i 's/launcher_present=1/launcher_present=0/' "$transaction/manifest"
    backend create; backend verify
}
duplicate_key() { echo 'manifest_version=1' >> "$transaction/manifest"; reject backend create; [[ ! -e "$transaction/backup" ]]; }
unknown_key() { echo 'unknown=1' >> "$transaction/manifest"; reject backend create; }
missing_key() { sed -i '/config_present=/d' "$transaction/manifest"; reject backend create; }
invalid_value() { sed -i 's/config_present=1/config_present=2/' "$transaction/manifest"; reject backend create; }
invalid_state() { sed -i 's/sub_state=exited/sub_state=dead/' "$transaction/manifest"; reject backend create; }
invalid_encoding() { printf '\377\n' >> "$transaction/manifest"; reject backend create; }
unsafe_manifest() { chmod 0644 "$transaction/manifest"; reject backend create; }
missing_source() { rm -- "${sources[2]}"; reject backend create; [[ ! -e "$transaction/backup" ]]; }
unexpected_source() { sed -i 's/config_present=1/config_present=0/' "$transaction/manifest"; reject backend create; }
symlink_source() { rm -- "${sources[2]}"; ln -s launcher "${sources[2]}"; reject backend create; }
hardlink_source() { ln "${sources[2]}" "$fixture/alias"; reject backend create; }
unsafe_tree() { chmod 0777 "$fixture/modules/nested"; reject backend create; }
overwrite() { backend create; reject backend create; backend verify; }
corrupt_content() { backend create; printf 'CONFIG\n' > "$transaction/backup/gpu-oc.conf"; touch -r "${sources[2]}" "$transaction/backup/gpu-oc.conf"; reject backend verify; }
corrupt_mode() { backend create; chmod 0644 "$transaction/backup/gpu-oc-launcher"; reject backend verify; }
extra_file() { backend create; touch "$transaction/backup/extra"; reject backend verify; }
missing_backup_file() { backend create; rm "$transaction/backup/gpu-oc.conf"; reject backend verify; }
copy_failure() { cp() { return 1; }; reject backend create; [[ -d "$transaction/backup" ]]; reject backend verify; }
seal() { backend create; _backup_integrity write "$transaction"; verify_backup_integrity "$transaction"; }
integrity_independent() { seal; rm -rf -- "${sources[@]}"; verify_backup_integrity "$transaction"; }
integrity_content() { seal; printf 'CONFIG\n' > "$transaction/backup/gpu-oc.conf"; touch -r "${sources[2]}" "$transaction/backup/gpu-oc.conf"; reject verify_backup_integrity "$transaction"; }
integrity_mode() { seal; chmod 0644 "$transaction/backup/gpu-oc-launcher"; reject verify_backup_integrity "$transaction"; }
integrity_owner() { seal; chown 0:65534 "$transaction/backup/gpu-oc.conf"; reject verify_backup_integrity "$transaction"; }
integrity_time() { seal; touch -m -d @1 "$transaction/backup/gpu-oc.conf"; reject verify_backup_integrity "$transaction"; }
integrity_extra() { seal; mkdir "$transaction/backup/gpu-oc/extra"; reject verify_backup_integrity "$transaction"; }
integrity_missing() { seal; rm "$transaction/backup/gpu-oc/nested/a file"; reject verify_backup_integrity "$transaction"; }
integrity_xattr() { seal; /usr/bin/python3 -I -c 'import os,sys; os.setxattr(sys.argv[1], "user.test", b"changed")' "$transaction/backup/gpu-oc.conf"; reject verify_backup_integrity "$transaction"; }
integrity_manifest() { seal; sed -i 's/unit_file_state=enabled/unit_file_state=disabled/' "$transaction/manifest"; reject verify_backup_integrity "$transaction"; }
integrity_corrupt() { seal; printf 'invalid\n' > "$transaction/integrity.json"; reject verify_backup_integrity "$transaction"; }
integrity_overwrite() { seal; local before; before=$(sha256sum "$transaction/integrity.json"); reject _backup_integrity write "$transaction"; [[ $(sha256sum "$transaction/integrity.json") == "$before" ]]; verify_backup_integrity "$transaction"; }
integrity_permissions() { seal; chmod 0644 "$transaction/integrity.json"; reject verify_backup_integrity "$transaction"; }
integrity_absent() { backend create; reject verify_backup_integrity "$transaction"; }
integrity_incomplete() { backend create; rm "$transaction/backup/gpu-oc.conf"; reject _backup_integrity write "$transaction"; [[ ! -e "$transaction/integrity.json" ]]; }
# Exercise the real orchestration with synthetic sources and manifest.
transaction_hooks() {
    write_manifest() { [[ "$1" == "$transaction" && -f "$1/manifest" ]]; }
    create_backup() { _backup_backend create "$1" "${sources[@]}"; }
    write_backup_integrity() {
        _backup_backend verify "$1" "${sources[@]}" || return 1
        _backup_integrity write "$1"
    }
}
transaction_success() {
    transaction_hooks
    _prepare_backup_transaction "$transaction"
    [[ $(cat "$transaction/state") == prepared ]]
    [[ $(stat -c '%a:%u:%g:%h' "$transaction/state") == 600:0:0:1 ]]
    verify_backup_integrity "$transaction"
}
transaction_manifest_failure() {
    transaction_hooks
    write_manifest() { return 1; }
    reject _prepare_backup_transaction "$transaction"
    [[ ! -e "$transaction/backup" && ! -e "$transaction/state" ]]
}
transaction_copy_failure() {
    transaction_hooks
    cp() { return 1; }
    reject _prepare_backup_transaction "$transaction"
    [[ ! -e "$transaction/integrity.json" && ! -e "$transaction/state" ]]
}
transaction_seal_failure() {
    transaction_hooks
    write_backup_integrity() { return 1; }
    reject _prepare_backup_transaction "$transaction"
    [[ -d "$transaction/backup" && ! -e "$transaction/state" ]]
}
transaction_verify_failure() {
    transaction_hooks
    verify_backup_integrity() { return 1; }
    reject _prepare_backup_transaction "$transaction"
    [[ -f "$transaction/integrity.json" && ! -e "$transaction/state" ]]
}
transaction_sync_failure() {
    transaction_hooks
    _sync_backup_transaction() { return 1; }
    reject _prepare_backup_transaction "$transaction"
    [[ -f "$transaction/integrity.json" && ! -e "$transaction/state" ]]
}
transaction_publish_failure() {
    transaction_hooks
    _publish_prepared_state() { return 1; }
    reject _prepare_backup_transaction "$transaction"
    [[ ! -e "$transaction/state" ]]
}
transaction_no_overwrite() {
    transaction_success
    local before
    before=$(stat -c '%i:%s:%y' "$transaction/state")
    reject _publish_prepared_state "$transaction"
    [[ $(stat -c '%i:%s:%y' "$transaction/state") == "$before" ]]
    [[ $(cat "$transaction/state") == prepared ]]
}
for test in full_backup empty_backup partial_backup duplicate_key unknown_key missing_key invalid_value invalid_state invalid_encoding unsafe_manifest missing_source unexpected_source symlink_source hardlink_source unsafe_tree overwrite corrupt_content corrupt_mode extra_file missing_backup_file copy_failure integrity_independent integrity_content integrity_mode integrity_owner integrity_time integrity_extra integrity_missing integrity_xattr integrity_manifest integrity_corrupt integrity_overwrite integrity_permissions integrity_absent integrity_incomplete transaction_success transaction_manifest_failure transaction_copy_failure transaction_seal_failure transaction_verify_failure transaction_sync_failure transaction_publish_failure transaction_no_overwrite; do
    run_case "$test"
done
printf '\nPassed: %s\nFailed: %s\n' "$passed" "$failed"
(( failed == 0 ))
