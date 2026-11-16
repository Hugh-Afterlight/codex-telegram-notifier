#!/bin/sh

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/../.." && pwd)
cd "$repo_root"

validation_root=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/codex-v0-personal-validation.XXXXXX")
/bin/chmod 700 "$validation_root"

cleanup() {
    /bin/rm -rf "$validation_root"
}
trap cleanup 0 1 2 15

wrapper=scripts/v0-personal/run-personal-notifier.sh
manager=scripts/v0-personal/manage.sh
public_tree_checker=scripts/v0-personal/check-public-tree.sh

echo "Checking public shell syntax and source-tree safety…"
/bin/sh -n "$wrapper"
/bin/sh -n "$manager"
/bin/sh -n "$script_dir/upgrade-here.sh"
/bin/sh -n "$public_tree_checker"
/bin/sh -n "$0"
/bin/sh "$public_tree_checker"

echo "Building the personal Helper (debug)…"
swift build --product codex-personal-notifier-helper
debug_bin_dir=$(swift build --product codex-personal-notifier-helper --show-bin-path)
helper=$debug_bin_dir/codex-personal-notifier-helper

echo "Running Swift tests with offline transports and credential stores…"
swift_test_log=$validation_root/swift-test.log
if /usr/bin/xcrun --find xctest > /dev/null 2>&1; then
    if swift test > "$swift_test_log" 2>&1; then
        :
    else
        /bin/cat "$swift_test_log" >&2
        exit 1
    fi
else
    clt_frameworks=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
    clt_libraries=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
    clt_testing_plugins=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
    [ -d "$clt_frameworks/Testing.framework" ] \
        || { echo "Swift Testing is unavailable in the active developer tools." >&2; exit 1; }

    set -- \
        --enable-swift-testing \
        --disable-xctest \
        -Xswiftc -F \
        -Xswiftc "$clt_frameworks" \
        -Xlinker -F \
        -Xlinker "$clt_frameworks" \
        -Xlinker -framework \
        -Xlinker Testing \
        -Xlinker -rpath \
        -Xlinker "$clt_frameworks" \
        -Xlinker -rpath \
        -Xlinker "$clt_libraries"
    if [ -d "$clt_testing_plugins" ]; then
        set -- "$@" -Xswiftc -plugin-path -Xswiftc "$clt_testing_plugins"
    fi

    if swift test "$@" \
        > "$swift_test_log" 2>&1
    then
        :
    else
        /bin/cat "$swift_test_log" >&2
        exit 1
    fi
fi
/bin/cat "$swift_test_log"
for expected_suite in \
    'Suite "Personal Stop notifier" passed' \
    'Suite "Personal credential store" passed' \
    'Suite "Personal Telegram client" passed'
do
    /usr/bin/grep -F "$expected_suite" "$swift_test_log" > /dev/null \
        || { echo "An expected personal test suite did not run." >&2; exit 1; }
done
/usr/bin/grep -F \
    'Test run with 38 tests in 4 suites passed' \
    "$swift_test_log" > /dev/null \
    || { echo "The runtime test summary was not exactly 38 tests / 4 suites passed." >&2; exit 1; }
if /usr/bin/grep -Eiq 'Test .* (skipped|disabled)' "$swift_test_log"; then
    echo "A personal test was skipped or disabled." >&2
    exit 1
fi

test_sources='
Tests/PersonalNotifierTests/PersonalNotifierTests.swift
Tests/PersonalNotifierTests/PersonalCredentialTests.swift
Tests/PersonalNotifierTests/PersonalTelegramClientTests.swift
'
declared_test_count=$(
    /usr/bin/grep -h '^[[:space:]]*@Test' $test_sources \
        | /usr/bin/wc -l \
        | /usr/bin/tr -d ' '
)
declared_suite_count=$(
    /usr/bin/grep -h '^[[:space:]]*@Suite' $test_sources \
        | /usr/bin/wc -l \
        | /usr/bin/tr -d ' '
)
[ "$declared_test_count" = 28 ] \
    || { echo "Expected exactly 28 personal tests, found $declared_test_count." >&2; exit 1; }
[ "$declared_suite_count" = 3 ] \
    || { echo "Expected exactly 3 personal suites, found $declared_suite_count." >&2; exit 1; }
printf '%s\n' "Personal test contract: 28 tests / 3 suites."

echo "Building the personal Helper (release)…"
swift build -c release --product codex-personal-notifier-helper

assert_neutral_output() {
    output_file=$1
    error_file=$2
    [ "$(/usr/bin/wc -c < "$output_file" | /usr/bin/tr -d ' ')" = "3" ] \
        || { echo "Neutral output was not exactly three bytes." >&2; exit 1; }
    [ "$(/usr/bin/wc -l < "$output_file" | /usr/bin/tr -d ' ')" = "1" ] \
        || { echo "Neutral output was not exactly one line." >&2; exit 1; }
    [ "$(/bin/cat "$output_file")" = "{}" ] \
        || { echo "Neutral output was not an empty JSON object." >&2; exit 1; }
    [ ! -s "$error_file" ] \
        || { echo "A neutral process wrote unexpected stderr." >&2; exit 1; }
}

echo "Checking real Helper neutrality without entering Keychain or network paths…"
direct_home=$validation_root/direct-helper-home
/bin/mkdir -p "$direct_home"

run_direct_helper() {
    input=$1
    name=$2
    printf '%s' "$input" \
        | HOME="$direct_home" "$helper" \
            > "$validation_root/$name.out" \
            2> "$validation_root/$name.err"
    assert_neutral_output \
        "$validation_root/$name.out" \
        "$validation_root/$name.err"
}

run_direct_helper '{' direct-malformed
run_direct_helper \
    '{"session_id":"fictional","turn_id":"fictional","hook_event_name":"Stop","stop_hook_active":true}' \
    direct-continuation

if /usr/bin/dd if=/dev/zero bs=262145 count=1 2> /dev/null \
    | HOME="$direct_home" "$helper" \
        > "$validation_root/direct-oversized.out" \
        2> "$validation_root/direct-oversized.err"; then
    :
else
    echo "The Helper returned non-zero for oversized Hook input." >&2
    exit 1
fi
assert_neutral_output \
    "$validation_root/direct-oversized.out" \
    "$validation_root/direct-oversized.err"

run_wrapper() {
    test_home=$1
    input=$2
    name=$3
    printf '%s' "$input" \
        | HOME="$test_home" /bin/sh "$wrapper" \
            > "$validation_root/$name.out" \
            2> "$validation_root/$name.err"
    assert_neutral_output \
        "$validation_root/$name.out" \
        "$validation_root/$name.err"
}

valid_input='{"session_id":"fictional-validation-session","turn_id":"fictional-validation-turn","cwd":"/Users/example/Fictional Validation Project","hook_event_name":"Stop","stop_hook_active":false}'

echo "Checking wrapper failure isolation…"
missing_home=$validation_root/missing-helper-home
/bin/mkdir -p "$missing_home"
run_wrapper "$missing_home" "$valid_input" wrapper-missing

failure_home=$validation_root/failing-helper-home
failure_bin="$failure_home/Library/Application Support/Codex Telegram Notifier/bin"
/bin/mkdir -p "$failure_bin"
failure_helper=$failure_bin/codex-personal-notifier-helper
{
    printf '%s\n' '#!/bin/sh'
    printf '%s\n' '/bin/cat > /dev/null 2> /dev/null || :'
    printf '%s\n' 'exit 23'
} > "$failure_helper"
/bin/chmod 700 "$failure_helper"
run_wrapper "$failure_home" "$valid_input" wrapper-failure

timeout_home=$validation_root/timeout-helper-home
timeout_bin="$timeout_home/Library/Application Support/Codex Telegram Notifier/bin"
/bin/mkdir -p "$timeout_bin"
timeout_helper=$timeout_bin/codex-personal-notifier-helper
{
    printf '%s\n' '#!/bin/sh'
    printf '%s\n' "trap '' TERM"
    printf '%s\n' 'exec /bin/sleep 10'
} > "$timeout_helper"
/bin/chmod 700 "$timeout_helper"

/usr/bin/python3 - "$wrapper" "$timeout_home" "$valid_input" <<'PY'
import os
import subprocess
import sys
import time

wrapper, test_home, hook_input = sys.argv[1:]
environment = os.environ.copy()
environment["HOME"] = test_home

started = time.monotonic()
completed = subprocess.run(
    ["/bin/sh", wrapper],
    input=hook_input.encode("utf-8"),
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    env=environment,
    timeout=4,
    check=False,
)
elapsed = time.monotonic() - started

if completed.returncode != 0:
    raise SystemExit("Wrapper returned a non-zero exit code")
if completed.stdout != b"{}\n" or completed.stderr != b"":
    raise SystemExit("Wrapper timeout path was not neutral")
if not 2.0 <= elapsed < 2.85:
    raise SystemExit(
        f"Wrapper KILL watchdog took {elapsed:.3f}s; expected 2.00-2.85s"
    )
PY

echo "Preparing fake Swift, 1Password and Helper commands…"
fake_tools=$validation_root/fake-tools
fake_source_bin=$fake_tools/source-bin
/bin/mkdir -p "$fake_source_bin"

fake_swift=$fake_tools/swift
{
    printf '%s\n' '#!/bin/sh'
    printf '%s\n' 'case " $* " in'
    printf '%s\n' '  *" --show-bin-path "*)'
    printf '%s\n' '    script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)'
    printf '%s\n' '    printf "%s\n" "$script_dir/source-bin"'
    printf '%s\n' '    ;;'
    printf '%s\n' 'esac'
    printf '%s\n' 'exit 0'
} > "$fake_swift"
/bin/chmod 700 "$fake_swift"

fake_op=$fake_tools/op
{
    printf '%s\n' '#!/bin/sh'
    printf '%s\n' '[ "$#" -eq 2 ] && [ "$1" = "read" ] || exit 1'
    printf '%s\n' ': > "${HOME}/fake-op-invoked"'
    printf '%s\n' 'case $2 in'
    printf '%s\n' '  op://Fake/Notifier/bot-token) printf "%s%s%s\n" "123456789" ":" "FICTIONAL_fake_token_1234567890" ;;'
    printf '%s\n' '  op://Fake/Notifier/chat-target) printf "%s\n" "fictional-chat-value" ;;'
    printf '%s\n' '  *) exit 1 ;;'
    printf '%s\n' 'esac'
} > "$fake_op"
/bin/chmod 700 "$fake_op"

fake_source_helper=$fake_source_bin/codex-personal-notifier-helper
{
    printf '%s\n' '#!/bin/sh'
    printf '%s\n' 'set -eu'
    printf '%s\n' 'flags="${HOME}/Library/Application Support/Codex Telegram Notifier/v0-personal/fake-credential-flags"'
    printf '%s\n' 'command_name=${1:-hook}'
    printf '%s\n' 'case $command_name in'
    printf '%s\n' '  credential-import)'
    printf '%s\n' '    [ "$#" -eq 2 ] || { printf "%s\n" unavailable; exit 1; }'
    printf '%s\n' '    IFS= read -r ignored_value || { printf "%s\n" unavailable; exit 1; }'
    printf '%s\n' '    [ -n "$ignored_value" ] || { printf "%s\n" unavailable; exit 1; }'
    printf '%s\n' '    /bin/mkdir -p "$flags"'
    printf '%s\n' '    /bin/chmod 700 "$flags"'
    printf '%s\n' '    case $2 in'
    printf '%s\n' '      bot-token) : > "$flags/bot-token" ;;'
    printf '%s\n' '      chat-target) : > "$flags/chat-target" ;;'
    printf '%s\n' '      *) printf "%s\n" unavailable; exit 1 ;;'
    printf '%s\n' '    esac'
    printf '%s\n' '    printf "%s\n" stored'
    printf '%s\n' '    ;;'
    printf '%s\n' '  check)'
    printf '%s\n' '    if [ -f "$flags/bot-token" ] && [ -f "$flags/chat-target" ]; then'
    printf '%s\n' '      printf "%s\n" configured'
    printf '%s\n' '    else'
    printf '%s\n' '      printf "%s\n" missing'
    printf '%s\n' '    fi'
    printf '%s\n' '    ;;'
    printf '%s\n' '  test)'
    printf '%s\n' '    : > "${HOME}/fake-test-invoked"'
    printf '%s\n' '    if [ -f "$flags/bot-token" ] && [ -f "$flags/chat-target" ]; then'
    printf '%s\n' '      printf "%s\n" accepted'
    printf '%s\n' '    else'
    printf '%s\n' '      printf "%s\n" not_configured'
    printf '%s\n' '      exit 1'
    printf '%s\n' '    fi'
    printf '%s\n' '    ;;'
    printf '%s\n' '  delete-credentials)'
    printf '%s\n' '    if [ -f "$flags/fail-delete" ]; then'
    printf '%s\n' '      printf "%s\n" unavailable'
    printf '%s\n' '      exit 1'
    printf '%s\n' '    fi'
    printf '%s\n' '    /bin/rm -f "$flags/bot-token" "$flags/chat-target"'
    printf '%s\n' '    printf "%s\n" deleted'
    printf '%s\n' '    ;;'
    printf '%s\n' '  hook)'
    printf '%s\n' '    /bin/cat > /dev/null 2> /dev/null || :'
    printf '%s\n' '    printf "{}\n"'
    printf '%s\n' '    ;;'
    printf '%s\n' '  *) printf "%s\n" unavailable; exit 1 ;;'
    printf '%s\n' 'esac'
} > "$fake_source_helper"
/bin/chmod 700 "$fake_source_helper"

fake_path=$fake_tools:/usr/bin:/bin:/usr/sbin:/sbin
bot_reference=op://Fake/Notifier/bot-token
chat_reference=op://Fake/Notifier/chat-target

run_manage() {
    test_home=$1
    shift
    HOME="$test_home" PATH="$fake_path" /bin/sh "$manager" "$@"
}

install_fake_runtime() {
    test_home=$1
    /bin/mkdir -p "$test_home/.codex"
    run_manage "$test_home" install-runtime
}

configure_and_test_fake_runtime() {
    test_home=$1
    run_manage "$test_home" configure "$bot_reference" "$chat_reference"
    run_manage "$test_home" test
    accepted_visible_marker="$test_home/Library/Application Support/Codex Telegram Notifier/v0-personal/install-state/test-user-confirmed-visible"
    if run_manage \
        "$test_home" \
        confirm-test-visible \
        --after-result-unknown \
        --confirm-exact-test-message-visible \
        > /dev/null 2>&1; then
        echo "User-visible fallback evidence was recorded over API accepted evidence." >&2
        exit 1
    fi
    [ ! -e "$accepted_visible_marker" ] \
        || { echo "API accepted evidence created a user-visible fallback marker." >&2; exit 1; }
    run_manage "$test_home" install-hook codex
}

echo "Checking fake-HOME environment report…"
doctor_home=$validation_root/doctor-home
/bin/mkdir -p "$doctor_home"
doctor_output=$(run_manage "$doctor_home" doctor 2>&1 || :)
for expected_line in 'runtime: missing' 'credentials: unchecked' 'hook-codex: missing'; do
    printf '%s\n' "$doctor_output" | /usr/bin/grep -Fx "$expected_line" > /dev/null \
        || { echo "doctor did not report $expected_line on a bare HOME." >&2; exit 1; }
done
printf '%s\n' "$doctor_output" | /usr/bin/grep -F 'remedy: install it: manage.sh install-runtime' > /dev/null \
    || { echo "doctor did not offer a remedy for a missing runtime." >&2; exit 1; }
printf '%s\n' "$doctor_output" | /usr/bin/grep -E '^findings: [1-9]' > /dev/null \
    || { echo "doctor did not count findings on a bare HOME." >&2; exit 1; }
if run_manage "$doctor_home" doctor > /dev/null 2>&1; then
    echo "doctor exited zero despite findings." >&2
    exit 1
fi
[ ! -e "$doctor_home/Library" ] \
    || { echo "doctor created state; it must stay read-only." >&2; exit 1; }

echo "Checking fake-HOME plan and fail-closed preflights…"
plan_home=$validation_root/plan-home
/bin/mkdir -p "$plan_home"
plan_output=$(run_manage "$plan_home" plan)
printf '%s\n' "$plan_output" \
    | /usr/bin/grep -F 'runtime-preflight: ready' > /dev/null
printf '%s\n' "$plan_output" \
    | /usr/bin/grep -F 'hook-codex-preflight: ready' > /dev/null

existing_support_home=$validation_root/existing-support-home
existing_support="$existing_support_home/Library/Application Support/Codex Telegram Notifier"
/bin/mkdir -p "$existing_support"
printf '%s\n' sentinel > "$existing_support/sentinel"
if run_manage "$existing_support_home" install-runtime > /dev/null 2>&1; then
    echo "install-runtime overwrote an existing support target." >&2
    exit 1
fi
[ "$(/bin/cat "$existing_support/sentinel")" = sentinel ] \
    || { echo "Existing support content changed." >&2; exit 1; }

existing_hook_home=$validation_root/existing-hook-home
/bin/mkdir -p "$existing_hook_home/.codex"
printf '%s\n' '{"existing":true}' > "$existing_hook_home/.codex/hooks.json"
if run_manage "$existing_hook_home" install-runtime > /dev/null 2>&1; then
    echo "install-runtime accepted an existing user Hook file." >&2
    exit 1
fi
[ ! -e "$existing_hook_home/Library/Application Support/Codex Telegram Notifier" ] \
    || { echo "A blocked preflight left a runtime behind." >&2; exit 1; }

echo "Checking failed credential cleanup never makes a false safety claim…"
cleanup_home=$validation_root/cleanup-failure-home
install_fake_runtime "$cleanup_home"
cleanup_root="$cleanup_home/Library/Application Support/Codex Telegram Notifier"
cleanup_flags=$cleanup_root/v0-personal/fake-credential-flags
/bin/mkdir -p "$cleanup_flags"
/bin/chmod 700 "$cleanup_flags"
: > "$cleanup_flags/fail-delete"
/bin/chmod 600 "$cleanup_flags/fail-delete"
if run_manage \
    "$cleanup_home" \
    configure \
    "$bot_reference" \
    op://Fake/Notifier/missing \
    > "$validation_root/cleanup-failure.out" \
    2> "$validation_root/cleanup-failure.err"; then
    echo "A partial credential import unexpectedly succeeded." >&2
    exit 1
fi
/usr/bin/grep -F \
    'Credential cleanup could not be verified; one or both items may remain.' \
    "$validation_root/cleanup-failure.err" > /dev/null \
    || { echo "A cleanup failure made an unsafe or unclear claim." >&2; exit 1; }
[ -f "$cleanup_flags/bot-token" ] \
    || { echo "The cleanup-failure double did not retain the partial item." >&2; exit 1; }
/bin/rm -f "$cleanup_flags/fail-delete"
run_manage "$cleanup_home" uninstall --purge --confirm-purge

echo "Checking explicit user-visible evidence after an unknown API result…"
visible_home=$validation_root/user-visible-home
install_fake_runtime "$visible_home"
visible_root="$visible_home/Library/Application Support/Codex Telegram Notifier"
visible_state=$visible_root/v0-personal/install-state
visible_marker=$visible_state/test-user-confirmed-visible
visible_accepted_marker=$visible_state/test-accepted

if run_manage "$visible_home" confirm-test-visible > /dev/null 2>&1; then
    echo "User-visible confirmation accepted missing flags." >&2
    exit 1
fi
if run_manage \
    "$visible_home" \
    confirm-test-visible \
    --after-result-unknown \
    > /dev/null 2>&1; then
    echo "User-visible confirmation accepted one missing flag." >&2
    exit 1
fi
if run_manage \
    "$visible_home" \
    confirm-test-visible \
    --after-result-unknown \
    --wrong-confirmation \
    > /dev/null 2>&1; then
    echo "User-visible confirmation accepted an incorrect flag." >&2
    exit 1
fi
[ ! -e "$visible_marker" ] \
    || { echo "Invalid confirmation flags created evidence." >&2; exit 1; }

if run_manage \
    "$visible_home" \
    confirm-test-visible \
    --after-result-unknown \
    --confirm-exact-test-message-visible \
    > /dev/null 2>&1; then
    echo "User-visible confirmation accepted missing credentials." >&2
    exit 1
fi
[ ! -e "$visible_marker" ] \
    || { echo "Missing credentials created user-visible evidence." >&2; exit 1; }

run_manage "$visible_home" configure "$bot_reference" "$chat_reference"
/bin/rm -f "$visible_home/fake-op-invoked" "$visible_home/fake-test-invoked"

printf '%s\n' '{"existing":true}' > "$visible_home/.codex/hooks.json"
/bin/chmod 600 "$visible_home/.codex/hooks.json"
if run_manage \
    "$visible_home" \
    confirm-test-visible \
    --after-result-unknown \
    --confirm-exact-test-message-visible \
    > /dev/null 2>&1; then
    echo "User-visible confirmation ignored an existing Hook." >&2
    exit 1
fi
[ ! -e "$visible_marker" ] \
    || { echo "An existing Hook still allowed confirmation evidence." >&2; exit 1; }
/bin/rm -f "$visible_home/.codex/hooks.json"

run_manage \
    "$visible_home" \
    confirm-test-visible \
    --after-result-unknown \
    --confirm-exact-test-message-visible \
    > "$validation_root/visible-confirm.out" \
    2> "$validation_root/visible-confirm.err"
[ "$(/bin/cat "$validation_root/visible-confirm.out")" \
    = "test-evidence: user-confirmed-visible-after-result-unknown" ] \
    || { echo "User-visible confirmation output was not the exact safe status." >&2; exit 1; }
[ ! -s "$validation_root/visible-confirm.err" ] \
    || { echo "Successful user-visible confirmation wrote stderr." >&2; exit 1; }
if /usr/bin/grep -Eiq 'accepted' "$validation_root/visible-confirm.out"; then
    echo "User-visible confirmation was mislabeled as API accepted." >&2
    exit 1
fi
[ -f "$visible_marker" ] && [ ! -L "$visible_marker" ] \
    || { echo "User-visible confirmation did not create a regular marker." >&2; exit 1; }
[ "$(/usr/bin/stat -f '%u' "$visible_marker")" = "$(/usr/bin/id -u)" ] \
    || { echo "User-visible marker owner was incorrect." >&2; exit 1; }
[ "$(/usr/bin/stat -f '%Lp' "$visible_marker")" = 600 ] \
    || { echo "User-visible marker mode was not 0600." >&2; exit 1; }
[ "$(/bin/cat "$visible_marker")" = visible-after-result-unknown-v1 ] \
    || { echo "User-visible marker content was incorrect." >&2; exit 1; }
[ ! -e "$visible_accepted_marker" ] \
    || { echo "User-visible confirmation forged API accepted evidence." >&2; exit 1; }
[ ! -e "$visible_home/fake-op-invoked" ] \
    && [ ! -e "$visible_home/fake-test-invoked" ] \
    || { echo "User-visible confirmation invoked 1Password or the test/network path." >&2; exit 1; }

printf '%s\n' modified > "$visible_marker"
/bin/chmod 600 "$visible_marker"
if run_manage "$visible_home" install-hook codex > /dev/null 2>&1; then
    echo "Hook installation accepted modified user-visible evidence." >&2
    exit 1
fi
[ ! -e "$visible_home/.codex/hooks.json" ] \
    || { echo "Modified evidence left a Hook behind." >&2; exit 1; }

printf '%s\n' visible-after-result-unknown-v1 > "$visible_marker"
/bin/chmod 644 "$visible_marker"
if run_manage "$visible_home" install-hook codex > /dev/null 2>&1; then
    echo "Hook installation accepted user-visible evidence with mode drift." >&2
    exit 1
fi
[ ! -e "$visible_home/.codex/hooks.json" ] \
    || { echo "Mode-drifted evidence left a Hook behind." >&2; exit 1; }

/bin/rm -f "$visible_marker"
visible_symlink_target=$validation_root/visible-marker-target
printf '%s\n' visible-after-result-unknown-v1 > "$visible_symlink_target"
/bin/chmod 600 "$visible_symlink_target"
/bin/ln -s "$visible_symlink_target" "$visible_marker"
if run_manage "$visible_home" install-hook codex > /dev/null 2>&1; then
    echo "Hook installation accepted symlinked user-visible evidence." >&2
    exit 1
fi
[ ! -e "$visible_home/.codex/hooks.json" ] \
    || { echo "Symlinked evidence left a Hook behind." >&2; exit 1; }

/bin/rm -f "$visible_marker"
run_manage \
    "$visible_home" \
    confirm-test-visible \
    --after-result-unknown \
    --confirm-exact-test-message-visible \
    > /dev/null
run_manage "$visible_home" install-hook codex
[ ! -e "$visible_home/fake-op-invoked" ] \
    && [ ! -e "$visible_home/fake-test-invoked" ] \
    || { echo "The user-visible Hook path invoked 1Password or test/network." >&2; exit 1; }
run_manage "$visible_home" uninstall --purge --confirm-purge

echo "Checking a new configuration invalidates an earlier accepted test…"
reconfigure_home=$validation_root/reconfigure-home
install_fake_runtime "$reconfigure_home"
run_manage "$reconfigure_home" configure "$bot_reference" "$chat_reference"
run_manage "$reconfigure_home" test
reconfigure_root="$reconfigure_home/Library/Application Support/Codex Telegram Notifier"
reconfigure_marker=$reconfigure_root/v0-personal/install-state/test-accepted
reconfigure_visible_marker=$reconfigure_root/v0-personal/install-state/test-user-confirmed-visible
[ -f "$reconfigure_marker" ] \
    || { echo "The first accepted test marker was missing." >&2; exit 1; }
printf '%s\n' visible-after-result-unknown-v1 > "$reconfigure_visible_marker"
/bin/chmod 600 "$reconfigure_visible_marker"
HOME="$reconfigure_home" \
    "$reconfigure_root/bin/codex-personal-notifier-helper" \
    delete-credentials > /dev/null
run_manage "$reconfigure_home" configure "$bot_reference" "$chat_reference"
[ ! -e "$reconfigure_marker" ] \
    || { echo "A new configuration retained a stale test marker." >&2; exit 1; }
[ ! -e "$reconfigure_visible_marker" ] \
    || { echo "A new configuration retained stale user-visible evidence." >&2; exit 1; }
run_manage "$reconfigure_home" uninstall --purge --confirm-purge

echo "Checking Hook rollback when ownership-state persistence fails…"
hook_rollback_home=$validation_root/hook-rollback-home
install_fake_runtime "$hook_rollback_home"
run_manage "$hook_rollback_home" configure "$bot_reference" "$chat_reference"
run_manage "$hook_rollback_home" test
hook_rollback_root="$hook_rollback_home/Library/Application Support/Codex Telegram Notifier"
hook_rollback_hash=$hook_rollback_root/v0-personal/install-state/hook.sha256
/bin/mkdir "$hook_rollback_hash"
/bin/chmod 700 "$hook_rollback_hash"
if run_manage "$hook_rollback_home" install-hook codex > /dev/null 2>&1; then
    echo "Hook installation ignored an unsafe ownership-state target." >&2
    exit 1
fi
[ ! -e "$hook_rollback_home/.codex/hooks.json" ] \
    || { echo "A failed Hook transaction left the Hook installed." >&2; exit 1; }
/bin/rmdir "$hook_rollback_hash"
run_manage "$hook_rollback_home" uninstall --purge --confirm-purge

echo "Checking complete fake-HOME install, configure, test, Hook and default uninstall…"
default_home=$validation_root/default-uninstall-home
install_fake_runtime "$default_home"

installed_root="$default_home/Library/Application Support/Codex Telegram Notifier"
installed_helper=$installed_root/bin/codex-personal-notifier-helper
installed_wrapper=$installed_root/bin/run-personal-notifier.sh
installed_state=$installed_root/v0-personal/install-state

[ "$(/usr/bin/stat -f '%Lp' "$installed_root")" = 700 ] \
    || { echo "Support root mode was not 0700." >&2; exit 1; }
[ "$(/usr/bin/stat -f '%Lp' "$installed_helper")" = 700 ] \
    || { echo "Installed Helper mode was not 0700." >&2; exit 1; }
[ "$(/usr/bin/stat -f '%Lp' "$installed_wrapper")" = 700 ] \
    || { echo "Installed wrapper mode was not 0700." >&2; exit 1; }
[ "$(/usr/bin/stat -f '%Lp' "$installed_state")" = 700 ] \
    || { echo "Install-state mode was not 0700." >&2; exit 1; }

configure_and_test_fake_runtime "$default_home"
installed_hook=$default_home/.codex/hooks.json
[ "$(/usr/bin/stat -f '%Lp' "$installed_hook")" = 600 ] \
    || { echo "Installed Hook mode was not 0600." >&2; exit 1; }

/usr/bin/python3 - "$installed_hook" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    value = json.load(handle)

commands = value["hooks"]["Stop"][0]["hooks"]
if len(commands) != 1:
    raise SystemExit("Installed Hook must contain one command")
if commands[0] != {
    "type": "command",
    "command": '/bin/sh "$HOME/Library/Application Support/Codex Telegram Notifier/bin/run-personal-notifier.sh"',
    "timeout": 3,
}:
    raise SystemExit("Installed Hook contract changed")
if set(value["hooks"]) != {"Stop"}:
    raise SystemExit("Installed Hook contains a non-Stop event")
PY

check_output=$(run_manage "$default_home" check)
printf '%s\n' "$check_output" | /usr/bin/grep -Fx 'runtime: installed' > /dev/null
printf '%s\n' "$check_output" | /usr/bin/grep -Fx 'credentials: configured' > /dev/null
printf '%s\n' "$check_output" | /usr/bin/grep -Fx 'hook-codex: installed' > /dev/null

/bin/chmod 755 "$installed_helper"
unsafe_runtime_check=$(run_manage "$default_home" check 2>&1 || :)
printf '%s\n' "$unsafe_runtime_check" \
    | /usr/bin/grep -Fx 'runtime: modified-or-unowned' > /dev/null \
    || { echo "Runtime mode drift was not detected." >&2; exit 1; }
/bin/chmod 700 "$installed_helper"

/bin/chmod 755 "$installed_root/v0-personal/attempts"
unsafe_attempts_check=$(run_manage "$default_home" check 2>&1 || :)
printf '%s\n' "$unsafe_attempts_check" \
    | /usr/bin/grep -Fx 'runtime: modified-or-unowned' > /dev/null \
    || { echo "Anonymous-attempt directory mode drift was not detected." >&2; exit 1; }
/bin/chmod 700 "$installed_root/v0-personal/attempts"

/bin/chmod 644 "$installed_hook"
unsafe_hook_check=$(run_manage "$default_home" check 2>&1 || :)
printf '%s\n' "$unsafe_hook_check" \
    | /usr/bin/grep -Fx 'hook-codex: modified' > /dev/null \
    || { echo "Hook mode drift was not detected." >&2; exit 1; }
/bin/chmod 600 "$installed_hook"

printf '%s\n' changed >> "$installed_wrapper"
if run_manage "$default_home" uninstall > /dev/null 2>&1; then
    echo "Uninstall removed a modified owned file." >&2
    exit 1
fi
[ -f "$installed_hook" ] && [ -f "$installed_helper" ] \
    || { echo "Fail-closed uninstall partially removed the installation." >&2; exit 1; }
/bin/cp "$wrapper" "$installed_wrapper"
/bin/chmod 700 "$installed_wrapper"

attempts=$installed_root/v0-personal/attempts
printf '%s\n' anonymous > "$attempts/fictional-marker"
/bin/chmod 600 "$attempts/fictional-marker"
run_manage "$default_home" uninstall

[ ! -e "$installed_hook" ] \
    || { echo "Default uninstall retained the Hook." >&2; exit 1; }
[ ! -e "$installed_helper" ] && [ ! -e "$installed_wrapper" ] \
    || { echo "Default uninstall retained runtime executables." >&2; exit 1; }
[ -f "$attempts/fictional-marker" ] \
    || { echo "Default uninstall removed anonymous attempts." >&2; exit 1; }
[ -f "$installed_root/v0-personal/fake-credential-flags/bot-token" ] \
    && [ -f "$installed_root/v0-personal/fake-credential-flags/chat-target" ] \
    || { echo "Default uninstall removed retained credentials in the fake store." >&2; exit 1; }

run_manage "$default_home" uninstall --purge --confirm-purge
[ ! -e "$installed_root" ] \
    || { echo "A later explicit purge retained the owned support root." >&2; exit 1; }

echo "Checking explicit fake-HOME purge boundaries…"
purge_home=$validation_root/purge-home
install_fake_runtime "$purge_home"
configure_and_test_fake_runtime "$purge_home"
purge_root="$purge_home/Library/Application Support/Codex Telegram Notifier"
run_manage "$purge_home" uninstall --purge --confirm-purge

[ ! -e "$purge_home/.codex/hooks.json" ] \
    || { echo "Purge retained the owned Hook." >&2; exit 1; }
[ ! -e "$purge_root" ] \
    || { echo "Purge retained the owned support root." >&2; exit 1; }

echo "Checking fake-HOME in-place runtime upgrade…"
upgrade_home=$validation_root/upgrade-home
install_fake_runtime "$upgrade_home"
configure_and_test_fake_runtime "$upgrade_home"
run_manage "$upgrade_home" set-device 'Mac mini' > /dev/null

upgrade_root="$upgrade_home/Library/Application Support/Codex Telegram Notifier"
upgrade_helper=$upgrade_root/bin/codex-personal-notifier-helper
upgrade_state=$upgrade_root/v0-personal/install-state
upgrade_attempts=$upgrade_root/v0-personal/attempts
printf '%s\n' anonymous > "$upgrade_attempts/fictional-marker"
/bin/chmod 600 "$upgrade_attempts/fictional-marker"
before_helper_hash=$(/usr/bin/shasum -a 256 "$upgrade_helper" | /usr/bin/awk '{print $1}')

# A changed source build must actually reach the installed executable.
printf '%s\n' '# fictional upgrade marker' >> "$fake_source_helper"

upgrade_output=$(run_manage "$upgrade_home" upgrade-runtime)
printf '%s\n' "$upgrade_output" | /usr/bin/grep -Fx 'runtime: upgraded' > /dev/null \
    || { echo "upgrade-runtime did not report an upgrade." >&2; exit 1; }
printf '%s\n' "$upgrade_output" | /usr/bin/grep -Fx 'previous-runtime: intact' > /dev/null \
    || { echo "upgrade-runtime misreported an intact previous runtime." >&2; exit 1; }
printf '%s\n' "$upgrade_output" | /usr/bin/grep -Fx 'device: Mac mini' > /dev/null \
    || { echo "upgrade-runtime did not retain the device label." >&2; exit 1; }

after_helper_hash=$(/usr/bin/shasum -a 256 "$upgrade_helper" | /usr/bin/awk '{print $1}')
[ "$before_helper_hash" != "$after_helper_hash" ] \
    || { echo "upgrade-runtime left the previous Helper installed." >&2; exit 1; }
[ "$(/usr/bin/stat -f '%Lp' "$upgrade_helper")" = 700 ] \
    || { echo "The upgraded Helper mode was not 0700." >&2; exit 1; }
[ -f "$upgrade_state/test-accepted" ] \
    || { echo "upgrade-runtime discarded the Telegram test evidence." >&2; exit 1; }
[ -f "$upgrade_state/device-label" ] \
    || { echo "upgrade-runtime discarded the device label." >&2; exit 1; }
[ -f "$upgrade_attempts/fictional-marker" ] \
    || { echo "upgrade-runtime discarded anonymous attempts." >&2; exit 1; }
[ -f "$upgrade_home/.codex/hooks.json" ] \
    || { echo "upgrade-runtime removed the installed Codex Hook." >&2; exit 1; }
[ -f "$upgrade_root/v0-personal/fake-credential-flags/bot-token" ] \
    || { echo "upgrade-runtime discarded retained credentials." >&2; exit 1; }
/usr/bin/find "$upgrade_root/bin" -name '.upgrade-*' -o -name '.previous-*' \
    | /usr/bin/grep . > /dev/null \
    && { echo "upgrade-runtime left staging files behind." >&2; exit 1; }
run_manage "$upgrade_home" check | /usr/bin/grep -Fx 'runtime: installed' > /dev/null \
    || { echo "check did not accept the upgraded runtime." >&2; exit 1; }

# A drifted runtime is repaired rather than refused.
printf '%s\n' 'drift' >> "$upgrade_helper"
drift_output=$(run_manage "$upgrade_home" upgrade-runtime)
printf '%s\n' "$drift_output" | /usr/bin/grep -Fx 'previous-runtime: drifted' > /dev/null \
    || { echo "upgrade-runtime did not report a drifted previous runtime." >&2; exit 1; }
run_manage "$upgrade_home" check | /usr/bin/grep -Fx 'runtime: installed' > /dev/null \
    || { echo "upgrade-runtime did not repair a drifted runtime." >&2; exit 1; }

# A failing build must leave the working runtime exactly as it was.
intact_helper_hash=$(/usr/bin/shasum -a 256 "$upgrade_helper" | /usr/bin/awk '{print $1}')
/bin/mv "$fake_swift" "$fake_swift.disabled"
{
    printf '%s\n' '#!/bin/sh'
    printf '%s\n' 'exit 1'
} > "$fake_swift"
/bin/chmod 700 "$fake_swift"
if run_manage "$upgrade_home" upgrade-runtime > /dev/null 2>&1; then
    echo "upgrade-runtime succeeded despite a failing build." >&2
    exit 1
fi
/bin/mv -f "$fake_swift.disabled" "$fake_swift"
[ "$(/usr/bin/shasum -a 256 "$upgrade_helper" | /usr/bin/awk '{print $1}')" \
    = "$intact_helper_hash" ] \
    || { echo "A failed upgrade replaced the installed Helper." >&2; exit 1; }
run_manage "$upgrade_home" check | /usr/bin/grep -Fx 'runtime: installed' > /dev/null \
    || { echo "A failed upgrade left the runtime inconsistent." >&2; exit 1; }

run_manage "$upgrade_home" uninstall --purge --confirm-purge > /dev/null

echo "Checking fake-HOME device-label boundaries…"
device_home=$validation_root/device-home
install_fake_runtime "$device_home"
device_label_file="$device_home/Library/Application Support/Codex Telegram Notifier/v0-personal/install-state/device-label"

[ ! -e "$device_label_file" ] \
    || { echo "A fresh install already carried a device label." >&2; exit 1; }
run_manage "$device_home" check 2>&1 | /usr/bin/grep -Fx 'device: unset' > /dev/null \
    || { echo "check did not report an unset device label." >&2; exit 1; }

run_manage "$device_home" set-device 'Mac mini' > /dev/null
[ "$(/bin/cat "$device_label_file")" = 'Mac mini' ] \
    || { echo "The stored device label did not match the requested value." >&2; exit 1; }
[ "$(/usr/bin/stat -f '%Lp' "$device_label_file")" = 600 ] \
    || { echo "The device label file mode was not 0600." >&2; exit 1; }
run_manage "$device_home" check 2>&1 | /usr/bin/grep -Fx 'device: Mac mini' > /dev/null \
    || { echo "check did not report the stored device label." >&2; exit 1; }

for unsafe_label in '' '   ' 'a-label-that-is-far-too-long-for-one-line'; do
    if run_manage "$device_home" set-device "$unsafe_label" > /dev/null 2>&1; then
        echo "set-device accepted an unsafe label." >&2
        exit 1
    fi
done
[ "$(/bin/cat "$device_label_file")" = 'Mac mini' ] \
    || { echo "A refused label still replaced the stored device label." >&2; exit 1; }

printf '%s' 'Mac
mini' > "$validation_root/newline-label"
if run_manage "$device_home" set-device "$(/bin/cat "$validation_root/newline-label")" \
    > /dev/null 2>&1; then
    echo "set-device accepted a multi-line label." >&2
    exit 1
fi

run_manage "$device_home" clear-device > /dev/null
[ ! -e "$device_label_file" ] \
    || { echo "clear-device retained the device label." >&2; exit 1; }
run_manage "$device_home" uninstall --purge --confirm-purge > /dev/null

echo "Checking fake-HOME Claude Code settings-merge boundaries…"
claude_home=$validation_root/claude-home
install_fake_runtime "$claude_home"
run_manage "$claude_home" configure "$bot_reference" "$chat_reference"
run_manage "$claude_home" test
/bin/mkdir -p "$claude_home/.claude"
claude_settings=$claude_home/.claude/settings.json
claude_settings_original=$validation_root/claude-settings-original.json

/usr/bin/python3 - "$claude_settings" <<'PY'
import json
import sys

original = {
    "tui": "fullscreen",
    "enabledPlugins": {"fictional-plugin@fictional-market": True},
    "hooks": {
        "PostToolUse": [
            {
                "matcher": "Write",
                "hooks": [{"type": "command", "command": "/usr/bin/true"}],
            }
        ],
        "Stop": [{"hooks": [{"type": "command", "command": "/usr/bin/true"}]}],
    },
}
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(original, handle, indent=2)
PY
/bin/cp "$claude_settings" "$claude_settings_original"

run_manage "$claude_home" install-hook claude > /dev/null

/usr/bin/python3 - "$claude_settings" "$claude_settings_original" <<'PY'
import json
import sys

notifier_command = (
    '/bin/sh "$HOME/Library/Application Support/Codex Telegram Notifier'
    '/bin/run-personal-notifier.sh"'
)

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    merged = json.load(handle)
with open(sys.argv[2], "r", encoding="utf-8") as handle:
    original = json.load(handle)

for key in ("tui", "enabledPlugins"):
    if merged.get(key) != original.get(key):
        raise SystemExit(f"Merging the Hook changed the unrelated key {key}")
if merged["hooks"]["PostToolUse"] != original["hooks"]["PostToolUse"]:
    raise SystemExit("Merging the Hook changed an unrelated hook event")

stop = merged["hooks"]["Stop"]
if len(stop) != 2:
    raise SystemExit("Merging the Hook did not append exactly one Stop group")
if stop[0] != original["hooks"]["Stop"][0]:
    raise SystemExit("Merging the Hook rewrote an unrelated Stop group")
if stop[1] != {
    "hooks": [
        {"type": "command", "command": notifier_command, "timeout": 3}
    ]
}:
    raise SystemExit("Merged Claude Code Hook contract changed")
PY

repeat_output=$(run_manage "$claude_home" install-hook claude)
printf '%s\n' "$repeat_output" \
    | /usr/bin/grep -Fx 'hook-claude: already installed' > /dev/null \
    || { echo "A repeated Claude Hook install was not idempotent." >&2; exit 1; }

claude_check=$(run_manage "$claude_home" check)
printf '%s\n' "$claude_check" | /usr/bin/grep -Fx 'hook-claude: installed' > /dev/null \
    || { echo "check did not report the installed Claude Hook." >&2; exit 1; }

run_manage "$claude_home" uninstall-hook claude > /dev/null
/usr/bin/python3 - "$claude_settings" "$claude_settings_original" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    reduced = json.load(handle)
with open(sys.argv[2], "r", encoding="utf-8") as handle:
    original = json.load(handle)

if reduced != original:
    raise SystemExit("Removing the Claude Hook did not restore the original settings")
PY

# An installed Claude Code Hook must also block after-the-fact evidence.
run_manage "$claude_home" install-hook claude > /dev/null
if run_manage \
    "$claude_home" \
    confirm-test-visible \
    --after-result-unknown \
    --confirm-exact-test-message-visible \
    > /dev/null 2>&1; then
    echo "User-visible evidence was recorded while a Claude Hook was live." >&2
    exit 1
fi
[ ! -e "$claude_home/Library/Application Support/Codex Telegram Notifier/v0-personal/install-state/test-user-confirmed-visible" ] \
    || { echo "A refused confirmation still wrote a user-visible marker." >&2; exit 1; }
run_manage "$claude_home" uninstall-hook claude > /dev/null

printf '%s\n' '[]' > "$claude_settings"
if run_manage "$claude_home" install-hook claude > /dev/null 2>&1; then
    echo "install-hook claude accepted a settings file that is not an object." >&2
    exit 1
fi
[ "$(/bin/cat "$claude_settings")" = "[]" ] \
    || { echo "A refused Claude Hook install still edited the settings file." >&2; exit 1; }

run_manage "$claude_home" uninstall --purge --confirm-purge > /dev/null

echo "Checking repository privacy and execution boundaries…"
production_personal_files='
Sources/TaskMonitorCore/Personal/PersonalNotifier.swift
Sources/TaskMonitorCore/Personal/PersonalAttemptLedger.swift
Sources/TaskMonitorCore/Personal/PersonalKeychainStore.swift
Sources/TaskMonitorCore/Personal/PersonalTelegramClient.swift
Sources/PersonalNotifierHelper/main.swift
scripts/v0-personal/run-personal-notifier.sh
scripts/v0-personal/manage.sh
scripts/v0-personal/upgrade-here.sh
'

existing_production_files=
for candidate in $production_personal_files; do
    if [ -f "$candidate" ]; then
        existing_production_files="$existing_production_files $candidate"
    fi
done

if printf '%s\n' "$existing_production_files" \
    | /usr/bin/xargs /usr/bin/grep -En \
        'transcript_path|last_assistant_message|tool_input|tool_response'; then
    echo "Production personal code reads a forbidden Codex content field." >&2
    exit 1
fi

shell_boundary_files='
scripts/v0-personal/run-personal-notifier.sh
scripts/v0-personal/manage.sh
scripts/v0-personal/upgrade-here.sh
'
if printf '%s\n' "$shell_boundary_files" \
    | /usr/bin/xargs /usr/bin/grep -En \
        '(^|[^[:alnum:]_])(curl|wget|nc|security)([^[:alnum:]_]|$)|URLSession|SecItem'; then
    echo "A shell management path can bypass the installed Helper boundary." >&2
    exit 1
fi

/bin/sh "$public_tree_checker"

echo "Public v0 offline validation passed. Only fake HOME, fake 1Password, fake Helper and URLProtocol doubles were used."
