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
seal() { backend create; _backup_integrity write "$transaction"; verify_backup_integrity "$transaction"; }
restore() { _restore_backend "$transaction" "${sources[@]}"; }
restored() { backend verify; verify_backup_integrity "$transaction"; [[ -z $(find "$fixture" -name '.gpu-oc-restore.*' -print) ]]; }
restore_changed() { seal; printf 'changed\n' > "${sources[2]}"; touch "$fixture/modules/extra"; restore; restored; }
restore_missing() { seal; rm -rf -- "${sources[@]}"; restore; restored; }
restore_repeat() { seal; restore; restore; restored; }
restore_absent() { rm -- "${sources[1]}"; sed -i 's/launcher_present=1/launcher_present=0/' "$transaction/manifest"; seal; touch "${sources[1]}"; restore; restored; [[ ! -e ${sources[1]} ]]; }
restore_corrupt() { seal; printf 'bad\n' > "$transaction/backup/gpu-oc.conf"; printf 'keep\n' > "${sources[2]}"; reject restore; [[ $(cat "${sources[2]}") == keep ]]; }
restore_unsafe_target() { seal; printf 'keep\n' > "${sources[2]}"; rm -- "${sources[3]}"; ln -s config "${sources[3]}"; reject restore; [[ $(cat "${sources[2]}") == keep && -L ${sources[3]} ]]; }
restore_overlap() { seal; reject _restore_backend "$transaction" "${sources[0]}" "${sources[0]}/nested/a file" "${sources[2]}" "${sources[3]}"; restored; }
restore_empty() { rm -rf -- "${sources[@]}"; sed -i -e 's/_present=1/_present=0/' -e 's/load_state=loaded/load_state=not-found/' -e 's/unit_file_state=enabled/unit_file_state=/' -e 's/active_state=active/active_state=inactive/' -e 's/sub_state=exited/sub_state=dead/' "$transaction/manifest"; seal; mkdir "${sources[0]}"; touch "${sources[@]:1}"; restore; restored; }
restore_foreign_staging() {
    local staging="$fixture/.gpu-oc-restore.${transaction##*/}.gpu-oc.service"
    seal
    mkdir "$staging"
    printf 'foreign\n' > "$staging/keep"
    printf 'changed\n' > "${sources[2]}"
    reject restore
    [[ $(cat "$staging/keep") == foreign ]]
    [[ $(cat "${sources[2]}") == changed ]]
    verify_backup_integrity "$transaction"
}
restore_metadata() {
    chmod 0750 "${sources[0]}"
    chmod 0640 "${sources[2]}"
    chown 0:65534 "${sources[2]}"
    touch -m -d '2020-01-02 03:04:05.123456789 UTC' "${sources[2]}"
    /usr/bin/python3 -I - "${sources[2]}" <<'PYTHON'
import os, sys
os.setxattr(sys.argv[1], 'user.gpu_oc_test', b'original')
PYTHON
    seal
    rm -rf -- "${sources[@]}"
    restore
    restored
}
restore_backup_unchanged() {
    local before after
    seal
    before=$(sha256sum "$transaction/manifest" "$transaction/integrity.json")
    rm -- "${sources[3]}"
    ln -s config "${sources[3]}"
    reject restore
    verify_backup_integrity "$transaction"
    after=$(sha256sum "$transaction/manifest" "$transaction/integrity.json")
    [[ "$before" == "$after" ]]
    rm -- "${sources[3]}"
    restore
    restored
}
# Inject faults into a test-only copy of the exact production function.
# No fault switches are exposed by the production backend.
fault_restore() {
    local needle="$1" replacement="$2" definition
    definition=$(declare -f _restore_backend)
    [[ "$definition" == *"$needle"* ]] || return 1
    definition=${definition/"$needle"/"$replacement"}
    (
        eval "$definition"
        restore
    )
}
restore_copy_failure() {
    seal
    reject fault_restore "subprocess.run(['/usr/bin/cp', '-aT', '--', source, candidate], check=True)" "raise OSError('injected copy failure')"
    [[ -f "$transaction/restore-gpu-oc.json" ]]
    verify_backup_integrity "$transaction"
    restore; restored
}
restore_sync_failure() {
    seal
    reject fault_restore 'sync_tree(candidate)' "raise OSError('injected sync failure')"
    [[ -f "$transaction/restore-gpu-oc.json" ]]
    restore; restored
}
restore_replace_failure() {
    seal
    reject fault_restore 'os.replace(candidate, target)' "raise OSError('injected replace failure')"
    [[ ! -e ${sources[0]} && -f "$transaction/restore-gpu-oc.json" ]]
    restore; restored
}
restore_interrupted() {
    seal
    reject fault_restore 'os.replace(candidate, target)' 'os.kill(os.getpid(), 9)' 2>"$fixture/kill.log"
    grep -q 'Killed' "$fixture/kill.log"
    [[ ! -e ${sources[0]} && -f "$transaction/restore-gpu-oc.json" ]]
    verify_backup_integrity "$transaction"
    restore; restored
}
restore_resume() {
    seal
    reject fault_restore 'sync_tree(candidate)' "raise OSError('injected sync failure')"
    local staging="$fixture/.gpu-oc-restore.${transaction##*/}.gpu-oc"
    printf 'foreign' > "$staging/owner"
    reject restore
    [[ $(cat "$staging/owner") == foreign ]]
    verify_backup_integrity "$transaction"
}
restore_cleanup() {
    seal
    reject fault_restore 'sync_tree(candidate)' "raise OSError('injected sync failure')"
    restore; restored
    [[ -z $(find "$transaction" -name 'restore-*.json' -print) ]]
}
restore_unregistered_stage() {
    seal
    reject fault_restore 'os.chown(staging, 0, 0)' "raise OSError('injected creation interruption')"
    local staging="$fixture/.gpu-oc-restore.${transaction##*/}.gpu-oc"
    [[ -d "$staging" && ! -e "$transaction/restore-gpu-oc.json" ]]
    reject restore
    [[ -d "$staging" ]]
    verify_backup_integrity "$transaction"
}
restore_pending_record() {
    seal
    reject fault_restore 'os.replace(pending, record_path(name))' "raise OSError('injected publication interruption')"
    [[ -f "$transaction/restore-gpu-oc.json.pending" && ! -e "$transaction/restore-gpu-oc.json" ]]
    reject restore
    [[ -f "$transaction/restore-gpu-oc.json.pending" ]]
    verify_backup_integrity "$transaction"
}
restore_cleanup_marker() {
    seal
    reject fault_restore 'os.rmdir(staging)' "raise OSError('injected cleanup interruption')"
    local staging="$fixture/.gpu-oc-restore.${transaction##*/}.gpu-oc"
    [[ -d "$staging" && ! -e "$staging/owner" ]]
    restore; restored
    [[ -z $(find "$transaction" -name 'restore-*' -print) ]]
}
restore_cleanup_pending() {
    seal
    reject fault_restore "data['phase'] = 'cleaning'" "write_new(record + '.pending', b'partial'); raise OSError('injected partial update')"
    [[ -f "$transaction/restore-gpu-oc.json.pending" && -f "$transaction/restore-gpu-oc.json" ]]
    restore; restored
    [[ -z $(find "$transaction" -name 'restore-*' -print) ]]
}
for test in restore_changed restore_missing restore_repeat restore_absent restore_corrupt restore_unsafe_target restore_overlap restore_empty restore_foreign_staging restore_metadata restore_backup_unchanged restore_copy_failure restore_sync_failure restore_replace_failure restore_interrupted restore_resume restore_cleanup restore_unregistered_stage restore_pending_record restore_cleanup_marker restore_cleanup_pending; do
    run_case "$test"
done
printf '\nPassed: %s\nFailed: %s\n' "$passed" "$failed"
(( failed == 0 ))
