#!/bin/bash
#!/bin/bash
# Test functions are invoked dynamically by run_test and EXIT traps.
# shellcheck disable=SC2317
# GPU-OC Installer Manifest Test Suite
# Starfleet Engineering – Automated Diagnostics

set -Euo pipefail

export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export LC_ALL=C

umask 077

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

source "$PROJECT_DIR/installer_common.sh"

PASSED=0
FAILED=0

ORIGINAL_TRANSACTION=""
ORIGINAL_MANIFEST=""

if (( EUID != 0 )); then
    echo "ERROR: Run this test suite with sudo."
    exit 1
fi

# --------------------------------------------------
# Test infrastructure
# --------------------------------------------------

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_equal() {
    if [[ "$1" != "$2" ]]; then
        printf "Expected: %s\nActual:   %s\n" "$2" "$1"
        fail "Values do not match."
    fi
}

assert_empty_directory() {
    local -a entries

    shopt -s nullglob dotglob
    entries=("$TEST_DIR"/*)

    (( ${#entries[@]} == 0 )) ||
        fail "Transaction directory is not empty."
}

expect_failure() {
    local expected="$1"
    local result

    if result="$(write_manifest "$TEST_DIR" 2>&1)"; then
        fail "Unexpected successful manifest creation."
    fi

    printf "%s\n" "$result"

    [[ "$result" == *"$expected"* ]] ||
        fail "Unexpected error message."
}

create_test_transaction() {
    TEST_DIR="$(create_transaction_directory)" ||
        fail "Unable to create test transaction."

    printf "Test directory: %s\n" "$TEST_DIR"

    trap cleanup_test_transaction EXIT
}

cleanup_test_transaction() {
    local rc=$?

    # Only remove empty transaction directories.
    # Preserve unexpected contents for investigation.
    if [[ -n "${TEST_DIR:-}" ]]; then
        if ! rmdir -- "$TEST_DIR"; then
            echo "Preserved transaction: $TEST_DIR" >&2
            rc=1
        fi
    fi

    exit "$rc"
}

run_test() {
    local name="$1"
    local function_name="$2"
    local rc

    printf "\n===== %s =====\n" "$name"

    set +e

    (
        set -Eeuo pipefail
        "$function_name"
    )

    rc=$?

    set -e

    if (( rc == 0 )); then
        echo "PASS: $name"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL: $name (exit status $rc)"
        FAILED=$((FAILED + 1))
    fi

    return 0
}

# --------------------------------------------------
# Test 1: Atomic publication failure
# --------------------------------------------------

test_publication_failure() {
    create_test_transaction

    local valid_manifest
    valid_manifest="$(capture_manifest)"

    ln() {
        [[ $# -eq 4 ]] ||
            fail "Unexpected ln argument count."

        [[ "$1" == "-T" && "$2" == "--" ]] ||
            fail "Unexpected ln options."

        [[ "$3" == "$TEST_DIR"/.manifest.* ]] ||
            fail "Unexpected temporary file path."

        [[ "$4" == "$TEST_DIR/manifest" ]] ||
            fail "Unexpected destination."

        [[ -f "$3" && ! -L "$3" ]] ||
            fail "Unsafe temporary manifest."

        assert_equal "$(cat -- "$3")" "$valid_manifest"

        assert_equal \
            "$(stat -c "%a:%u:%g:%h" -- "$3")" \
            "600:0:0:1"

        echo "[TEST] Temporary manifest verified." >&2
        echo "[TEST] Simulated ln failure." >&2
        return 1
    }

    expect_failure "Unable to publish manifest."

    unset -f ln

    assert_empty_directory
}

# --------------------------------------------------
# Test 2: Concurrent publication
# --------------------------------------------------

test_concurrent_publication() {
    create_test_transaction

    ln() {
        [[ $# -eq 4 ]] ||
            fail "Unexpected ln arguments."

        [[ "$4" == "$TEST_DIR/manifest" ]] ||
            fail "Unexpected destination."

        # Simulate another writer publishing first.
        (
            set -o noclobber
            printf "%s\n" "COMPETING_MANIFEST" > "$4"
        ) || fail "Unable to create competing manifest."

        command ln "$@"
    }

    expect_failure "Unable to publish manifest."

    unset -f ln

    assert_equal \
        "$(cat -- "$TEST_DIR/manifest")" \
        "COMPETING_MANIFEST"

    assert_equal \
        "$(stat -c "%a:%u:%g:%h" -- "$TEST_DIR/manifest")" \
        "600:0:0:1"

    shopt -s nullglob dotglob
    local -a entries=("$TEST_DIR"/*)

    (( ${#entries[@]} == 1 )) ||
        fail "Unexpected temporary files."

    rm -- "$TEST_DIR/manifest"

    assert_empty_directory
}

# --------------------------------------------------
# Test 3: Unsafe temporary file permissions
# --------------------------------------------------

test_unsafe_temporary_permissions() {
    create_test_transaction

    mktemp() {
        local path

        path="$(command mktemp "$@")" || return 1

        # Only manipulate temporary manifest files.
        if [[ "$path" == "$TEST_DIR"/.manifest.* ]]; then
            chmod 0644 -- "$path" || return 1
        fi

        printf "%s\n" "$path"
    }

    expect_failure "Unexpected manifest permissions."

    unset -f mktemp

    assert_empty_directory
}

# --------------------------------------------------
# Test 4: Temporary hardlink removal failure
# --------------------------------------------------

test_hardlink_removal_failure() {
    create_test_transaction

    rm() {
        if [[ $# -eq 2 &&
              "$1" == "--" &&
              "$2" == "$TEST_DIR"/.manifest.* ]]; then

            echo "[TEST] Simulated unlink failure." >&2
            return 1
        fi

        command rm "$@"
    }

    expect_failure "Unable to remove temporary manifest name."

    unset -f rm

    shopt -s nullglob dotglob

    local -a temporary_files=("$TEST_DIR"/.manifest.*)

    (( ${#temporary_files[@]} == 1 )) ||
        fail "Expected exactly one temporary hardlink."

    local temporary_path="${temporary_files[0]}"
    local manifest_path="$TEST_DIR/manifest"

    [[ -f "$manifest_path" && ! -L "$manifest_path" ]] ||
        fail "Published manifest missing or unsafe."

    [[ "$temporary_path" -ef "$manifest_path" ]] ||
        fail "Files do not reference the same inode."

    assert_equal \
        "$(stat -c "%h" -- "$manifest_path")" \
        "2"

    if check_secure_file "$manifest_path"; then
        fail "Manifest with multiple hardlinks accepted."
    fi

    echo "PASS: Incomplete publication detected."

    # Controlled recovery for this test only.
    command rm -- "$temporary_path"

    check_secure_file "$manifest_path" ||
        fail "Manifest invalid after test recovery."

    assert_equal \
        "$(stat -c "%h" -- "$manifest_path")" \
        "1"

    command rm -- "$manifest_path"

    assert_empty_directory
}

# --------------------------------------------------
# Test 5: Existing symbolic manifest link
# --------------------------------------------------

test_existing_manifest_symlink() {
    create_test_transaction

    ln -s -- "nonexistent-target" "$TEST_DIR/manifest"

    expect_failure "Manifest already exists."

    [[ -L "$TEST_DIR/manifest" ]] ||
        fail "Symbolic link was modified."

    assert_equal \
        "$(readlink -- "$TEST_DIR/manifest")" \
        "nonexistent-target"

    rm -- "$TEST_DIR/manifest"

    assert_empty_directory
}

# --------------------------------------------------
# Test 6: Existing manifest directory
# --------------------------------------------------

test_existing_manifest_directory() {
    create_test_transaction

    mkdir -m 0700 -- "$TEST_DIR/manifest"

    expect_failure "Manifest already exists."

    [[ -d "$TEST_DIR/manifest" &&
       ! -L "$TEST_DIR/manifest" ]] ||
        fail "Manifest directory was modified."

    rmdir -- "$TEST_DIR/manifest"

    assert_empty_directory
}

# --------------------------------------------------
# Test 7: Successful integration
# --------------------------------------------------

test_successful_integration() {
    create_test_transaction

    local expected
    expected="$(capture_manifest)"

    write_manifest "$TEST_DIR" ||
        fail "Manifest creation failed."

    local manifest_path="$TEST_DIR/manifest"

    check_secure_file "$manifest_path" ||
        fail "Manifest security check failed."

    assert_equal \
        "$(stat -c "%a:%u:%g:%h" -- "$manifest_path")" \
        "600:0:0:1"

    assert_equal \
        "$(cat -- "$manifest_path")" \
        "$expected"

    assert_equal \
        "$(wc -l < "$manifest_path")" \
        "9"

    shopt -s nullglob dotglob

    local -a entries=("$TEST_DIR"/*)

    (( ${#entries[@]} == 1 )) ||
        fail "Unexpected transaction files."

    local checksum_before
    local metadata_before

    checksum_before="$(sha256sum -- "$manifest_path")"
    metadata_before="$(stat -c "%d:%i:%a:%u:%g:%h:%y:%z" \
        -- "$manifest_path")"

    expect_failure "Manifest already exists."

    assert_equal \
        "$(sha256sum -- "$manifest_path")" \
        "$checksum_before"

    assert_equal \
        "$(stat -c "%d:%i:%a:%u:%g:%h:%y:%z" -- "$manifest_path")" \
        "$metadata_before"

    echo "PASS: Manifest content and metadata verified."
    echo "PASS: Overwrite protection verified."

    rm -- "$manifest_path"

    assert_empty_directory
}

# --------------------------------------------------
# Test 8: Original manifest integrity
# --------------------------------------------------

test_original_manifest_integrity() {
    check_secure_directory "$ORIGINAL_TRANSACTION" ||
        fail "Original transaction is unsafe."

    check_secure_file "$ORIGINAL_MANIFEST" ||
        fail "Original manifest is unsafe."

    assert_equal \
        "$(sha256sum -- "$ORIGINAL_MANIFEST")" \
        "$ORIGINAL_CHECKSUM"

    assert_equal \
        "$(stat -c "%d:%i:%a:%u:%g:%h:%y:%z" \
            -- "$ORIGINAL_MANIFEST")" \
        "$ORIGINAL_METADATA"

    echo "PASS: Original manifest remains unchanged."
}

# --------------------------------------------------
# Main
# --------------------------------------------------

echo "============================================"
echo " GPU-OC MANIFEST TEST SUITE"
echo " Starfleet Engineering Diagnostics"
echo "============================================"

echo
echo "===== ACQUIRE INSTALLATION LOCK ====="

acquire_installation_lock || exit 1

prepare_backup_directory || exit 1

# Create a fresh reference for this run, never reuse a host-specific backup.
cleanup_reference() {
    local rc=$?
    trap - EXIT
    if [[ -n "$ORIGINAL_TRANSACTION" ]]; then
        if [[ ! "$ORIGINAL_TRANSACTION" =~ ^/var/backups/gpu-oc/transaction\.[a-zA-Z0-9]{10}$ ]] ||
            ! check_secure_directory "$ORIGINAL_TRANSACTION"; then
            echo "Unsafe reference transaction; preserved." >&2
            exit 1
        fi
        if [[ -e "$ORIGINAL_MANIFEST" || -L "$ORIGINAL_MANIFEST" ]]; then
            if ! check_secure_file "$ORIGINAL_MANIFEST" ||
                ! check_no_mountpoints "$ORIGINAL_MANIFEST" ||
                ! rm -- "$ORIGINAL_MANIFEST"; then
                echo "Reference manifest preserved." >&2
                exit 1
            fi
        fi
        if ! rmdir -- "$ORIGINAL_TRANSACTION"; then
            echo "Preserved reference transaction: $ORIGINAL_TRANSACTION" >&2
            rc=1
        fi
    fi
    exit "$rc"
}

ORIGINAL_TRANSACTION="$(create_transaction_directory)" || exit 1
ORIGINAL_MANIFEST="$ORIGINAL_TRANSACTION/manifest"
trap cleanup_reference EXIT
write_manifest "$ORIGINAL_TRANSACTION" || exit 1
check_secure_file "$ORIGINAL_MANIFEST" || exit 1
ORIGINAL_CHECKSUM="$(sha256sum -- "$ORIGINAL_MANIFEST")" || exit 1
ORIGINAL_METADATA="$(stat -c "%d:%i:%a:%u:%g:%h:%y:%z" \
    -- "$ORIGINAL_MANIFEST")" || exit 1

START_TIME=$SECONDS

run_test "ATOMIC PUBLICATION FAILURE" \
    test_publication_failure

run_test "CONCURRENT PUBLICATION" \
    test_concurrent_publication

run_test "UNSAFE TEMPORARY PERMISSIONS" \
    test_unsafe_temporary_permissions

run_test "HARDLINK REMOVAL FAILURE" \
    test_hardlink_removal_failure

run_test "EXISTING MANIFEST SYMLINK" \
    test_existing_manifest_symlink

run_test "EXISTING MANIFEST DIRECTORY" \
    test_existing_manifest_directory

run_test "SUCCESSFUL INTEGRATION" \
    test_successful_integration

run_test "ORIGINAL MANIFEST INTEGRITY" \
    test_original_manifest_integrity

echo
echo "============================================"
echo " TEST SUMMARY"
echo "============================================"

printf "Passed:   %d\n" "$PASSED"
printf "Failed:   %d\n" "$FAILED"
printf "Total:    %d\n" "$((PASSED + FAILED))"
printf "Duration: %d seconds\n" "$((SECONDS - START_TIME))"

if (( FAILED != 0 )); then
    echo "STATUS: DIAGNOSTICS FAILED"
    exit 1
fi

echo "STATUS: ALL MANIFEST TESTS PASSED"
echo "All systems operational. Ready for warp."


exit 0
