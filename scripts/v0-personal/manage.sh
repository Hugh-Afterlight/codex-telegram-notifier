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
codex_hook_hash_file=$install_state_root/hook.sha256
test_accepted_file=$install_state_root/test-accepted
test_user_confirmed_visible_file=$install_state_root/test-user-confirmed-visible
test_user_confirmed_visible_value='visible-after-result-unknown-v1'
claude_hook_marker_file=$install_state_root/claude-hook-installed
device_label_file=$install_state_root/device-label
maximum_device_label_characters=24
helper=$bin_root/codex-personal-notifier-helper
wrapper=$bin_root/run-personal-notifier.sh
source_wrapper=$script_dir/run-personal-notifier.sh
codex_hook_file=${HOME:-}/.codex/hooks.json
claude_hook_file=${HOME:-}/.claude/settings.json
claude_settings_backup_root=$install_state_root/claude-settings-backups

# Both hosts run the same wrapper. Codex owns ~/.codex/hooks.json outright;
# Claude Code shares ~/.claude/settings.json with unrelated settings, so its
# entry is merged in and identified later by this exact command string.
hook_command='/bin/sh "$HOME/Library/Application Support/Codex Telegram Notifier/bin/run-personal-notifier.sh"'
hook_timeout=3

# Removes every entry that runs this notifier, then drops the containers the
# notifier would have created. Applied to both the merged and the original
# file, the two results must match: the merge added our entry and nothing else.
claude_hook_removal_filter='
def prune:
    if (.hooks.Stop? // null) == [] then del(.hooks.Stop) else . end
    | if (.hooks? // null) == {} then del(.hooks) else . end;
.hooks.Stop = [
    (.hooks.Stop // [])[]
    | .hooks = [(.hooks // [])[] | select(.command != $command)]
    | select((.hooks | length) > 0)
]
| prune
'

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
    codex_hook_status=ready
    claude_hook_status=ready

    if path_exists "$support_root"; then
        runtime_status=blocked-existing-target
    fi
    if path_exists "$codex_hook_file"; then
        codex_hook_status=blocked-existing-target
    fi
    if ! [ -x /usr/bin/jq ]; then
        claude_hook_status=blocked-no-jq
    elif path_exists "$claude_hook_file"; then
        if ! [ -f "$claude_hook_file" ] || [ -L "$claude_hook_file" ]; then
            claude_hook_status=blocked-unsafe-target
        elif ! /usr/bin/jq -e 'type == "object"' "$claude_hook_file" > /dev/null 2>&1; then
            claude_hook_status=blocked-unreadable-target
        else
            claude_hook_status=ready-by-merge
        fi
    else
        claude_hook_status=ready-by-creation
    fi

    printf '%s\n' \
        "Personal Codex and Claude Code to Telegram notifier plan" \
        "runtime: ~/Library/Application Support/Codex Telegram Notifier" \
        "hook-codex: ~/.codex/hooks.json (exclusive file)" \
        "hook-claude: ~/.claude/settings.json (merged entry)" \
        "runtime-preflight: $runtime_status" \
        "hook-codex-preflight: $codex_hook_status" \
        "hook-claude-preflight: $claude_hook_status" \
        "excluded: config.toml, plugins, marketplaces, caches, background services"
}

# Read-only environment report. It is written for someone following this
# repository with an assistant: one command names every missing prerequisite
# and the exact remedy, instead of discovering them one failed step at a time.
doctor() {
    [ "$#" -eq 0 ] || die "Usage: manage.sh doctor"
    findings=0

    note() {
        printf '%s\n' "  remedy: $1"
        findings=$((findings + 1))
    }

    if swift_version=$(command -v swift > /dev/null 2>&1 && swift --version 2>/dev/null | /usr/bin/head -1); then
        printf '%s\n' "swift: ${swift_version:-present}"
    else
        printf '%s\n' "swift: missing"
        note "install Xcode Command Line Tools: xcode-select --install"
    fi

    if /usr/bin/xcode-select -p > /dev/null 2>&1; then
        printf '%s\n' "developer-tools: $(/usr/bin/xcode-select -p)"
    else
        printf '%s\n' "developer-tools: missing"
        note "run: xcode-select --install"
    fi

    if [ -x /usr/bin/jq ]; then
        printf '%s\n' "jq: /usr/bin/jq"
    else
        printf '%s\n' "jq: missing"
        note "needed only for the Claude Code Hook; macOS 15+ ships it at /usr/bin/jq"
    fi

    op_command=$(command -v op 2> /dev/null || :)
    if [ -n "$op_command" ] && [ -x "$op_command" ]; then
        printf '%s\n' "1password-cli: $op_command"
        op_accounts=$("$op_command" account list --format json 2> /dev/null | /usr/bin/jq -r 'length' 2> /dev/null || :)
        case ${op_accounts:-unknown} in
            unknown)
                printf '%s\n' "1password-accounts: unknown"
                note "sign in to the 1Password app or run: op signin"
                ;;
            0)
                printf '%s\n' "1password-accounts: none"
                note "add an account in the 1Password app, then retry"
                ;;
            1)
                printf '%s\n' "1password-accounts: 1"
                ;;
            *)
                # Only matters while importing credentials, so it is guidance
                # rather than a missing prerequisite.
                printf '%s\n' "1password-accounts: $op_accounts"
                printf '%s\n' "  hint: several accounts are configured, so plain 'op read' is ambiguous; prefix configure with OP_ACCOUNT=<account>"
                ;;
        esac
    else
        printf '%s\n' "1password-cli: missing"
        note "install it (https://developer.1password.com/docs/cli) — configure accepts op:// references only"
    fi

    case ${HOME:-} in
        /*)
            printf '%s\n' "home: ok"
            ;;
        *)
            printf '%s\n' "home: unsafe"
            note "HOME must be an absolute path"
            ;;
    esac

    if path_exists "$support_root"; then
        if (require_runtime) > /dev/null 2>&1; then
            printf '%s\n' "runtime: installed"
            credential_state=$(safe_helper_status check || :)
            printf '%s\n' "credentials: $credential_state"
            [ "$credential_state" = "configured" ] \
                || note "import both values: manage.sh configure 'op://<vault>/<item>/<field>' 'op://<vault>/<item>/<field>'"
            device_label=$(read_device_label || :)
            printf '%s\n' "device: ${device_label:-unset}"
            [ -n "$device_label" ] \
                || printf '%s\n' "  hint: with several Macs, name this one: manage.sh set-device 'MacBook'"
        else
            printf '%s\n' "runtime: modified-or-unowned"
            note "rebuild it in place: manage.sh upgrade-runtime"
        fi
    else
        printf '%s\n' "runtime: missing" "credentials: unchecked" "device: unchecked"
        note "install it: manage.sh install-runtime"
    fi

    if path_exists "$codex_hook_file"; then
        printf '%s\n' "hook-codex: present"
    else
        printf '%s\n' "hook-codex: missing"
        printf '%s\n' "  hint: only if you use Codex: manage.sh install-hook codex"
    fi

    if [ ! -x /usr/bin/jq ]; then
        printf '%s\n' "hook-claude: unchecked-no-jq"
    elif [ -f "$claude_hook_file" ] && [ ! -L "$claude_hook_file" ] \
        && [ "$(claude_hook_occurrences || :)" != "0" ] \
        && [ -n "$(claude_hook_occurrences || :)" ]; then
        printf '%s\n' "hook-claude: present"
    else
        printf '%s\n' "hook-claude: missing"
        printf '%s\n' "  hint: only if you use Claude Code: manage.sh install-hook claude"
    fi

    printf '%s\n' "findings: $findings"
    [ "$findings" -eq 0 ]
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
        && die "The product support directory already exists; use manage.sh upgrade-runtime to rebuild it in place."
    path_exists "$codex_hook_file" \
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

# Rebuilds and replaces only the two owned executables. Credentials, the
# device label, attempt markers, test evidence and both Hooks are untouched,
# so no restart and no renewed Codex trust are needed afterwards.
upgrade_runtime() {
    [ "$#" -eq 0 ] || die "Usage: manage.sh upgrade-runtime"
    require_owned_state
    is_owned_directory_with_mode "$bin_root" 700 \
        || die "The runtime directory is missing, unsafe or unowned."
    is_owned_directory_with_mode "$attempts_root" 700 \
        || die "The anonymous-attempt directory is missing, unsafe or unowned."
    [ -f "$source_wrapper" ] && [ ! -L "$source_wrapper" ] \
        || die "The source wrapper is missing or unsafe."

    # A drifted runtime is reported, not refused: the upgrade overwrites both
    # executables with a fresh build, which is the repair.
    previous_state=intact
    file_matches_state "$helper" "$helper_hash_file" 700 || previous_state=drifted
    file_matches_state "$wrapper" "$wrapper_hash_file" 700 || previous_state=drifted

    source_helper=$(build_release_helper) \
        || die "The release Helper build failed or its output was unsafe."

    staged_helper=$bin_root/.upgrade-helper.$$
    staged_wrapper=$bin_root/.upgrade-wrapper.$$
    saved_helper=$bin_root/.previous-helper.$$
    saved_wrapper=$bin_root/.previous-wrapper.$$
    for staging_path in \
        "$staged_helper" "$staged_wrapper" "$saved_helper" "$saved_wrapper"
    do
        path_exists "$staging_path" \
            && die "A temporary runtime path already exists."
    done

    upgrade_committed=false
    cleanup_upgrade() {
        if [ "$upgrade_committed" != true ]; then
            if [ -f "$saved_helper" ] && [ ! -L "$saved_helper" ]; then
                /bin/mv -f "$saved_helper" "$helper" 2> /dev/null || :
            fi
            if [ -f "$saved_wrapper" ] && [ ! -L "$saved_wrapper" ]; then
                /bin/mv -f "$saved_wrapper" "$wrapper" 2> /dev/null || :
            fi
        fi

        for leftover in \
            "$staged_helper" "$staged_wrapper" "$saved_helper" "$saved_wrapper"
        do
            if [ -f "$leftover" ] && [ ! -L "$leftover" ]; then
                /bin/rm -f "$leftover"
            fi
        done
    }
    trap cleanup_upgrade 0 1 2 15

    # Everything that can fail without touching the installation happens first.
    /bin/cp "$source_helper" "$staged_helper" \
        || die "Could not stage the rebuilt Helper."
    /bin/cp "$source_wrapper" "$staged_wrapper" \
        || die "Could not stage the wrapper."
    /bin/chmod 700 "$staged_helper" "$staged_wrapper" \
        || die "Could not protect the staged runtime."
    staged_helper_hash=$(sha256_file "$staged_helper") \
        || die "Could not hash the staged Helper."
    staged_wrapper_hash=$(sha256_file "$staged_wrapper") \
        || die "Could not hash the staged wrapper."

    if path_exists "$helper"; then
        /bin/mv -f "$helper" "$saved_helper" \
            || die "Could not set the previous Helper aside."
    fi
    /bin/mv -f "$staged_helper" "$helper" \
        || die "Could not install the rebuilt Helper."
    if path_exists "$wrapper"; then
        /bin/mv -f "$wrapper" "$saved_wrapper" \
            || die "Could not set the previous wrapper aside."
    fi
    /bin/mv -f "$staged_wrapper" "$wrapper" \
        || die "Could not install the wrapper."

    [ "$(sha256_file "$helper" || :)" = "$staged_helper_hash" ] \
        && [ "$(sha256_file "$wrapper" || :)" = "$staged_wrapper_hash" ] \
        || die "The installed runtime changed during the upgrade."

    upgrade_committed=true
    # If either hash write fails the executables are new but their recorded
    # state is stale; re-running upgrade-runtime repairs exactly that.
    write_private_file "$helper_hash_file" "$staged_helper_hash"
    write_private_file "$wrapper_hash_file" "$staged_wrapper_hash"
    write_private_file "$install_state_root/upgraded-at-utc" \
        "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')"
    trap - 0 1 2 15
    cleanup_upgrade

    device_label=$(read_device_label || :)
    printf '%s\n' \
        "runtime: upgraded" \
        "previous-runtime: $previous_state" \
        "credentials: retained" \
        "device: ${device_label:-unset}" \
        "anonymous-attempts: retained" \
        "hooks: unchanged" \
        "next: no restart and no renewed Codex trust are needed"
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

    # This evidence only means anything before any Hook is live, so both hosts
    # are checked; otherwise an already-notifying install could be used to
    # justify itself after the fact.
    path_exists "$codex_hook_file" \
        && die "~/.codex/hooks.json already exists; confirmation was not recorded."
    if [ -x /usr/bin/jq ] && [ -f "$claude_hook_file" ] && [ ! -L "$claude_hook_file" ]; then
        case $(claude_hook_occurrences || :) in
            ''|0)
                ;;
            *)
                die "The Claude Code Hook is already installed; confirmation was not recorded."
                ;;
        esac
    fi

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

require_test_evidence() {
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
}

install_codex_hook() {
    require_runtime
    require_test_evidence
    path_exists "$codex_hook_file" \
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
            && [ -f "$codex_hook_file" ] \
            && [ ! -L "$codex_hook_file" ] \
            && [ "$(sha256_file "$codex_hook_file" || :)" = "$hook_hash" ]; then
            /bin/rm -f "$codex_hook_file"
        fi

        if [ "$hook_state_committed" != true ] \
            && [ -n "$hook_hash" ] \
            && is_owned_file_with_mode "$codex_hook_hash_file" 600 \
            && [ "$(/bin/cat "$codex_hook_hash_file")" = "$hook_hash" ]; then
            /bin/rm -f "$codex_hook_hash_file"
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

    /bin/ln "$hook_temporary" "$codex_hook_file" \
        || die "~/.codex/hooks.json appeared during installation; nothing was overwritten."
    hook_installed=true
    /bin/rm -f "$hook_temporary"

    [ "$(sha256_file "$codex_hook_file" || :)" = "$hook_hash" ] \
        || die "The installed Hook changed before ownership state was written."
    write_private_file "$codex_hook_hash_file" "$hook_hash"
    hook_state_committed=true
    trap - 0 1 2 15
    printf '%s\n' \
        "hook-codex: installed" \
        "next: review and trust this single Stop Hook in Codex /hooks"
}

require_jq() {
    [ -x /usr/bin/jq ] \
        || die "/usr/bin/jq is required to edit ~/.claude/settings.json safely."
}

read_device_label() {
    is_owned_file_with_mode "$device_label_file" 600 || return 1
    /bin/cat "$device_label_file"
}

# The label is user-chosen and goes out with every notification, so it is
# bounded and free of control characters before it is ever stored.
set_device_label() {
    [ "$#" -eq 1 ] || die "Usage: manage.sh set-device <label>"
    label=$1
    require_owned_state

    carriage_return=$(printf '\r')
    case $label in
        ''|*'
'*|*"$carriage_return"*|*'	'*)
            die "The device label must be one line without tab characters."
            ;;
    esac
    [ "$label" = "$(printf '%s' "$label" | /usr/bin/sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')" ] \
        || die "The device label must not start or end with whitespace."

    label_characters=$(printf '%s' "$label" | /usr/bin/wc -m | /usr/bin/tr -d ' ')
    [ "$label_characters" -le "$maximum_device_label_characters" ] \
        || die "The device label must be at most $maximum_device_label_characters characters."

    write_private_file "$device_label_file" "$label"
    printf '%s\n' \
        "device: $label" \
        "next: notifications now read \"<host> $label 本轮已结束\""
}

clear_device_label() {
    [ "$#" -eq 0 ] || die "Usage: manage.sh clear-device"
    require_owned_state

    if path_exists "$device_label_file"; then
        is_owned_file_with_mode "$device_label_file" 600 \
            || die "The device label file is unsafe or unowned."
        /bin/rm -f "$device_label_file" \
            || die "Could not remove the device label."
    fi
    printf '%s\n' "device: unset"
}

require_safe_claude_settings() {
    claude_root=${HOME}/.claude
    [ -d "$claude_root" ] && [ ! -L "$claude_root" ] \
        || die "~/.claude must already exist as a real directory."

    if ! path_exists "$claude_hook_file"; then
        (umask 077 && printf '%s\n' '{}' > "$claude_hook_file") \
            || die "Could not create ~/.claude/settings.json."
        /bin/chmod 600 "$claude_hook_file"
    fi

    [ -f "$claude_hook_file" ] && [ ! -L "$claude_hook_file" ] \
        || die "~/.claude/settings.json is not a regular file."
    [ "$(/usr/bin/stat -f '%u' "$claude_hook_file")" = "$(/usr/bin/id -u)" ] \
        || die "~/.claude/settings.json is not owned by the current user."
    /usr/bin/jq -e 'type == "object"' "$claude_hook_file" > /dev/null 2>&1 \
        || die "~/.claude/settings.json is not a JSON object; refusing to edit it."
}

claude_hook_occurrences() {
    /usr/bin/jq \
        --arg command "$hook_command" \
        '[(.hooks.Stop // [])[] | (.hooks // [])[] | select(.command == $command)] | length' \
        "$claude_hook_file" 2> /dev/null
}

backup_claude_settings() {
    # The Hook can outlive the runtime, so fall back to a backup beside the
    # settings file rather than recreating an uninstalled support tree.
    if is_owned_directory_with_mode "$install_state_root" 700; then
        backup_root=$claude_settings_backup_root
        /bin/mkdir -p "$backup_root" \
            || die "Could not prepare the settings backup directory."
        /bin/chmod 700 "$backup_root"
    else
        backup_root=${HOME}/.claude
    fi

    backup_path=$(
        /usr/bin/mktemp \
            "$backup_root/settings.json.notifier-backup.$(/bin/date -u '+%Y%m%dT%H%M%SZ').XXXXXX"
    ) || die "Could not create a settings backup file."
    /bin/cp "$claude_hook_file" "$backup_path" \
        || die "Could not back up ~/.claude/settings.json."
    /bin/chmod 600 "$backup_path" \
        || die "Could not protect the settings backup."
    printf '%s\n' "$backup_path"
}

# Proves the only difference between the two files is this notifier's entry:
# after removing that entry from each, the documents must be identical.
require_claude_settings_only_differ_by_hook() {
    candidate=$1
    verify_root=$(
        /usr/bin/mktemp -d "${TMPDIR:-/tmp}/codex-telegram-notifier-verify.XXXXXX"
    ) || die "Could not create a verification directory."
    verify_before=$verify_root/before.json
    verify_after=$verify_root/after.json

    verify_status=0
    /usr/bin/jq -S --arg command "$hook_command" \
        "$claude_hook_removal_filter" "$claude_hook_file" > "$verify_before" \
        || verify_status=1
    if [ "$verify_status" -eq 0 ]; then
        /usr/bin/jq -S --arg command "$hook_command" \
            "$claude_hook_removal_filter" "$candidate" > "$verify_after" \
            || verify_status=1
    fi
    if [ "$verify_status" -eq 0 ]; then
        /usr/bin/diff -q "$verify_before" "$verify_after" > /dev/null 2>&1 \
            || verify_status=2
    fi
    /bin/rm -rf "$verify_root"

    case $verify_status in
        0)
            return 0
            ;;
        2)
            die "The prepared settings file changes settings outside this Hook; nothing was applied."
            ;;
        *)
            die "The settings files could not be compared; nothing was applied."
            ;;
    esac
}

install_claude_hook() {
    require_runtime
    require_test_evidence
    require_jq
    require_safe_claude_settings

    occurrences=$(claude_hook_occurrences) \
        || die "Could not inspect ~/.claude/settings.json."
    case $occurrences in
        0)
            ;;
        1)
            printf '%s\n' "hook-claude: already installed"
            return 0
            ;;
        *)
            die "~/.claude/settings.json lists this Hook more than once; not editing it."
            ;;
    esac

    settings_mode=$(/usr/bin/stat -f '%Lp' "$claude_hook_file") \
        || die "Could not read the settings file mode."
    settings_temporary=$claude_root/.codex-telegram-notifier-settings.$$
    path_exists "$settings_temporary" \
        && die "A temporary settings path already exists."

    cleanup_claude_hook_install() {
        if [ -f "$settings_temporary" ] && [ ! -L "$settings_temporary" ]; then
            /bin/rm -f "$settings_temporary"
        fi
    }
    trap cleanup_claude_hook_install 0 1 2 15

    backup_path=$(backup_claude_settings)

    (
        umask 077
        /usr/bin/jq \
            --arg command "$hook_command" \
            --argjson timeout "$hook_timeout" \
            '.hooks = ((.hooks // {})
                | .Stop = ((.Stop // [])
                    + [{hooks: [{type: "command", command: $command, timeout: $timeout}]}]))' \
            "$claude_hook_file" > "$settings_temporary"
    ) || die "Could not prepare the merged settings file."

    /usr/bin/jq -e 'type == "object"' "$settings_temporary" > /dev/null 2>&1 \
        || die "The prepared settings file is not a valid JSON object."
    merged_occurrences=$(
        /usr/bin/jq \
            --arg command "$hook_command" \
            '[(.hooks.Stop // [])[] | (.hooks // [])[] | select(.command == $command)] | length' \
            "$settings_temporary" 2> /dev/null
    ) || die "Could not inspect the prepared settings file."
    [ "$merged_occurrences" = "1" ] \
        || die "The prepared settings file does not list this Hook exactly once."
    require_claude_settings_only_differ_by_hook "$settings_temporary"

    /bin/chmod "$settings_mode" "$settings_temporary" \
        || die "Could not restore the settings file mode."
    /bin/mv -f "$settings_temporary" "$claude_hook_file" \
        || die "Could not apply the merged settings file."
    trap - 0 1 2 15

    write_private_file "$claude_hook_marker_file" "$hook_command"
    printf '%s\n' \
        "hook-claude: installed" \
        "backup: $backup_path" \
        "next: restart Claude Code so the new Stop Hook is loaded"
}

uninstall_claude_hook() {
    require_jq

    if ! path_exists "$claude_hook_file"; then
        printf '%s\n' "hook-claude: already absent"
        return 0
    fi
    [ -f "$claude_hook_file" ] && [ ! -L "$claude_hook_file" ] \
        || die "~/.claude/settings.json is not a regular file."
    /usr/bin/jq -e 'type == "object"' "$claude_hook_file" > /dev/null 2>&1 \
        || die "~/.claude/settings.json is not a JSON object; refusing to edit it."

    occurrences=$(claude_hook_occurrences) \
        || die "Could not inspect ~/.claude/settings.json."
    if [ "$occurrences" = "0" ]; then
        if path_exists "$claude_hook_marker_file"; then
            /bin/rm -f "$claude_hook_marker_file"
        fi
        printf '%s\n' "hook-claude: already absent"
        return 0
    fi

    claude_root=${HOME}/.claude
    settings_mode=$(/usr/bin/stat -f '%Lp' "$claude_hook_file") \
        || die "Could not read the settings file mode."
    settings_temporary=$claude_root/.codex-telegram-notifier-settings.$$
    path_exists "$settings_temporary" \
        && die "A temporary settings path already exists."

    cleanup_claude_hook_uninstall() {
        if [ -f "$settings_temporary" ] && [ ! -L "$settings_temporary" ]; then
            /bin/rm -f "$settings_temporary"
        fi
    }
    trap cleanup_claude_hook_uninstall 0 1 2 15

    backup_path=$(backup_claude_settings)

    (
        umask 077
        /usr/bin/jq --arg command "$hook_command" \
            "$claude_hook_removal_filter" "$claude_hook_file" > "$settings_temporary"
    ) || die "Could not prepare the reduced settings file."

    /usr/bin/jq -e 'type == "object"' "$settings_temporary" > /dev/null 2>&1 \
        || die "The prepared settings file is not a valid JSON object."
    require_claude_settings_only_differ_by_hook "$settings_temporary"

    /bin/chmod "$settings_mode" "$settings_temporary" \
        || die "Could not restore the settings file mode."
    /bin/mv -f "$settings_temporary" "$claude_hook_file" \
        || die "Could not apply the reduced settings file."
    trap - 0 1 2 15

    if path_exists "$claude_hook_marker_file"; then
        /bin/rm -f "$claude_hook_marker_file"
    fi
    printf '%s\n' \
        "hook-claude: removed" \
        "backup: $backup_path" \
        "next: restart Claude Code so the Stop Hook is unloaded"
}

check_status() {
    overall=0
    codex_hook_present=false
    claude_hook_present=false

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
        device_label=$(read_device_label || :)
        if [ -n "$device_label" ]; then
            printf '%s\n' "device: $device_label"
        else
            printf '%s\n' "device: unset"
        fi
    else
        printf '%s\n' "runtime: modified-or-unowned" "credentials: unchecked"
        overall=1
    fi

    if ! path_exists "$codex_hook_file"; then
        printf '%s\n' "hook-codex: missing"
    elif [ -f "$codex_hook_hash_file" ] \
        && file_matches_state "$codex_hook_file" "$codex_hook_hash_file" 600; then
        printf '%s\n' "hook-codex: installed"
        codex_hook_present=true
    elif [ -f "$codex_hook_hash_file" ]; then
        printf '%s\n' "hook-codex: modified"
        overall=1
    else
        printf '%s\n' "hook-codex: unowned"
        overall=1
    fi

    if ! [ -x /usr/bin/jq ]; then
        printf '%s\n' "hook-claude: unchecked-no-jq"
        overall=1
    elif ! path_exists "$claude_hook_file"; then
        printf '%s\n' "hook-claude: missing"
    elif [ ! -f "$claude_hook_file" ] || [ -L "$claude_hook_file" ]; then
        printf '%s\n' "hook-claude: unsafe-target"
        overall=1
    else
        claude_occurrences=$(claude_hook_occurrences || :)
        case $claude_occurrences in
            0)
                printf '%s\n' "hook-claude: missing"
                ;;
            1)
                printf '%s\n' "hook-claude: installed"
                claude_hook_present=true
                ;;
            [0-9]*)
                printf '%s\n' "hook-claude: duplicated"
                overall=1
                ;;
            *)
                printf '%s\n' "hook-claude: unreadable"
                overall=1
                ;;
        esac
    fi

    # At least one host must be wired up for the installation to be useful.
    if [ "$codex_hook_present" != true ] && [ "$claude_hook_present" != true ]; then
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

    claude_hook_installed=false
    if [ -x /usr/bin/jq ] && [ -f "$claude_hook_file" ] && [ ! -L "$claude_hook_file" ]; then
        claude_occurrences=$(claude_hook_occurrences || :)
        case $claude_occurrences in
            ''|0)
                ;;
            *)
                claude_hook_installed=true
                ;;
        esac
    fi

    if ! path_exists "$support_root" && ! path_exists "$codex_hook_file"; then
        if [ "$claude_hook_installed" = true ]; then
            uninstall_claude_hook
            return 0
        fi
        printf '%s\n' "uninstall: already absent"
        return 0
    fi

    require_owned_state
    preflight_uninstall_file "$helper" "$helper_hash_file" 700 "The Helper"
    preflight_uninstall_file "$wrapper" "$wrapper_hash_file" 700 "The wrapper"
    if path_exists "$codex_hook_file" || [ -f "$codex_hook_hash_file" ]; then
        preflight_uninstall_file "$codex_hook_file" "$codex_hook_hash_file" 600 "The Hook"
    fi

    if [ "$purge" = true ]; then
        delete_helper=$(credential_delete_helper) \
            || die "No verified Helper is available to delete the two exact credentials."
        delete_result=$("$delete_helper" delete-credentials 2> /dev/null || :)
        [ "$delete_result" = "deleted" ] \
            || die "Credential deletion failed; uninstall stopped before removing files."
    fi

    # Only reached once every owned path passed its preflight, so a failed
    # uninstall never leaves the shared settings file half-edited.
    if [ "$claude_hook_installed" = true ]; then
        uninstall_claude_hook
    fi

    if path_exists "$codex_hook_file"; then
        /bin/rm -f "$codex_hook_file"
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
    upgrade-runtime)
        upgrade_runtime "$@"
        ;;
    doctor)
        doctor "$@"
        ;;
    configure)
        configure "$@"
        ;;
    set-device)
        set_device_label "$@"
        ;;
    clear-device)
        clear_device_label "$@"
        ;;
    test)
        [ "$#" -eq 0 ] || die "Usage: manage.sh test"
        test_message
        ;;
    confirm-test-visible)
        confirm_test_visible "$@"
        ;;
    install-hook)
        [ "$#" -eq 1 ] || die "Usage: manage.sh install-hook codex|claude"
        case $1 in
            codex)
                install_codex_hook
                ;;
            claude)
                install_claude_hook
                ;;
            *)
                die "Usage: manage.sh install-hook codex|claude"
                ;;
        esac
        ;;
    uninstall-hook)
        [ "$#" -eq 1 ] || die "Usage: manage.sh uninstall-hook claude"
        case $1 in
            claude)
                uninstall_claude_hook
                ;;
            codex)
                die "Remove the Codex Hook with manage.sh uninstall; it owns ~/.codex/hooks.json."
                ;;
            *)
                die "Usage: manage.sh uninstall-hook claude"
                ;;
        esac
        ;;
    check)
        [ "$#" -eq 0 ] || die "Usage: manage.sh check"
        check_status
        ;;
    uninstall)
        uninstall "$@"
        ;;
    *)
        die "Usage: manage.sh doctor|plan|install-runtime|upgrade-runtime|configure|set-device <label>|clear-device|test|confirm-test-visible|install-hook <host>|uninstall-hook claude|check|uninstall"
        ;;
esac
