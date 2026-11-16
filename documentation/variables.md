# Configuration and Secrets

## Runtime Configuration Map

| Name | Used by | Scope | Source and storage | Rotation / change path | Risk |
| --- | --- | --- | --- | --- | --- |
| `HOME` | Manager, wrapper, Helper | Local process | Inherited process environment; not persisted as product configuration | Fix the invoking shell environment | A wrong or unsafe value could redirect file access; the manager requires an absolute non-root value and the Helper rejects malformed values. |
| Telegram Bot Token | Keychain store and Telegram client | Secret, local user | Selected 1Password field → stdin → one fixed Keychain Generic Password item | Rotate at Telegram, then explicit purge and repeat installation/configuration with the new 1Password value | High: authorizes Bot API calls and appears in the in-memory request URL. It must never enter logs, files, arguments, or fixtures. |
| Telegram chat target | Keychain store and Telegram client | Sensitive identifier, local user | Selected 1Password field → stdin → one fixed Keychain Generic Password item | Explicit purge and repeat installation/configuration | High: controls the destination for notifications. It must never enter public files or diagnostics. |
| Bot Token `op://` reference | Manager during `configure` | Local setup locator | User-supplied command argument; not used at runtime | Update the supplied reference when the 1Password field moves | Medium: not the secret value, but may reveal private vault/item naming in shell history. |
| Chat target `op://` reference | Manager during `configure` | Local setup locator | User-supplied command argument; not used at runtime | Update the supplied reference when the 1Password field moves | Medium: same locator-disclosure risk as above. |
| Keychain service/account identifiers | Keychain store | Public fixed identifier | Compiled source | Requires an explicit credential migration; do not rename casually | Medium: changing it makes existing credentials appear missing. Codex and Claude Code use `com.hugh.codex-telegram-notifier.v0-personal`; Antigravity uses `com.hugh.antigravity-telegram-notifier.v0-personal`. |
| Device label | Helper hook mode | Local display value | User-supplied `set-device` argument → one private 0600 install-state file | `set-device` with a new value, or `clear-device` | Medium: it is sent to Telegram with every notification. It is never derived from the machine name, because macOS defaults that name to "<real name>'s Mac". |
| Telegram API endpoint and time limits | Telegram client | Public fixed policy | Compiled source | Code change plus full offline and guarded live revalidation | Medium: mistakes can leak credentials or weaken failure isolation. |
| Hook timeout and wrapper watchdog | Hook template and wrapper | Public fixed policy | Compiled shell/JSON behavior | Code change plus timing and neutral-output tests | High: an unsafe value can delay or interfere with host turn finalization. |
| Hook command string | Manager | Public fixed identifier | Compiled shell constant | Code change plus reinstalling both hooks | High: it is how the manager finds its own entry inside the shared `~/.claude/settings.json`; a drifted value orphans the installed entry. |

## Secret Handling Contract

- No secret is bundled in the source, executable defaults, tests, fixtures, README, or diagnostics.
- No `.env` or plaintext configuration file is supported.
- Secret values are not command arguments or environment variables.
- `configure` resolves 1Password references and pipes values over stdin directly to the installed Helper.
- Runtime reads only from the two exact Keychain items.
- Hook mode never prints a secret, request URL, request body, raw provider response, or system error description.
- Test credentials in the test suite are visibly fictional and are rejected by the tracked-file safety policy if they do not meet the fixture convention.

## Before Enabling the Hook

- Run the full offline validator.
- Review the source and tested-environment limits.
- Confirm the runtime preflight is `ready` and each host preflight you intend to use is `ready`, `ready-by-merge`, or `ready-by-creation`.
- Store the Bot Token and chat target as concealed 1Password fields.
- Confirm no secret value is present in shell history, local files, or copied commands.
- Run one fixed configuration test.
- Treat `accepted`, `result_unknown`, and user-visible observation as separate evidence.
- Install the Hooks only after the test gate passes; manually trust the Codex Hook, and restart Claude Code to load its Hook.
- Run `manage.sh check` and verify only safe status categories are shown.

## Rotation and Incident Response

1. Stop new automatic attempts by removing the owned runtime/Hook with the reviewed uninstall path.
2. Revoke or rotate the Bot Token at Telegram when compromise is possible.
3. Use explicit purge to remove the two exact Keychain items and owned state.
4. Store replacement values in 1Password.
5. Repeat preflight, installation, configuration, test, Hook installation, Codex manual trust or Claude Code restart, and status checks.

Do not edit Keychain databases, Codex private trust data, or install-state hashes by hand. Edit `~/.claude/settings.json` through `manage.sh` so the backup and verification steps run.
