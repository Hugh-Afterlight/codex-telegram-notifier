# Hook Automation

## Automation Inventory

| Automation | Trigger | Owner | Automatic? | Side effect |
| --- | --- | --- | --- | --- |
| Root Stop notifier (Codex) | A manually trusted Codex root `Stop` event | Current local user | Automatic after explicit installation and trust | One anonymous local claim and at most one Telegram request |
| Root Stop notifier (Claude Code) | A Claude Code root `Stop` event | Current local user | Automatic after explicit installation and a restart | One anonymous local claim and at most one Telegram request |

There is no embedded LLM, agent prompt, tool-calling model, webhook receiver, scheduler, or remote-control channel. This document exists because each host Hook is an external automation trigger.

## Approval Boundary

Automation is disabled until the user:

1. reviews the source and read-only plan;
2. installs the owned runtime;
3. imports two credentials;
4. runs one fixed test;
5. establishes safe test evidence;
6. installs the Hook for the chosen host or hosts;
7. reviews and trusts the exact Hook manually in Codex — `/hooks` in the CLI, Settings → Hooks in the desktop app — and restarts Claude Code so it loads its Hook.

The manager does not grant trust or edit Codex private trust data. For Claude Code it edits only `~/.claude/settings.json`, and only through a backed-up merge whose result is verified to differ from the original by exactly this tool's own entry.

## Accepted Input

The Helper reads bounded JSON from Hook stdin and declares only:

- `hook_event_name`;
- `session_id`;
- optional `turn_id` (Codex);
- optional `prompt_id` (Claude Code);
- optional `cwd`;
- optional `stop_hook_active`.

It proceeds only when:

- the event is exactly `Stop`;
- exactly one host round field is present, and both identities are bounded, trimmed, and free of control characters;
- `stop_hook_active` is not `true`.

Unknown fields are ignored. The automation never reads session-record paths, prompt text, assistant answers, result summaries, tool input/output, logs, or private host data. Claude Code additionally offers the final assistant message on this event; it is deliberately not declared and never read.

The installed Hook supplies the expected root context, but the Helper does not authenticate the invoking process, root origin, or host version.

## Exact Capability Surface

| Component | Allowed capability |
| --- | --- |
| Host Hook runner | Execute one fixed `/bin/sh` wrapper command |
| Wrapper | Read stdin, start/terminate the fixed Helper, drain remaining input, return neutral JSON |
| Helper | Read bounded stdin; derive a safe message; call the ledger, Keychain store, and Telegram client |
| Ledger | Create one exclusive private marker in the fixed attempts directory |
| Keychain store | Read/write/delete exactly two fixed Generic Password accounts |
| Telegram client | Make one HTTPS `sendMessage` request to Telegram Bot API |

No component may append instructions to the host, request continuation, approve permissions, start tasks, read conversations, or execute arbitrary tools.

## Steering and Hard Guardrails

There is no model prompt or natural-language steering layer. Behavior is fixed in code.

Non-prompt guardrails include:

- one supported Hook event;
- bounded input and identity fields;
- `stop_hook_active` is not `true`;
- SHA-256 anonymous identity;
- exclusive marker creation;
- current-user owner, type, mode, and hash checks;
- exact Keychain service/accounts;
- fixed message shape;
- ephemeral HTTPS client with no redirects;
- one request and no automatic retry;
- client wall-clock bound, wrapper watchdog, and outer Hook timeout;
- suppressed Helper stdout/stderr;
- exact neutral Hook response.

## Output Contract

The wrapper returns:

```json
{}
```

followed by one newline and exit status `0`. This is the only Hook-visible output.

The Telegram message contains only:

- fixed status `Codex 本轮已结束` or `Claude Code 本轮已结束`, optionally naming the machine with the user-chosen device label;
- safe project display name or `无本地项目`;
- local time.

No provider response body or internal result is returned to the host.

## Side-Effect Ownership

- The product owns the anonymous claim, Keychain access, and Telegram request.
- The host owns the lifecycle event and whether the installed Hook is invoked.
- Telegram owns API acceptance and downstream delivery.
- The user owns setup, credentials, manual trust, and uninstall/purge decisions.
- There are no agent-generated suggestions or agent-owned mutations.

## Failure Handling and Controls

| Control | Behavior |
| --- | --- |
| De-duplication | First exclusive claim wins; duplicates make no request |
| Rate bound | At most one request for one valid round |
| Retry | None, including timeout or connection loss |
| Timeout | Network wait is bounded to 1.5 seconds; for a lingering Helper the wrapper sends TERM after 2 seconds and KILL 0.25 seconds later; the outer Hook timeout is 3 seconds |
| Logging | No task-content or provider-response log; only anonymous attempt/install state |
| Failure output | Silent neutral `{}` regardless of internal failure |
| Kill switch | Use the owned `manage.sh uninstall` path; explicit purge also removes credentials and anonymous state |
| Scope change | New event types, message content, retry policy, or provider require a reviewed product and test update |

The automation deliberately favors non-interference with the host over guaranteed notification delivery.

## Antigravity.app Companion Automation

`scripts/v0-antigravity/manage.sh` configures `"antigravity-telegram-notifier"` in `~/.gemini/config/hooks.json` with `SessionStart`, `PreInvocation`, and `Stop` (`timeout: 3`, neutral `{}` output). `SessionStart` and `PreInvocation` write only anonymous state (`role`, `sawSessionStart`, `turnStartSteps`) and never send Telegram messages. `Stop` ignores `lastUserInput`, `transcriptPath`, `artifactDirectoryPath`, and `error`, and suppresses `fullyIdle != true`, `continuationActive != false`, non-`NO_TOOL_CALL` reasons, and subagents.
