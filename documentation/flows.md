# Load-Bearing Flows

Only flows that cross a permission, privacy, integrity, external-side-effect, or uninstall boundary are documented here.

## 1. Install Runtime and Configure Secrets

**Actor:** current local Mac user

**Preconditions:** reviewed source; supported local environment; safe HOME; no existing notifier support root; no existing user Hook file; 1Password CLI can resolve two user-selected references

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

**Success outcome:** one safe test-evidence category exists; one root `Stop` Hook is installed; the user separately reviews and trusts it in Codex

| Step | Action and crossing | Authorization or integrity check | Deny/failure behavior | Side effect |
| --- | --- | --- | --- | --- |
| 1 | User runs `manage.sh test`; Helper calls Telegram | Runtime and credentials must validate | One rejected, unknown, missing, or local-failure result is returned; no retry | At most one fixed test request |
| 2 | API reports success | Response must be valid, bounded, non-redirected, and successful | Any malformed or ambiguous response remains unknown | Writes an `accepted` evidence marker |
| 3 | Optional manual visible confirmation after an unknown result | Exact two-flag command; configured credentials; no Hook; no forged API-accepted marker | Any mismatch or unsafe marker stops | Writes a separately named user-visible evidence marker; sends no request |
| 4 | User runs `install-hook` | Owned runtime; one valid test-evidence marker; Hook target absent | Stops before overwrite; rolls back if ownership-state persistence fails | Creates one private user-level root `Stop` Hook and records its hash |
| 5 | User reviews Codex `/hooks` and trusts the command | Manual user decision in the supported Codex interface | Without trust, the automation remains inactive | Codex stores its own trust decision |

**Trust boundaries:** Helper → Telegram; user observation → explicit evidence command; manager → Codex Hook file; user → Codex trust UI.

An API `accepted` category and a user-visible observation remain different facts.

## 3. Automatic Root Stop Notification

**Actors:** Codex Hook runner and installed local Helper

**Preconditions:** single Hook installed and trusted; user started the root turn; no automatic-continuation Hook; runtime and credentials remain valid

**Success outcome:** one local attempt is claimed and one bounded Telegram request is made; Codex receives neutral output

| Step | Action and crossing | Authorization or integrity check | Deny/failure behavior | Side effect |
| --- | --- | --- | --- | --- |
| 1 | Codex passes Hook JSON to the wrapper | Hook is active only after manual trust | Missing Helper still drains input and returns `{}` | None |
| 2 | Wrapper invokes Helper under watchdog | Helper must be a regular executable; child stdout/stderr are discarded | Timeout or crash is terminated and neutralized | Temporary child processes only |
| 3 | Helper decodes the event | Input size; `hook_event_name = Stop`; valid identities; `stop_hook_active = false` | Unsupported, malformed, incomplete, oversized, or continuation events are ignored; caller/root origin is not independently authenticated | None |
| 4 | Helper derives message and anonymous key | Project is only the bounded final path component or fallback | Unsafe project becomes fallback | Message exists only in process memory |
| 5 | Ledger claims marker atomically | Attempts directory must be owned, real, and mode `0700`; marker uses exclusive creation and mode `0600` | Existing marker is a duplicate; unsafe storage stops the attempt | One anonymous marker |
| 6 | Helper reads Keychain | Exact service/accounts; no authentication UI in Hook mode; values must validate | Missing/locked/unavailable values stop after the claim | No secret copy on disk |
| 7 | Helper calls Telegram | Fixed HTTPS endpoint and JSON fields; ephemeral session; no redirect; bounded wall clock | Reject/timeout/disconnect/malformed response is safely classified; no retry | At most one outbound request |
| 8 | Wrapper returns | Wrapper owns the output contract | All internal failures remain silent | Exact neutral `{}` and exit `0` |

**Trust boundaries:** Codex → wrapper → Helper → local state/Keychain → Telegram.

## 4. Default Uninstall and Explicit Purge

**Actor:** current local Mac user

**Preconditions:** installation ownership state still exists and every removal target matches recorded type, owner, mode, and hash

**Success outcome:** only owned targets are removed; retained-versus-deleted state matches the selected command

| Path | Checks | Removed | Retained | Failure behavior |
| --- | --- | --- | --- | --- |
| `manage.sh uninstall` | Preflight every owned Hook/runtime file before deletion | Hook, Helper, wrapper | Two Keychain items, anonymous attempts, owned state needed for later purge | Any changed or unowned target stops before removal |
| `manage.sh uninstall --purge --confirm-purge` | Same file checks; a verified Helper must delete both exact Keychain accounts before file removal | Hook, runtime, two exact credentials, owned personal state | Unrelated Keychain, Codex, 1Password, and application-support data | Credential deletion uncertainty stops before file removal |

The manager never removes a shared parent directory broadly and never edits Codex private trust data. A now-inert trust record may remain.
