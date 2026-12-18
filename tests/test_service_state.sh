#!/bin/bash

set -Eeuo pipefail

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

source "$PROJECT_DIR/installer_common.sh"

FIXTURE="$(mktemp -d)"
trap 'rm -f -- "$FIXTURE/gpu-oc.service"; rmdir -- "$FIXTURE"' EXIT

UNIT_PATH="$FIXTURE/gpu-oc.service"

passed=0
failed=0

# Simulate the systemd manager and validate the query.
systemctl() {
    local -a expected_args=(
        show
        --all
        --no-pager
        -p LoadState
        -p UnitFileState
        -p ActiveState
        -p SubState
        -p FragmentPath
        -p DropInPaths
        -p NeedDaemonReload
        gpu-oc.service
    )

    local i=0
    local arg

    if [[ "${LC_ALL:-}" != C ]]; then
        printf '[TEST ERROR] Unexpected locale.\n' >&2
        return 99
    fi

    if (( $# != ${#expected_args[@]} )); then
        printf '[TEST ERROR] Unexpected argument count.\n' >&2
        return 99
    fi

    for arg in "$@"; do
        if [[ "$arg" != "${expected_args[$i]}" ]]; then
            printf '[TEST ERROR] Argument %d: expected %q, received %q\n' \
                "$i" "${expected_args[$i]}" "$arg" >&2
            return 99
        fi

        i=$((i + 1))
    done

    printf '%s\n' "$MOCK_SYSTEMD_OUTPUT"
    return "$MOCK_SYSTEMD_RC"
}

# Simulate the enablement link inspection.
check_service_enablement_links() {
    printf '%s\n' "$MOCK_FILESYSTEM_STATE"
    return "$MOCK_FILESYSTEM_RC"
}

# Check only the isolated test unit.
check_secure_file() {
    [[ "$1" == "$UNIT_PATH" &&
       -f "$1" &&
       ! -L "$1" ]]
}

reset_fixture() {
    rm -f -- "$UNIT_PATH"
    touch -- "$UNIT_PATH"

    MOCK_SYSTEMD_RC=0
    MOCK_FILESYSTEM_RC=0
    MOCK_FILESYSTEM_STATE=enabled

    MOCK_SYSTEMD_OUTPUT="LoadState=loaded
UnitFileState=enabled
ActiveState=active
SubState=exited
FragmentPath=$UNIT_PATH
DropInPaths=
NeedDaemonReload=no"
}

expect_success() {
    local name="$1"
    local expected="$2"
    local output

    if output="$(_capture_service_state "$UNIT_PATH")" &&
       [[ "$output" == "$expected" ]]; then
        printf 'PASS: %s\n' "$name"
        passed=$((passed + 1))
    else
        printf 'FAIL: %s\n' "$name"
        printf 'Expected:\n%s\n' "$expected"
        printf 'Received:\n%s\n' "$output"
        failed=$((failed + 1))
    fi
}

expect_failure() {
    local name="$1"
    local expected_error="$2"
    local output rc

    if output="$(_capture_service_state "$UNIT_PATH" 2>&1)"; then
        printf 'FAIL: %s (unexpected success)\n' "$name"
        failed=$((failed + 1))
    else
        rc=$?

        if [[ "$output" == *"[TEST ERROR]"* ]]; then
            printf 'FAIL: %s (invalid mock invocation)\n' "$name"
            printf '%s\n' "$output"
            failed=$((failed + 1))
            return 0
        fi

        if [[ "$rc" == 1 &&
              "$output" == *"$expected_error"* &&
              "$output" != *"service_load_state="* &&
              "$output" != *"service_unit_file_state="* &&
              "$output" != *"service_active_state="* &&
              "$output" != *"service_sub_state="* ]]; then
            printf 'PASS: %s\n' "$name"
            passed=$((passed + 1))
        else
            printf 'FAIL: %s\n' "$name"
            printf 'Exit status: %s\n' "$rc"
            printf 'Received:\n%s\n' "$output"
            failed=$((failed + 1))
        fi
    fi
}

echo "============================================"
echo " GPU-OC SERVICE STATE TEST SUITE"
echo " Starfleet Systemd Diagnostics"
echo "============================================"

# 1. Enabled and active installation.
reset_fixture

expect_success "Enabled active installation" \
'service_load_state=loaded
service_unit_file_state=enabled
service_active_state=active
service_sub_state=exited'

# 2. Disabled and inactive installation.
reset_fixture

MOCK_SYSTEMD_OUTPUT="LoadState=loaded
UnitFileState=disabled
ActiveState=inactive
SubState=dead
FragmentPath=$UNIT_PATH
DropInPaths=
NeedDaemonReload=no"

MOCK_FILESYSTEM_STATE=disabled

expect_success "Disabled inactive installation" \
'service_load_state=loaded
service_unit_file_state=disabled
service_active_state=inactive
service_sub_state=dead'

# 3. Fresh installation.
reset_fixture

rm -- "$UNIT_PATH"

MOCK_SYSTEMD_OUTPUT='LoadState=not-found
UnitFileState=
ActiveState=inactive
SubState=dead
FragmentPath=
DropInPaths=
NeedDaemonReload=no'

MOCK_FILESYSTEM_STATE=disabled

expect_success "Fresh installation" \
'service_load_state=not-found
service_unit_file_state=
service_active_state=inactive
service_sub_state=dead'

# 4. Missing enablement link.
reset_fixture

MOCK_FILESYSTEM_STATE=disabled

expect_failure "Missing enablement link" \
    "Inconsistent or unsupported systemd enablement state."

# 5. Duplicate property.
reset_fixture

MOCK_SYSTEMD_OUTPUT+=$'\nLoadState=loaded'

expect_failure "Duplicate property" \
    "Duplicate systemd property: LoadState"

# 6. Missing property.
reset_fixture

MOCK_SYSTEMD_OUTPUT="${MOCK_SYSTEMD_OUTPUT%$'\n'NeedDaemonReload=no}"

expect_failure "Missing property" \
    "Missing systemd property: NeedDaemonReload"

# 7. Unexpected property.
reset_fixture

MOCK_SYSTEMD_OUTPUT+=$'\nUnknownProperty=value'

expect_failure "Unexpected property" \
    "Unexpected systemd property: UnknownProperty"

# 8. Incorrect fragment path.
reset_fixture

MOCK_SYSTEMD_OUTPUT="${MOCK_SYSTEMD_OUTPUT/FragmentPath=$UNIT_PATH/FragmentPath=/unexpected/gpu-oc.service}"

expect_failure "Incorrect fragment path" \
    "Unexpected systemd unit location."

# 9. Unsupported drop-in.
reset_fixture

MOCK_SYSTEMD_OUTPUT="${MOCK_SYSTEMD_OUTPUT/DropInPaths=/DropInPaths=unexpected.conf}"

expect_failure "Unsupported drop-in" \
    "Systemd drop-in configurations are not supported."

# 10. Required daemon reload.
reset_fixture

MOCK_SYSTEMD_OUTPUT="${MOCK_SYSTEMD_OUTPUT/NeedDaemonReload=no/NeedDaemonReload=yes}"

expect_failure "Required daemon reload" \
    "Systemd daemon reload is required."

# 11. Unsupported runtime state.
reset_fixture

MOCK_SYSTEMD_OUTPUT="${MOCK_SYSTEMD_OUTPUT/SubState=exited/SubState=running}"

expect_failure "Unsupported runtime state" \
    "Unsupported systemd runtime state."

# 12. Failed systemd query.
reset_fixture

MOCK_SYSTEMD_RC=1

expect_failure "Failed systemd query" \
    "Unable to query systemd service state."

# 13. Failed filesystem inspection.
reset_fixture

MOCK_FILESYSTEM_RC=1

expect_failure "Failed filesystem inspection" ""

# 14. Unexpected enablement link.
reset_fixture

MOCK_SYSTEMD_OUTPUT="${MOCK_SYSTEMD_OUTPUT/UnitFileState=enabled/UnitFileState=disabled}"

expect_failure "Unexpected enablement link" \
    "Inconsistent or unsupported systemd enablement state."

# 15. Unsupported enablement state.
reset_fixture

MOCK_SYSTEMD_OUTPUT="${MOCK_SYSTEMD_OUTPUT/UnitFileState=enabled/UnitFileState=masked}"

expect_failure "Masked service" \
    "Unsupported systemd enablement state."

# 16. Unsupported load state.
reset_fixture

MOCK_SYSTEMD_OUTPUT="${MOCK_SYSTEMD_OUTPUT/LoadState=loaded/LoadState=error}"

expect_failure "Unsupported load state" \
    "Unsupported systemd load state."

# 17. Loaded service without unit file.
reset_fixture

rm -- "$UNIT_PATH"

expect_failure "Missing unit file" ""

# 18. Loaded service with symbolic unit file.
reset_fixture

rm -- "$UNIT_PATH"
ln -s -- /nonexistent "$UNIT_PATH"

expect_failure "Symbolic unit file" ""

# 19. Missing service with existing unit file.
reset_fixture

MOCK_SYSTEMD_OUTPUT='LoadState=not-found
UnitFileState=
ActiveState=inactive
SubState=dead
FragmentPath=
DropInPaths=
NeedDaemonReload=no'

MOCK_FILESYSTEM_STATE=disabled

expect_failure "Missing service with existing unit file" \
    "Inconsistent systemd unit presence."

# 20. Missing service with inconsistent runtime state.
reset_fixture

rm -- "$UNIT_PATH"

MOCK_SYSTEMD_OUTPUT='LoadState=not-found
UnitFileState=
ActiveState=active
SubState=exited
FragmentPath=
DropInPaths=
NeedDaemonReload=no'

MOCK_FILESYSTEM_STATE=disabled

expect_failure "Inconsistent missing service runtime state" \
    "Inconsistent missing service state."

echo
echo "============================================"
echo " TEST SUMMARY"
echo "============================================"

printf 'Passed: %d\n' "$passed"
printf 'Failed: %d\n' "$failed"
printf 'Total:  %d\n' "$((passed + failed))"

if (( failed != 0 )); then
    echo "STATUS: DIAGNOSTICS FAILED"
    exit 1
fi

echo "STATUS: ALL SERVICE STATE TESTS PASSED"
exit 0
