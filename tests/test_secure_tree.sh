#!/bin/bash

# GPU-OC Secure Directory Tree Test Suite
# Starfleet Engineering - Security Diagnostics

set -Euo pipefail

export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
export LC_ALL=C

umask 077

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=installer_common.sh
source "$PROJECT_DIR/installer_common.sh"

PASSED=0
FAILED=0

if (( EUID != 0 )); then
    echo "ERROR: Run this test suite with sudo."
    exit 1
fi

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

cleanup_fixture() {
    local rc=$?

    if [[ "${FIXTURE:-}" =~ ^/var/backups/gpu-oc/gpu-oc-tree-test\.[a-zA-Z0-9]{10}$ ]]; then
        if ! command rm -rf --one-file-system -- "$FIXTURE"; then
            echo "ERROR: Fixture cleanup failed." >&2
            rc=1
        fi
    else
        echo "ERROR: Invalid fixture path." >&2
        rc=1
    fi

    exit "$rc"
}

create_fixture() {
    FIXTURE="$(mktemp -d /var/backups/gpu-oc/gpu-oc-tree-test.XXXXXXXXXX)" ||
        fail "Unable to create fixture."

    trap cleanup_fixture EXIT

    TREE="$FIXTURE/tree"

    mkdir -m 0700 -- "$TREE" ||
        fail "Unable to create test tree."
}

expect_success() {
    check_secure_tree "$1" ||
        fail "Secure tree was rejected."
}

expect_failure() {
    local path="$1"
    local expected="$2"
    local result

    if result="$(check_secure_tree "$path" 2>&1)"; then
        fail "Unsafe tree was accepted."
    fi

    printf '%s\n' "$result"

    [[ "$result" == *"$expected"* ]] ||
        fail "Unexpected error message."
}

test_case() {
    local number="$1"

    create_fixture

    case "$number" in
        1)
            mkdir -p -- "$TREE/level1/level2"
            touch -- "$TREE/module.py"
            touch -- "$TREE/level1/level2/module.py"
            expect_success "$TREE"
            ;;

        2)
            expect_success "$TREE"
            ;;

        3)
            expect_failure "$TREE/missing" \
                "Not a directory"
            ;;

        4)
            expect_failure "" \
                "Invalid directory tree path"

            expect_failure "relative/path" \
                "Invalid directory tree path"
            ;;

        5)
            mkdir -- "$TREE/unsafe"
            chmod 0777 -- "$TREE/unsafe"

            expect_failure "$TREE" \
                "Unsafe directory permissions"
            ;;

        6)
            touch -- "$TREE/unsafe.py"
            chmod 0666 -- "$TREE/unsafe.py"

            expect_failure "$TREE" \
                "Unsafe file permissions"
            ;;

        7)
            touch -- "$TREE/foreign.py"
            chown 65534:65534 -- "$TREE/foreign.py"

            expect_failure "$TREE" \
                "File not owned by root"
            ;;

        8)
            touch -- "$FIXTURE/target"
            ln -s -- "$FIXTURE/target" "$TREE/link"

            expect_failure "$TREE" \
                "Symbolic link rejected"
            ;;

        9)
            mkdir -- "$FIXTURE/target"
            ln -s -- "$FIXTURE/target" "$TREE/link"

            expect_failure "$TREE" \
                "Symbolic link rejected"
            ;;

        10)
            ln -s -- "$FIXTURE/nonexistent" "$TREE/link"

            expect_failure "$TREE" \
                "Symbolic link rejected"
            ;;

        11)
            touch -- "$TREE/original"
            ln -- "$TREE/original" "$TREE/hardlink"

            expect_failure "$TREE" \
                "Hard-linked file rejected"
            ;;

        12)
            mkfifo -- "$TREE/pipe"

            expect_failure "$TREE" \
                "Unsupported filesystem object"
            ;;

        13)
            python3 - "$TREE/socket" <<'PYTHON'
import socket
import sys

with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
    sock.bind(sys.argv[1])
PYTHON

            expect_failure "$TREE" \
                "Unsupported filesystem object"
            ;;

        14)
            touch -- "$TREE/file with spaces"
            touch -- "$TREE/"$'file\twith\ttabs'
            touch -- "$TREE/"$'file\nwith\nnewlines'
            touch -- "$TREE/-leading-dash"
            touch -- "$TREE/file[*]?"

            expect_success "$TREE"
            ;;

        15)
            find() {
                echo "[TEST] Simulated find failure." >&2
                return 1
            }

            expect_failure "$TREE" \
                "Directory tree traversal failed"

            unset -f find
            ;;

        16)
            touch -- "$TREE/module.py"

            find() {
                printf '%s\0' "$TREE"
                printf '%s\0' "$TREE/module.py"

                echo "[TEST] Simulated partial traversal." >&2
                return 1
            }

            expect_failure "$TREE" \
                "Directory tree traversal failed"

            unset -f find
            ;;

        17)
            expect_failure "/" "Invalid directory tree path"
            ;;

        18)
            expect_failure "$TREE/" "Invalid directory tree path"
            ;;

        19)
            expect_failure "$FIXTURE//tree" "Invalid directory tree path"
            ;;

        20)
            expect_failure "/$TREE" "Invalid directory tree path"
            ;;

        21)
            expect_failure "$FIXTURE/./tree" "Invalid directory tree path"
            ;;

        22)
            expect_failure "$TREE/." "Invalid directory tree path"
            ;;

        23)
            expect_failure "$TREE/../tree" "Invalid directory tree path"
            ;;

        24)
            expect_failure "$TREE/.." "Invalid directory tree path"
            ;;

        25)
            ln -s -- "$TREE" "$FIXTURE/link"
            expect_failure "$FIXTURE/link/" "Invalid directory tree path"
            ;;

        26)
            ln -s -- "$TREE" "$FIXTURE/link"
            expect_failure "$FIXTURE/link" "Symbolic link rejected"
            ;;

        27)
            mkdir -- "$TREE/child"
            ln -s -- "$TREE" "$FIXTURE/link"
            expect_failure "$FIXTURE/link/child" "Symbolic link rejected"
            ;;

        28)
            mkdir -- "$TREE/child"
            chmod 0777 -- "$TREE"
            expect_failure "$TREE/child" "Unsafe directory permissions"
            ;;

        29)
            mkdir -- "$TREE/child"
            chown 65534:65534 -- "$TREE"
            expect_failure "$TREE/child" "Directory not owned by root"
            ;;

        30)
            mkdir -p -- "$TREE/a/b"
            expect_success "$TREE/a/b"
            ;;

        31)
            expect_failure /tmp/nonexistent "Unsafe directory permissions"
            ;;

        32)
            mkdir -- "$FIXTURE/source"
            unshare --mount --propagation private /bin/bash -c '
                set -Eeuo pipefail
                source "$1"
                mount --bind "$2/source" "$3"
                if output=$(check_secure_tree "$3" 2>&1); then exit 1; fi; printf "%s\n" "$output"; [[ "$output" == *"Mountpoint rejected:"* ]]
            ' bash "$PROJECT_DIR/installer_common.sh" "$FIXTURE" "$TREE"
            ;;

        33)
            mkdir -- "$FIXTURE/source"
            unshare --mount --propagation private /bin/bash -c '
                set -Eeuo pipefail
                source "$1"
                mkdir "$3/mounted"; mount --bind "$2/source" "$3/mounted"
                if output=$(check_secure_tree "$3" 2>&1); then exit 1; fi; printf "%s\n" "$output"; [[ "$output" == *"Mountpoint rejected:"* ]]
            ' bash "$PROJECT_DIR/installer_common.sh" "$FIXTURE" "$TREE"
            ;;

        34)
            mkdir -- "$FIXTURE/source"
            unshare --mount --propagation private /bin/bash -c '
                set -Eeuo pipefail
                source "$1"
                touch "$2/source/file" "$3/file"; mount --bind "$2/source/file" "$3/file"
                if output=$(check_secure_tree "$3" 2>&1); then exit 1; fi; printf "%s\n" "$output"; [[ "$output" == *"Mountpoint rejected:"* ]]
            ' bash "$PROJECT_DIR/installer_common.sh" "$FIXTURE" "$TREE"
            ;;

        35)
            mkdir -- "$FIXTURE/source"
            unshare --mount --propagation private /bin/bash -c '
                set -Eeuo pipefail
                source "$1"
                mkdir "$3/mounted"; mount -t tmpfs -o size=1m tmpfs "$3/mounted"
                if output=$(check_secure_tree "$3" 2>&1); then exit 1; fi; printf "%s\n" "$output"; [[ "$output" == *"Mountpoint rejected:"* ]]
            ' bash "$PROJECT_DIR/installer_common.sh" "$FIXTURE" "$TREE"
            ;;

        36)
            mkdir -- "$FIXTURE/source"
            unshare --mount --propagation private /bin/bash -c '
                set -Eeuo pipefail
                source "$1"
                mkdir "$3/with space"; mount --bind "$2/source" "$3/with space"
                if output=$(check_secure_tree "$3" 2>&1); then exit 1; fi; printf "%s\n" "$output"; [[ "$output" == *"Mountpoint rejected:"* ]]
            ' bash "$PROJECT_DIR/installer_common.sh" "$FIXTURE" "$TREE"
            ;;

        37)
            mkdir -- "$FIXTURE/source"
            unshare --mount --propagation private /bin/bash -c '
                set -Eeuo pipefail
                source "$1"
                mkdir "$2/tree-other"; mount --bind "$2/source" "$2/tree-other"
                check_secure_tree "$3"
            ' bash "$PROJECT_DIR/installer_common.sh" "$FIXTURE" "$TREE"
            ;;

        *)
            fail "Unknown test case."
            ;;
    esac
}

run_test() {
    local number="$1"
    local name="$2"
    local rc

    printf '\n===== TEST %02d: %s =====\n' \
        "$number" "$name"

    set +e
    (
        set -Eeuo pipefail
        test_case "$number"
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

echo "============================================"
echo " GPU-OC SECURE TREE TEST SUITE"
echo " Starfleet Security Diagnostics"
echo "============================================"

acquire_installation_lock
prepare_backup_directory

START_TIME=$SECONDS

run_test 1  "SECURE NESTED TREE"
run_test 2  "EMPTY DIRECTORY"
run_test 3  "MISSING ROOT DIRECTORY"
run_test 4  "INVALID PATHS"
run_test 5  "UNSAFE DIRECTORY PERMISSIONS"
run_test 6  "UNSAFE FILE PERMISSIONS"
run_test 7  "FOREIGN FILE OWNER"
run_test 8  "SYMBOLIC FILE LINK"
run_test 9  "SYMBOLIC DIRECTORY LINK"
run_test 10 "DANGLING SYMBOLIC LINK"
run_test 11 "HARD-LINKED FILE"
run_test 12 "FIFO"
run_test 13 "UNIX SOCKET"
run_test 14 "UNUSUAL FILENAMES"
run_test 15 "FIND FAILURE"
run_test 16 "PARTIAL TRAVERSAL FAILURE"
run_test 17 "ROOT PATH"
run_test 18 "TRAILING SLASH"
run_test 19 "DOUBLE SLASH"
run_test 20 "LEADING DOUBLE SLASH"
run_test 21 "EMBEDDED DOT"
run_test 22 "TRAILING DOT"
run_test 23 "EMBEDDED DOTDOT"
run_test 24 "TRAILING DOTDOT"
run_test 25 "SYMLINK WITH SLASH"
run_test 26 "ROOT SYMLINK"
run_test 27 "ANCESTOR SYMLINK"
run_test 28 "WRITABLE ANCESTOR"
run_test 29 "FOREIGN ANCESTOR"
run_test 30 "SECURE ANCESTORS"
run_test 31 "TMP ANCESTOR"
run_test 32 "ROOT BIND MOUNT"
run_test 33 "NESTED BIND MOUNT"
run_test 34 "FILE BIND MOUNT"
run_test 35 "TMPFS MOUNT"
run_test 36 "ESCAPED MOUNT PATH"
run_test 37 "SIBLING MOUNT"

echo
echo "============================================"
echo " TEST SUMMARY"
echo "============================================"

printf 'Passed:   %d\n' "$PASSED"
printf 'Failed:   %d\n' "$FAILED"
printf 'Total:    %d\n' "$((PASSED + FAILED))"
printf 'Duration: %d seconds\n' "$((SECONDS - START_TIME))"

if (( FAILED != 0 )); then
    echo "STATUS: DIAGNOSTICS FAILED"
    exit 1
fi

echo "STATUS: ALL SECURE TREE TESTS PASSED"
echo "All decks secure. Shields at maximum."

exit 0
