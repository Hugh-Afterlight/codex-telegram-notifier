#!/bin/sh

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/../.." && pwd)

product_name='Antigravity Telegram Notifier'
owner_value='antigravity-telegram-notifier-v0-personal'
hook_key='antigravity-telegram-notifier'
support_root="${HOME:-}/Library/Application Support/$product_name"
bin_root=$support_root/bin
state_root=$support_root/v0-personal
attempts_root=$state_root/attempts
conversations_root=$state_root/conversations
install_state_root=$state_root/install-state
owner_file=$install_state_root/owner
device_label_file=$install_state_root/device-label
helper_hash_file=$install_state_root/helper.sha256
wrapper_hash_file=$install_state_root/wrapper.sha256
hook_entry_hash_file=$install_state_root/hook-entry.sha256
hook_mode_file=$install_state_root/hook-install-mode
hook_backup_file=$install_state_root/hooks.json.pre-install-backup
test_accepted_file=$install_state_root/test-accepted
test_user_confirmed_visible_file=$install_state_root/test-user-confirmed-visible
test_user_confirmed_visible_value='visible-after-result-unknown-v1'
helper=$bin_root/antigravity-personal-notifier-helper
wrapper=$bin_root/run-antigravity-notifier.sh
source_wrapper=$script_dir/run-antigravity-notifier.sh
hook_dir=${HOME:-}/.gemini/config
hook_file=$hook_dir/hooks.json

die() {
    printf '%s\n' "$1" >&2
    exit 1
}

require_safe_home() {
    carriage_return=$(printf '\r')

    case ${HOME:-} in
        /*)
            ;;
        *)
            die "HOME must be an absolute path."
            ;;
    esac

    case $HOME in
        *'
'*|*"$carriage_return"*)
            die "HOME contains an unsupported character."
            ;;
    esac

    [ "$HOME" != "/" ] || die "Refusing to use the filesystem root as HOME."
}

path_exists() {
    [ -e "$1" ] || [ -L "$1" ]
}

is_owned_file_with_mode() {
    candidate=$1
    expected_mode=$2

    [ -f "$candidate" ] \
        && [ ! -L "$candidate" ] \
        && [ "$(/usr/bin/stat -f '%u' "$candidate")" = "$(/usr/bin/id -u)" ] \
        && [ "$(/usr/bin/stat -f '%Lp' "$candidate")" = "$expected_mode" ]
}

is_owned_directory_with_mode() {
    candidate=$1
    expected_mode=$2

    [ -d "$candidate" ] \
        && [ ! -L "$candidate" ] \
        && [ "$(/usr/bin/stat -f '%u' "$candidate")" = "$(/usr/bin/id -u)" ] \
        && [ "$(/usr/bin/stat -f '%Lp' "$candidate")" = "$expected_mode" ]
}

sha256_file() {
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    /usr/bin/shasum -a 256 -- "$1" | /usr/bin/awk '{print $1}'
}

read_expected_hash() {
    hash_file=$1
    is_owned_file_with_mode "$hash_file" 600 || return 1
    expected=$(/bin/cat "$hash_file")
    case $expected in
        *[!0-9a-f]*|'')
            return 1
            ;;
    esac
    [ "${#expected}" -eq 64 ] || return 1
    printf '%s\n' "$expected"
}

write_private_file() {
    destination=$1
    value=$2
    temporary=$install_state_root/.write.$$

    if path_exists "$destination" \
        && ! is_owned_file_with_mode "$destination" 600; then
        die "Refusing to replace unsafe installation state."
    fi
    path_exists "$temporary" \
        && die "A temporary installation-state path already exists."

    (umask 077 && printf '%s\n' "$value" > "$temporary") \
        || die "Could not write installation state."
    /bin/chmod 600 "$temporary" \
        || die "Could not protect installation state."
    /bin/mv -f "$temporary" "$destination" \
        || die "Could not apply installation state."
}

detect_device_label() {
    hardware_family=
    if [ -x /usr/sbin/system_profiler ] && [ -x /usr/bin/jq ]; then
        hardware_family=$(
            /usr/sbin/system_profiler -json SPHardwareDataType 2> /dev/null \
                | /usr/bin/jq -r '.SPHardwareDataType[0].machine_name // empty' \
                2> /dev/null || :
        )
    fi

    case $hardware_family in
        'Mac mini'|'Mac Mini')
            printf '%s\n' "Mac mini"
            return 0
            ;;
        MacBook*)
            printf '%s\n' "MacBook"
            return 0
            ;;
    esac

    hardware_model=$(/usr/sbin/sysctl -n hw.model 2> /dev/null || :)
    case $hardware_model in
        MacBook*|macbook*)
            printf '%s\n' "MacBook"
            ;;
        Macmini*|macmini*)
            printf '%s\n' "Mac mini"
            ;;
        *)
            return 1
            ;;
    esac
}

validate_device_label() {
    label=$1
    case $label in
        "Mac mini"|"MacBook")
            printf '%s\n' "$label"
            ;;
        *)
            return 1
            ;;
    esac
}

parse_device_argument() {
    explicit_device=
    if [ "$#" -eq 2 ] && [ "$1" = "--device" ]; then
        explicit_device=$2
    elif [ "$#" -ne 0 ]; then
        return 1
    fi

    if [ -n "$explicit_device" ]; then
        validate_device_argument_value "$explicit_device"
        return $?
    fi

    detect_device_label
}

validate_device_argument_value() {
    validate_device_label "$1"
}

require_owned_state() {
    is_owned_directory_with_mode "$support_root" 700 \
        || die "The product support directory is missing, unsafe or unowned."
    is_owned_directory_with_mode "$state_root" 700 \
        || die "The personal state directory is missing, unsafe or unowned."
    is_owned_directory_with_mode "$install_state_root" 700 \
        || die "The installation state is missing, unsafe or unowned."
    is_owned_file_with_mode "$owner_file" 600 \
        || die "The installation owner marker is missing."
    [ "$(/bin/cat "$owner_file")" = "$owner_value" ] \
        || die "The installation owner marker does not match."
}

file_matches_state() {
    installed_file=$1
    recorded_hash_file=$2
    expected_mode=$3
    path_exists "$installed_file" || return 1
    is_owned_file_with_mode "$installed_file" "$expected_mode" || return 1
    expected=$(read_expected_hash "$recorded_hash_file") || return 1
    actual=$(sha256_file "$installed_file") || return 1
    [ "$actual" = "$expected" ]
}

require_runtime() {
    require_owned_state
    is_owned_directory_with_mode "$bin_root" 700 \
        || die "The runtime directory is missing, unsafe or unowned."
    is_owned_directory_with_mode "$attempts_root" 700 \
        || die "The anonymous-attempt directory is missing, unsafe or unowned."
    is_owned_directory_with_mode "$conversations_root" 700 \
        || die "The conversation-state directory is missing, unsafe or unowned."
    is_owned_file_with_mode "$device_label_file" 600 \
        || die "The device-label marker is missing or unsafe."
    validate_device_label "$(/bin/cat "$device_label_file")" > /dev/null \
        || die "The device-label marker is invalid."
    file_matches_state "$helper" "$helper_hash_file" 700 \
        || die "The installed Helper is missing or has changed."
    file_matches_state "$wrapper" "$wrapper_hash_file" 700 \
        || die "The installed wrapper is missing or has changed."
}

safe_helper_status() {
    subcommand=$1
    shift
    status=0

    output=$("$helper" "$subcommand" "$@" 2> /dev/null) || status=$?
    status=${status:-0}
    case $output in
        configured|missing|unavailable|stored|deleted|accepted|rejected|result_unknown|not_configured|local_failure)
            printf '%s\n' "$output"
            ;;
        *)
            printf '%s\n' "local_failure"
            status=1
            ;;
    esac
    return "$status"
}

inspect_hook_file_state() {
    if ! path_exists "$hook_file"; then
        printf '%s\n' "absent"
        return 0
    fi
    if [ ! -f "$hook_file" ] || [ -L "$hook_file" ]; then
        printf '%s\n' "unsafe"
        return 0
    fi

    /usr/bin/python3 - "$hook_file" "$hook_key" <<'PY'
import hashlib
import json
import sys

hook_path, hook_key = sys.argv[1:]
try:
    with open(hook_path, "r", encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    print("invalid-json")
    raise SystemExit(0)

if not isinstance(data, dict):
    print("invalid-json")
    raise SystemExit(0)

if hook_key in data:
    encoded = json.dumps(data[hook_key], sort_keys=True, separators=(",", ":")).encode("utf-8")
    digest = hashlib.sha256(encoded).hexdigest()
    print(f"present-owned-key:{digest}")
elif len(data) == 0:
    print("existing-empty")
else:
    print("existing-mergeable")
PY
}

plan() {
    device_label=$(parse_device_argument "$@" 2> /dev/null || printf '%s\n' "undetected")
    runtime_status=ready
    hook_status=ready

    if path_exists "$support_root"; then
        runtime_status=blocked-existing-target
    fi

    hook_probe=$(inspect_hook_file_state)
    case $hook_probe in
        absent)
            hook_status=ready-create
            ;;
        existing-empty|existing-mergeable)
            hook_status=ready-merge
            ;;
        present-owned-key:*)
            hook_status=blocked-existing-hook-key
            ;;
        *)
            hook_status=blocked-unsafe-hooks-json
            ;;
    esac

    printf '%s\n' \
        "Personal Antigravity to Telegram notifier plan" \
        "device-label: $device_label" \
        "runtime: ~/Library/Application Support/Antigravity Telegram Notifier" \
        "hook: ~/.gemini/config/hooks.json" \
        "runtime-preflight: $runtime_status" \
        "hook-preflight: $hook_status" \
        "excluded: ~/.codex, Codex Telegram Notifier, Antigravity IDE/CLI settings, caches, background services"
}

build_release_helper() {
    (
        cd "$repo_root"
        swift build -c release --product antigravity-personal-notifier-helper > /dev/null
    ) || return 1

    release_bin_dir=$(
        cd "$repo_root"
        swift build -c release \
            --product antigravity-personal-notifier-helper \
            --show-bin-path
    ) || return 1
    built_helper=$release_bin_dir/antigravity-personal-notifier-helper
    [ -f "$built_helper" ] \
        && [ ! -L "$built_helper" ] \
        && [ -x "$built_helper" ] \
        || return 1
    printf '%s\n' "$built_helper"
}

install_runtime() {
    device_label=$(parse_device_argument "$@") \
        || die "Could not determine device label; pass --device 'Mac mini' or --device 'MacBook'."

    path_exists "$support_root" \
        && die "The product support directory already exists; refusing to merge or overwrite."
    hook_probe=$(inspect_hook_file_state)
    case $hook_probe in
        absent|existing-empty|existing-mergeable)
            ;;
        present-owned-key:*)
            die "~/.gemini/config/hooks.json already contains $hook_key; refusing to overwrite."
            ;;
        *)
            die "~/.gemini/config/hooks.json is invalid or unsafe; refusing to continue."
            ;;
    esac

    [ -f "$source_wrapper" ] && [ ! -L "$source_wrapper" ] \
        || die "The source wrapper is missing or unsafe."

    source_helper=$(build_release_helper) \
        || die "The release Helper build failed or its output was unsafe."

    application_support="${HOME}/Library/Application Support"
    /bin/mkdir -p "$application_support" \
        || die "Could not prepare Application Support."
    [ -d "$application_support" ] && [ ! -L "$application_support" ] \
        || die "Application Support is not a safe directory."

    /bin/mkdir "$support_root" \
        || die "Could not create the product support directory."

    install_ok=false
    cleanup_install() {
        if [ "$install_ok" != true ] && [ -d "$support_root" ] && [ ! -L "$support_root" ]; then
            /bin/rm -rf "$support_root"
        fi
    }
    trap cleanup_install 0 1 2 15

    /bin/chmod 700 "$support_root"
    /bin/mkdir "$bin_root"
    /bin/chmod 700 "$bin_root"
    /bin/mkdir -p "$attempts_root" "$conversations_root" "$install_state_root"
    /bin/chmod 700 "$state_root" "$attempts_root" "$conversations_root" "$install_state_root"

    /bin/cp "$source_helper" "$helper"
    /bin/cp "$source_wrapper" "$wrapper"
    /bin/chmod 700 "$helper" "$wrapper"

    helper_hash=$(sha256_file "$helper") \
        || die "Could not hash the installed Helper."
    wrapper_hash=$(sha256_file "$wrapper") \
        || die "Could not hash the installed wrapper."
    write_private_file "$owner_file" "$owner_value"
    write_private_file "$device_label_file" "$device_label"
    write_private_file "$helper_hash_file" "$helper_hash"
    write_private_file "$wrapper_hash_file" "$wrapper_hash"
    write_private_file "$install_state_root/installed-at-utc" \
        "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')"

    install_ok=true
    trap - 0 1 2 15
    printf '%s\n' "runtime: installed" "device-label: $device_label"
}

validate_reference() {
    reference=$1
    carriage_return=$(printf '\r')
    case $reference in
        op://?*)
            ;;
        *)
            return 1
            ;;
    esac
    case $reference in
        *'
'*|*"$carriage_return"*)
            return 1
            ;;
    esac
}

clear_test_evidence() {
    for evidence_file in \
        "$test_accepted_file" \
        "$test_user_confirmed_visible_file"
    do
        if path_exists "$evidence_file"; then
            is_owned_file_with_mode "$evidence_file" 600 \
                || die "A Telegram test-evidence marker is unsafe or unowned."
        fi
    done

    for evidence_file in \
        "$test_accepted_file" \
        "$test_user_confirmed_visible_file"
    do
        if path_exists "$evidence_file"; then
            /bin/rm -f "$evidence_file" \
                || die "Could not invalidate previous Telegram test evidence."
        fi
    done
}

fail_configuration_with_cleanup() {
    failure_message=$1
    cleanup_status=0
    cleanup_result=$(
        "$helper" delete-credentials 2> /dev/null
    ) || cleanup_status=$?

    if [ "$cleanup_status" -eq 0 ] && [ "$cleanup_result" = "deleted" ]; then
        die "$failure_message Imported credentials were removed."
    fi
    die "$failure_message Credential cleanup could not be verified; one or both items may remain."
}

configure() {
    [ "$#" -eq 2 ] \
        || die "Usage: manage.sh configure <bot-token-op-reference> <chat-target-op-reference>"
    bot_reference=$1
    chat_reference=$2
    validate_reference "$bot_reference" \
        || die "The Bot Token reference must be an op:// reference."
    validate_reference "$chat_reference" \
        || die "The chat target reference must be an op:// reference."
    require_runtime
    clear_test_evidence

    credential_state=$(safe_helper_status check || :)
    case $credential_state in
        missing)
            ;;
        configured)
            die "Credentials already exist; refusing to overwrite them."
            ;;
        *)
            die "Credential state is unavailable."
            ;;
    esac

    op_command=$(command -v op 2> /dev/null || :)
    [ -n "$op_command" ] && [ -x "$op_command" ] && [ ! -d "$op_command" ] \
        || die "The 1Password CLI is unavailable."

    if "$op_command" read "$bot_reference" 2> /dev/null \
        | "$helper" credential-import bot-token > /dev/null 2> /dev/null; then
        :
    else
        fail_configuration_with_cleanup "Bot Token import failed."
    fi

    if "$op_command" read "$chat_reference" 2> /dev/null \
        | "$helper" credential-import chat-target > /dev/null 2> /dev/null; then
        :
    else
        fail_configuration_with_cleanup "Chat target import failed."
    fi

    credential_state=$(safe_helper_status check || :)
    if [ "$credential_state" != "configured" ]; then
        fail_configuration_with_cleanup "Credential verification failed."
    fi

    printf '%s\n' "credentials: configured"
}

test_message() {
    require_runtime
    clear_test_evidence
    result=$(safe_helper_status test || :)
    case $result in
        accepted)
            write_private_file "$test_accepted_file" accepted
            printf '%s\n' "test: accepted"
            ;;
        rejected|result_unknown|not_configured|local_failure)
            printf '%s\n' "test: $result"
            return 1
            ;;
        *)
            printf '%s\n' "test: local_failure"
            return 1
            ;;
    esac
}

confirm_test_visible() {
    [ "$#" -eq 2 ] \
        && [ "$1" = "--after-result-unknown" ] \
        && [ "$2" = "--confirm-exact-test-message-visible" ] \
        || die "Usage: manage.sh confirm-test-visible --after-result-unknown --confirm-exact-test-message-visible"
    require_runtime

    hook_probe=$(inspect_hook_file_state)
    case $hook_probe in
        present-owned-key:*)
            die "~/.gemini/config/hooks.json already contains $hook_key; confirmation was not recorded."
            ;;
    esac

    if path_exists "$test_accepted_file"; then
        is_owned_file_with_mode "$test_accepted_file" 600 \
            || die "The Telegram API test marker is unsafe or unowned."
        die "Telegram API accepted evidence already exists; user-visible fallback evidence was not recorded."
    fi

    credential_state=$(safe_helper_status check || :)
    [ "$credential_state" = "configured" ] \
        || die "Configured credentials are required before recording user-visible evidence."

    if path_exists "$test_user_confirmed_visible_file"; then
        is_owned_file_with_mode "$test_user_confirmed_visible_file" 600 \
            || die "The user-visible test marker is unsafe or unowned."
        [ "$(/bin/cat "$test_user_confirmed_visible_file")" \
            = "$test_user_confirmed_visible_value" ] \
            || die "The user-visible test marker has changed."
    else
        write_private_file \
            "$test_user_confirmed_visible_file" \
            "$test_user_confirmed_visible_value"
    fi

    printf '%s\n' "test-evidence: user-confirmed-visible-after-result-unknown"
}

install_hook() {
    require_runtime
    test_evidence_present=false

    if path_exists "$test_accepted_file"; then
        is_owned_file_with_mode "$test_accepted_file" 600 \
            || die "The Telegram API test marker is unsafe or unowned."
        [ "$(/bin/cat "$test_accepted_file")" = "accepted" ] \
            || die "The Telegram API test marker has changed."
        test_evidence_present=true
    fi

    if path_exists "$test_user_confirmed_visible_file"; then
        is_owned_file_with_mode "$test_user_confirmed_visible_file" 600 \
            || die "The user-visible test marker is unsafe or unowned."
        [ "$(/bin/cat "$test_user_confirmed_visible_file")" \
            = "$test_user_confirmed_visible_value" ] \
            || die "The user-visible test marker has changed."
        test_evidence_present=true
    fi

    [ "$test_evidence_present" = true ] \
        || die "Safe Telegram test evidence is required before Hook installation."

    [ -d "$hook_dir" ] && [ ! -L "$hook_dir" ] \
        || die "~/.gemini/config must already exist as a real directory."

    hook_probe=$(inspect_hook_file_state)
    install_mode=
    case $hook_probe in
        absent)
            install_mode=created
            ;;
        existing-empty|existing-mergeable)
            install_mode=merged
            ;;
        present-owned-key:*)
            die "~/.gemini/config/hooks.json already contains $hook_key; refusing to overwrite."
            ;;
        *)
            die "~/.gemini/config/hooks.json is invalid or unsafe; refusing to merge."
            ;;
    esac

    if [ "$install_mode" = merged ]; then
        is_owned_file_with_mode "$hook_file" 600 \
            || is_owned_file_with_mode "$hook_file" 644 \
            || die "Existing ~/.gemini/config/hooks.json has unexpected ownership or permissions."
        /bin/cp "$hook_file" "$hook_backup_file" \
            || die "Could not back up existing ~/.gemini/config/hooks.json."
        /bin/chmod 600 "$hook_backup_file" \
            || die "Could not protect Hook backup."
    fi

    hook_temporary=$hook_dir/.antigravity-telegram-notifier-hooks.$$
    path_exists "$hook_temporary" \
        && die "A temporary Hook path already exists."

    hook_applied=false
    hook_state_committed=false
    cleanup_hook_install() {
        if [ -f "$hook_temporary" ] && [ ! -L "$hook_temporary" ]; then
            /bin/rm -f "$hook_temporary"
        fi
        if [ "$hook_state_committed" != true ] && [ "$hook_applied" = true ]; then
            if [ "$install_mode" = created ]; then
                /bin/rm -f "$hook_file"
            elif [ -f "$hook_backup_file" ]; then
                /bin/cp "$hook_backup_file" "$hook_file" || :
            fi
        fi
    }
    trap cleanup_hook_install 0 1 2 15

    entry_hash=$(
        /usr/bin/python3 - "$hook_file" "$hook_temporary" "$hook_key" "$install_mode" <<'PY'
import hashlib
import json
import sys

hook_path, temp_path, hook_key, mode = sys.argv[1:]
command_str = '/bin/sh "$HOME/Library/Application Support/Antigravity Telegram Notifier/bin/run-antigravity-notifier.sh"'
entry = {
    "SessionStart": [
        {
            "type": "command",
            "command": command_str,
            "timeout": 3,
        }
    ],
    "PreInvocation": [
        {
            "type": "command",
            "command": command_str,
            "timeout": 3,
        }
    ],
    "Stop": [
        {
            "type": "command",
            "command": command_str,
            "timeout": 3,
        }
    ],
}

if mode == "merged":
    with open(hook_path, "r", encoding="utf-8") as handle:
        root = json.load(handle)
    if not isinstance(root, dict) or hook_key in root:
        raise SystemExit(1)
else:
    root = {}

root[hook_key] = entry
with open(temp_path, "w", encoding="utf-8") as handle:
    json.dump(root, handle, indent=2, ensure_ascii=False)
    handle.write("\n")

encoded = json.dumps(entry, sort_keys=True, separators=(",", ":")).encode("utf-8")
print(hashlib.sha256(encoded).hexdigest())
PY
    ) || die "Could not prepare the Hook JSON."

    /bin/chmod 600 "$hook_temporary"
    /usr/bin/plutil -convert json -o /dev/null -- "$hook_temporary" \
        || die "The prepared Hook JSON is invalid."

    if [ "$install_mode" = created ]; then
        /bin/ln "$hook_temporary" "$hook_file" \
            || die "~/.gemini/config/hooks.json appeared during installation; nothing was overwritten."
        /bin/rm -f "$hook_temporary"
    else
        /bin/mv -f "$hook_temporary" "$hook_file" \
            || die "Could not update ~/.gemini/config/hooks.json."
    fi
    hook_applied=true

    hook_after=$(inspect_hook_file_state)
    [ "$hook_after" = "present-owned-key:$entry_hash" ] \
        || die "The installed Hook entry changed before ownership state was written."

    write_private_file "$hook_entry_hash_file" "$entry_hash"
    write_private_file "$hook_mode_file" "$install_mode"
    hook_state_committed=true
    trap - 0 1 2 15
    printf '%s\n' \
        "hook: installed ($install_mode)" \
        "next: start a new conversation in Antigravity.app to use the Hook"
}

check_status() {
    overall=0

    if ! path_exists "$support_root"; then
        printf '%s\n' "runtime: missing" "credentials: unchecked"
        overall=1
    elif [ ! -d "$support_root" ] || [ -L "$support_root" ]; then
        printf '%s\n' "runtime: unowned" "credentials: unchecked"
        overall=1
    elif (
        require_runtime
    ) > /dev/null 2>&1; then
        printf '%s\n' "runtime: installed"
        printf '%s\n' "device-label: $(/bin/cat "$device_label_file")"
        credential_state=$(safe_helper_status check || :)
        case $credential_state in
            configured|missing|unavailable)
                printf '%s\n' "credentials: $credential_state"
                ;;
            *)
                printf '%s\n' "credentials: unavailable"
                overall=1
                ;;
        esac
        [ "$credential_state" = "configured" ] || overall=1
    else
        printf '%s\n' "runtime: modified-or-unowned" "credentials: unchecked"
        overall=1
    fi

    hook_probe=$(inspect_hook_file_state)
    case $hook_probe in
        absent|existing-empty|existing-mergeable)
            printf '%s\n' "hook: missing"
            overall=1
            ;;
        present-owned-key:*)
            actual_entry_hash=${hook_probe#present-owned-key:}
            if [ -f "$hook_entry_hash_file" ] \
                && is_owned_file_with_mode "$hook_file" 600 \
                && expected_entry_hash=$(read_expected_hash "$hook_entry_hash_file") \
                && [ "$actual_entry_hash" = "$expected_entry_hash" ]; then
                printf '%s\n' "hook: installed"
            elif [ -f "$hook_entry_hash_file" ]; then
                printf '%s\n' "hook: modified"
                overall=1
            else
                printf '%s\n' "hook: unowned"
                overall=1
            fi
            ;;
        *)
            printf '%s\n' "hook: unowned"
            overall=1
            ;;
    esac

    return "$overall"
}

preflight_uninstall_file() {
    installed_file=$1
    recorded_hash_file=$2
    expected_mode=$3
    label=$4

    if path_exists "$installed_file"; then
        file_matches_state "$installed_file" "$recorded_hash_file" "$expected_mode" \
            || die "$label has changed or is not owned; uninstall stopped before removing anything."
    elif read_expected_hash "$recorded_hash_file" > /dev/null; then
        :
    else
        die "$label ownership state is missing; uninstall stopped."
    fi
}

credential_delete_helper() {
    if file_matches_state "$helper" "$helper_hash_file" 700; then
        printf '%s\n' "$helper"
        return 0
    fi

    build_release_helper
}

uninstall() {
    purge=false
    if [ "$#" -eq 0 ]; then
        :
    elif [ "$#" -eq 2 ] \
        && [ "$1" = "--purge" ] \
        && [ "$2" = "--confirm-purge" ]; then
        purge=true
    else
        die "Usage: manage.sh uninstall [--purge --confirm-purge]"
    fi

    hook_probe=$(inspect_hook_file_state)
    has_owned_hook=false
    case $hook_probe in
        present-owned-key:*)
            has_owned_hook=true
            ;;
    esac

    if ! path_exists "$support_root" && [ "$has_owned_hook" = false ]; then
        printf '%s\n' "uninstall: already absent"
        return 0
    fi

    require_owned_state
    preflight_uninstall_file "$helper" "$helper_hash_file" 700 "The Helper"
    preflight_uninstall_file "$wrapper" "$wrapper_hash_file" 700 "The wrapper"

    if [ "$has_owned_hook" = true ] || [ -f "$hook_entry_hash_file" ]; then
        expected_entry_hash=$(read_expected_hash "$hook_entry_hash_file") \
            || die "The Hook ownership state is missing; uninstall stopped."
        if [ "$has_owned_hook" = true ]; then
            is_owned_file_with_mode "$hook_file" 600 \
                || die "The Hook file mode or owner has changed; uninstall stopped."
            actual_entry_hash=${hook_probe#present-owned-key:}
            [ "$actual_entry_hash" = "$expected_entry_hash" ] \
                || die "The Hook entry has changed; uninstall stopped before removing anything."
        fi
    fi

    if [ "$purge" = true ]; then
        delete_helper=$(credential_delete_helper) \
            || die "No verified Helper is available to delete the two exact credentials."
        delete_result=$("$delete_helper" delete-credentials 2> /dev/null || :)
        [ "$delete_result" = "deleted" ] \
            || die "Credential deletion failed; uninstall stopped before removing files."
    fi

    if [ "$has_owned_hook" = true ]; then
        install_mode=$(/bin/cat "$hook_mode_file" 2> /dev/null || printf '%s\n' "merged")
        hook_temporary=$hook_dir/.antigravity-telegram-notifier-uninstall.$$
        remaining_count=$(
            /usr/bin/python3 - "$hook_file" "$hook_temporary" "$hook_key" <<'PY'
import json
import sys

hook_path, temp_path, hook_key = sys.argv[1:]
with open(hook_path, "r", encoding="utf-8") as handle:
    root = json.load(handle)
root.pop(hook_key, None)
if len(root) > 0:
    with open(temp_path, "w", encoding="utf-8") as handle:
        json.dump(root, handle, indent=2, ensure_ascii=False)
        handle.write("\n")
print(len(root))
PY
        ) || die "Could not update ~/.gemini/config/hooks.json during uninstall."

        if [ "$remaining_count" -eq 0 ] && [ "$install_mode" = "created" ]; then
            /bin/rm -f "$hook_file"
        elif [ "$remaining_count" -eq 0 ]; then
            (umask 077 && printf '{}\n' > "$hook_temporary")
            /bin/chmod 600 "$hook_temporary"
            /bin/mv -f "$hook_temporary" "$hook_file"
        else
            /bin/chmod 600 "$hook_temporary"
            /usr/bin/plutil -convert json -o /dev/null -- "$hook_temporary"
            /bin/mv -f "$hook_temporary" "$hook_file"
        fi
    fi

    if path_exists "$helper"; then
        /bin/rm -f "$helper"
    fi
    if path_exists "$wrapper"; then
        /bin/rm -f "$wrapper"
    fi
    [ ! -d "$bin_root" ] || /bin/rmdir "$bin_root" 2> /dev/null || :

    if [ "$purge" = true ]; then
        /bin/rm -rf "$state_root"
        /bin/rmdir "$support_root" 2> /dev/null || :
        printf '%s\n' \
            "uninstall: purged" \
            "credentials: deleted" \
            "anonymous-state: deleted"
    else
        write_private_file "$install_state_root/runtime-uninstalled" true
        printf '%s\n' \
            "uninstall: runtime-removed" \
            "credentials: retained" \
            "anonymous-state: retained" \
            "purge: manage.sh uninstall --purge --confirm-purge"
    fi
}

require_safe_home

command_name=${1:-}
if [ "$#" -gt 0 ]; then
    shift
fi

case $command_name in
    plan)
        plan "$@"
        ;;
    install-runtime)
        install_runtime "$@"
        ;;
    configure)
        configure "$@"
        ;;
    test)
        [ "$#" -eq 0 ] || die "Usage: manage.sh test"
        test_message
        ;;
    confirm-test-visible)
        confirm_test_visible "$@"
        ;;
    install-hook)
        [ "$#" -eq 0 ] || die "Usage: manage.sh install-hook"
        install_hook
        ;;
    check)
        [ "$#" -eq 0 ] || die "Usage: manage.sh check"
        check_status
        ;;
    uninstall)
        uninstall "$@"
        ;;
    *)
        die "Usage: manage.sh plan|install-runtime|configure|test|confirm-test-visible|install-hook|check|uninstall"
        ;;
esac
