#!/bin/sh

# This Hook adapter is deliberately silent except for one neutral JSON object.
# Helper absence, failure or timeout must never change the Antigravity turn.

home_directory=${HOME:-}
helper="$home_directory/Library/Application Support/Antigravity Telegram Notifier/bin/antigravity-personal-notifier-helper"

finish_neutrally() {
    /bin/cat > /dev/null 2> /dev/null || :
    printf '{}\n'
    exit 0
}

run_helper_neutrally() {
    exec 3<&0 || finish_neutrally

    "$1" <&3 > /dev/null 2> /dev/null &
    helper_pid=$!
    exec 3<&-

    (
        /bin/sleep 2
        /bin/kill -TERM "$helper_pid" 2> /dev/null || exit 0
        /bin/sleep 0.25
        /bin/kill -KILL "$helper_pid" 2> /dev/null || :
    ) > /dev/null 2>&1 &
    watchdog_pid=$!

    wait "$helper_pid" > /dev/null 2>&1 || :
    /bin/kill "$watchdog_pid" 2> /dev/null || :
    wait "$watchdog_pid" > /dev/null 2>&1 || :
    finish_neutrally
}

if [ -n "$home_directory" ] \
    && [ -f "$helper" ] \
    && [ ! -L "$helper" ] \
    && [ -x "$helper" ]; then
    run_helper_neutrally "$helper"
fi

finish_neutrally
