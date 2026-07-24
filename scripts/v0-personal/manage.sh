#!/bin/sh

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/../.." && pwd)

product_name='Codex Telegram Notifier'
owner_value='codex-telegram-notifier-v0-personal'
support_root="${HOME:-}/Library/Application Support/$product_name"
bin_root=$support_root/bin
state_root=$support_root/v0-personal
attempts_root=$state_root/attempts
install_state_root=$state_root/install-state
owner_file=$install_state_root/owner
helper_hash_file=$install_state_root/helper.sha256
wrapper_hash_file=$install_state_root/wrapper.sha256
hook_hash_file=$install_state_root/hook.sha256
test_accepted_file=$install_state_root/test-accepted
test_user_confirmed_visible_file=$install_state_root/test-user-confirmed-visible
test_user_confirmed_visible_value='visible-after-result-unknown-v1'
helper=$bin_root/codex-personal-notifier-helper
wrapper=$bin_root/run-personal-notifier.sh
source_wrapper=$script_dir/run-personal-notifier.sh
hook_file=${HOME:-}/.codex/hooks.json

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

plan() {
    runtime_status=ready
    hook_status=ready

    if path_exists "$support_root"; then
        runtime_status=blocked-existing-target
    fi
    if path_exists "$hook_file"; then
        hook_status=blocked-existing-target
    fi

    printf '%s\n' \
        "Personal Codex to Telegram notifier plan" \
        "runtime: ~/Library/Application Support/Codex Telegram Notifier" \
        "hook: ~/.codex/hooks.json" \
        "runtime-preflight: $runtime_status" \
        "hook-preflight: $hook_status" \
        "excluded: config.toml, plugins, marketplaces, caches, background services"
}

build_release_helper() {
    (
        cd "$repo_root"
        swift build -c release --product codex-personal-notifier-helper > /dev/null
    ) || return 1

    release_bin_dir=$(
        cd "$repo_root"
        swift build -c release \
            --product codex-personal-notifier-helper \
            --show-bin-path
    ) || return 1
    built_helper=$release_bin_dir/codex-personal-notifier-helper
    [ -f "$built_helper" ] \
        && [ ! -L "$built_helper" ] \
        && [ -x "$built_helper" ] \
        || return 1
    printf '%s\n' "$built_helper"
}

install_runtime() {
    path_exists "$support_root" \
        && die "The product support directory already exists; refusing to merge or overwrite."
    path_exists "$hook_file" \
        && die "~/.codex/hooks.json already exists; refusing to merge or overwrite."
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
    /bin/mkdir -p "$attempts_root" "$install_state_root"
    /bin/chmod 700 "$state_root" "$attempts_root" "$install_state_root"

    /bin/cp "$source_helper" "$helper"
    /bin/cp "$source_wrapper" "$wrapper"
    /bin/chmod 700 "$helper" "$wrapper"

    helper_hash=$(sha256_file "$helper") \
        || die "Could not hash the installed Helper."
    wrapper_hash=$(sha256_file "$wrapper") \
        || die "Could not hash the installed wrapper."
    write_private_file "$owner_file" "$owner_value"
    write_private_file "$helper_hash_file" "$helper_hash"
    write_private_file "$wrapper_hash_file" "$wrapper_hash"
    write_private_file "$install_state_root/installed-at-utc" \
        "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')"

    install_ok=true
    trap - 0 1 2 15
    printf '%s\n' "runtime: installed"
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

    path_exists "$hook_file" \
        && die "~/.codex/hooks.json already exists; confirmation was not recorded."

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
    path_exists "$hook_file" \
        && die "~/.codex/hooks.json already exists; refusing to merge or overwrite."

    codex_root=${HOME}/.codex
    [ -d "$codex_root" ] && [ ! -L "$codex_root" ] \
        || die "~/.codex must already exist as a real directory."

    hook_temporary=$codex_root/.codex-telegram-notifier-hooks.$$
    hook_installed=false
    hook_state_committed=false
    hook_hash=
    cleanup_hook_install() {
        if [ -f "$hook_temporary" ] && [ ! -L "$hook_temporary" ]; then
            /bin/rm -f "$hook_temporary"
        fi

        if [ "$hook_state_committed" != true ] \
            && [ "$hook_installed" = true ] \
            && [ -n "$hook_hash" ] \
            && [ -f "$hook_file" ] \
            && [ ! -L "$hook_file" ] \
            && [ "$(sha256_file "$hook_file" || :)" = "$hook_hash" ]; then
            /bin/rm -f "$hook_file"
        fi

        if [ "$hook_state_committed" != true ] \
            && [ -n "$hook_hash" ] \
            && is_owned_file_with_mode "$hook_hash_file" 600 \
            && [ "$(/bin/cat "$hook_hash_file")" = "$hook_hash" ]; then
            /bin/rm -f "$hook_hash_file"
        fi
    }
    path_exists "$hook_temporary" \
        && die "A temporary Hook path already exists."
    trap cleanup_hook_install 0 1 2 15

    (
        umask 077
        printf '%s\n' \
            '{' \
            '  "hooks": {' \
            '    "Stop": [' \
            '      {' \
            '        "hooks": [' \
            '          {' \
            '            "type": "command",' \
            '            "command": "/bin/sh \"$HOME/Library/Application Support/Codex Telegram Notifier/bin/run-personal-notifier.sh\"",' \
            '            "timeout": 3' \
            '          }' \
            '        ]' \
            '      }' \
            '    ]' \
            '  }' \
            '}' \
            > "$hook_temporary"
    ) || die "Could not prepare the Hook file."
    /bin/chmod 600 "$hook_temporary"
    /usr/bin/plutil -convert json -o /dev/null -- "$hook_temporary" \
        || die "The prepared Hook JSON is invalid."
    hook_hash=$(sha256_file "$hook_temporary") \
        || die "Could not hash the prepared Hook."

    /bin/ln "$hook_temporary" "$hook_file" \
        || die "~/.codex/hooks.json appeared during installation; nothing was overwritten."
    hook_installed=true
    /bin/rm -f "$hook_temporary"

    [ "$(sha256_file "$hook_file" || :)" = "$hook_hash" ] \
        || die "The installed Hook changed before ownership state was written."
    write_private_file "$hook_hash_file" "$hook_hash"
    hook_state_committed=true
    trap - 0 1 2 15
    printf '%s\n' \
        "hook: installed" \
        "next: review and trust this single Stop Hook in Codex /hooks"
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

    if ! path_exists "$hook_file"; then
        printf '%s\n' "hook: missing"
        overall=1
    elif [ -f "$hook_hash_file" ] \
        && file_matches_state "$hook_file" "$hook_hash_file" 600; then
        printf '%s\n' "hook: installed"
    elif [ -f "$hook_hash_file" ]; then
        printf '%s\n' "hook: modified"
        overall=1
    else
        printf '%s\n' "hook: unowned"
        overall=1
    fi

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

    if ! path_exists "$support_root" && ! path_exists "$hook_file"; then
        printf '%s\n' "uninstall: already absent"
        return 0
    fi

    require_owned_state
    preflight_uninstall_file "$helper" "$helper_hash_file" 700 "The Helper"
    preflight_uninstall_file "$wrapper" "$wrapper_hash_file" 700 "The wrapper"
    if path_exists "$hook_file" || [ -f "$hook_hash_file" ]; then
        preflight_uninstall_file "$hook_file" "$hook_hash_file" 600 "The Hook"
    fi

    if [ "$purge" = true ]; then
        delete_helper=$(credential_delete_helper) \
            || die "No verified Helper is available to delete the two exact credentials."
        delete_result=$("$delete_helper" delete-credentials 2> /dev/null || :)
        [ "$delete_result" = "deleted" ] \
            || die "Credential deletion failed; uninstall stopped before removing files."
    fi

    if path_exists "$hook_file"; then
        /bin/rm -f "$hook_file"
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
            "anonymous-attempts: deleted"
    else
        write_private_file "$install_state_root/runtime-uninstalled" true
        printf '%s\n' \
            "uninstall: runtime-removed" \
            "credentials: retained" \
            "anonymous-attempts: retained" \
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
        [ "$#" -eq 0 ] || die "Usage: manage.sh plan"
        plan
        ;;
    install-runtime)
        [ "$#" -eq 0 ] || die "Usage: manage.sh install-runtime"
        install_runtime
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
