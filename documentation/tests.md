# Test Coverage

## Test Entry Point

```sh
./scripts/v0-personal/validate-offline.sh
./scripts/v0-antigravity/validate-offline.sh
```

The repository contains 38 Swift tests in 4 suites (28 Codex and Claude Code tests in 3 suites plus 10 Antigravity tests in 1 suite). Both validation scripts also run shell and fake-HOME integration checks using test doubles and temporary directories; they never access real Telegram, real Keychain items, the real Codex Hook, `~/.claude/settings.json`, or `~/.gemini/config/hooks.json`.

There is no CI workflow in this source archive. These checks are the required local release gate, but they do not currently gate merges to `main` automatically.

## Existing Coverage

| Use case | Rule and negative expectation | Evidence source | Status |
| --- | --- | --- | --- |
| Valid root Stop | Accept only a valid root `Stop`; generate only fixed status, safe project/fallback, and local time | `PersonalNotifierTests.swift`; `PersonalNotifier.swift` | Existing automated unit |
| Round identity | Length-separated `session_id + turn_id` is stable; different turns cannot collide through simple concatenation | `PersonalNotifierTests.swift`; `PersonalNotifier.swift` | Existing automated unit |
| Host resolution | A Codex `turn_id` and a Claude Code `prompt_id` produce the matching fixed message; one identical round identifier claims separate markers per host | `PersonalNotifierTests.swift`; `PersonalNotifier.swift` | Existing automated unit |
| Absent continuation flag | A missing `stop_hook_active` is a normal round for both hosts rather than a silent stop | `PersonalNotifierTests.swift`; `PersonalNotifier.swift` | Existing automated unit |
| Device label | A set label names the machine in the first line and leaves the attempt key unchanged; empty, padded-only, multi-line, control-character, and over-length labels degrade to the host name alone | `PersonalNotifierTests.swift`; `PersonalNotifier.swift` | Existing automated unit |
| Device label storage | `set-device` stores a private 0600 label, refuses unsafe values without replacing a stored one, `check` reports it, and `clear-device` removes it | `validate-offline.sh`; `manage.sh` | Existing fake-HOME integration |
| Unsupported input | Malformed, incomplete, oversized, non-Stop, and `stop_hook_active = true` input must produce no action | `PersonalNotifierTests.swift`; direct Helper checks in `validate-offline.sh` | Existing unit and integration |
| Project privacy | Full or unsafe paths must not enter the message; unsafe input becomes fallback | `PersonalNotifierTests.swift`; `PersonalNotifier.swift` | Existing automated unit |
| Anonymous marker | Marker contains no raw identity/message/path and uses private schema and permissions | `PersonalNotifierTests.swift`; `PersonalAttemptLedger.swift` | Existing automated unit |
| Duplicate claim | Serial and 100-way concurrent duplicate claims must have one winner | `PersonalNotifierTests.swift` | Existing automated concurrency |
| Duplicate delivery | Concurrent runners for one round must call delivery once; different valid rounds remain independent | `PersonalNotifierTests.swift` | Existing automated concurrency |
| Delivery classification | Accepted, rejected, missing configuration, timeout, and unknown outcomes are deterministic and never retry | `PersonalNotifierTests.swift` | Existing automated unit |
| Keychain scope | Only fixed import kinds, service, and two accounts are used | `PersonalCredentialTests.swift`; `PersonalKeychainStore.swift` | Existing automated unit with fake backend |
| Keychain failures | Invalid, missing, locked/unavailable, malformed, failed write, and partial delete never expose or broaden access | `PersonalCredentialTests.swift` | Existing automated unit with fake backend |
| Telegram request | One safe POST for success; rejection, timeout, disconnect, malformed/oversized response, redirect, and invalid credentials do not retry | `PersonalTelegramClientTests.swift`; `PersonalTelegramClient.swift` | Existing automated network-double integration |
| Wrapper neutrality | Missing, failing, and TERM-ignoring Helpers must return exact neutral output before the Hook timeout | `validate-offline.sh`; `run-personal-notifier.sh` | Existing shell integration |
| Install preflight | Existing support or Codex Hook targets must block without overwrite or partial runtime | `validate-offline.sh`; `manage.sh` | Existing fake-HOME integration |
| Claude settings merge | Unrelated keys, unrelated hook events, and unrelated Stop groups survive the merge; a repeated install is idempotent; a non-object settings file is refused unedited; removal restores the original document exactly | `validate-offline.sh`; `manage.sh` | Existing fake-HOME integration |
| Configure/test evidence | Partial credential failures clean up or report uncertainty; accepted and user-visible evidence cannot impersonate each other | `validate-offline.sh`; `manage.sh` | Existing fake-HOME integration |
| Hook transaction | Unsafe/missing evidence and ownership-state write failure must leave no installed Hook | `validate-offline.sh`; `manage.sh` | Existing fake-HOME integration |
| Runtime upgrade | A rebuilt Helper actually replaces the installed one while credentials, device label, attempts, test evidence and both Hooks survive; drift is repaired and reported; a failing build leaves the previous runtime byte-identical and consistent | `validate-offline.sh`; `manage.sh` | Existing fake-HOME integration |
| Status and uninstall | Mode/hash drift is detected; default uninstall preserves credentials/attempts; explicit purge removes exact owned state | `validate-offline.sh`; `manage.sh` | Existing fake-HOME integration |
| Public-source privacy | Tracked files must not contain machine-specific user paths, real credential shapes, plaintext secret-file paths, forbidden Codex content fields, or build artifacts | `validate-offline.sh`; `.gitignore` | Existing static gate |
| Buildability | Debug and release Helper builds must succeed; all three expected test suites must run | `validate-offline.sh`; `Package.swift` | Existing local build gate |

## Proposed Tests

| Use case | Rule and expected negative behavior | Type | Status |
| --- | --- | --- | --- |
| Clean-clone reproducibility | A new clone in the tested environment builds and passes the same offline validator without relying on parent-workspace files | Guarded local integration | Proposed release check |
| Real Keychain setup | On an explicitly approved disposable/test setup, the two exact items import, read without Hook UI, and purge without touching others | Guarded live | Proposed when Keychain code changes |
| Real host Hook contract | A user-started root turn on a newly supported Codex or Claude Code version produces the documented minimal fields and neutral completion | Guarded live + manual review | Proposed for every support-range change |
| Manual trust boundary | Hook remains inactive before manual trust and active only after the user reviews the exact command | Manual review | Proposed for every support-range change |
| Telegram visibility | A fixed test or one ordinary completion is visible in the intended chat without being mislabeled as guaranteed delivery | Guarded live + user confirmation | Proposed only with explicit credentials and approval |

## Gaps

| Priority | Unverified rule or limitation | Exposure |
| --- | --- | --- |
| High | No automated test can prove Telegram displayed a message to a client. | API acceptance and user-visible delivery can differ. |
| High | No test can guarantee exactly-once delivery after a request has started. | A provider acceptance followed by connection loss may remain ambiguous. |
| High | No compatibility evidence exists for other Codex or Claude Code versions, other Macs, Intel, Windows, or Linux. | Hook fields, trust behavior, Keychain, and shell utilities may differ. |
| High | The Helper does not authenticate caller or root provenance. | Another same-user process with local execution access can construct a valid event. |
| Medium | Concurrency coverage is in-process; there is no concurrent multi-process or crash-point matrix. | The marker policy is strong for tested paths but is not a crash-recovery or exactly-once protocol. |
| Medium | Manual Codex Hook trust cannot be established by the offline suite. | A correct file can remain inactive until the user reviews it, and an untrusted Hook is skipped silently, so the only local signal is the absence of new attempt markers. |
| Medium | The Codex trust surface moves between versions. | A documented entry point can disappear, as `/hooks` did in the desktop app, leaving an installed Hook that never fires. |
| Medium | An existing `~/.codex/hooks.json` is not merged. | Installation intentionally stops; coexistence is unsupported rather than untested success. |
| Medium | The Claude Code merge is verified structurally, not against a live Claude Code. | A settings file this tool accepts could still be rejected by a future Claude Code schema change. |
| Low | Attempt markers have no automatic retention cleanup. | Long-running use accumulates small private marker files until purge. |
| Low | There is no hosted CI gate. | A maintainer must run the local validator and inspect its result before merging or publishing. |

The gaps are product boundaries, not hidden passing claims.
