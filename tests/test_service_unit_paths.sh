#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

set -Eeuo pipefail

export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077

# shellcheck source=installer_common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../installer_common.sh"

expect() {
    local input="$1"
    local expected="$2"
    local description="$3"
    local actual

    if ! actual="$(_parse_service_unit_paths "$input")"; then
        echo "FAIL: $description (parser rejected input)"
        exit 1
    fi

    if [[ "$actual" != "$expected" ]]; then
        echo "FAIL: $description (unexpected output)"
        printf 'Expected:\n%s\n' "$expected"
        printf 'Actual:\n%s\n' "$actual"
        exit 1
    fi

    echo "PASS: $description"
}

reject() {
    local input="$1"
    local description="$2"

    if _parse_service_unit_paths "$input" >/dev/null 2>&1; then
        echo "FAIL: $description"
        exit 1
    fi

    echo "PASS: $description"
}

# Valid inputs.
expect '/etc/systemd/system' \
    '/etc/systemd/system' \
    'single canonical path'

expect '/run/systemd/system /etc/systemd/system /usr/lib/systemd/system' \
    $'/run/systemd/system\n/etc/systemd/system\n/usr/lib/systemd/system' \
    'multiple paths preserve order'

expect '  /etc/systemd/system   /run/systemd/system  ' \
    $'/etc/systemd/system\n/run/systemd/system' \
    'multiple separating spaces'

# Invalid inputs.
reject '' 'empty input'
reject '   ' 'whitespace-only input'

reject '/run/systemd/system /usr/lib/systemd/system' \
    'missing canonical path'

reject '/etc/systemd/system relative/path' \
    'relative path'

reject $'/etc/systemd/system\n/run/systemd/system' \
    'embedded newline'

reject '/etc/systemd/system /run/systemd/\x20test' \
    'escaped path'

reject '/etc/systemd/system invalid' \
    'invalid trailing token'
# Reject duplicate search paths.
reject '/etc/systemd/system /etc/systemd/system' \
    'duplicate canonical path'

reject '/etc/systemd/system /run/systemd/system /run/systemd/system' \
    'duplicate noncanonical path'

# Reject non-normalized paths.
reject '/etc/systemd/system /run/../etc/systemd/system' \
    'parent directory component'

reject '/etc/systemd/system /run/./systemd/system' \
    'current directory component'

reject '/etc/systemd/system /run//systemd/system' \
    'repeated slash'

reject '/etc/systemd/system /run/systemd/system/' \
    'trailing slash'

# Reject control characters.
reject $'/etc/systemd/system /run/systemd/\t system' \
    'embedded tab'

reject $'/etc/systemd/system /run/systemd/system\r' \
    'embedded carriage return'

reject $'/etc/systemd/system /run/systemd/\x1btest' \
    'embedded escape character'

# Reject the filesystem root.
reject '/etc/systemd/system /' \
    'filesystem root'
echo "All baseline UnitPath parser tests passed."
