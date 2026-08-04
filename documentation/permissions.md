# Permissions

## Authorization Model

This is a single-user local utility. It has no application roles, login token, server session, database account, or row-level security.

Authorization is derived from:

- the current macOS user owning the runtime and local state;
- regular-file, directory, POSIX mode, and SHA-256 checks;
- two fixed Keychain service/account pairs;
- the user's manual Codex Hook trust decision, and for Claude Code the user's explicit merge into `~/.claude/settings.json`;
- the Bot Token authorizing the request at Telegram.

`session_id + turn_id` (Codex) or `session_id + prompt_id` (Claude Code) identifies a local round for de-duplication. It is not an authorization claim.

The Helper trusts the installed Hook context; it does not authenticate the invoking process, root origin, or host version. Any same-user process able to invoke the Helper with valid input can exercise the same local capability.

## Actors

| Actor | Allowed role |
| --- | --- |
| Current local user | Explicitly run setup, test, status, uninstall, and purge commands; choose 1Password references; review Hook trust |
| 1Password CLI | Read only the two references supplied by the user during `configure` |
| Host Hook runner | Invoke only the installed root `Stop` command with Hook JSON on stdin |
| Installed wrapper | Start the fixed Helper, enforce the watchdog, suppress child output, return neutral JSON |
| Installed Helper | Validate Hook input; access owned state; read/write the two fixed Keychain items through management modes; call Telegram |
| Telegram Bot API | Authenticate the Bot Token and accept or reject `sendMessage` |

## Resource Matrix

| Resource / operation | Local user | Manager | Wrapper | Helper | External provider |
| --- | --- | --- | --- | --- | --- |
| Source files / review | Read and build | Read fixed wrapper and package | None | None | None |
| Runtime install target / create | Explicit command | Allowed only when absent | Execute installed Helper | Execute | None |
| Runtime files / replace | Explicit new setup only | Refuses merge or overwrite | None | None | None |
| Install state / write | Through manager | Fixed private markers and hashes | None | Anonymous claim through ledger only | None |
| Attempt markers / create | Indirectly through trusted Hook | Prepare private directory | None | Exclusive create only | None |
| Attempt markers / read task identity | Not available | Not available | Not available | Not stored | None |
| Bot Token / chat target import | Select references | Pipe values; no direct persistence | None | Validate and write exact Keychain items | 1Password supplies selected values |
| Bot Token / chat target runtime read | No UI path in product | Safe status only | Forbidden | Two exact Keychain items | None |
| Bot Token / chat target delete | Explicit purge | Invoke verified Helper | Forbidden | Delete two exact accounts | None |
| Telegram `sendMessage` | Trigger test or ordinary Codex use | Test via Helper only | Forbidden | One bounded request | Telegram accepts/rejects |
| Codex Hook file / create | Explicit command | Create only when absent | None | None | None |
| Claude settings file / merge | Explicit command | Back up, add one entry, verify nothing else changed | None | None | None |
| Codex Hook trust / grant | Manual decision | Forbidden | None | None | Codex stores decision |
| Claude settings keys outside `hooks` | Owned by the user | Must round-trip byte-identical | None | None | None |
| Other Hook/config/plugin state | Outside product scope | Forbidden | Forbidden | Forbidden | None |

## Local File Controls

- Product directories must be real directories owned by the current user with mode `0700`.
- Runtime executables must be regular, non-symlink files owned by the current user with mode `0700`.
- Hook, hashes, evidence markers, and attempt files must be regular, non-symlink files owned by the current user with mode `0600`.
- Installed Helper, wrapper, and Hook contents must match recorded SHA-256 values before status or removal is trusted.
- Exclusively owned targets are denied rather than merged.
- The one shared target, `~/.claude/settings.json`, is merged only after a backup, and only when removing this tool's entry from the result reproduces the original document exactly.

## Keychain Controls

- Class: Generic Password.
- Scope: one fixed service with exactly two fixed accounts.
- Hook reads request failure rather than authentication UI.
- Missing, locked, malformed, or denied items collapse to unavailable configuration.
- Purge targets both owned accounts and reports failure if either exact deletion cannot be verified.
- No broad Keychain enumeration or deletion exists.

## Network Controls

- Only the Swift Telegram client sends network traffic.
- The wrapper and manager do not bypass the Helper with another HTTP client.
- Requests use HTTPS, an ephemeral session, no cookies/cache, no redirect following, a bounded wall clock, and no automatic retry.
- The request contains only `chat_id` and fixed plain-text `text`.

## Data-Layer Note

There is no database and therefore no table or row-level security policy. Data integrity is enforced by local ownership/mode/hash checks, atomic exclusive marker creation, bounded schemas, and exact resource names.
