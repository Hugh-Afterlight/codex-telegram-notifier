# First-Time Setup

The install steps in the [README](../README.md) assume you already have a Telegram bot and both values stored in 1Password. This page covers how to get there, and the mistakes that are easy to make on the way.

Run this first — it names every missing prerequisite and its remedy in one pass:

```sh
./scripts/v0-personal/manage.sh doctor
```

`doctor` is read-only. It reports `findings: 0` when the machine is ready.

## 1. Create the Telegram bot

1. Open Telegram and start a chat with `@BotFather`.
2. Send `/newbot` and follow the prompts. You choose a display name and a unique username ending in `bot`.
3. BotFather replies with the **bot token**, shaped like `123456789:AA...`.

Treat that token as a password: it authorizes anything the bot can do.

## 2. Store the token in 1Password

Put it in 1Password **through the 1Password app**, not through a terminal command. A token typed on a command line is recorded in shell history and can appear in process listings.

1. Create an item — an *API Credential* works well. Name it whatever you like.
2. Put the token in a concealed field. Note the vault name, item name, and field name; together they form the reference `op://<vault>/<item>/<field>`.

## 3. Start a chat with your bot, then find the chat target

The bot can only message a chat it has seen. Open Telegram, find your bot, and send it any message.

The **chat target** is the numeric id of that conversation. To read it without ever displaying the token:

```sh
op read "op://<vault>/<item>/<token-field>" \
  | sed 's|^|url = "https://api.telegram.org/bot|; s|$|/getUpdates"|' \
  | curl -sS --config - \
  | jq '[.result[]? | (.message // .channel_post).chat.id] | unique'
```

This pipes the token straight into `curl` through a config file on standard input, so it never becomes a command argument. The output is a list of chat ids — normally exactly one. A negative number means a group or channel, which is fine.

Nothing is returned if the bot has no recent messages: Telegram keeps updates for about 24 hours, so send the bot a message and retry.

Store that id in 1Password as a second concealed field, again through the app. You now have both references the installer needs.

## 4. Common stumbles

| Symptom | Cause and fix |
| --- | --- |
| `The 1Password CLI is unavailable.` | `op` is not installed or not on `PATH`. There is no alternative path: `configure` accepts only `op://` references |
| `op read` fails or picks the wrong vault | Several 1Password accounts are configured, so the reference is ambiguous. Prefix the command: `OP_ACCOUNT=<account> ./scripts/v0-personal/manage.sh configure ...`. `doctor` reports how many accounts it found |
| `test: result_unknown` | The request went out but no confirmation arrived within the 1.5-second budget — usually a cold connection, not a failure. Run `test` once more; it commonly returns `accepted`. Only if it stays unknown, check Telegram and use `confirm-test-visible` |
| `Safe Telegram test evidence is required before Hook installation.` | `test` has not returned `accepted` yet. The Hook install is deliberately gated on proof that delivery works |
| The Hook is installed but nothing arrives | The host has not loaded or trusted it. Claude Code loads Hooks when a session starts, so restart it. Codex requires manual trust: `/hooks` in the CLI, **Settings → Hooks** in the desktop app |
| Notifications stop after reinstalling | Codex binds trust to a hash of the command. A changed command string has to be trusted again |

## 5. Confirming it works without watching Telegram

Delivery results are deliberately not stored, so `check` cannot prove a message arrived. There is still a local signal: every notified round leaves one anonymous marker.

```sh
ls -1lT "$HOME/Library/Application Support/Codex Telegram Notifier/v0-personal/attempts"
```

A new marker appearing right after a turn ends means the Hook fired. No new marker means the host never called it — which points at loading or trust, not at Telegram.

With several Macs, give each one a label so the notifications name their machine:

```sh
./scripts/v0-personal/manage.sh set-device 'MacBook'
```

## Related documents

- [README](../README.md)
- [Architecture](architecture.md)
- [Configuration and secrets](variables.md)
- [Load-bearing flows](flows.md)
