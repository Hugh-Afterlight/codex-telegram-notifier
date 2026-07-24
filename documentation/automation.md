# Hook Automation

## Automation Inventory

| Automation | Trigger | Owner | Automatic? | Side effect |
| --- | --- | --- | --- | --- |
| Root Stop notifier | A manually trusted Codex root `Stop` event | Current local user | Automatic after explicit installation and trust | One anonymous local claim and at most one Telegram request |

There is no embedded LLM, agent prompt, tool-calling model, webhook receiver, scheduler, or remote-control channel. This document exists because the Codex Hook is an external automation trigger.

## Approval Boundary

Automation is disabled until the user:

1. reviews the source and read-only plan;
2. installs the owned runtime;
3. imports two credentials;
4. runs one fixed test;
5. establishes safe test evidence;
6. installs the single Hook file;
7. reviews and trusts the exact Hook manually in Codex.

The manager does not grant trust or edit Codex private trust data.

## Accepted Input

The Helper reads bounded JSON from Hook stdin and declares only:

- `hook_event_name`;
- `session_id`;
- `turn_id`;
- optional `cwd`;
- optional `stop_hook_active`.

It proceeds only when:

- the event is exactly `Stop`;
- both identities are present, bounded, trimmed, and free of control characters;
- `stop_hook_active` is exactly `false`.

Unknown fields are ignored. The automation never reads `transcript_path`, prompt text, assistant answers, result summaries, tool input/output, logs, or private Codex data.

The installed Hook supplies the expected root context, but the Helper does not authenticate the invoking process, root origin, or Codex version.

## Exact Capability Surface

| Component | Allowed capability |
| --- | --- |
| Codex Hook runner | Execute one fixed `/bin/sh` wrapper command |
| Wrapper | Read stdin, start/terminate the fixed Helper, drain remaining input, return neutral JSON |
| Helper | Read bounded stdin; derive a safe message; call the ledger, Keychain store, and Telegram client |
| Ledger | Create one exclusive private marker in the fixed attempts directory |
| Keychain store | Read/write/delete exactly two fixed Generic Password accounts |
| Telegram client | Make one HTTPS `sendMessage` request to Telegram Bot API |

No component may append instructions to Codex, request continuation, approve permissions, start tasks, read conversations, or execute arbitrary tools.

## Steering and Hard Guardrails

There is no model prompt or natural-language steering layer. Behavior is fixed in code.

Non-prompt guardrails include:

- one supported Hook event;
- bounded input and identity fields;
- `stop_hook_active = false`;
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

- fixed status `Codex 本轮已结束`;
- safe project display name or `无本地项目`;
- local time.

No provider response body or internal result is returned to Codex.

## Side-Effect Ownership

- The product owns the anonymous claim, Keychain access, and Telegram request.
- Codex owns the lifecycle event and whether the trusted Hook is invoked.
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

The automation deliberately favors non-interference with Codex over guaranteed notification delivery.
