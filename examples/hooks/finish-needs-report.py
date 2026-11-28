#!/usr/bin/env python3
# finish-needs-report.py -- example checking hook for Claude Code (agentmap.nvim, examples/hooks/). Not registered
# by agentmap: copy it and register it yourself.
#
# Blocks : a sub-agent that tries to finish without a report section (## Report / ## 報告 /
#          ## Needs confirmation / ## 要確認, the simple form of docs/writing-convention.md). Only ONCE per sub-agent.
# Cannot : it checks the shape (a heading), not whether the report is true or complete. It does not look at the
#          main agent. Unlike AgentMap's gate (X), no person decides here: a gate waits for you, this only reads.
# Events : SubagentStop (last_assistant_message) and PreToolUse with the matcher SubagentHandback: in auto mode a
#          sub-agent hands its report back with that tool and Claude Code discards a SubagentStop block after it.
# Once   : SubagentStop passes when stop_hook_active is true. Do not remove this, or the sub-agent can never finish.
#          SubagentHandback passes the second time thanks to a marker file in the temp folder.
# Answer : JSON with exit 0. On its own failure: one stderr line and exit 1 (Claude Code goes on without the check).
# Reason : the check's name, what it looked at, which rule matched, what happened, what to do next.
#
# Register (settings.json, "hooks"):
#   "SubagentStop": [{ "hooks": [{ "type": "command", "command": "python3 ~/.claude/hooks/finish-needs-report.py" }] }],
#   "PreToolUse":   [{ "matcher": "SubagentHandback",
#                      "hooks": [{ "type": "command", "command": "python3 ~/.claude/hooks/finish-needs-report.py" }] }]
# Wrapped: :AgentMapWrap finish-needs-report python3 ~/.claude/hooks/finish-needs-report.py  (paste it into both)
import json, os, re, sys, tempfile

HEADING = re.compile(r"^#{2,3}[ \t]+(report|needs confirmation|報告|要確認)(?=$|[ \t(（:：])", re.I | re.M)
NEXT = "Add the section (Done / Approach / Why / Open issues)"


def has_report(text):
    return isinstance(text, str) and HEADING.search(text) is not None


def marker(d):
    name = "agentmap-finish-%s-%s" % (d.get("session_id"), d.get("agent_id"))
    return os.path.join(tempfile.gettempdir(), re.sub(r"[^A-Za-z0-9._-]", "_", name))


def main():
    d = json.loads(sys.stdin.read())
    ev = d.get("hook_event_name")
    if ev == "SubagentStop":
        msg = d.get("last_assistant_message")
        # stop_hook_active: we already pushed this sub-agent back once. Without last_assistant_message (it handed
        # back through the tool) there is nothing to read here; the PreToolUse branch has checked it.
        if d.get("stop_hook_active") or not isinstance(msg, str) or has_report(msg):
            return
        print(json.dumps({"decision": "block", "reason": (
            "finish-needs-report: your final message has no \"## Report\" section (looked at the last message, "
            "%d characters). You have not finished yet. %s and finish again." % (len(msg), NEXT))}))
    elif ev == "PreToolUse" and d.get("tool_name") == "SubagentHandback":
        msg = (d.get("tool_input") or {}).get("message")
        m = marker(d)
        if has_report(msg) or os.path.exists(m):
            if os.path.exists(m):
                os.remove(m)
            return
        open(m, "w").close()
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
            "permissionDecisionReason": (
                "finish-needs-report: your report has no \"## Report\" section (looked at the SubagentHandback "
                "message, %d characters). It was not handed back yet. %s and call SubagentHandback again."
                % (len(msg) if isinstance(msg, str) else 0, NEXT))}}))


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        sys.stderr.write("finish-needs-report: could not check this finish (%s: %s)\n" % (type(e).__name__, e))
        sys.exit(1)
