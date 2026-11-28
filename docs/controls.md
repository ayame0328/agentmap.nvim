# Controls: the wrapper, verdicts and records

This page is for people who write check hooks for Claude Code and want AgentMap to show what they
did. The overview is in the README, section "Controls: what stopped an agent, and why".
[日本語](controls.ja.md)

## What the wrapper promises

`bin/agentmap-wrap` sits in front of your hook. It is a small Python script (3.7 or later,
standard library only) and does not decide anything:

1. Your hook gets exactly the bytes Claude Code sent, even when they are not JSON.
2. Your hook's stdout and stderr come back unchanged, and are flushed before anything is recorded.
   The result is taken when your hook exits, which is what Claude Code does with a hook registered
   directly. If the hook leaves a background process that still holds its output, the wrapper keeps
   reading for 0.2 s and then returns what the hook wrote. Anything the background process writes
   after that is not passed on, and the process is left running.
3. The exit code is your hook's. If your hook was killed by signal N, the code is 128 + N.
4. If Claude Code stops the wrapper (its `timeout`), the wrapper passes the signal on to your hook
   and to everything it started in its process group (both sides of a pipe, for example), and
   records `aborted`. If the hook has not ended after 2 seconds, it gets SIGKILL. Once the hook has
   ended, whatever is still left in its group gets SIGKILL at once, so a process that ignores
   SIGTERM does not outlive the stopped check. A background process that left the group
   (`setsid …`) is not stopped. If it still holds the hook's output, the wrapper stops reading
   0.5 s after the hook ended and exits anyway.
5. Recording happens last and any error in it is swallowed (written to `<root>/collector.log` if
   possible). A failed record never changes the result.
6. If your hook cannot be started, the wrapper says so on stderr and exits like a shell would: 127
   (not found) or 126 (not executable).
7. On an unexpected error the wrapper returns your hook's result. If your hook is already running,
   it waits for it; if it was not started yet, it tries once to run it directly, and only then
   exits 1. It never returns 0 or 2 unless your hook
   did.
8. It does not wait for anything else, takes no lock, uses no network and adds no timeout of its own.
9. It adds no text to stdout or stderr (apart from the error lines in 6 and 7 and a missing `--`).
10. Environment variables and the working folder reach your hook as they are. When `LANG` is unset
    or `C`, Python adds `LC_CTYPE=C.UTF-8` to its own environment at start-up (PEP 538); on Linux
    the wrapper takes it out again before starting your hook. Systems without `/proc` (macOS) are
    the exception: there your hook sees the `LC_CTYPE` that Python added.

## Registering it

`:AgentMapWrap [name] {command}` prints the command to put in place of your hook's `"command"`:

```sh
H='<your command>'; W='<plugin>/bin/agentmap-wrap'; if [ -r "$W" ] && command -v python3 >/dev/null 2>&1; then exec python3 "$W" --root '<root>' --name '<name>' -- "$H"; else exec sh -c "$H"; fi
```

Your command is written once, in `H`. If the wrapper file or Python is missing (you removed the
plugin, or Python), the `else` branch runs your hook directly with `sh -c`, so the check does not
silently disappear. Claude Code runs hook commands with `/bin/sh -c`, so the line uses no bash
features. Keep your `matcher`, `timeout` and `async` as they were.

Check the path of your script. If the command runs a script that is not there
(`python3 ~/.claude/hooks/missing.py`), the hook fails on every call, wrapped or not. python3 exits
with 2 in that case, and Claude Code reads exit code 2 as a block, so every matching tool is
stopped. `:checkhealth agentmap` warns when it can tell that the file is missing (absolute paths
and paths starting with `~`, `$HOME` or `$CLAUDE_PROJECT_DIR`).

`--name` is the check's name in the views (`[A-Za-z0-9._-]`, up to 40 characters). Two hooks with
the same name are counted together. `--root` is AgentMap's record folder; `:checkhealth agentmap`
warns when it differs from the current one.

`:AgentMapInstallHooks` only touches AgentMap's own recorder (`agentmap-collect`). Wrapped hooks
are never changed or removed by it.

## How an answer is read

The wrapper records what your hook answered. Whether the tool finally runs is up to Claude Code:
another hook or a permission rule may still stop a call your hook let through. Rules are applied
from the top:

| Your hook | Verdict | Shown as |
|---|---|---|
| was stopped by a signal (timeout) | `aborted` | `?` |
| could not be started | `error` | `?` |
| exit code 2 | `block` (reason: stderr) | `✗` |
| any exit code other than 0 and 2 | `error` (reason: stderr) | `?` |
| exit 0, JSON `continue: false` | `block` (reason: `stopReason`) | `✗` |
| exit 0, `hookSpecificOutput.permissionDecision: "deny"` | `block` (reason: `permissionDecisionReason`) | `✗` |
| exit 0, `permissionDecision: "ask"` | `ask` | `?` |
| exit 0, `decision: "block"` | `block` (reason: `reason`) | `✗` |
| exit 0, `hookSpecificOutput.decision.behavior: "deny"` (PermissionRequest) | `block` (reason: `decision.message`) | `✗` |
| exit 0, `decision.behavior: "allow"` (PermissionRequest) | `pass` | `✓` |
| exit 0, `permissionDecision: "allow"` or `decision: "approve"` | `pass` | `✓` |
| exit 0, `permissionDecision` with another word | `unknown` | `?` |
| exit 0, other JSON, or no JSON | `pass` | `✓` |

`additionalContext` and `systemMessage` are kept as a note (200 characters). When the hook returned
`updatedInput`, the control says so (the new input itself is not kept).

## What happened next ("Effect")

| Control | Effect shown |
|---|---|
| hook at `PreToolUse` blocked, or a permission denial | Claude Code did not run the tool. The agent received the reason as the tool's error. |
| hook passed | This hook let the call through. |
| hook failed (`error`) | The hook failed. Claude Code went on WITHOUT this check. |
| hook timed out (`aborted`) | The hook did not answer in time. Claude Code went on WITHOUT this check. |
| hook at `Stop` / `SubagentStop` blocked | The agent was not allowed to finish. It received the reason and went on working. |
| hook at `PostToolUse` blocked | The tool had already run. The agent received the reason. |
| hook at `UserPromptSubmit` blocked | The prompt was not sent to the model. |
| hook answered `ask` | Claude Code asked you to confirm. The outcome is the next permission line, if any. |
| permission `cancelled` | The call was cancelled. |
| your gate or pause: waiting / passed | Waiting for you. / It went on. |
| your instruction (or Fix at the gate), handed over at the agent's end | The agent was not allowed to finish yet. It got your instruction at its end and went on working. |
| your instruction, before a tool call (`steer.mode = "deny"` / `"context"`) | Your instruction reached the agent just before a tool call. |
| your instruction, relayed through the main agent | Your instruction went to the main agent, to be passed on to this agent. |
| your instruction, typed into the agent's terminal | Your instruction was typed into the agent's terminal. |
| your instruction, delivery not in the records | Your instruction was delivered to the agent. |
| your instruction, not applied | The instruction was handed over, but the agent finished without applying it. |

These sentences come from what Claude Code 2.1.332 did in tests, not from the model's words.

Your own gates, pauses and instructions are listed but never counted as `✓` `✗` `?`: not on the box
edge, not in the header, not in notices and not in the export's counts. In the lists they form a
group of their own, marked with the pause and steering marks, so a red `✗` always comes from a check
or a permission.

## Exit code 2 and JSON

Both block the tool. With exit code 2 the model receives
`PreToolUse:Bash hook error: [<registered command>]: <stderr>`, and once the hook is wrapped the
registered command is the whole wrapped line. A JSON answer (`permissionDecision: "deny"` with a
reason) reaches the model as `PreToolUse:Bash hook error: <reason>` with or without the wrapper.
Prefer JSON.

## Records

Per run, in `<root>/projects/<project>/runs/<session>/`:

- `controls/<agent>~<name>~<prompt>.cnt`: 8 bytes per run of a wrapped hook: one letter (`p` pass,
  `b` block, `a` ask, `e` error, `t` aborted, `u` unknown; upper case when a line was also
  written) and the time in ms, zero-padded to 6 digits. Example: `p000003`. These files are the
  source of the counts. 3000 tool calls with one check are 24 KB.
- `hooks.jsonl`: one line with a `control` object, but only when the verdict is not a pass, on the
  first run, when the hook left a note, or when it took 1 second or more. A hook still running at
  1 second also gets a `started` line, so the map can show `…`. For most passes only the count and
  the time are kept; the first pass and a pass of 1 second or more also get a line. At most 200 such lines per agent, check and
  prompt. A line holds the name, verdict, how it answered, the reason (300 characters), the exit
  code, the time, what the hook looked at (120 characters) and the last 120 characters of your
  command. Every text goes through the same secret filter as the recorder. The filter goes by the
  shape of the text and can miss a secret (see "Privacy" in the README), so keep secrets out of
  command lines.
- `hooks.jsonl` also gets one line per auto mode denial from the `PermissionDenied` hook.
- `events.jsonl`: denials and unwrapped hook results read from the transcript (`control_seen`, at
  most 500 per run).

The full hook input (the whole tool input) and your hook's full output are never stored.

## Writing the reason

The reason is what the agent reads when it is bounced, and what you read in the map. A useful
reason fits in 1 to 3 sentences and says:

1. which check is speaking (start with its name)
2. what it looked at (the command, or how much of the last message)
3. which rule matched (which entry of a list, what was missing)
4. what happened ("Nothing was deleted", "You have not finished yet")
5. what to do next

State the source and the facts. Do not argue with the model or threaten it. Example from
`protect-folders.py`:

```
protect-folders: `rm -rf secrets/old` would delete inside the protected folder `secrets`
(PROTECTED[2] in /home/you/.claude/hooks/protect-folders.py). Nothing was deleted. If this
deletion is really needed, ask the user to run it themselves.
```

A hook that gives no reason is shown as "(the hook gave no reason)".

## Hooks you have not wrapped

AgentMap reads `settings.json` (yours and the project's) to list them, and Claude Code's transcript
to see when they blocked, failed or timed out. It cannot know how often they passed or how long
they took: Claude Code writes nothing for a silent pass. The views say this.

## Limits

- If Python runs but the wrapper file is broken, Claude Code treats that as a failed hook and goes
  on without the check. The shell cannot tell this apart from a failure inside your hook.
  `:checkhealth agentmap` runs the wrapper once with a known input to catch it.
- The records can be written by any process running as your user, including an agent's Bash.
  Faked records change the marks, not the checks: the checks are your real hooks, run by Claude
  Code.
- Transcripts are read up to 20 MB per agent. A transcript Claude Code has deleted cannot be read.
- `protect-folders.py` is an example to start from, not a complete guard. It reads only the command
  text. It looks at every line and through `( )`, `{ }`, `!`, `sudo`, `env`, `nice`, `xargs` and a
  few other wrappers, but it does not catch a command kept in a variable (`c=rm; $c -rf .git`),
  `sh -c '…'` or `eval`, deletions inside another script or program (Python, make), `find -exec rm`,
  moves and `>` overwrites, deleting a parent folder (`rm -rf ~`), or overwrites with Write. If you
  need a real guarantee, use file permissions or a sandbox.
