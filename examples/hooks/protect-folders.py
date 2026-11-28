#!/usr/bin/env python3
# protect-folders.py -- example checking hook for Claude Code (agentmap.nvim, examples/hooks/). Not registered
# by agentmap: copy it, edit PROTECTED, and register it yourself. It is an example, not a full guard.
#
# Blocks : a Bash command that deletes a folder in PROTECTED or something inside it: rm, rmdir, unlink,
#          shred, `git clean`, `find ... -delete`, on any line and in any part split by ; && || | &.
#          Leading ( { ! and the wrappers sudo, env, command, nice, time, nohup, exec, xargs are looked through.
# Cannot : it only reads the command text; it is not a sandbox. Not caught: a command kept in a variable
#          (`c=rm; $c -rf .git`), `sh -c '...'` and `eval`, deletions inside another script or program
#          (python, perl, make), `find -exec rm`, `mv` or `>` overwrites, deleting a parent folder
#          (`rm -rf ~`, unless the parent is in PROTECTED), and overwrites with the Write tool.
# Answer : JSON (permissionDecision "deny") with exit 0; nothing when the command passes.
#          When this hook itself fails (stdin not JSON, ...) it prints one line to stderr and exits 1:
#          Claude Code then goes on WITHOUT this check and AgentMap shows "?". To fail closed, use exit 2.
# Reason : 1-3 sentences that say: the check's name, what it looked at, which rule matched,
#          what happened ("Nothing was deleted"), what to do next. Facts and source only.
#
# Register (settings.json, "hooks"):
#   "PreToolUse": [{ "matcher": "Bash", "hooks": [{ "type": "command",
#                    "command": "python3 ~/.claude/hooks/protect-folders.py", "timeout": 10 }] }]
# Wrapped (so AgentMap counts passes and blocks): run in Neovim
#   :AgentMapWrap protect-folders python3 ~/.claude/hooks/protect-folders.py
# and paste the printed command in place of the command above.
import json, os, re, shlex, sys

PROTECTED = ["~/Documents", ".git", "secrets"]  # relative entries are relative to the session's cwd
DELETERS = ("rm", "rmdir", "unlink", "shred")
SEPARATORS = (";", "&&", "||", "|", "&", ";;")
PREFIXES = ("(", "{", "!", "sudo", "env", "command", "nice", "time", "nohup", "exec", "xargs")

def words(cmd):
    cmd = re.sub(r"\\\r?\n", " ", cmd)  # a line continued with \ is one line
    cmd = re.sub(r"\r?\n", " ; ", cmd)  # each line is its own command
    try:
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        return list(lex)
    except ValueError:
        return cmd.split()

def targets(part):
    """Paths one command (a part between separators) would delete, or [] when it deletes nothing."""
    if part and os.path.basename(part[0]) in PREFIXES:  # sudo -u root rm ... -> look from the deleter on
        names = [os.path.basename(w) for w in part]
        part = next((part[i:] for i, n in enumerate(names) if n in DELETERS + ("git", "find")), [])
    name, rest = (os.path.basename(part[0]), part[1:]) if part else ("", [])
    rest = [w for w in rest if w not in (")", "}") and not w.startswith(("<", ">"))]
    if name in DELETERS:
        return [w for w in rest if not w.startswith("-")]
    if name == "git" and rest[:1] == ["clean"]:
        return [w for w in rest[1:] if not w.startswith("-")] or ["."]
    if name == "find" and "-delete" in rest:
        paths = []
        for w in rest:
            if w.startswith("-") or w in ("(", "!"):
                break
            paths.append(w)
        return paths or ["."]
    return []

def main():
    d = json.loads(sys.stdin.read())
    cmd = (d.get("tool_input") or {}).get("command")
    if d.get("tool_name") != "Bash" or not isinstance(cmd, str):
        return
    cwd = d.get("cwd") or os.getcwd()
    absp = lambda p: os.path.normpath(os.path.join(cwd, os.path.expanduser(p)))
    parts = [[]]
    for w in words(cmd):
        parts.append([]) if w in SEPARATORS else parts[-1].append(w)
    for t in (absp(x) for p in parts for x in targets(p)):
        for i, folder in enumerate(PROTECTED):
            f = absp(folder)
            if t == f or t.startswith(f + os.sep):
                line = cmd.strip().split("\n", 1)[0][:80]
                reason = ("protect-folders: `%s` would delete inside the protected folder `%s` (PROTECTED[%d] in %s). "
                          "Nothing was deleted. If this deletion is really needed, ask the user to run it themselves."
                          % (line, folder, i, os.path.abspath(__file__)))
                print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                                         "permissionDecisionReason": reason}}))
                return

if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        sys.stderr.write("protect-folders: could not check this command (%s: %s)\n" % (type(e).__name__, e))
        sys.exit(1)
