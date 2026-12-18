#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

set -Eeuo pipefail

export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077

# shellcheck source=installer_common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../installer_common.sh"

expect() {
    local description="$1"
    shift

    if ! _check_service_enablement_consistency "$@"; then
        echo "FAIL: $description"
        exit 1
    fi

    echo "PASS: $description"
}

reject() {
    local description="$1"
    shift

    if _check_service_enablement_consistency "$@" \
        >/dev/null 2>&1; then
        echo "FAIL: $description"
        exit 1
    fi

    echo "PASS: $description"
}

# Supported states.
expect 'enabled installation' \
    loaded enabled enabled

expect 'disabled installation' \
    loaded disabled disabled

expect 'fresh installation' \
    not-found '' disabled

# Inconsistent states.
reject 'missing enablement link' \
    loaded enabled disabled

reject 'unexpected enablement link' \
    loaded disabled enabled

reject 'missing unit with enablement link' \
    not-found '' enabled

reject 'missing unit with enabled state' \
    not-found enabled disabled

reject 'missing unit with disabled state' \
    not-found disabled disabled

reject 'loaded unit without enablement state' \
    loaded '' disabled

# Unsupported systemd states.
reject 'masked unit' \
    loaded masked disabled

reject 'runtime enablement' \
    loaded enabled-runtime enabled

reject 'static unit' \
    loaded static disabled

reject 'linked unit' \
    loaded linked disabled

reject 'unsupported load state' \
    error disabled disabled

# Invalid filesystem states.
reject 'unknown filesystem state' \
    loaded enabled unknown

reject 'empty filesystem state' \
    loaded disabled ''

reject 'all states empty' \
    '' '' ''

# Reject ambiguous field separators.
reject 'embedded separator in load state' \
    'loaded:enabled' '' enabled

echo "All service consistency tests passed."
