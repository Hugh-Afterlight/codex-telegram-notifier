# Load-Bearing Flows

Only flows that cross a permission, privacy, integrity, external-side-effect, or uninstall boundary are documented here.

## 1. Install Runtime and Configure Secrets

**Actor:** current local Mac user

**Preconditions:** reviewed source; supported local environment; safe HOME; no existing notifier support root; no existing `~/.codex/hooks.json`; 1Password CLI can resolve two user-selected references

**Success outcome:** owned runtime installed; two validated values stored in two exact Keychain items; no Hook installed yet

| Step | Action and crossing | Authorization or integrity check | Deny/failure behavior | Side effect |
| --- | --- | --- | --- | --- |
| 1 | User runs `manage.sh plan` | HOME must be absolute and not `/` | Reports blocked targets; writes nothing | None |
| 2 | User runs `install-runtime` | Both target roots must be absent; source wrapper must be a regular file; release Helper must build safely | Stops without merging or overwriting | Creates private runtime/state directories, installs Helper/wrapper, records hashes |
| 3 | User passes two `op://` references to `configure` | Runtime owner, type, mode, and hashes must match; credentials must currently be missing | Stops if state is unavailable or credentials already exist | Clears stale test evidence |
| 4 | `op read` pipes each value to the Helper | Reference shape, size, encoding, and credential format are checked | Partial configuration triggers exact credential cleanup; an uncertain cleanup is reported honestly | Writes only two fixed Keychain accounts |
| 5 | Helper verifies configuration | Both Keychain values must exist and pass format checks | Returns `missing` or `unavailable` without exposing values | None |

**Trust boundaries:** user shell → manager; 1Password → Helper stdin; Helper → Keychain.

## 2. Test, Record Evidence, and Install the Hook

**Actor:** current local Mac user

**Preconditions:** owned runtime and configured credentials

**Success outcome:** one safe test-evidence category exists; a root `Stop` Hook is installed for one or both hosts; the user separately trusts the Codex Hook or restarts Claude Code

| Step | Action and crossing | Authorization or integrity check | Deny/failure behavior | Side effect |
| --- | --- | --- | --- | --- |
| 1 | User runs `manage.sh test`; Helper calls Telegram | Runtime and credentials must validate | One rejected, unknown, missing, or local-failure result is returned; no retry | At most one fixed test request |
| 2 | API reports success | Response must be valid, bounded, non-redirected, and successful | Any malformed or ambiguous response remains unknown | Writes an `accepted` evidence marker |
| 3 | Optional manual visible confirmation after an unknown result | Exact two-flag command; configured credentials; no Hook; no forged API-accepted marker | Any mismatch or unsafe marker stops | Writes a separately named user-visible evidence marker; sends no request |
| 4 | User runs `install-hook codex` | Owned runtime; one valid test-evidence marker; Hook target absent | Stops before overwrite; rolls back if ownership-state persistence fails | Creates one private user-level root `Stop` Hook and records its hash |
| 5 | User runs `install-hook claude` | Owned runtime; one valid test-evidence marker; settings file is a user-owned JSON object; entry not already present | Refuses a non-object, symlinked, or foreign-owned file; aborts if the merged result differs anywhere except this tool's own entry | Backs up the settings file, then adds exactly one Stop entry |
| 6 | User reviews the Hook in Codex and trusts it, or restarts Claude Code | Manual user decision in the supported host interface; the Codex surface is `/hooks` in the CLI and Settings → Hooks in the desktop app | Without trust or a restart, that host's automation remains inactive, and Codex fails closed by silently skipping an untrusted Hook | Codex stores its own trust decision, bound to a hash of the command; Claude Code loads Hooks at session start |

**Trust boundaries:** Helper → Telegram; user observation → explicit evidence command; manager → Codex Hook file; manager → shared Claude settings file; user → Codex trust UI.

An API `accepted` category and a user-visible observation remain different facts.

## 3. Automatic Root Stop Notification

**Actors:** the host Hook runner and the installed local Helper

**Preconditions:** the host's Hook is installed and loaded; user started the root turn; no automatic-continuation Hook; runtime and credentials remain valid

**Success outcome:** one local attempt is claimed and one bounded Telegram request is made; the host receives neutral output

| Step | Action and crossing | Authorization or integrity check | Deny/failure behavior | Side effect |
| --- | --- | --- | --- | --- |
| 1 | The host passes Hook JSON to the wrapper | Hook is active only after Codex trust or a Claude Code restart | Missing Helper still drains input and returns `{}` | None |
| 2 | Wrapper invokes Helper under watchdog | Helper must be a regular executable; child stdout/stderr are discarded | Timeout or crash is terminated and neutralized | Temporary child processes only |
| 3 | Helper decodes the event | Input size; `hook_event_name = Stop`; valid identities; `stop_hook_active` not `true`; exactly one host round field | Unsupported, malformed, incomplete, oversized, or continuation events are ignored; caller/root origin is not independently authenticated | None |
| 4 | Helper derives message and anonymous key | Project is only the bounded final path component or fallback | Unsafe project becomes fallback | Message exists only in process memory |
| 5 | Ledger claims marker atomically | Attempts directory must be owned, real, and mode `0700`; marker uses exclusive creation and mode `0600` | Existing marker is a duplicate; unsafe storage stops the attempt | One anonymous marker |
| 6 | Helper reads Keychain | Exact service/accounts; no authentication UI in Hook mode; values must validate | Missing/locked/unavailable values stop after the claim | No secret copy on disk |
| 7 | Helper calls Telegram | Fixed HTTPS endpoint and JSON fields; ephemeral session; no redirect; bounded wall clock | Reject/timeout/disconnect/malformed response is safely classified; no retry | At most one outbound request |
| 8 | Wrapper returns | Wrapper owns the output contract | All internal failures remain silent | Exact neutral `{}` and exit `0` |

**Trust boundaries:** host → wrapper → Helper → local state/Keychain → Telegram.

## 4. In-Place Runtime Upgrade

**Actor:** current local Mac user

**Preconditions:** an owned installation exists; the repository holds the new source

**Success outcome:** both owned executables are rebuilt and re-recorded; every other piece of installed state survives

| Step | Action and crossing | Authorization or integrity check | Deny/failure behavior | Side effect |
| --- | --- | --- | --- | --- |
| 1 | User runs `upgrade-runtime` | Support, state, install-state, runtime and attempts directories must be owned with their expected modes | Stops before building | None |
| 2 | Manager records whether the installed runtime still matches its hashes | Informational only; drift is repaired, not refused | None | None |
| 3 | Release Helper is rebuilt and staged inside the runtime directory | Build must succeed and produce a regular executable | Stops with the installation untouched | Two private staged files |
| 4 | Staged files replace the installed executables | Previous files are moved aside first; installed hashes must match the staged ones | Any failure restores the previous executables | Executables replaced |
| 5 | New hashes are recorded | Private `0600` install-state writes | A failed write leaves new executables with stale hashes; re-running the upgrade repairs exactly that | Updated ownership state |

**Trust boundaries:** user shell → manager; manager → owned runtime files.

Credentials, the device label, attempt markers, test evidence, and both hosts' Hooks are outside this flow and are never touched. Because the Hook command still names the same wrapper path, no restart and no renewed Codex trust are required.

## 5. Default Uninstall and Explicit Purge

**Actor:** current local Mac user

**Preconditions:** installation ownership state still exists and every removal target matches recorded type, owner, mode, and hash

**Success outcome:** only owned targets are removed; retained-versus-deleted state matches the selected command

| Path | Checks | Removed | Retained | Failure behavior |
| --- | --- | --- | --- | --- |
| `manage.sh uninstall-hook claude` | Settings file must be a user-owned JSON object; removal result is verified | Only this tool's Stop entry | Every other setting, the runtime, and the Codex Hook | A verification mismatch stops before the file is replaced |
| `manage.sh uninstall` | Preflight every owned Hook/runtime file before deletion | Both hosts' Hooks, Helper, wrapper | Two Keychain items, anonymous attempts, owned state needed for later purge | Any changed or unowned target stops before removal, leaving the shared settings file untouched |
| `manage.sh uninstall --purge --confirm-purge` | Same file checks; a verified Helper must delete both exact Keychain accounts before file removal | Both hosts' Hooks, runtime, two exact credentials, owned personal state | Unrelated Keychain, Codex, Claude Code, 1Password, and application-support data | Credential deletion uncertainty stops before file removal |

The manager never removes a shared parent directory broadly and never edits Codex private trust data. A now-inert Codex trust record may remain, and Claude Code unloads its Hook on the next restart. Settings backups are kept rather than deleted.
