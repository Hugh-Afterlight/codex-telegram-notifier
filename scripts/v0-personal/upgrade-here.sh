#!/bin/sh

set -eu

# One command that brings an already-installed personal notifier on this Mac up
# to the current source: validate, upgrade the runtime in place, name the
# machine, then prove the result with one live notification.
#
# It exists because updating several machines otherwise means retyping a block
# of quoted shell, which breaks as soon as anything retypes or re-quotes it.
#
# Usage:
#   ./scripts/v0-personal/upgrade-here.sh              # name the Mac from hw.model
#   ./scripts/v0-personal/upgrade-here.sh 'Studio'     # name it explicitly

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
manager=$script_dir/manage.sh
validator=$script_dir/validate-offline.sh
wrapper="${HOME:-}/Library/Application Support/Codex Telegram Notifier/bin/run-personal-notifier.sh"

die() {
    printf '%s\n' "$1" >&2
    exit 1
}

[ -f "$manager" ] && [ ! -L "$manager" ] \
    || die "manage.sh is missing next to this script."
[ -f "$validator" ] && [ ! -L "$validator" ] \
    || die "validate-offline.sh is missing next to this script."
[ "$#" -le 1 ] \
    || die "Usage: upgrade-here.sh [device-label]"

# The label is either given explicitly or derived from the hardware model.
# hw.model is a product identifier such as Macmini9,1, so it never carries the
# owner's name the way the macOS computer name does.
if [ "$#" -eq 1 ]; then
    device_label=$1
else
    hardware=$(/usr/sbin/sysctl -n hw.model 2> /dev/null || :)
    case $hardware in
        Macmini*)
            device_label='Mac mini'
            ;;
        MacBook*)
            device_label='MacBook'
            ;;
        MacStudio*|Mac13*|Mac14*|Mac15*|Mac16*)
            die "This Mac model is not mapped to a label. Pass one: upgrade-here.sh 'Studio'"
            ;;
        *)
            die "Could not name this Mac from hw.model. Pass one: upgrade-here.sh 'My Mac'"
            ;;
    esac
fi

printf '%s\n' "== 1/4 offline validation =="
/bin/sh "$validator" > /dev/null \
    || die "Offline validation failed; nothing was changed. Run validate-offline.sh directly to see why."
printf '%s\n' "offline-validation: passed"

printf '%s\n' "== 2/4 in-place runtime upgrade =="
/bin/sh "$manager" upgrade-runtime

printf '%s\n' "== 3/4 device label =="
/bin/sh "$manager" set-device "$device_label"

printf '%s\n' "== 4/4 status =="
/bin/sh "$manager" check

[ -f "$wrapper" ] && [ ! -L "$wrapper" ] \
    || die "The installed wrapper is missing; the upgrade did not complete."

# A fixed fictional path keeps the notification obviously a verification and
# keeps this JSON free of anything that would need escaping.
verification=$(
    printf '%s' '{"session_id":"upgrade-here","prompt_id":"upgrade-here-round","cwd":"/upgrade-verification","hook_event_name":"Stop","stop_hook_active":false}' \
        | /bin/sh "$wrapper"
)
[ "$verification" = "{}" ] \
    || die "The wrapper did not return neutral output."

printf '%s\n' \
    "verification: one notification was attempted" \
    "expect in Telegram: <host> $device_label 本轮已结束 / 项目：upgrade-verification" \
    "note: delivery is never confirmed locally; check Telegram to be sure"
