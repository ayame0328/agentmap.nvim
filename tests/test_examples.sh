#!/usr/bin/env bash
# ============================================================
#  test_examples.sh -- tests for the example checking hooks in examples/hooks/ (DESIGN-v0.2-controls §8)
#  requires: python3
#    protect-folders.py     a delete inside PROTECTED is denied (JSON, exit 0), also on a later line, inside
#                           ( ) / { }, after ! and behind sudo / env / nice / xargs; other commands pass
#                           silently, a broken input exits 1 with one stderr line
#    finish-needs-report.py SubagentStop without a report section is pushed back once (stop_hook_active passes),
#                           PreToolUse:SubagentHandback is denied once (marker file), a report passes,
#                           a broken input exits 1
#    each case runs directly and through bin/agentmap-wrap: same exit / stdout / stderr, and the .cnt letter
#    and line verdict of the wrapped run. The reason texts follow the 5 points (name first, what was looked at,
#    the rule, what happened, what to do next).
# ============================================================
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CFG="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export TMPDIR="$TMP/tmp"
mkdir -p "$TMPDIR"

python3 - "$CFG" "$TMP" <<'PY'
import json, os, subprocess, sys
sys.dont_write_bytecode = True
cfg, tmp = sys.argv[1], sys.argv[2]
WRAP = os.path.join(cfg, "bin", "agentmap-wrap")
EX = os.path.join(cfg, "examples", "hooks")
ROOT = os.path.join(tmp, "root")
bad = []

def check(c, msg):
    print(("  ok   " if c else "  FAIL ") + msg)
    if not c:
        bad.append(msg)

def run(argv, stdin):
    p = subprocess.run(argv, input=stdin, capture_output=True, env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"))
    return p.returncode, p.stdout, p.stderr

n = [0]
def case(script, name, d, raw=None):
    """直に 1 回、包み越しに 1 回。(直の結果, 包みの結果, .cnt, 最後の行の control)"""
    n[0] += 1
    sid = "x%02d" % n[0]
    if isinstance(d, dict):
        d = dict({"session_id": sid, "cwd": "/home/user/work/demo", "prompt_id": "p1",
                  "transcript_path": "/home/user/.claude/projects/-home-user-work-demo/%s.jsonl" % sid}, **d)
    stdin = raw if raw is not None else json.dumps(d).encode()
    path = os.path.join(EX, script)
    a = run(["python3", path], stdin)
    if isinstance(d, dict) and d.get("tool_name") == "SubagentHandback":
        for f in os.listdir(os.environ["TMPDIR"]):  # 直に動かしたときの印を消して、包み越しも 1 回目にする
            os.remove(os.path.join(os.environ["TMPDIR"], f))
    b = run(["python3", WRAP, "--root", ROOT, "--name", name, "--", "python3 '%s'" % path], stdin)
    run_dir = os.path.join(ROOT, "projects", "-home-user-work-demo", "runs", sid)
    aid = d.get("agent_id") if isinstance(d, dict) else None
    try:
        c = open(os.path.join(run_dir, "controls", "%s~%s~p1.cnt" % (aid or "ROOT", name)), "rb").read()
    except OSError:
        c = None
    try:
        line = json.loads(open(os.path.join(run_dir, "hooks.jsonl")).read().splitlines()[-1])["control"]
    except (OSError, IndexError):
        line = {}
    return a, b, c, line

def same_head(got, full):
    """記録の reason は理由の文の先頭 300 字（包みの head）。置き場所の長さで文の長さが変わっても同じ確かめ方にする"""
    return isinstance(got, str) and len(got) == min(len(full), 300) and full.startswith(got)

def five_points(reason, name, looked, rule, happened, nxt):
    return (reason.startswith(name + ": ") and looked in reason and rule in reason and happened in reason and nxt in reason)

# ---- protect-folders.py
PF = "protect-folders.py"
bash = lambda c: {"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": c}}
a, b, c, line = case(PF, "protect-folders", bash("ls && rm -rf ./.git/hooks"))
j = json.loads(a[1] or b"{}").get("hookSpecificOutput") or {}
r = j.get("permissionDecisionReason", "")
check(a[0] == 0 and j.get("permissionDecision") == "deny" and a[2] == b"", "protect-folders: delete inside .git -> deny JSON, exit 0")
check(five_points(r, "protect-folders", "`ls && rm -rf ./.git/hooks`", "PROTECTED[1] in " + os.path.join(EX, PF),
                  "Nothing was deleted.", "ask the user to run it themselves"), "protect-folders: the reason has the 5 points")
check(a == b and c is not None and c[:1] == b"B" and line.get("verdict") == "block" and line.get("via") == "json_deny"
      and same_head(line.get("reason"), r) and line.get("target") == "ls && rm -rf ./.git/hooks", "protect-folders: wrapped -> same result, B, block / json_deny")
for cmd, what in (("find secrets -name '*.key' -delete", "find -delete"), ("git clean -fdx secrets", "git clean"),
                  ("echo hi; shred -u ~/Documents/a.txt", "after ;"), ("cat x | unlink secrets/y", "after |")):
    a, b, c, line = case(PF, "protect-folders", bash(cmd))
    check(a == b and b"deny" in a[1] and c[:1] == b"B", "protect-folders: %s is denied" % what)
for cmd, what in (("echo start\nrm -rf .git", "on the second line"), ("(rm -rf .git)", "inside ( )"),
                  ("{ rm -rf .git; }", "inside { }"), ("sudo rm -rf .git", "behind sudo"), ("env rm -rf .git", "behind env"),
                  ("xargs rm -rf <<< .git", "behind xargs"), ("rm -rf \\\n  .git", "a line continued with \\"),
                  ("nice -n 5 rm -r secrets", "behind nice -n 5"), ("! rm .git/x", "after !")):
    a, b, c, line = case(PF, "protect-folders", bash(cmd))
    check(a == b and b"deny" in a[1] and c[:1] == b"B", "protect-folders: %s is denied" % what)
for cmd, what in (("rm -rf build", "a delete outside PROTECTED"), ("echo ok\nrm -rf build", "a delete outside PROTECTED on line 2"),
                  ("sudo ls .git", "sudo without a delete"), ("(cd build && make)", "( ) without a delete"), ("echo rm .git", "rm as an argument"),
                  ("ls -la .git", "reading a protected folder"), ("git status", "other git commands")):
    a, b, c, line = case(PF, "protect-folders", bash(cmd))
    check(a == b == (0, b"", b"") and c[:1] == b"P" and line.get("verdict") == "pass", "protect-folders: %s passes silently" % what)
a, b, c, line = case(PF, "protect-folders", {"hook_event_name": "PreToolUse", "tool_name": "Write", "tool_input": {"file_path": ".git/x"}})
check(a == b == (0, b"", b""), "protect-folders: other tools pass (the Write tool is not seen)")
a, b, c, line = case(PF, "protect-folders", {"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": "broken"})
check(a == b and a[0] == 1 and a[1] == b"" and a[2].startswith(b"protect-folders: ") and a[2].count(b"\n") == 1
      and c[:1] == b"E" and line.get("verdict") == "error", "protect-folders: broken input -> exit 1, one stderr line, wrapped E / error")
a, b, c, line = case(PF, "protect-folders", None, raw=b"not json")
check(a == b and a[0] == 1 and c is None, "protect-folders: non-JSON stdin -> exit 1 both ways (no record)")

# ---- finish-needs-report.py
FR = "finish-needs-report.py"
stop = lambda m, **kw: dict({"hook_event_name": "SubagentStop", "agent_id": "a1", "last_assistant_message": m}, **kw)
a, b, c, line = case(FR, "finish-needs-report", stop("All done, files changed."))
j = json.loads(a[1] or b"{}")
check(a[0] == 0 and j.get("decision") == "block", "finish-needs-report: SubagentStop without a report -> block, exit 0")
check(five_points(j.get("reason", ""), "finish-needs-report", "looked at the last message, %d characters" % len("All done, files changed."), 'no "## Report" section',
                  "You have not finished yet.", "Add the section (Done / Approach / Why / Open issues) and finish again."),
      "finish-needs-report: the reason has the 5 points")
check(a == b and c[:1] == b"B" and line.get("via") == "decision_block", "finish-needs-report: wrapped -> same, B, decision_block")
a, b, c, line = case(FR, "finish-needs-report", stop("All done, files changed.", stop_hook_active=True))
check(a == b == (0, b"", b"") and c[:1] == b"P", "finish-needs-report: stop_hook_active -> passes (never pushed back twice)")
for msg, what in (("x\n## Report\n- Done: a", "## Report"), ("## 報告\n- やったこと: a", "## 報告"),
                  ("### needs confirmation (2)\n- Question: b", "### needs confirmation"), ("## 要確認：\n- 確認したいこと: c", "## 要確認：")):
    a, b, c, line = case(FR, "finish-needs-report", stop(msg))
    check(a == b == (0, b"", b"") and c[:1] == b"P", "finish-needs-report: %s passes" % what)
for msg, what in (("## Reports\nx", "## Reports"), ("# Report\nx", "# Report"), ("see ## Report", "not at line start")):
    a, b, c, line = case(FR, "finish-needs-report", stop(msg))
    check(a == b and b'"block"' in a[1], "finish-needs-report: %s is not a heading -> block" % what)
a, b, c, line = case(FR, "finish-needs-report", {"hook_event_name": "SubagentStop", "agent_id": "a1"})
check(a == b == (0, b"", b""), "finish-needs-report: no last_assistant_message (handed back) -> passes")

hb = lambda m: {"hook_event_name": "PreToolUse", "tool_name": "SubagentHandback", "agent_id": "a2", "tool_input": {"message": m}}
a, b, c, line = case(FR, "finish-needs-report", hb("short note"))
h = json.loads(a[1] or b"{}").get("hookSpecificOutput") or {}
check(a[0] == 0 and h.get("permissionDecision") == "deny"
      and h.get("permissionDecisionReason", "").endswith("and call SubagentHandback again.")
      and "looked at the SubagentHandback message, 10 characters" in h.get("permissionDecisionReason", ""),
      "finish-needs-report: SubagentHandback without a report -> deny")
check(a == b and c[:1] == b"B" and line.get("via") == "json_deny", "finish-needs-report: wrapped -> same, B, json_deny")
# 2 回目（同じ session と子）は通す。印のファイルは消える
d2 = {"session_id": "hb2", "cwd": "/w", "hook_event_name": "PreToolUse", "tool_name": "SubagentHandback", "agent_id": "a3",
      "tool_input": {"message": "no heading"}}
s = json.dumps(d2).encode()
r1 = run(["python3", os.path.join(EX, FR)], s)
r2 = run(["python3", os.path.join(EX, FR)], s)
check(b"deny" in r1[1] and r2 == (0, b"", b"") and not any("hb2" in f for f in os.listdir(os.environ["TMPDIR"])),
      "finish-needs-report: the second SubagentHandback passes and the marker file is removed")
w1 = run(["python3", WRAP, "--root", ROOT, "--name", "fr", "--", "python3 '%s'" % os.path.join(EX, FR)], s)
w2 = run(["python3", WRAP, "--root", ROOT, "--name", "fr", "--", "python3 '%s'" % os.path.join(EX, FR)], s)
check(w1 == r1 and w2 == r2, "finish-needs-report: wrapped, deny once then pass")
a, b, c, line = case(FR, "finish-needs-report", hb("## Report\n- Done: x"))
check(a == b == (0, b"", b""), "finish-needs-report: SubagentHandback with a report passes")
a, b, c, line = case(FR, "finish-needs-report", {"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": "ls"}})
check(a == b == (0, b"", b""), "finish-needs-report: other tools pass")
a, b, c, line = case(FR, "finish-needs-report", {"hook_event_name": "PreToolUse", "tool_name": "SubagentHandback", "tool_input": "broken"})
check(a == b and a[0] == 1 and a[2].startswith(b"finish-needs-report: ") and c[:1] == b"E", "finish-needs-report: broken input -> exit 1, wrapped E")

# ---- shape of the files
for f in (PF, FR):
    text = open(os.path.join(EX, f), encoding="utf-8").read()
    check(len(text.splitlines()) <= 100, "%s: 100 lines or fewer (%d)" % (f, len(text.splitlines())))
    check(all(k in text for k in ("Blocks", "Cannot", "Register", "Wrapped")), "%s: the header says what it blocks / cannot / how to register / wrap" % f)
    for word in ("import requests", "subprocess", "urllib"):
        check(word not in text, "%s: standard library only, no %s" % (f, word))
check(not os.path.exists(os.path.join(EX, "__pycache__")), "no __pycache__ in examples/hooks/")
sys.exit(1 if bad else 0)
PY
code=$?
if [ $code -eq 0 ]; then echo "PASS test_examples.sh"; else echo "FAIL test_examples.sh"; exit 1; fi
