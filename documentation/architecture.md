# Architecture

## Product Overview

Codex Telegram Notifier is a source-built personal macOS utility. A root `Stop` Hook installed in Codex, in Claude Code, or in both invokes a bounded local wrapper and Helper. The Helper validates the event, claims one anonymous attempt for the round, reads two credentials from macOS Keychain, and tries one Telegram `sendMessage` request.

Key assumptions:

- every supported round is started by the user;
- a valid root `Stop` means only that the host turn ended;
- no other Hook automatically continues the host after the root `Stop`;
- the current local user owns the runtime, state, Keychain items, Bot, and chat target;
- only the environment listed in the README is supported by evidence.

There are no application accounts, login sessions, server-side roles, database, backend, user interface, or background daemon.

## Technology

| Area | Implementation |
| --- | --- |
| Language and build | Swift 6, Swift Package Manager |
| Core frameworks | Foundation, CryptoKit, Security, Darwin |
| Network | Ephemeral `URLSession` to Telegram Bot API |
| Secrets | Two macOS Keychain Generic Password items |
| Setup secret source | 1Password CLI, used only during configuration |
| Hook adapter | POSIX shell wrapper with a watchdog |
| State | Private local files containing hashes, ownership state, and anonymous attempt markers |
| Tests | Swift Testing, `URLProtocol` doubles, fake Keychain backend, fake HOME integration |

There are no third-party Swift package dependencies.

## Runtime Components

| Component | Responsibility | Forbidden responsibility |
| --- | --- | --- |
| `manage.sh` | Preflight, build/install, in-place runtime upgrade, one-time credential import, test gate, per-host Hook creation and removal, status, uninstall | It does not read secret values into shell variables, call Telegram directly, or edit Codex private trust state. It edits `~/.claude/settings.json` only through a backed-up, verified merge. |
| `run-personal-notifier.sh` | Pass Hook stdin to the Helper within a bounded watchdog and return one neutral `{}` | It does not read Keychain, send network requests, or expose Helper output. |
| `PersonalNotifierHelper` | Dispatch Hook and management modes; keep outputs bounded | Hook mode does not log input, paths, credentials, errors, or provider responses. |
| `PersonalNotifier` | Decode the minimal Stop contract, resolve the host from the round field, validate identity and the optional device label, derive the anonymous key and fixed message | It does not decode prompt, answer, session-record, or tool fields, and never derives the device label from the machine name. |
| `PersonalAttemptLedger` | Atomically claim one marker per anonymous round key | It does not store raw `session_id`, the raw round identifier, project path, or message. |
| `PersonalKeychainStore` | Access two fixed Generic Password accounts without authentication UI in Hook mode | It does not use plaintext files or broad Keychain searches. |
| `PersonalTelegramClient` | Make one bounded HTTPS request and classify the safe result | It does not retry, follow redirects, cache, or log the credential-bearing URL/body. |

## End-to-End Identity and Claim Flow

This application has no authentication session. The installed Hook context is trusted to represent the supported host root path; the Helper does not authenticate the invoking process, root provenance, or host version. It treats `session_id` and the host round identifier (`turn_id` for Codex, `prompt_id` for Claude Code) as untrusted event fields. They are:

1. checked for presence, bounds, whitespace, and control characters;
2. length-separated with a per-host fixed domain label, so the two hosts cannot claim each other's markers;
3. hashed with SHA-256;
4. used only as the filename key for an exclusive local claim.

The resulting marker is an idempotency claim, not proof of authorization or Telegram acceptance. An existing marker means the same local round has already started an attempt.

## Runtime Flow

```text
Codex or Claude Code root Stop
  -> installed command Hook
  -> silent shell wrapper and watchdog
  -> Helper validates the minimal event and resolves the host
  -> anonymous atomic claim in the host's namespace
  -> two exact Keychain reads
  -> one Telegram sendMessage request
  -> neutral {} returned to the host
```

Any validation, storage, Keychain, Helper, or network failure collapses to a silent neutral Hook result.

## Trust Boundaries

| Crossing | Untrusted input or capability | Hard boundary |
| --- | --- | --- |
| User shell → manager | Command and 1Password references | Fixed command grammar, absolute safe HOME, fail-closed target and ownership checks |
| 1Password → Helper | Bot Token and chat target | Values travel over stdin, are bounded and validated, then enter only two fixed Keychain items |
| Host → wrapper | Hook JSON stdin | Wrapper suppresses child output and owns the single neutral response |
| Wrapper → Helper | Untrusted Hook object | Bounded read; only six declared Stop fields are decoded |
| Helper → local state | Attempt and install state | Current-user ownership, regular-file checks, modes `0700`/`0600`, exclusive creation, recorded hashes |
| Helper → Keychain | Secret reads/writes | Fixed service and account names; Hook reads fail instead of showing authentication UI |
| Helper → Telegram | Credential-bearing HTTPS request | Fixed HTTPS provider, ephemeral session, no redirects, bounded wait, no automatic retry |

## Storage

- Installed Helper and wrapper are private, executable, and hash-recorded.
- The attempts directory is private to the current user.
- Each attempt marker contains only schema version and claim time.
- Install state contains non-secret owner, hashes, install state, and test-evidence categories.
- Automatic delivery results are discarded rather than persisted.
- Bot Token and chat target are stored only in Keychain at runtime.
- No event inbox, conversation archive, database, analytics, or remote backend exists.

## Known Risks and Assumptions

| Risk or assumption | Evidence location | Consequence |
| --- | --- | --- |
| `Stop` is a turn-end signal, not business success | `PersonalNotifier.swift`; `README.md` | User-facing wording must remain “本轮已结束”. |
| Telegram has no client idempotency key | `PersonalTelegramClient.swift`; `PersonalNotifier.swift` | A timeout or lost connection may be ambiguous; the app does not retry. |
| The Hook performs bounded synchronous network work | `PersonalTelegramClient.swift`; `run-personal-notifier.sh` | Provider delay is capped, but still adds a short end-of-turn delay. |
| Host Hook fields and trust behavior are version-sensitive | `PersonalNotifier.swift`; tested-environment table in `README.md` | A new Codex or Claude Code version requires renewed validation. |
| An existing `~/.codex/hooks.json` is unsupported | `manage.sh` | Codex Hook installation stops instead of merging or overwriting. |
| `~/.claude/settings.json` is shared and must be merged | `manage.sh` | The merge is backed up and verified; any change outside this tool's own entry aborts before the file is replaced. |
| An absent `stop_hook_active` is treated as a normal round | `PersonalNotifier.swift` | A host that stops publishing the field keeps notifying instead of silently going dark, at the cost of one possible extra message. |
| Only one Mac environment is verified | `README.md`; `documentation/tests.md` | The package target is not a broad compatibility claim. |
| The fixed Keychain service preserves compatibility with the installed personal runtime | `PersonalKeychainStore.swift` | Renaming it would require an explicit credential migration. |
| Caller and root provenance are not authenticated in the Helper | `PersonalNotifier.swift`; `PersonalNotifierHelper/main.swift` | Another same-user process that can invoke the Helper with valid JSON can start an attempt. |
| Project-name filtering is structural only | `PersonalNotifier.swift` | A bounded but semantically sensitive directory name could be sent to Telegram. |
| The device label is explicit, never inferred | `PersonalNotifier.swift`; `manage.sh` | Multi-machine setups need one extra command per machine, in exchange for never sending a macOS default name containing the user's real name. |
| The claim occurs before credential and network checks | `PersonalNotifier.swift`; `PersonalAttemptLedger.swift` | A missing credential, crash, rejection, or ambiguous result consumes the round without retry. |
| Attempt markers have no pruning policy | `PersonalAttemptLedger.swift`; `manage.sh` | Markers accumulate until explicit purge. |
| Automatic delivery results are not persisted | `PersonalNotifierHelper/main.swift`; `PersonalAttemptLedger.swift` | Local status cannot report whether an earlier automatic request was accepted, rejected, or ambiguous. |

## Capabilities That Do Not Exist

- No email sending — no `emails.md`.
- No scheduled work or background job — no `cron.md`.
- No public web route or SEO surface — no `seo.md`.

Each host Hook is automatic after explicit local installation, so both are documented in `automation.md`.

## Related Documents

- [Flows](flows.md)
- [Permissions](permissions.md)
- [Variables and secrets](variables.md)
- [Tests](tests.md)
- [Automation](automation.md)
- [README](../README.md)
- [Product brief](../BRIEF.md)
- [Personal iteration PRD](../iterations/v0-personal/PRD.md)

## Antigravity.app Companion Architecture

The repository also includes an isolated companion path for `Antigravity.app` (`2.32.1`):

- `scripts/v0-antigravity/manage.sh` and `run-antigravity-notifier.sh` manage `~/Library/Application Support/Antigravity Telegram Notifier/` and the `"antigravity-telegram-notifier"` entry in `~/.gemini/config/hooks.json` (safely merging with existing keys and keeping a backup).
- `AntigravityNotifierHelper` (`Sources/AntigravityNotifierHelper/main.swift`) uses `AntigravityNotifier` and `AntigravityConversationStateStore` (`0700`/`0600` anonymous `conv-<sha256>.json` files storing only `role`, `sawSessionStart`, and `turnStartSteps`).
- Auxiliary non-notifying `SessionStart` and `PreInvocation` hooks record per-round `initialNumSteps` and suppress subagents (`initialNumSteps == 0` on `invocationNum == 0`), while `Stop` notifies only on `terminationReason == "NO_TOOL_CALL"`, `fullyIdle == true`, and `continuationActive == false`.
- Credentials use separate Keychain service `com.hugh.antigravity-telegram-notifier.v0-personal` via `PersonalKeychainStore(service:)` and reuse `PersonalAttemptLedger` and `PersonalTelegramClient`.
