#!/bin/sh

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/../.." && pwd)
cd "$repo_root"

validation_root=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/antigravity-v0-validation.XXXXXX")
/bin/chmod 700 "$validation_root"

cleanup() {
    /bin/rm -rf "$validation_root"
}
trap cleanup 0 1 2 15

wrapper=scripts/v0-antigravity/run-antigravity-notifier.sh
manager=scripts/v0-antigravity/manage.sh
public_tree_checker=scripts/v0-personal/check-public-tree.sh

echo "Checking shell syntax and public source-tree safety…"
/bin/sh -n "$wrapper"
/bin/sh -n "$manager"
/bin/sh -n "$public_tree_checker"
/bin/sh -n "$0"
/bin/sh "$public_tree_checker"

echo "Building the Antigravity Helper (debug)…"
swift build --product antigravity-personal-notifier-helper
debug_bin_dir=$(swift build --product antigravity-personal-notifier-helper --show-bin-path)
helper=$debug_bin_dir/antigravity-personal-notifier-helper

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
    'Suite "Antigravity Stop notifier" passed' \
    'Suite "Personal Stop notifier" passed' \
    'Suite "Personal credential store" passed' \
    'Suite "Personal Telegram client" passed'
do
    /usr/bin/grep -F "$expected_suite" "$swift_test_log" > /dev/null \
        || { echo "An expected test suite did not run: $expected_suite" >&2; exit 1; }
done
/usr/bin/grep -F \
    'Test run with 38 tests in 4 suites passed' \
    "$swift_test_log" > /dev/null \
    || { echo "The runtime test summary was not exactly 38 tests / 4 suites passed." >&2; exit 1; }

echo "Building the Antigravity Helper (release)…"
swift build -c release --product antigravity-personal-notifier-helper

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
    '{"hookEventName":"Stop","conversationId":"fictional","executionNum":0,"terminationReason":"USER_CANCELED","fullyIdle":true,"continuationActive":false}' \
    direct-canceled
run_direct_helper \
    '{"hookEventName":"Stop","conversationId":"fictional","executionNum":0,"terminationReason":"NO_TOOL_CALL","fullyIdle":true,"continuationActive":true}' \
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

valid_input='{"hookEventName":"Stop","conversationId":"fictional-agy-conv","executionNum":0,"terminationReason":"NO_TOOL_CALL","fullyIdle":true,"continuationActive":false,"workspacePaths":["/Users/example/Fictional Project"]}'

echo "Checking wrapper failure isolation…"
missing_home=$validation_root/missing-helper-home
/bin/mkdir -p "$missing_home"
run_wrapper "$missing_home" "$valid_input" wrapper-missing

failure_home=$validation_root/failing-helper-home
failure_bin="$failure_home/Library/Application Support/Antigravity Telegram Notifier/bin"
/bin/mkdir -p "$failure_bin"
failure_helper=$failure_bin/antigravity-personal-notifier-helper
{
    printf '%s\n' '#!/bin/sh'
    printf '%s\n' '/bin/cat > /dev/null 2> /dev/null || :'
    printf '%s\n' 'exit 23'
} > "$failure_helper"
/bin/chmod 700 "$failure_helper"
run_wrapper "$failure_home" "$valid_input" wrapper-failure

timeout_home=$validation_root/timeout-helper-home
timeout_bin="$timeout_home/Library/Application Support/Antigravity Telegram Notifier/bin"
/bin/mkdir -p "$timeout_bin"
timeout_helper=$timeout_bin/antigravity-personal-notifier-helper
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

fake_source_helper=$fake_source_bin/antigravity-personal-notifier-helper
{
    printf '%s\n' '#!/bin/sh'
    printf '%s\n' 'set -eu'
    printf '%s\n' 'flags="${HOME}/Library/Application Support/Antigravity Telegram Notifier/v0-personal/fake-credential-flags"'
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

echo "Checking fake-HOME clean create + check + uninstall + purge…"
clean_home=$validation_root/clean-home
/bin/mkdir -p "$clean_home/.gemini/config"
plan_out=$(run_manage "$clean_home" plan --device "Mac mini")
printf '%s\n' "$plan_out" | /usr/bin/grep -Fx 'runtime-preflight: ready' > /dev/null
printf '%s\n' "$plan_out" | /usr/bin/grep -Fx 'hook-preflight: ready-create' > /dev/null

run_manage "$clean_home" install-runtime --device "Mac mini"
run_manage "$clean_home" configure "$bot_reference" "$chat_reference"
run_manage "$clean_home" test
run_manage "$clean_home" install-hook

[ "$(/usr/bin/stat -f '%Lp' "$clean_home/.gemini/config/hooks.json")" = 600 ] \
    || { echo "Created hooks.json mode was not 0600." >&2; exit 1; }

/usr/bin/python3 - "$clean_home/.gemini/config/hooks.json" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    data = json.load(handle)

if set(data.keys()) != {"antigravity-telegram-notifier"}:
    raise SystemExit("Unexpected top-level keys in created hooks.json")
entry = data["antigravity-telegram-notifier"]
if set(entry.keys()) != {"SessionStart", "PreInvocation", "Stop"}:
    raise SystemExit("Unexpected events in hooks.json entry")
PY

check_out=$(run_manage "$clean_home" check)
printf '%s\n' "$check_out" | /usr/bin/grep -Fx 'runtime: installed' > /dev/null
printf '%s\n' "$check_out" | /usr/bin/grep -Fx 'device-label: Mac mini' > /dev/null
printf '%s\n' "$check_out" | /usr/bin/grep -Fx 'credentials: configured' > /dev/null
printf '%s\n' "$check_out" | /usr/bin/grep -Fx 'hook: installed' > /dev/null

run_manage "$clean_home" uninstall
[ ! -e "$clean_home/.gemini/config/hooks.json" ] \
    || { echo "Created hooks.json was not removed on uninstall." >&2; exit 1; }
run_manage "$clean_home" uninstall --purge --confirm-purge
[ ! -e "$clean_home/Library/Application Support/Antigravity Telegram Notifier" ] \
    || { echo "Purge retained owned support root." >&2; exit 1; }

echo "Checking fake-HOME safe merge & non-destructive uninstall with pre-existing hooks.json…"
merge_home=$validation_root/merge-home
/bin/mkdir -p "$merge_home/.gemini/config"
cat <<'JSON' > "$merge_home/.gemini/config/hooks.json"
{
  "other-user-hook": {
    "Stop": [
      {
        "type": "command",
        "command": "echo keep-me",
        "timeout": 5
      }
    ]
  }
}
JSON
/bin/chmod 600 "$merge_home/.gemini/config/hooks.json"

merge_plan=$(run_manage "$merge_home" plan --device "MacBook")
printf '%s\n' "$merge_plan" | /usr/bin/grep -Fx 'hook-preflight: ready-merge' > /dev/null

run_manage "$merge_home" install-runtime --device "MacBook"
run_manage "$merge_home" configure "$bot_reference" "$chat_reference"
run_manage "$merge_home" test
run_manage "$merge_home" install-hook

/usr/bin/python3 - "$merge_home/.gemini/config/hooks.json" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    data = json.load(handle)

if set(data.keys()) != {"other-user-hook", "antigravity-telegram-notifier"}:
    raise SystemExit("Merged hooks.json lost existing hook or added wrong keys")
PY

run_manage "$merge_home" uninstall
/usr/bin/python3 - "$merge_home/.gemini/config/hooks.json" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    data = json.load(handle)

if set(data.keys()) != {"other-user-hook"}:
    raise SystemExit("Uninstall did not cleanly preserve other-user-hook")
PY
run_manage "$merge_home" uninstall --purge --confirm-purge

echo "Checking repository privacy and execution boundaries…"
production_antigravity_files='
Sources/TaskMonitorCore/Personal/AntigravityNotifier.swift
Sources/AntigravityNotifierHelper/main.swift
scripts/v0-antigravity/run-antigravity-notifier.sh
scripts/v0-antigravity/manage.sh
'

if printf '%s\n' "$production_antigravity_files" \
    | /usr/bin/xargs /usr/bin/grep -En \
        'lastUserInput|transcriptPath|artifactDirectoryPath'; then
    echo "Production Antigravity code references a forbidden content field." >&2
    exit 1
fi

shell_boundary_files='
scripts/v0-antigravity/run-antigravity-notifier.sh
scripts/v0-antigravity/manage.sh
'
if printf '%s\n' "$shell_boundary_files" \
    | /usr/bin/xargs /usr/bin/grep -En \
        '(^|[^[:alnum:]_])(curl|wget|nc|security)([^[:alnum:]_]|$)|URLSession|SecItem'; then
    echo "A shell management path can bypass the installed Helper boundary." >&2
    exit 1
fi

all_antigravity_files="$production_antigravity_files
Package.swift
Tests/PersonalNotifierTests/AntigravityNotifierTests.swift
scripts/v0-antigravity/validate-offline.sh
"

local_user_name=$(/usr/bin/id -un)
machine_path_pattern="/Users/$local_user_name"
credential_shape_pattern='[0-9]{8,10}:[A-Za-z0-9_-]{25,}'

if printf '%s\n' "$production_antigravity_files Package.swift" \
    | /usr/bin/xargs /usr/bin/grep -En "$credential_shape_pattern"; then
    echo "A credential-shaped value entered production Antigravity files." >&2
    exit 1
fi

if printf '%s\n' "$all_antigravity_files" \
    | /usr/bin/xargs /usr/bin/grep -En "$machine_path_pattern"; then
    echo "A machine-specific user path entered Antigravity files." >&2
    exit 1
fi

if printf '%s\n' "$all_antigravity_files" \
    | /usr/bin/xargs /usr/bin/grep -En '[[:blank:]]+$'; then
    echo "Trailing whitespace found in Antigravity files." >&2
    exit 1
fi

echo "Antigravity v0 offline validation passed. Only fake HOME, fake 1Password, fake Helper and URLProtocol doubles were used."
