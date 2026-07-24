# Codex Telegram Notifier

A small, source-only completion reminder for one personal Mac. After a supported user-started Codex root turn reaches `Stop`, it tries once to send a short Telegram message:

```text
Codex 本轮已结束

项目：{safe project name or 无本地项目}
时间：{local time}
```

`Stop` means that the supported Codex turn ended. It does not prove that the user's business goal succeeded.

## Scope

This repository archives the source, tests, setup method, and safety boundaries of the working personal version. It is not:

- a signed or notarized binary release;
- a supported installer for other people or Macs;
- a menu bar app, task dashboard, history viewer, or remote-control tool;
- compatible with another Hook that automatically continues Codex after a root `Stop`;
- a guarantee of delivery or absolute exactly-once behavior.

Only the following environment has been tested:

| Component | Tested value |
| --- | --- |
| macOS | 26.5.2 (`25F84`) |
| Hardware | Apple Silicon (`arm64`) |
| Codex Desktop compatibility baseline | 0.145.0-alpha.30 |
| Swift | 6.3.3 |
| 1Password CLI | 2.32.1 |

The Swift package declares macOS 13 as its deployment target, but that declaration is not a compatibility claim. Other macOS, Codex, Swift, or hardware versions have not been verified.

The offline validator does not invoke `codex --version` or depend on a Codex CLI found on `PATH`.

## How It Works

1. A manually reviewed Codex root `Stop` Hook invokes a small shell wrapper.
2. The wrapper gives the Helper a bounded execution window and always returns neutral `{}` output to Codex.
3. The Helper accepts only `Stop` with `stop_hook_active = false` and valid round identities. Root provenance comes from the installed Hook context; the Helper does not independently authenticate the caller.
4. It hashes the length-separated `session_id + turn_id` and atomically claims one anonymous marker.
5. It reads two exact credentials from macOS Keychain and makes one bounded Telegram `sendMessage` request.
6. Missing configuration, malformed input, duplicate events, Telegram rejection, timeout, or local failure never blocks or continues Codex.

The product does not read `transcript_path`, prompts, answers, tool content, Codex private databases, private logs, or UI pixels.

## Prerequisites

- The tested macOS and Codex environment above.
- Swift 6 and Xcode Command Line Tools.
- A Telegram Bot and chat target owned by you.
- 1Password CLI (`op`) with both values stored as concealed fields.
- No existing notifier support directory and no existing `~/.codex/hooks.json`.

The current setup intentionally refuses to merge with an existing Hook file or an existing notifier installation.

## Validate the Source

Run the offline validation before installing anything:

```sh
./scripts/v0-personal/validate-offline.sh
```

It builds the Helper in debug and release modes, runs 23 tests in 3 suites, exercises fake-HOME installation and rollback paths, uses Keychain and network doubles, checks neutral Hook behavior, and scans the public source boundary. It does not use real Telegram or real credentials.

## Install on the Tested Mac

Review each step before running it. The setup changes local application-support files, two Keychain items, and—only after the test gate—a single user-level Codex Hook.

### 1. Read-only preflight

```sh
./scripts/v0-personal/manage.sh plan
```

Continue only when both preflight results are `ready`. An existing target is a stop condition; the script does not merge or overwrite it.

### 2. Install the owned runtime

```sh
./scripts/v0-personal/manage.sh install-runtime
```

This builds the release Helper, installs the Helper and wrapper under the current user's Application Support directory, and records private owner, mode, and SHA-256 state.

### 3. Import credentials from 1Password

Pass 1Password references, not secret values:

```sh
./scripts/v0-personal/manage.sh configure \
  'op://<vault>/<item>/<bot-token-field>' \
  'op://<vault>/<item>/<chat-target-field>'
```

`manage.sh` runs `op read` and pipes each value through standard input to the installed Helper. The values are stored in two exact macOS Keychain Generic Password items. They are not written to this repository, an environment file, a command argument, or local diagnostic state.

### 4. Send one fixed test message

```sh
./scripts/v0-personal/manage.sh test
```

- If the result is `test: accepted`, continue.
- If the result is `test: result_unknown`, first check Telegram. Only if the exact fixed configuration-test message is visible may you record that separate user-visible evidence:

  ```sh
  ./scripts/v0-personal/manage.sh confirm-test-visible \
    --after-result-unknown \
    --confirm-exact-test-message-visible
  ```

- For rejection, missing configuration, or local failure, stop and diagnose. Do not reinterpret the result or retry automatically.

### 5. Install the single root Stop Hook

```sh
./scripts/v0-personal/manage.sh install-hook
```

The command runs only after safe test evidence exists. It creates one `Stop` command Hook with a three-second Hook timeout and refuses to overwrite an existing Hook file.

### 6. Review and trust the Hook manually

Open Codex `/hooks`, inspect the single `Stop` command and its installed wrapper, then trust it manually. The setup script does not modify Codex private trust data.

### 7. Check safe status

```sh
./scripts/v0-personal/manage.sh check
```

The expected categories are:

```text
runtime: installed
credentials: configured
hook: installed
```

These categories confirm owned local files and credential shape. They do not confirm Codex trust state or prove Telegram delivery.

## Uninstall

Default uninstall removes only the owned Hook, Helper, and wrapper:

```sh
./scripts/v0-personal/manage.sh uninstall
```

It intentionally retains the two Keychain items and anonymous attempt markers.

Explicit purge also deletes those two exact Keychain items and the owned personal state:

```sh
./scripts/v0-personal/manage.sh uninstall --purge --confirm-purge
```

Both paths verify ownership, file type, mode, and recorded hashes before removal. If an installed target has changed or ownership evidence is missing, uninstall stops before deleting anything. An inert Codex trust record may remain after the Hook file is removed.

## Privacy and Delivery Limits

- Telegram receives only the fixed status, a bounded final path component used as the project display name or the fallback, and local time.
- “Safe project name” means structurally bounded, not semantically redacted. A valid but sensitive directory name could still be sent.
- The on-disk attempt marker contains only a schema version and claim time; its filename contains a SHA-256 digest, not the raw Codex identities.
- Runtime delivery results are not persisted; `check` cannot report whether a prior automatic request was accepted, rejected, or ambiguous.
- The Bot Token and chat target remain in macOS Keychain during normal use.
- One valid round starts at most one local attempt. Telegram provides no client idempotency key, so a timeout or connection loss after a request starts can be ambiguous.
- Ambiguous results are not retried automatically.
- The anonymous claim is written before credential and network checks. A failed attempt is not retried for that round, and attempt markers have no automatic retention cleanup.
- The wrapper and Helper remain silent on Hook paths and always return neutral output to Codex.

## Documentation

- [Architecture](documentation/architecture.md)
- [Load-bearing flows](documentation/flows.md)
- [Permissions](documentation/permissions.md)
- [Configuration and secrets](documentation/variables.md)
- [Test coverage](documentation/tests.md)
- [Hook automation](documentation/automation.md)
- [Product brief](BRIEF.md)
- [Personal iteration PRD](iterations/v0-personal/PRD.md)

## License

MIT. See [LICENSE](LICENSE).
