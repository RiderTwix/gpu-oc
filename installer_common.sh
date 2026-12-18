#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

# Shared security routines for installation and removal.
#
# All Starfleet vessels follow the same safety protocols.
# Duplicating security code is an invitation to the Borg.

# Report a security violation without modifying the affected path.
security_error() {
    printf '[SECURITY ERROR] %s\n' "$*" >&2
    return 1
}

# Verify that a directory is owned by root and cannot be
# modified by unprivileged users.
check_secure_directory() {
    local path="$1"
    local owner mode

    [[ ! -L "$path" ]] ||
        { security_error "Symbolic link rejected: $path"; return 1; }

    [[ -d "$path" ]] ||
        { security_error "Not a directory: $path"; return 1; }

    owner="$(stat -c '%u' -- "$path")" || return 1
    mode="$(stat -c '%a' -- "$path")" || return 1

    [[ "$owner" == "0" ]] ||
        { security_error "Directory not owned by root: $path"; return 1; }

    # Reject group and world write permissions.
    if (( (8#$mode & 0022) != 0 )); then
        security_error "Unsafe directory permissions: $path"
        return 1
    fi
}

# Verify a regular system file before replacing or removing it.
check_secure_file() {
    local path="$1"
    local owner mode links

    [[ ! -L "$path" ]] ||
        { security_error "Symbolic link rejected: $path"; return 1; }

    [[ -f "$path" ]] ||
        { security_error "Not a regular file: $path"; return 1; }

    owner="$(stat -c '%u' -- "$path")" || return 1
    mode="$(stat -c '%a' -- "$path")" || return 1
    links="$(stat -c '%h' -- "$path")" || return 1

    [[ "$owner" == "0" ]] ||
        { security_error "File not owned by root: $path"; return 1; }

    [[ "$links" == "1" ]] ||
        { security_error "Hard-linked file rejected: $path"; return 1; }

    if (( (8#$mode & 0022) != 0 )); then
        security_error "Unsafe file permissions: $path"
        return 1
    fi
}

# Missing destination files are permitted during a fresh
# installation. Dangling symbolic links are not.
check_optional_file() {
    local path="$1"

    if [[ -e "$path" || -L "$path" ]]; then
        check_secure_file "$path" || return 1
    fi
}

check_optional_directory() {
    local path="$1"

    if [[ -e "$path" || -L "$path" ]]; then
        check_secure_directory "$path" || return 1
    fi
}

# Verify parent directories before examining their children.
# Trust is good. Verification is better.
# Resistance to input validation is futile.
check_destination_paths() {
    local path

    for path in \
        / \
        /usr \
        /usr/local \
        /usr/local/bin \
        /usr/local/lib \
        /etc \
        /etc/systemd \
        /etc/systemd/system \
        /var \
        /var/backups \
        /var/lib \
        /run
    do
        check_secure_directory "$path" || return 1
    done

    for path in \
        /usr/local/lib/gpu-oc \
        /var/backups/gpu-oc \
        /var/lib/gpu-oc \
        /run/gpu-oc \
        /run/gpu-oc-installer
    do
        check_optional_directory "$path" || return 1
    done

    for path in \
        /usr/local/bin/gpu-oc \
        /etc/gpu-oc.conf \
        /etc/systemd/system/gpu-oc.service
    do
        check_optional_file "$path" || return 1
    done

    printf '[INFO] Destination path security checks passed.\n'
}

# Serialize installation and removal operations.
# Only one captain may initiate the self-destruct sequence.
acquire_installation_lock() {
    local lock_dir="/run/gpu-oc-installer"
    local lock_file="$lock_dir/installer.lock"

    if (( EUID != 0 )); then
        security_error "Installation locking requires root privileges."
        return 1
    fi

    check_secure_directory /run || return 1

    if [[ ! -e "$lock_dir" && ! -L "$lock_dir" ]]; then
        mkdir -m 0700 -- "$lock_dir" || return 1
    fi

    check_secure_directory "$lock_dir" || return 1

    if [[ "$(stat -c '%a' -- "$lock_dir")" != "700" ]]; then
        security_error "Unexpected lock directory permissions."
        return 1
    fi

    check_optional_file "$lock_file" || return 1

    # Create the lock file with restrictive permissions.
    # Never truncate or unlink an existing lock inode.
    (
        umask 077
        : >> "$lock_file"
    ) || return 1

    check_secure_file "$lock_file" || return 1

    if [[ "$(stat -c '%a' -- "$lock_file")" != "600" ]]; then
        security_error "Unexpected lock file permissions."
        return 1
    fi

    # Keep the descriptor open for the lifetime of the installer.
    exec 9>>"$lock_file" || return 1

    if ! flock -x -w 10 9; then
        exec 9>&-
        security_error "Another installation or removal is in progress."
        return 1
    fi

    printf '[INFO] Installation lock acquired.\n'
}

# Prepare the protected backup root directory.
# Classified Starfleet data requires restricted access.
prepare_backup_directory() {
    local backup_dir="/var/backups/gpu-oc"
    local path

    if (( EUID != 0 )); then
        security_error "Backup preparation requires root privileges."
        return 1
    fi

    for path in / /var /var/backups; do
        check_secure_directory "$path" || return 1
    done

    if [[ ! -e "$backup_dir" && ! -L "$backup_dir" ]]; then
        mkdir -m 0700 -- "$backup_dir" || return 1
    fi

    check_secure_directory "$backup_dir" || return 1

    if [[ "$(stat -c '%a:%u:%g' -- "$backup_dir")" != "700:0:0" ]]; then
        security_error "Unexpected backup directory ownership or permissions."
        return 1
    fi
}

# Create a unique directory for an installation transaction.
# Every warp jump needs a safe return coordinate.
create_transaction_directory() {
    local backup_dir="/var/backups/gpu-oc"
    local transaction_dir

    prepare_backup_directory || return 1

    transaction_dir="$(
        umask 077
        mktemp -d -- "$backup_dir/transaction.XXXXXXXXXX"
    )" || return 1

    check_secure_directory "$transaction_dir" || return 1

    if [[ "$(stat -c '%a:%u:%g' -- "$transaction_dir")" != "700:0:0" ]]; then
        security_error "Unexpected transaction directory ownership or permissions."
        return 1
    fi

    printf '%s\n' "$transaction_dir"
}

# Validate and parse the systemd manager's unit search paths.
_parse_service_unit_paths() {
    local LC_ALL=C
    local unit_paths="$1"
    local path
    local -a search_paths=()
    local -A seen_paths=()
    local canonical_path_found=false

    # Reject empty input and control characters.
    if [[ -z "$unit_paths" ||
          "$unit_paths" =~ [[:cntrl:]] ]]; then
        security_error "Invalid systemd manager unit path list."
        return 1
    fi

    IFS=' ' read -r -a search_paths <<< "$unit_paths"

    for path in "${search_paths[@]}"; do

        # Require absolute, unescaped paths.
        if [[ "$path" != /* || "$path" == *\\* ]]; then
            security_error "Unsupported systemd unit path: $path"
            return 1
        fi

        # Reject the filesystem root and non-normalized paths.
        if [[ "$path" == / ||
              "$path" == */ ||
              "$path" == *//* ||
              "$path/" == */./* ||
              "$path/" == */../* ]]; then
            security_error "Non-normalized systemd unit path: $path"
            return 1
        fi

        # Reject duplicate search paths.
        if [[ "${seen_paths[$path]:-}" == 1 ]]; then
            security_error "Duplicate systemd unit path: $path"
            return 1
        fi

        seen_paths["$path"]=1

        if [[ "$path" == /etc/systemd/system ]]; then
            canonical_path_found=true
        fi
    done

    if [[ "$canonical_path_found" != true ]]; then
        security_error "Canonical systemd unit path is missing."
        return 1
    fi

    printf '%s\n' "${search_paths[@]}"
}

# Inspect the supported enablement layout without changing systemd.
check_service_enablement_links() {
    local unit_paths parsed_paths
    local -a search_paths=()

    if ! unit_paths="$(systemctl --system --no-pager \
        show --property=UnitPath --value)"; then
        security_error "Unable to determine systemd manager unit paths."
        return 1
    fi

    parsed_paths="$(_parse_service_unit_paths "$unit_paths")" ||
        return 1

    mapfile -t search_paths <<< "$parsed_paths"

    _check_service_enablement_links \
        /etc/systemd/system/gpu-oc.service \
        "${search_paths[@]}"
}

_check_service_enablement_links() {
    local unit_path="$1" root link target listing
    local expected="${unit_path%/*}/multi-user.target.wants/gpu-oc.service"
    local state=disabled
    local scan_failed
    local normalized_target resolved_target
    shift

    for root in "$@"; do
        [[ -e "$root" || -L "$root" ]] || continue
        check_secure_directory "$root" || return 1
        # Reject competing unit files and unsupported filesystem objects.
        local candidate
        candidate="$root/gpu-oc.service"

        if [[ -e "$candidate" || -L "$candidate" ]]; then
            if [[ "$candidate" != "$unit_path" ]]; then
                security_error "Competing systemd unit: $candidate"
                return 1
            fi

            if [[ ! -f "$candidate" || -L "$candidate" ]]; then
                security_error "Unsupported systemd unit type: $candidate"
                return 1
            fi

            check_secure_file "$candidate" || return 1
        fi

        # NUL-delimited paths preserve whitespace and newlines.
        # Use an explicit temporary file location independent of TMPDIR.
        listing="$(mktemp -- /tmp/gpu-oc-service-links.XXXXXXXXXX)" ||
            {
                security_error "Unable to create temporary link listing."
                return 1
            }
        if ! find -P "$root" -type l -print0 > "$listing"; then
            rm -f -- "$listing"
            security_error "Unable to inspect systemd links: $root"
            return 1
        fi

        scan_failed=false

        while IFS= read -r -d '' link; do
            if ! target="$(readlink -- "$link" && printf '.')"; then
                scan_failed=true
                break
            fi
            target="${target%.}"
            target="${target%$'\n'}"
            # Resolve relative targets against the link's parent directory.
            if [[ "$target" == /* ]]; then
                normalized_target="$target"
            else
                normalized_target="${link%/*}/$target"
            fi

            # Normalize without following symbolic links.
            if ! normalized_target="$(realpath -ms -- "$normalized_target")"; then
                scan_failed=true
                break
            fi

            # Resolve intermediate symbolic links.
            if ! resolved_target="$(realpath -m -- "$link")"; then
                scan_failed=true
                break
            fi

            if [[ "${link##*/}" != gpu-oc.service &&
                  "${normalized_target##*/}" != gpu-oc.service &&
                  "${resolved_target##*/}" != gpu-oc.service ]]; then
                continue
            fi
            if [[ "$link" != "$expected" || "$target" != "$unit_path" ]] ||
               ! check_secure_directory "${link%/*}" ||
               [[ "$(stat -c '%u' -- "$link")" != 0 ]]; then
                security_error "Unsupported systemd link: $link"
                scan_failed=true
                break
            fi
            state=enabled
        done < "$listing"
        rm -f -- "$listing" || return 1
        [[ "$scan_failed" == false ]] || return 1
    done
    printf '%s\n' "$state"
}

# Verify consistency between systemd and filesystem enablement.
_check_service_enablement_consistency() {
    local load_state="$1"
    local unit_file_state="$2"
    local filesystem_state="$3"

    if [[ "$load_state" == *:* ||
          "$unit_file_state" == *:* ||
          "$filesystem_state" == *:* ]]; then
        security_error "Invalid systemd state value."
        return 1
    fi

    case "$load_state:$unit_file_state:$filesystem_state" in
        loaded:enabled:enabled|\
        loaded:disabled:disabled|\
        not-found::disabled)
            return 0
            ;;

        *)
            security_error \
                "Inconsistent or unsupported systemd enablement state."
            return 1
            ;;
    esac
}

# Capture and validate the current systemd service state.
# The ship's computer must report a consistent status.
# Capture the production systemd service state.
capture_service_state() {
    _capture_service_state /etc/systemd/system/gpu-oc.service
}

# Internal backend with an explicit unit file path.
_capture_service_state() {
    local service="gpu-oc.service"
    local service_path="$1"
    local output key value property filesystem_state

    local -A properties=()

    output="$(
        LC_ALL=C systemctl show \
            --all \
            --no-pager \
            -p LoadState \
            -p UnitFileState \
            -p ActiveState \
            -p SubState \
            -p FragmentPath \
            -p DropInPaths \
            -p NeedDaemonReload \
            "$service"
    )" || {
        security_error "Unable to query systemd service state."
        return 1
    }

    while IFS='=' read -r key value; do
        case "$key" in
            LoadState|UnitFileState|ActiveState|SubState|\
            FragmentPath|DropInPaths|NeedDaemonReload)
                if [[ -v "properties[$key]" ]]; then
                    security_error "Duplicate systemd property: $key"
                    return 1
                fi

                properties["$key"]="$value"
                ;;
            *)
                security_error "Unexpected systemd property: $key"
                return 1
                ;;
        esac
    done <<< "$output"

    # Every requested property must be present,
    # even if its value is empty.
    for property in \
        LoadState UnitFileState ActiveState SubState \
        FragmentPath DropInPaths NeedDaemonReload
    do
        if [[ ! -v "properties[$property]" ]]; then
            security_error "Missing systemd property: $property"
            return 1
        fi
    done

    if [[ -n "${properties[DropInPaths]}" ]]; then
        security_error "Systemd drop-in configurations are not supported."
        return 1
    fi

    if [[ "${properties[NeedDaemonReload]}" != "no" ]]; then
        security_error "Systemd daemon reload is required."
        return 1
    fi

    case "${properties[LoadState]}" in
        loaded)
            check_secure_file "$service_path" || return 1

            if [[ "${properties[FragmentPath]}" != "$service_path" ]]; then
                security_error "Unexpected systemd unit location."
                return 1
            fi

            case "${properties[UnitFileState]}" in
                enabled|disabled)
                    ;;
                *)
                    security_error "Unsupported systemd enablement state."
                    return 1
                    ;;
            esac

            case "${properties[ActiveState]}:${properties[SubState]}" in
                active:exited|inactive:dead)
                    ;;
                *)
                    security_error "Unsupported systemd runtime state."
                    return 1
                    ;;
            esac
            ;;

        not-found)
            if [[ -e "$service_path" || -L "$service_path" ]]; then
                security_error "Inconsistent systemd unit presence."
                return 1
            fi

            if [[ -n "${properties[FragmentPath]}" ||
                  -n "${properties[UnitFileState]}" ||
                  "${properties[ActiveState]}" != "inactive" ||
                  "${properties[SubState]}" != "dead" ]]; then
                security_error "Inconsistent missing service state."
                return 1
            fi
            ;;

        *)
            security_error "Unsupported systemd load state."
            return 1
            ;;
    esac

    # Inspect the actual systemd enablement layout.
    filesystem_state="$(check_service_enablement_links)" ||
        return 1

    # Require agreement between systemd and the filesystem.
    _check_service_enablement_consistency \
        "${properties[LoadState]}" \
        "${properties[UnitFileState]}" \
        "$filesystem_state" || return 1

    printf 'service_load_state=%s\n' \
        "${properties[LoadState]}"

    printf 'service_unit_file_state=%s\n' \
        "${properties[UnitFileState]}"

    printf 'service_active_state=%s\n' \
        "${properties[ActiveState]}"

    printf 'service_sub_state=%s\n' \
        "${properties[SubState]}"
}

# Capture the presence of existing installation components.
# Record the ship's inventory before entering warp.
capture_installation_state() {
    local install_dir="/usr/local/lib/gpu-oc"
    local launcher_path="/usr/local/bin/gpu-oc"
    local config_path="/etc/gpu-oc.conf"
    local service_path="/etc/systemd/system/gpu-oc.service"

    local install_dir_present=0
    local launcher_present=0
    local config_present=0
    local service_present=0

    if [[ -e "$install_dir" || -L "$install_dir" ]]; then
        check_secure_directory "$install_dir" || return 1
        install_dir_present=1
    fi

    if [[ -e "$launcher_path" || -L "$launcher_path" ]]; then
        check_secure_file "$launcher_path" || return 1
        launcher_present=1
    fi

    if [[ -e "$config_path" || -L "$config_path" ]]; then
        check_secure_file "$config_path" || return 1
        config_present=1
    fi

    if [[ -e "$service_path" || -L "$service_path" ]]; then
        check_secure_file "$service_path" || return 1
        service_present=1
    fi

    printf 'install_dir_present=%s\n' "$install_dir_present"
    printf 'launcher_present=%s\n' "$launcher_present"
    printf 'config_present=%s\n' "$config_present"
    printf 'service_present=%s\n' "$service_present"
}

# Assemble a consistent installation manifest.
# All departments must agree before the captain authorizes warp.
capture_manifest() {
    local installation_state
    local service_state

    installation_state="$(capture_installation_state)" || return 1
    service_state="$(capture_service_state)" || return 1

    # Verify consistency between filesystem and systemd state.
    if grep -qx 'service_present=1' <<< "$installation_state"; then
        if ! grep -qx 'service_load_state=loaded' <<< "$service_state"; then
            security_error "Inconsistent installed service state."
            return 1
        fi
    elif grep -qx 'service_present=0' <<< "$installation_state"; then
        if ! grep -qx 'service_load_state=not-found' <<< "$service_state"; then
            security_error "Inconsistent missing service state."
            return 1
        fi
    else
        security_error "Missing service presence information."
        return 1
    fi

    printf 'manifest_version=1\n'
    printf '%s\n' "$installation_state"
    printf '%s\n' "$service_state"
}

# Write the installation manifest without replacing existing data.
# The captain's log must never be overwritten.
write_manifest() {
    local transaction_dir="${1:-}"
    local backup_dir="/var/backups/gpu-oc"
    local manifest_path
    local temporary_path
    local manifest_content

    if (( EUID != 0 )); then
        security_error "Manifest creation requires root privileges."
        return 1
    fi

    # Accept only direct transaction directories.
    if [[ ! "$transaction_dir" =~ ^/var/backups/gpu-oc/transaction\.[a-zA-Z0-9]{10}$ ]]; then
        security_error "Invalid transaction directory path."
        return 1
    fi

    prepare_backup_directory || return 1

    check_secure_directory "$transaction_dir" || return 1

    if [[ "$(stat -c '%a:%u:%g' -- "$transaction_dir")" != "700:0:0" ]]; then
        security_error "Unexpected transaction directory permissions."
        return 1
    fi

    if [[ "${transaction_dir%/*}" != "$backup_dir" ]]; then
        security_error "Unexpected transaction directory location."
        return 1
    fi

    manifest_path="$transaction_dir/manifest"

    if [[ -e "$manifest_path" || -L "$manifest_path" ]]; then
        security_error "Manifest already exists."
        return 1
    fi

    manifest_content="$(capture_manifest)" || return 1

    temporary_path="$(
        umask 077
        mktemp -- "$transaction_dir/.manifest.XXXXXXXXXX"
    )" || return 1

    if ! printf '%s\n' "$manifest_content" > "$temporary_path"; then
        rm -f -- "$temporary_path"
        security_error "Unable to write manifest."
        return 1
    fi

    if ! check_secure_file "$temporary_path"; then
        rm -f -- "$temporary_path"
        return 1
    fi

    if [[ "$(stat -c '%a:%u:%g' -- "$temporary_path")" != "600:0:0" ]]; then
        rm -f -- "$temporary_path"
        security_error "Unexpected manifest permissions."
        return 1
    fi

    # Publish atomically without replacing an existing manifest.
    if ! ln -T -- "$temporary_path" "$manifest_path"; then
        rm -f -- "$temporary_path"
        security_error "Unable to publish manifest."
        return 1
    fi

    if ! rm -- "$temporary_path"; then
        security_error "Unable to remove temporary manifest name."
        return 1
    fi

    check_secure_file "$manifest_path" || return 1
}

# Validate ancestors from the root down, before following any child.
check_secure_ancestors() {
    local path="$1" parent component current=""
    local -a components
    check_secure_directory / || return 1
    parent="${path%/*}"
    [[ -n "$parent" ]] || return 0
    IFS=/ read -r -d '' -a components < <(printf '%s\0' "${parent#/}") || return 1
    for component in "${components[@]}"; do
        current="$current/$component"
        check_secure_directory "$current" || return 1
    done
}

# Reject mounts at or below the requested path, including bind mounts.
check_no_mountpoints() {
    /usr/bin/python3 -I - "$1" <<'PYTHON'
import os
import re
import sys

root = os.fsencode(sys.argv[1])
try:
    with open('/proc/self/mountinfo', 'rb') as stream:
        records = stream.readlines()
    if not records:
        raise ValueError('empty mount table')
    for record in records:
        fields = record.split()
        if len(fields) < 10 or b'-' not in fields[6:]:
            raise ValueError('invalid mount record')
        target = re.sub(rb'\\(040|011|012|134)',
                        lambda m: bytes([int(m[1], 8)]), fields[4])
        if target == root or target.startswith(root + b'/'):
            print('[SECURITY ERROR] Mountpoint rejected: ' + repr(os.fsdecode(target)), file=sys.stderr)
            sys.exit(1)
except (OSError, ValueError) as exc:
    print(f'[SECURITY ERROR] Unable to inspect mount table: {exc}', file=sys.stderr)
    sys.exit(1)
PYTHON
}

# Recursively validate an installation directory.
# Security teams must inspect every deck of the ship.
check_secure_tree() {
    local root_path="${1:-}"
    local entry
    local scan_status=0
    local scan_complete=0

    # Reject ambiguous and non-canonical path syntax.
    # Navigation coordinates must be unambiguous.
    case "$root_path" in
        ""|/|[!/]*|*/|*//*|*/./*|*/.|*/../*|*/..)
            security_error "Invalid directory tree path."
            return 1
            ;;
    esac

    check_secure_ancestors "$root_path" || return 1
    check_secure_directory "$root_path" || return 1
    check_no_mountpoints "$root_path" || return 1

    while IFS= read -r -d '' entry; do

        # An empty record marks a successful traversal.
        if [[ -z "$entry" ]]; then
            scan_complete=1
            break
        fi

        if [[ -L "$entry" ]]; then
            security_error "Symbolic link rejected: $entry"
            scan_status=1
            break

        elif [[ -d "$entry" ]]; then
            if ! check_secure_directory "$entry"; then
                scan_status=1
                break
            fi

        elif [[ -f "$entry" ]]; then
            if ! check_secure_file "$entry"; then
                scan_status=1
                break
            fi

        else
            security_error "Unsupported filesystem object: $entry"
            scan_status=1
            break
        fi

    done < <(
        if find -P "$root_path" -xdev -print0; then
            printf '\0'
        fi
    )

    if (( scan_status != 0 )); then
        return 1
    fi

    if (( scan_complete != 1 )); then
        security_error "Directory tree traversal failed."
        return 1
    fi

    return 0
}

# Read and validate a manifest without executing its contents.
# Never execute instructions received from an unknown vessel.
read_manifest() {
    local manifest_path="${1:-}"
    local manifest_dir
    local validated

    if [[ "$manifest_path" != /*/manifest ]]; then
        security_error "Invalid manifest path."
        return 1
    fi

    manifest_dir="${manifest_path%/*}"

    check_secure_tree "$manifest_dir" || return 1
    check_secure_file "$manifest_path" || return 1

    if [[ "$(stat -c '%a:%u:%g' -- "$manifest_path")" != "600:0:0" ]]; then
        security_error "Unexpected manifest permissions."
        return 1
    fi

    validated="$(
        /usr/bin/python3 -I - "$manifest_path" <<'PYTHON'
import os
import stat
import sys


def reject(message):
    print(f"[SECURITY ERROR] {message}", file=sys.stderr)
    raise SystemExit(1)


expected_keys = (
    "manifest_version",
    "install_dir_present",
    "launcher_present",
    "config_present",
    "service_present",
    "service_load_state",
    "service_unit_file_state",
    "service_active_state",
    "service_sub_state",
)

try:
    fd = os.open(
        sys.argv[1],
        os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
    )

    with os.fdopen(fd, "rb") as stream:
        metadata = os.fstat(stream.fileno())

        if (
            not stat.S_ISREG(metadata.st_mode)
            or metadata.st_uid != 0
            or metadata.st_gid != 0
            or metadata.st_nlink != 1
            or stat.S_IMODE(metadata.st_mode) != 0o600
        ):
            reject("Unsafe manifest metadata.")

        raw = stream.read(4097)

except OSError:
    reject("Unable to read manifest.")

if not raw or len(raw) > 4096:
    reject("Invalid manifest size.")

try:
    content = raw.decode("ascii")
except UnicodeDecodeError:
    reject("Invalid manifest encoding.")

if not content.endswith("\n"):
    reject("Incomplete manifest.")

if any(ord(char) < 32 and char != "\n" for char in content):
    reject("Invalid manifest control character.")

values = {}

for line in content[:-1].split("\n"):
    key, separator, value = line.partition("=")

    if not separator or key not in expected_keys:
        reject("Unknown or malformed manifest entry.")

    if key in values:
        reject(f"Duplicate manifest key: {key}")

    values[key] = value

if set(values) != set(expected_keys):
    reject("Missing manifest entries.")

if values["manifest_version"] != "1":
    reject("Unsupported manifest version.")

for key in expected_keys[1:5]:
    if values[key] not in ("0", "1"):
        reject(f"Invalid manifest value: {key}")

service_state = (
    values["service_present"],
    values["service_load_state"],
    values["service_unit_file_state"],
    values["service_active_state"],
    values["service_sub_state"],
)

allowed_states = {
    ("0", "not-found", "", "inactive", "dead"),
    ("1", "loaded", "enabled", "active", "exited"),
    ("1", "loaded", "enabled", "inactive", "dead"),
    ("1", "loaded", "disabled", "active", "exited"),
    ("1", "loaded", "disabled", "inactive", "dead"),
}

if service_state not in allowed_states:
    reject("Inconsistent manifest service state.")

for key in expected_keys:
    print(f"{key}={values[key]}")
PYTHON
    )" || return 1

    printf '%s\n' "$validated"
}

# Production paths are fixed; the internal backend also accepts test fixtures.
create_backup() {
    _backup_backend create "${1:-}" /usr/local/lib/gpu-oc \
        /usr/local/bin/gpu-oc /etc/gpu-oc.conf /etc/systemd/system/gpu-oc.service
}

verify_backup() {
    _backup_backend verify "${1:-}" /usr/local/lib/gpu-oc \
        /usr/local/bin/gpu-oc /etc/gpu-oc.conf /etc/systemd/system/gpu-oc.service
}

# Caller must hold the installation lock throughout the transaction.
_backup_backend() {
    local action="$1" transaction="$2"
    shift 2
    local -a sources=("$@") names=(gpu-oc gpu-oc-launcher gpu-oc.conf gpu-oc.service)
    local -a keys=(install_dir_present launcher_present config_present service_present)
    local -A manifest=()
    local content key value i src backup
    if (( EUID != 0 )) || [[ ! "$transaction" =~ ^/var/backups/gpu-oc/transaction\.[a-zA-Z0-9]{10}$ ]]; then
        security_error "Invalid backup transaction or privileges."
        return 1
    fi
    [[ "$action" == create || "$action" == verify ]] || return 1
    [[ ${#sources[@]} == 4 ]] || return 1
    prepare_backup_directory || return 1
    check_secure_tree "$transaction" || return 1
    [[ $(stat -c '%a:%u:%g' -- "$transaction") == 700:0:0 ]] || return 1
    content="$(read_manifest "$transaction/manifest")" || return 1
    while IFS='=' read -r key value; do
        manifest["$key"]="$value"
    done <<< "$content"
    backup="$transaction/backup"
    for i in "${!sources[@]}"; do
        src="${sources[i]}"
        case "$src" in
            ""|/|[!/]*|*/|*//*|*/./*|*/.|*/../*|*/..) return 1 ;;
        esac
        # Never copy a transaction into itself or from its descendants.
        if [[ "$src" == "$transaction" || "$src" == "$transaction/"* || "$transaction" == "$src/"* ]]; then
            security_error "Overlapping backup paths."
            return 1
        fi
        check_secure_ancestors "$src" || return 1
        if [[ ${manifest[${keys[i]}]} == 1 ]]; then
            if (( i == 0 )); then
                check_secure_tree "$src" || return 1
            else
                check_secure_file "$src" || return 1
                check_no_mountpoints "$src" || return 1
            fi
        elif [[ -e "$src" || -L "$src" ]]; then
            security_error "Source presence differs from manifest: $src"
            return 1
        fi
    done
    if [[ "$action" == create ]]; then
        # mkdir fails if any object already occupies this name.
        mkdir -m 0700 -- "$backup" || return 1
        for i in "${!sources[@]}"; do
            if [[ ${manifest[${keys[i]}]} == 1 ]]; then
                cp -aT -- "${sources[i]}" "$backup/${names[i]}" || return 1
            fi
        done
    fi
    check_secure_tree "$backup" || return 1
    [[ $(stat -c '%a:%u:%g' -- "$backup") == 700:0:0 ]] || return 1
    # Compare exact inventory, contents, ownership, modes, mtime and xattrs.
    /usr/bin/python3 -I - "$backup" "$content" "${sources[@]}" <<'PYTHON'
import os
import stat
import sys

backup, content, *sources = sys.argv[1:]
values = dict(line.split('=', 1) for line in content.splitlines())
names = ('gpu-oc', 'gpu-oc-launcher', 'gpu-oc.conf', 'gpu-oc.service')
keys = ('install_dir_present', 'launcher_present', 'config_present', 'service_present')


def compare(src, dst):
    a, b = os.lstat(src), os.lstat(dst)
    def metadata(s):
        return (s.st_mode, s.st_uid, s.st_gid, s.st_mtime_ns)
    if metadata(a) != metadata(b):
        raise ValueError(f'Metadata mismatch: {dst!r}')
    def attrs(path):
        return {k: os.getxattr(path, k, follow_symlinks=False)
                for k in os.listxattr(path, follow_symlinks=False)}
    if attrs(src) != attrs(dst):
        raise ValueError(f'Extended attributes mismatch: {dst!r}')
    if stat.S_ISDIR(a.st_mode):
        entries = set(os.listdir(src))
        if entries != set(os.listdir(dst)):
            raise ValueError(f'Directory inventory mismatch: {dst!r}')
        for entry in entries:
            compare(os.path.join(src, entry), os.path.join(dst, entry))
    elif stat.S_ISREG(a.st_mode) and a.st_nlink == b.st_nlink == 1:
        if a.st_size != b.st_size:
            raise ValueError(f'Size mismatch: {dst!r}')
        with open(src, 'rb') as left, open(dst, 'rb') as right:
            while True:
                chunk = left.read(1048576)
                if chunk != right.read(1048576):
                    raise ValueError(f'Content mismatch: {dst!r}')
                if not chunk:
                    break
    else:
        raise ValueError(f'Unsupported object: {dst!r}')

try:
    expected = {name for name, key in zip(names, keys) if values[key] == '1'}
    if set(os.listdir(backup)) != expected:
        raise ValueError('Backup inventory mismatch.')
    for src, name in zip(sources, names):
        if name in expected:
            compare(src, os.path.join(backup, name))
        elif os.path.lexists(src):
            raise ValueError(f'Unexpected source: {src!r}')
except (OSError, ValueError, RecursionError) as exc:
    print(f'[SECURITY ERROR] Backup verification failed: {exc}', file=sys.stderr)
    sys.exit(1)
PYTHON
}

# Caller holds the installation lock. Seal only a verified backup.
write_backup_integrity() {
    local transaction="${1:-}"
    verify_backup "$transaction" || return 1
    _backup_integrity write "$transaction"
}

verify_backup_integrity() {
    _backup_integrity verify "${1:-}"
}

# Internal writer is also used with verified synthetic test fixtures.
_backup_integrity() {
    local action="$1" transaction="$2" content
    if (( EUID != 0 )) || [[ ! "$transaction" =~ ^/var/backups/gpu-oc/transaction\.[a-zA-Z0-9]{10}$ ]]; then
        security_error "Invalid integrity transaction or privileges."
        return 1
    fi
    prepare_backup_directory || return 1
    check_secure_tree "$transaction" || return 1
    [[ $(stat -c '%a:%u:%g' -- "$transaction") == 700:0:0 ]] || return 1
    content=$(read_manifest "$transaction/manifest") || return 1
    check_secure_tree "$transaction/backup" || return 1
    [[ $(stat -c '%a:%u:%g' -- "$transaction/backup") == 700:0:0 ]] || return 1
    /usr/bin/python3 -I - "$action" "$transaction" "$content" <<'PYTHON'
import hashlib
import json
import os
import stat
import sys
import tempfile

action, transaction, content = sys.argv[1:]
backup = os.path.join(transaction, 'backup')
manifest = os.path.join(transaction, 'manifest')
target = os.path.join(transaction, 'integrity.json')
limit = 16 * 1024 * 1024


def secure_open(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    stream = os.fdopen(fd, 'rb')
    s = os.fstat(fd)
    if not stat.S_ISREG(s.st_mode) or s.st_uid != 0 or s.st_nlink != 1 or s.st_mode & 0o022:
        stream.close()
        raise ValueError('Unsafe file: ' + repr(path))
    return stream


def digest(stream):
    h = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1048576), b''):
        h.update(chunk)
    return h.hexdigest()


def inventory(path, relative, entries):
    s = os.lstat(path)
    if s.st_uid != 0 or s.st_mode & 0o022:
        raise ValueError('Unsafe metadata: ' + repr(path))
    record = dict(path=relative, uid=s.st_uid, gid=s.st_gid,
                  mode=stat.S_IMODE(s.st_mode), mtime_ns=s.st_mtime_ns,
                  xattrs={k: os.getxattr(path, k, follow_symlinks=False).hex()
                          for k in os.listxattr(path, follow_symlinks=False)})
    if stat.S_ISDIR(s.st_mode):
        record['type'] = 'directory'
        entries.append(record)
        for name in sorted(os.listdir(path)):
            inventory(os.path.join(path, name), os.path.join(relative, name), entries)
    elif stat.S_ISREG(s.st_mode) and s.st_nlink == 1:
        with secure_open(path) as stream:
            record.update(type='file', size=s.st_size, sha256=digest(stream))
        entries.append(record)
    else:
        raise ValueError('Unsupported object: ' + repr(path))


try:
    values = dict(line.split('=', 1) for line in content.splitlines())
    names = ('gpu-oc', 'gpu-oc-launcher', 'gpu-oc.conf', 'gpu-oc.service')
    keys = ('install_dir_present', 'launcher_present', 'config_present', 'service_present')
    expected = {name for name, key in zip(names, keys) if values[key] == '1'}
    if set(os.listdir(backup)) != expected:
        raise ValueError('Backup inventory mismatch.')
    for name in expected:
        mode = os.lstat(os.path.join(backup, name)).st_mode
        if not (stat.S_ISDIR(mode) if name == 'gpu-oc' else stat.S_ISREG(mode)):
            raise ValueError('Incorrect component type.')
    entries = []
    inventory(backup, '.', entries)
    with secure_open(manifest) as stream:
        manifest_hash = digest(stream)
    payload = (json.dumps(dict(version=1, manifest_sha256=manifest_hash, entries=entries),
                          sort_keys=True, ensure_ascii=True, separators=(',', ':')) + '\n').encode('ascii')
    if len(payload) > limit:
        raise ValueError('Integrity inventory too large.')
    if action == 'write':
        fd, temporary = tempfile.mkstemp(prefix='.integrity.', dir=transaction)
        try:
            with os.fdopen(fd, 'wb') as stream:
                os.fchown(stream.fileno(), 0, 0)
                os.fchmod(stream.fileno(), 0o600)
                stream.write(payload)
                stream.flush()
                os.fsync(stream.fileno())
            os.link(temporary, target, follow_symlinks=False)
        finally:
            os.unlink(temporary)
        fd = os.open(transaction, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)
    elif action != 'verify':
        raise ValueError('Invalid integrity action.')
    with secure_open(target) as stream:
        s = os.fstat(stream.fileno())
        if stat.S_IMODE(s.st_mode) != 0o600 or s.st_gid != 0:
            raise ValueError('Unsafe integrity file permissions.')
        if stream.read(limit + 1) != payload:
            raise ValueError('Integrity mismatch.')
except (OSError, ValueError, RecursionError) as exc:
    print(f'[SECURITY ERROR] Backup integrity failed: {exc}', file=sys.stderr)
    sys.exit(1)
PYTHON
}

# Caller holds the installation lock for the entire transaction and subsequent
# installation. Return the transaction path only after durable preparation.
prepare_backup_transaction() {
    local transaction
    transaction=$(create_transaction_directory) || return 1
    if ! _prepare_backup_transaction "$transaction"; then
        security_error "Preparation failed; retained transaction: $transaction"
        return 1
    fi
    printf '%s\n' "$transaction"
}

_prepare_backup_transaction() {
    local transaction="$1"
    write_manifest "$transaction" || return 1
    create_backup "$transaction" || return 1
    write_backup_integrity "$transaction" || return 1
    verify_backup_integrity "$transaction" || return 1
    _sync_backup_transaction "$transaction" || return 1
    _publish_prepared_state "$transaction" || return 1
}

# Synchronize files before their containing directories, then the backup root.
_sync_backup_transaction() {
    local transaction="$1"
    (( EUID == 0 )) || return 1
    [[ "$transaction" =~ ^/var/backups/gpu-oc/transaction\.[a-zA-Z0-9]{10}$ ]] || return 1
    check_secure_tree "$transaction" || return 1
    /usr/bin/python3 -I - "$transaction" <<'PYTHON'
import os
import stat
import sys

root = sys.argv[1]

def sync(path, directory=False):
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    if directory:
        flags |= os.O_DIRECTORY
    fd = os.open(path, flags)
    try:
        s = os.fstat(fd)
        if not (stat.S_ISDIR(s.st_mode) if directory else
                stat.S_ISREG(s.st_mode) and s.st_nlink == 1):
            raise ValueError('Unexpected object during sync')
        os.fsync(fd)
    finally:
        os.close(fd)

def fail(exc):
    raise exc

try:
    for directory, _, files in os.walk(root, topdown=False, onerror=fail):
        for name in files:
            sync(os.path.join(directory, name))
        sync(directory, True)
    for parent in (os.path.dirname(root), '/var/backups', '/var', '/'):
        sync(parent, True)
except (OSError, ValueError) as exc:
    sys.exit(f'[SECURITY ERROR] Backup synchronization failed: {exc}')
PYTHON
}

# Publish a complete state without replacing an existing state file.
_publish_prepared_state() {
    local transaction="$1"
    (( EUID == 0 )) || return 1
    [[ "$transaction" =~ ^/var/backups/gpu-oc/transaction\.[a-zA-Z0-9]{10}$ ]] || return 1
    check_secure_tree "$transaction" || return 1
    verify_backup_integrity "$transaction" || return 1
    /usr/bin/python3 -I - "$transaction" <<'PYTHON'
import os
import sys
import tempfile

root = sys.argv[1]
target = os.path.join(root, 'state')
try:
    fd, temporary = tempfile.mkstemp(prefix='.state.', dir=root)
    try:
        with os.fdopen(fd, 'wb') as stream:
            os.fchown(stream.fileno(), 0, 0)
            os.fchmod(stream.fileno(), 0o600)
            stream.write(b'prepared\n')
            stream.flush()
            os.fsync(stream.fileno())
        os.link(temporary, target, follow_symlinks=False)
    finally:
        os.unlink(temporary)
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)
except OSError as exc:
    sys.exit(f'[SECURITY ERROR] State publication failed: {exc}')
PYTHON
}

# Restore filesystem components only. Caller holds the installation lock
# and must ensure that no service or application is using the targets.
restore_backup() {
    _restore_backend "${1:-}" /usr/local/lib/gpu-oc /usr/local/bin/gpu-oc \
        /etc/gpu-oc.conf /etc/systemd/system/gpu-oc.service
}

_restore_backend() {
    local transaction="$1"; shift
    local -a targets=("$@")
    local i target content
    (( EUID == 0 )) || return 1
    [[ ${#targets[@]} == 4 ]] || return 1
    verify_backup_integrity "$transaction" || return 1
    content=$(read_manifest "$transaction/manifest") || return 1
    for i in "${!targets[@]}"; do
        target=${targets[i]}
        case "$target" in
            ""|/|[!/]*|*/|*//*|*/./*|*/.|*/../*|*/..) return 1 ;;
        esac
        [[ "$target" != "$transaction" && "$target" != "$transaction/"* && "$transaction" != "$target/"* ]] || return 1
        check_secure_ancestors "$target" || return 1
        if [[ -e "$target" || -L "$target" ]]; then
            if (( i == 0 )); then
                check_secure_tree "$target" || return 1
            else
                check_secure_file "$target" || return 1
                check_no_mountpoints "$target" || return 1
            fi
        fi
    done
    # Reject overlapping targets before making any changes.
    local a b
    for a in "${!targets[@]}"; do
        for b in "${!targets[@]}"; do
            (( a != b )) || continue
            [[ ${targets[a]} != "${targets[b]}" && ${targets[a]} != "${targets[b]}/"* ]] || return 1
        done
    done
    /usr/bin/python3 -I - "$transaction" "$content" "${targets[@]}" <<'PYTHON'
import os
import stat
import sys
import shutil
import subprocess
import hashlib
import json
import secrets
import re

transaction, content, *targets = sys.argv[1:]
values = dict(line.split('=', 1) for line in content.splitlines())
names = ('gpu-oc', 'gpu-oc-launcher', 'gpu-oc.conf', 'gpu-oc.service')
keys = ('install_dir_present', 'launcher_present', 'config_present', 'service_present')

def sync(path, directory=False):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK |
                 (os.O_DIRECTORY if directory else 0))
    try:
        os.fsync(fd)
    finally:
        os.close(fd)

def inventory(path):
    s = os.lstat(path)
    attrs = {k: os.getxattr(path, k, follow_symlinks=False)
             for k in os.listxattr(path, follow_symlinks=False)}
    meta = (s.st_mode, s.st_uid, s.st_gid, s.st_mtime_ns, attrs)
    if stat.S_ISDIR(s.st_mode):
        return meta, {n: inventory(os.path.join(path, n)) for n in os.listdir(path)}
    if not stat.S_ISREG(s.st_mode) or s.st_nlink != 1:
        raise ValueError('Unsafe restore object')
    digest = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            digest.update(block)
    return meta, digest.digest()

def sync_tree(path):
    if os.path.isdir(path):
        for n in os.listdir(path):
            sync_tree(os.path.join(path, n))
        sync(path, True)
    else:
        sync(path)

def remove(path):
    if os.path.isdir(path):
        shutil.rmtree(path)
    elif os.path.lexists(path):
        os.unlink(path)

def stage_path(target, name):
    return os.path.join(os.path.dirname(target),
                        '.gpu-oc-restore.' + os.path.basename(transaction) + '.' + name)

# The caller holds the installer lock. Root-level concurrent changes are unsupported.
def secure(path, directory=False):
    st = os.lstat(path)
    if st.st_uid != 0 or st.st_gid != 0 or stat.S_IMODE(st.st_mode) != (0o700 if directory else 0o600):
        raise ValueError('Unsafe recovery metadata')
    if not (stat.S_ISDIR(st.st_mode) if directory else stat.S_ISREG(st.st_mode) and st.st_nlink == 1):
        raise ValueError('Unsafe recovery object')
    return st

def no_mounts(path):
    root = os.fsencode(path)
    with open('/proc/self/mountinfo', 'rb') as f:
        for line in f:
            mount = re.sub(rb'\\(040|011|012|134)', lambda m: bytes([int(m[1], 8)]), line.split()[4])
            if mount == root or mount.startswith(root + b'/'):
                raise ValueError('Recovery mountpoint rejected')

def safe_tree(path):
    st = os.lstat(path)
    if st.st_uid != 0 or st.st_mode & 0o022:
        raise ValueError('Unsafe recovery tree')
    if stat.S_ISDIR(st.st_mode):
        for n in os.listdir(path):
            safe_tree(os.path.join(path, n))
    elif not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
        raise ValueError('Unsafe recovery tree object')

def record_path(name):
    return os.path.join(transaction, 'restore-' + name + '.json')

def read_record(name, target):
    record = record_path(name)
    secure(record)
    with open(record, 'rb') as f:
        data = json.loads(f.read(8193))
    if not isinstance(data, dict) or set(data) != {'target', 'dev', 'ino', 'token', 'phase'} or data['phase'] not in ('active', 'cleaning') or type(data['dev']) is not int or type(data['ino']) is not int or data['target'] != target or not isinstance(data['token'], str) or not re.fullmatch('[0-9a-f]{64}', data['token']):
        raise ValueError('Invalid recovery record')
    return data

def validate_stage(name, target):
    staging = stage_path(target, name)
    record = record_path(name)
    pending = record + '.pending'
    if os.path.lexists(pending):
        secure(pending)
        no_mounts(pending)
    if not os.path.lexists(record):
        if os.path.lexists(staging):
            raise ValueError('Existing staging directory requires recovery: ' + repr(staging))
        return
    data = read_record(name, target)
    if not os.path.lexists(staging):
        return
    st = secure(staging, True)
    no_mounts(staging)
    safe_tree(staging)
    if (st.st_dev, st.st_ino) != (data['dev'], data['ino']):
        raise ValueError('Recovery identity mismatch')
    marker = os.path.join(staging, 'owner')
    if data['phase'] == 'cleaning' and not os.listdir(staging):
        return
    secure(marker)
    with open(marker, 'rb') as f:
        if f.read(65) != data['token'].encode('ascii'):
            raise ValueError('Recovery token mismatch')
    if set(os.listdir(staging)) - {'owner', 'candidate'}:
        raise ValueError('Unexpected recovery contents')

def cleanup_stage(name, target):
    staging = stage_path(target, name)
    record = record_path(name)
    validate_stage(name, target)
    pending = record + '.pending'
    if os.path.lexists(pending):
        os.unlink(pending)
        sync(transaction, True)
    if os.path.lexists(staging):
        data = read_record(name, target)
        remove(os.path.join(staging, 'candidate'))
        sync(staging, True)
        if data['phase'] != 'cleaning':
            data['phase'] = 'cleaning'
            publish_record(name, data)
        marker = os.path.join(staging, 'owner')
        if os.path.lexists(marker):
            os.unlink(marker)
        sync(staging, True)
        os.rmdir(staging)
        sync(os.path.dirname(target), True)
    if os.path.lexists(record):
        sync(os.path.dirname(target), True)
        os.unlink(record)
        sync(transaction, True)

def write_new(path, payload):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, 'wb') as f:
        os.fchown(f.fileno(), 0, 0)
        f.write(payload)
        f.flush()
        os.fsync(f.fileno())

def publish_record(name, data):
    pending = record_path(name) + '.pending'
    write_new(pending, json.dumps(data).encode('ascii'))
    os.replace(pending, record_path(name))
    sync(transaction, True)

def create_stage(name, target):
    staging = stage_path(target, name)
    os.mkdir(staging, 0o700)
    os.chown(staging, 0, 0)
    st = secure(staging, True)
    token = secrets.token_hex(32)
    write_new(os.path.join(staging, 'owner'), token.encode('ascii'))
    sync(staging, True)
    sync(os.path.dirname(target), True)
    data = dict(target=target, dev=st.st_dev, ino=st.st_ino, token=token, phase='active')
    publish_record(name, data)
    return staging

try:
    for name, target in zip(names, targets):
        staging = stage_path(target, name)
        if any(staging == t or staging.startswith(t + '/') or t.startswith(staging + '/') for t in targets):
            raise ValueError('Overlapping staging path')
        validate_stage(name, target)
    for name, key, target in zip(names, keys, targets):
        parent = os.path.dirname(target)
        cleanup_stage(name, target)
        if values[key] == '0':
            remove(target)
            sync(parent, True)
            continue
        source = os.path.join(transaction, 'backup', name)
        staging = create_stage(name, target)
        candidate = os.path.join(staging, 'candidate')
        subprocess.run(['/usr/bin/cp', '-aT', '--', source, candidate], check=True)
        if inventory(source) != inventory(candidate):
            raise ValueError('Staged restore mismatch')
        sync_tree(candidate)
        sync(staging, True)
        sync(parent, True)
        if os.path.isdir(candidate) and os.path.lexists(target):
            remove(target)
        os.replace(candidate, target)
        sync(staging, True)
        sync(parent, True)
        if inventory(source) != inventory(target):
            raise ValueError('Restored component mismatch')
        cleanup_stage(name, target)
except (OSError, ValueError, TypeError, RecursionError, subprocess.SubprocessError) as exc:
    sys.exit(f'[SECURITY ERROR] Restore failed: {exc}')
PYTHON
}
