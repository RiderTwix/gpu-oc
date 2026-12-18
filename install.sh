#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

# System-wide installer for gpu-oc.
# Starfleet regulations prohibit blind installations.

set -Eeuo pipefail

export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
umask 022

# Starfleet-approved installation coordinates.
readonly APP_NAME="gpu-oc"
readonly INSTALL_DIR="/usr/local/lib/gpu-oc"
readonly BIN_PATH="/usr/local/bin/gpu-oc"
readonly CONFIG_PATH="/etc/gpu-oc.conf"
readonly SERVICE_PATH="/etc/systemd/system/gpu-oc.service"
readonly BACKUP_DIR="/var/backups/gpu-oc"

SOURCE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
readonly SOURCE_DIR

readonly MODULES=(
    gpu_oc.py
    nvml.py
    validation.py
    log_config.py
    gpu_lock.py
    gpu_config.py
    wait_for_gpu.py
)

DRY_RUN=false
SERVICE_MODE="preserve"

info() {
    printf '[INFO] [%s] %s\n' "$APP_NAME" "$*"
}

warn() {
    printf '[WARNING] %s\n' "$*" >&2
}

die() {
    printf '[ERROR] %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'HELP'
gpu-oc system installer

Usage:
    sudo ./install.sh [OPTIONS]

Options:
    --help              Show this help message.
    --dry-run           Preview installation without changes.
    --enable-service    Enable automatic startup.
    --disable-service   Disable automatic startup.

Existing configuration files are preserved.
GPU clock offsets are not modified during installation.
HELP
}

# Parse arguments before checking privileges so that help
# remains available to unprivileged users.
parse_arguments() {
    while (( $# > 0 )); do
        case "$1" in
            --help|-h)
                usage
                exit 0
                ;;
            --dry-run)
                DRY_RUN=true
                ;;
            --enable-service)
                [[ "$SERVICE_MODE" != "disable" ]] ||
                    die "Conflicting service options."
                SERVICE_MODE="enable"
                ;;
            --disable-service)
                [[ "$SERVICE_MODE" != "enable" ]] ||
                    die "Conflicting service options."
                SERVICE_MODE="disable"
                ;;
            *)
                die "Unknown option: $1"
                ;;
        esac
        shift
    done
}

# Check the prerequisites before engaging the warp drive.
check_requirements() {
    [[ "$(uname -s)" == "Linux" ]] ||
        die "Linux is required."

    (( BASH_VERSINFO[0] >= 4 )) ||
        die "Bash 4 or newer is required."

    if [[ "$DRY_RUN" == false ]]; then
        (( EUID == 0 )) ||
            die "Installation requires root privileges. Please use sudo."
    fi

    local command_name

        for command_name in install systemctl systemd-analyze \
            stat mktemp cp mv rm flock cmp; do

        command -v "$command_name" >/dev/null 2>&1 ||
            die "Required command not found: $command_name"
    done

    [[ -x /usr/bin/python3 ]] ||
        die "Python 3 is required."

    /usr/bin/python3 -E -s -c \
        'import sys; assert sys.version_info >= (3, 10)' ||
        die "Python 3.10 or newer is required."

    # NVML is needed at runtime, but not during installation.
    if ! /usr/bin/python3 -E -s -c \
        'import ctypes; ctypes.CDLL("libnvidia-ml.so.1")' \
        >/dev/null 2>&1; then

        warn "NVIDIA NVML library is currently unavailable."
        warn "The NVIDIA driver is required to use gpu-oc."
    fi

    info "System requirements satisfied."
}

# Check that the source tree contains every required file.
check_source_files() {
    local file

    for file in "${MODULES[@]}" gpu-oc.service; do
        [[ -f "$SOURCE_DIR/$file" ]] ||
            die "Missing source file: $file"

        [[ ! -L "$SOURCE_DIR/$file" ]] ||
            die "Symbolic source links are not supported: $file"

        [[ -r "$SOURCE_DIR/$file" ]] ||
            die "Source file is not readable: $file"
    done

    info "All required source files are available."
}

# Display the intended changes without touching the system.
show_plan() {
    local module

    printf '\nInstallation plan:\n\n'

    printf 'Source directory:  %s\n' "$SOURCE_DIR"
    printf 'Install directory: %s\n' "$INSTALL_DIR"
    printf 'Launcher:          %s\n' "$BIN_PATH"
    printf 'Configuration:     %s\n' "$CONFIG_PATH"
    printf 'Systemd unit:      %s\n' "$SERVICE_PATH"
    printf 'Backup directory:  %s\n' "$BACKUP_DIR"
    printf 'Service mode:      %s\n' "$SERVICE_MODE"

    printf '\nPython modules:\n'

    for module in "${MODULES[@]}"; do
        printf '  %s\n' "$module"
    done

    printf '\n'

    if [[ -e "$BIN_PATH" || -e "$INSTALL_DIR" ||
          -e "$SERVICE_PATH" ]]; then
        info "Existing installation detected."
    else
        info "New installation detected."
    fi

    info "Existing configuration will be preserved."
    info "GPU clock offsets will not be modified."
}

main() {
    parse_arguments "$@"
    check_requirements
    check_source_files
    show_plan

    if [[ "$DRY_RUN" == true ]]; then
        info "Dry run completed. No changes were made."
        exit 0
    fi

    # Installation remains disabled until backup and rollback
    # mechanisms have been implemented and tested.
    # The warp core is not cleared for departure just yet.
    die "Installation backend is not implemented yet."
}

main "$@"
