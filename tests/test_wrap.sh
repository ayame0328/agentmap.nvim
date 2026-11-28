#!/usr/bin/env bash
# ============================================================
#  test_wrap.sh -- tests for bin/agentmap-wrap (the checking-hook wrapper, DESIGN-v0.2-controls §3.1, §4)
#  requires: python3
#    (a) every row of the verdict table (§2): exit code, stdout, stderr byte-identical to running the hook
#        directly; the .cnt letter; the line's verdict / via / reason (and note / changed_input)
#    (b) 3 passes -> 1 line, .cnt "P p p" (24 bytes)      (c) 201 blocks -> 200 lines, 200 upper + 1 lower
#    (d) a 1.2 s pass -> started + done with the same id   (e) SIGTERM to the wrapper -> the hook ends too,
#        aborted, exit 143 (also a hook that ignores SIGTERM: SIGKILL after 2 s)
#    (f) unwritable root -> same result, no record          (g) non-JSON / 3 MB stdin, a hook that does not
#        read stdin, 300 KB stdout                          (h) missing / non-executable hook -> 127 / 126
#    (i) no "--" -> exit 1                                  (j) no --name -> basename
#    (k) .cnt names with / without agent_id and prompt_id   (l) secrets in target / reason -> ***
#    (m) the 9 shared helpers give the same output as bin/agentmap-collect for the same 20 inputs
#    (n) the wrapper adds less than 60 ms; R10: environment and working folder reach the hook
#    (o) the Python < 3.11 path (forced by a harness): SIGTERM reaches a piped grandchild, and the wrapper
#        ends within 0.5 s of the hook even when a detached grandchild still holds its output (both paths)
#    (p) faults injected after the hook started (communicate / time.time raise once): the real exit code and
#        output come back; never 0 or 2 unless the hook gave it (R7)
#    (q) R10 in the C locale: the hook gets no LC_CTYPE that Python added (PEP 538); a set LC_CTYPE stays
#    (r) B1: a hook that leaves a background child holding its output (deny JSON / exit 2 / pass / 200 KB):
#        the result comes back within 1 s, the same as direct; the passing hook's child is not killed (both paths)
#    (s) R4: after SIGTERM, a grandchild that ignores SIGTERM is killed with SIGKILL; exit 143 (both paths)
# ============================================================
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CFG="$(cd "$HERE/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export AGENTMAP_DIR="$TMP/store"

python3 - "$CFG" "$TMP" <<'PY'
import importlib.machinery, importlib.util, json, os, signal, subprocess, sys, time
sys.dont_write_bytecode = True
cfg, tmp = sys.argv[1], sys.argv[2]
WRAP, COLLECT = os.path.join(cfg, "bin", "agentmap-wrap"), os.path.join(cfg, "bin", "agentmap-collect")
ROOT = os.path.join(tmp, "root")
SLUG = "-home-user-work-demo"
bad = []

def check(c, msg):
    print(("  ok   " if c else "  FAIL ") + msg)
    if not c:
        bad.append(msg)

def payload(sid, **kw):
    d = {"session_id": sid, "hook_event_name": "PreToolUse", "cwd": "/home/user/work/demo",
         "transcript_path": "/home/user/.claude/projects/%s/%s.jsonl" % (SLUG, sid), "prompt_id": "p1",
         "permission_mode": "auto", "tool_name": "Bash", "tool_use_id": "toolu_" + sid,
         "tool_input": {"command": "ls -la"}}
    d.update(kw)
    return {k: v for k, v in d.items() if v is not None}

def run(argv, stdin=b"", **kw):
    p = subprocess.run(argv, input=stdin, capture_output=True, **kw)
    return (128 - p.returncode if p.returncode < 0 else p.returncode), p.stdout, p.stderr

def wrap(real, stdin, name="t", root=ROOT, extra=(), **kw):
    args = ["python3", WRAP, "--root", root] + (["--name", name] if name else []) + list(extra) + ["--"]
    return run(args + (real if isinstance(real, list) else [real]), stdin, **kw)

def direct(real, stdin, **kw):
    return run(real if isinstance(real, list) else ["sh", "-c", real], stdin, **kw)

def rundir(sid):
    return os.path.join(ROOT, "projects", SLUG, "runs", sid)

def lines(sid):
    try:
        return [json.loads(l)["control"] for l in open(os.path.join(rundir(sid), "hooks.jsonl"), encoding="utf-8")]
    except OSError:
        return []

def cnt(sid, name="t", target="ROOT", pid="p1"):
    try:
        return open(os.path.join(rundir(sid), "controls", "%s~%s~%s.cnt" % (target, name, pid)), "rb").read()
    except OSError:
        return None

ALLOWED = {"id", "name", "phase", "verdict", "via", "reason", "note", "exit", "signal", "ms", "target", "cmd", "changed_input"}
J = lambda o: "cat >/dev/null; printf '%%s' '%s'" % json.dumps(o)
HSO = lambda **kw: {"hookSpecificOutput": dict({"hookEventName": "PreToolUse"}, **kw)}

# ---- (a) the verdict table, top to bottom
rows = [
    ("exit 2 -> block / exit2 / stderr", "cat >/dev/null; echo 'no rm here' >&2; exit 2", "b", "block", "exit2", "no rm here"),
    ("exit 1 -> error / exit / stderr", "cat >/dev/null; echo broken >&2; exit 1", "e", "error", "exit", "broken"),
    ("exit 3 -> error / exit", "cat >/dev/null; exit 3", "e", "error", "exit", None),
    ("continue false -> block / continue_false / stopReason", J({"continue": False, "stopReason": "halt now"}), "b", "block", "continue_false", "halt now"),
    ("permissionDecision deny -> block / json_deny", J(HSO(permissionDecision="deny", permissionDecisionReason="nope")), "b", "block", "json_deny", "nope"),
    ("permissionDecision ask -> ask / json_ask", J(HSO(permissionDecision="ask", permissionDecisionReason="ask first")), "a", "ask", "json_ask", "ask first"),
    ("decision block -> block / decision_block / reason", J({"decision": "block", "reason": "not yet"}), "b", "block", "decision_block", "not yet"),
    ("decision.behavior deny -> block / request_deny / message", J({"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "deny", "message": "denied by policy"}}}), "b", "block", "request_deny", "denied by policy"),
    ("decision.behavior allow -> pass / request_allow", J({"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}}), "p", "pass", "request_allow", None),
    ("permissionDecision allow -> pass / json_allow", J(HSO(permissionDecision="allow", permissionDecisionReason="fine")), "p", "pass", "json_allow", "fine"),
    ("decision approve -> pass / json_allow", J({"decision": "approve"}), "p", "pass", "json_allow", None),
    ("other permissionDecision word -> unknown / json / the word", J(HSO(permissionDecision="defer" + "x" * 60)), "u", "unknown", "json", "defer" + "x" * 35),
    ("other JSON -> pass / json", J({"suppressOutput": True}), "p", "pass", "json", None),
    ("not JSON -> pass / exit0", "cat >/dev/null; echo hello", "p", "pass", "exit0", None),
    ("empty -> pass / exit0", "cat >/dev/null", "p", "pass", "exit0", None),
    ("hook killed by a signal -> aborted / signal", "cat >/dev/null; kill -TERM $$", "t", "aborted", "signal", None),
]
for i, (what, real, letter, verdict, via, reason) in enumerate(rows):
    sid = "a%02d" % i
    stdin = json.dumps(payload(sid)).encode()
    got, exp = wrap(real, stdin), direct(real, stdin)
    ls = lines(sid)
    c = ls[-1] if ls else {}
    ok = (got == exp and cnt(sid) is not None and cnt(sid)[:1] == letter.upper().encode() and len(cnt(sid)) == 8
          and len(ls) == 1 and c.get("phase") == "done" and c.get("verdict") == verdict and c.get("via") == via
          and c.get("reason") == reason and set(c) <= ALLOWED)
    check(ok, "(a) %s" % what + ("" if ok else "  got=%r exp=%r cnt=%r line=%r" % (got, exp, cnt(sid), c)))
check(lines("a15")[-1].get("signal") == 15 and "exit" not in lines("a15")[-1] and wrap(rows[15][1], b"{}")[0] == 143,
      "(a) signal: signal 15, no exit, exit code 143 (R3)")
check(lines("a00")[-1].get("exit") == 2 and lines("a00")[-1].get("target") == "ls -la"
      and lines("a00")[-1].get("cmd") == rows[0][1], "(a) exit / target / cmd on the line")
# note・changed_input・JSON の rows の stdout がそのまま返ること
sid = "a90"
real = J(dict(HSO(permissionDecision="allow", additionalContext="ctx text", updatedInput={"command": "ls"}), systemMessage="sys msg"))
stdin = json.dumps(payload(sid)).encode()
got = wrap(real, stdin)
c = (lines(sid) or [{}])[-1]
check(got == direct(real, stdin) and c.get("note") == "sys msg | ctx text" and c.get("changed_input") is True
      and c.get("verdict") == "pass" and "ls" not in json.dumps(c.get("note")), "(a) systemMessage / additionalContext -> note, updatedInput -> changed_input")
check(not any("changed_input" in l for l in lines("a09")), "(a) no updatedInput -> no changed_input")

# ---- (b) 3 passes
sid = "b1"
for _ in range(3):
    wrap("cat >/dev/null", json.dumps(payload(sid)).encode())
c = cnt(sid) or b""
check(len(lines(sid)) == 1 and len(c) == 24 and c[0:1] == b"P" and c[8:9] == b"p" and c[16:17] == b"p"
      and all(c[i + 7:i + 8] == b"\n" and c[i + 1:i + 7].isdigit() for i in (0, 8, 16)), "(b) 3 passes: 1 line, .cnt P/p/p, 8 bytes each")

# ---- (c) 201 blocks
sid = "c1"
stdin = json.dumps(payload(sid)).encode()
for _ in range(201):
    wrap("cat >/dev/null; exit 2", stdin)
c = cnt(sid) or b""
check(len(lines(sid)) == 200 and len(c) == 201 * 8 and c[0::8].count(b"B") == 200 and c[0::8].count(b"b") == 1,
      "(c) 201 blocks: 200 lines, 200 upper-case + 1 lower-case")

# ---- (d) 1.2 s pass -> started + done
sid = "d1"
wrap("cat >/dev/null; sleep 1.2", json.dumps(payload(sid)).encode())
ls = lines(sid)
check(len(ls) == 2 and ls[0]["phase"] == "started" and ls[1]["phase"] == "done" and ls[0]["id"] == ls[1]["id"]
      and ls[1]["verdict"] == "pass" and ls[1]["ms"] >= 1000 and "verdict" not in ls[0], "(d) slow pass: started + done, same id")
check(ls and ls[0]["id"].startswith("t-") and ls[0]["id"].count("-") == 2, "(d) id = <name>-<epoch ms>-<pid>")
# 速い 2 回目（通過・.cnt あり）は行を書かない
wrap("cat >/dev/null", json.dumps(payload(sid)).encode())
check(len(lines(sid)) == 2, "(d) a fast pass after that writes no line")
# 0.5 s の通過（1 秒未満）は 2 回目から行を書かない（started も書かない）
wrap("cat >/dev/null; sleep 0.5", json.dumps(payload(sid)).encode())
check(len(lines(sid)) == 2 and len(cnt(sid) or b"") == 24, "(d) a 0.5 s pass after the first writes no line (lines only at 1 s or more)")

# ---- (e) SIGTERM to the wrapper
def pgrep(pat):
    return subprocess.run(["pgrep", "-f", pat], capture_output=True).stdout.split()
for what, real, pat, wait in (("hook ends on SIGTERM", "cat >/dev/null; sleep 31.7", "sleep 31.7", 0),
                              ("hook ignores SIGTERM -> SIGKILL after 2 s", "trap '' TERM; cat >/dev/null; sleep 31.9", "sleep 31.9", 2)):
    sid = "e" + str(wait)
    p = subprocess.Popen(["python3", WRAP, "--root", ROOT, "--name", "t", "--", real], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    p.stdin.write(json.dumps(payload(sid)).encode())
    p.stdin.close()
    time.sleep(1.3)  # started の行は 1 秒を過ぎてから
    t0 = time.time()
    p.send_signal(signal.SIGTERM)
    try:
        p.wait(timeout=10)
    except subprocess.TimeoutExpired:
        p.kill()
    dt = time.time() - t0
    time.sleep(0.2)
    ls = lines(sid)
    check(p.returncode == 143 and not pgrep(pat) and ls and ls[-1].get("verdict") == "aborted"
          and ls[-1].get("via") == "signal" and ls[-1].get("signal") == 15 and (cnt(sid) or b"")[:1] == b"T"
          and dt >= wait * 0.9 and dt < wait + 3,
          "(e) %s: exit 143, no process left, aborted / signal 15 (%.1f s)" % (what, dt))
    check(ls and ls[0].get("phase") == "started", "(e) %s: started line while it ran" % what)

# ---- (f) unwritable root
stdin = json.dumps(payload("f1")).encode()
real = "cat >/dev/null; echo out; echo err >&2; exit 2"
check(wrap(real, stdin, root="/proc/nonexistent/agentmap") == direct(real, stdin), "(f) unwritable --root: same exit / stdout / stderr")

# ---- (g) stdin / stdout shapes
for what, real, stdin in (("non-JSON stdin", "cat; exit 2", b"not json \x00\xff"),
                          ("3 MB stdin passed through byte for byte", "cat", os.urandom(3 * 1024 * 1024)),
                          ("hook that does not read stdin", "echo hi", b"x" * (3 * 1024 * 1024)),
                          ("300 KB stdout", "cat >/dev/null; head -c 300000 /dev/zero | tr '\\0' x", b"{}"),
                          ("empty stdin", "cat; echo end", b"")):
    got, exp = wrap(real, stdin, root=os.path.join(tmp, "g")), direct(real, stdin)
    check(got == exp, "(g) %s: same exit / stdout / stderr (%d bytes out)" % (what, len(got[1])))
check(not os.path.exists(os.path.join(tmp, "g", "projects")), "(g) no record without a JSON payload with session_id")

# ---- (h) missing / non-executable hook (argv form)
sid = "h1"
code, out, err = wrap(["/nonexistent/hook", "arg"], json.dumps(payload(sid)).encode())
ls = lines(sid)
check(code == 127 and out == b"" and err.startswith(b"agentmap-wrap: cannot run /nonexistent/hook arg: ") and err.count(b"\n") == 1,
      "(h) missing hook: exit 127, one stderr line")
check(ls and ls[-1].get("verdict") == "error" and ls[-1].get("via") == "spawn" and ls[-1].get("exit") == 127 and ls[-1].get("reason"),
      "(h) missing hook: error / spawn")
noexec = os.path.join(tmp, "noexec.sh")
open(noexec, "w").write("#!/bin/sh\nexit 0\n")
os.chmod(noexec, 0o644)
code, out, err = wrap([noexec, "x"], json.dumps(payload("h2")).encode())
check(code == 126 and err.startswith(b"agentmap-wrap: cannot run "), "(h) non-executable hook: exit 126")
check(direct("/nonexistent/hook arg", b"")[0] == 127, "(h) the same command through sh also gives 127")

# ---- (i) no "--"
for what, argv in (("no --", ["python3", WRAP, "--root", ROOT, "echo", "x"]), ("nothing after --", ["python3", WRAP, "--"]),
                   ("blank after --", ["python3", WRAP, "--", " "])):
    check(run(argv, b"{}") == (1, b"", b"agentmap-wrap: no hook command given\n"), "(i) %s: exit 1 and one stderr line" % what)
check(run(["python3", WRAP, "--future-flag", "1", "--", "exit 0"], b"{}") == (0, b"", b""), "(i) unknown arguments are ignored")

# ---- (j) --name
hook = os.path.join(tmp, "bin dir", "my-hook.v2.sh")
os.makedirs(os.path.dirname(hook))
open(hook, "w").write("#!/bin/sh\ncat >/dev/null\nexit 0\n")
os.chmod(hook, 0o755)
wrap([hook, "--flag"], json.dumps(payload("j1")).encode(), name=None)
check(cnt("j1", name="my-hook.v2.sh") is not None, "(j) no --name: basename of the first word (argv form)")
wrap("cat >/dev/null; true", json.dumps(payload("j2")).encode(), name=None)
check(cnt("j2", name="cat") is not None, "(j) no --name, one word: first word of the shell command")
wrap("cat >/dev/null", json.dumps(payload("j3")).encode(), name="bad name!")
check(cnt("j3", name="cat") is not None, "(j) --name of the wrong shape -> basename")
wrap("cat >/dev/null", json.dumps(payload("j4")).encode(), name=None, extra=["--name=ok.name-1"])
check(cnt("j4", name="ok.name-1") is not None, "(j) --name=VALUE")

# ---- (k) .cnt names
wrap("cat >/dev/null", json.dumps(payload("k1", agent_id="a/b 1")).encode())
check(cnt("k1", target="a_b_1") is not None, "(k) agent_id -> safe_name(agent_id)")
wrap("cat >/dev/null", json.dumps(payload("k2", prompt_id=None)).encode())
check(cnt("k2", pid="none") is not None, "(k) no prompt_id -> none")
long_pid = "p/" + "x" * 60
wrap("cat >/dev/null", json.dumps(payload("k3", prompt_id=long_pid)).encode())
check(cnt("k3", pid=("p_" + "x" * 60)[:40]) is not None, "(k) prompt_id -> safe_name, first 40 characters")
ls = lines("k1")
check(ls and json.loads(open(os.path.join(rundir("k1"), "hooks.jsonl")).readline()).get("agent_id") == "a/b 1", "(k) agent_id on the line as given")

# ---- (l) secrets
sid = "l1"
wrap("cat >/dev/null; echo 'failed: token=abc123 api_key: sk-abcdefghijk' >&2; exit 2",
     json.dumps(payload(sid, tool_input={"command": "curl -H 'Authorization: Bearer abc123' x?token=abc123"})).encode())
c = (lines(sid) or [{}])[-1]
check("abc123" not in json.dumps(c) and "sk-abcdefghijk" not in json.dumps(c) and "***" in c.get("target", "")
      and "***" in c.get("reason", ""), "(l) secrets in target / reason / cmd are ***")

# ---- (m) parity with the collector
def load(path, name):
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader)
    m = importlib.util.module_from_spec(spec)
    loader.exec_module(m)
    return m
W, C = load(WRAP, "am_wrap"), load(COLLECT, "am_collect")
texts = ["", "plain", "token=abc", "Bearer xyz.abc", "api_key: 'sk-1234567890ab'", "ghp_" + "a" * 30, "a\nb\r\nc",
         "x" * 1000, "日本語の文字列。password=秘密", None, 42, "AKIA" + "A" * 16, "/a/b/" + "c" * 200, "line1\nline2 token: t",
         "xoxb-1234567890-abc", "authorization=Basic%20abc", "  spaced  ", "-home-user", "a/b\\c:d", "ok"]
# 指摘 12 の形と「伏せない」例（入力, 期待値）。tests/test_check_provider.lua の REDACT_CASES と同じ表（Lua との一致を見る）
REDACT_CASES = [
    ("mysql -u root -phunter2 appdb", "mysql -u root -p*** appdb"),
    ("mysqldump -uroot -p'hunter2' db", "mysqldump -uroot -p'***' db"),
    ("mysql -u root -p appdb", "mysql -u root -p appdb"),
    ("sshpass -p hunter2 ssh -p 22 u@h", "sshpass -p *** ssh -p 22 u@h"),
    ("docker login -u bob -p hunter2 reg.invalid", "docker login -u bob -p *** reg.invalid"),
    ("x --password hunter2 --passwd hunter2 --pass hunter2", "x --password *** --passwd *** --pass ***"),
    ("x --token hunter2 --secret hunter2 --api-key hunter2 --with-token hunter2",
     "x --token *** --secret *** --api-key *** --with-token ***"),
    ("x --password=hunter2 --TOKEN=hunter2", "x --password=*** --TOKEN=***"),
    ("git clone https://bob:hunter2@example.invalid/r.git", "git clone https://bob:***@example.invalid/r.git"),
    ("curl https://:hunter2@h/x", "curl https://:***@h/x"),
    ("curl -u bob:hunter2 https://h/", "curl -u bob:*** https://h/"),
    ("curl -ubob:hunter2 --user bob:hunter2 h", "curl -ubob:*** --user bob:*** h"),
    ("DB_PASS=hunter2 ./run", "DB_PASS=*** ./run"),
    ("APP_KEY=hunter2 DB_PASSWORD=hunter2 MYSQL_PWD=hunter2 MY_SECRET='hunter2' API_TOKEN=hunter2",
     "APP_KEY=*** DB_PASSWORD=*** MYSQL_PWD=*** MY_SECRET='***' API_TOKEN=***"),
    ("aws configure set aws_secret_access_key AbC123", "aws configure set aws_secret_access_key ***"),
    ("aws_secret_access_key = AbC123 client_secret: AbC123", "aws_secret_access_key = *** client_secret: ***"),
    ("Permission denied: mysql -phunter2 db | curl -u bob:hunter2 h", "Permission denied: mysql -p*** db | curl -u bob:*** h"),
    ("PGPASSWORD=hunter2 psql; GITHUBTOKEN=hunter2 XPASSWD=hunter2 MYSECRET = hunter2",
     "PGPASSWORD=*** psql; GITHUBTOKEN=*** XPASSWD=*** MYSECRET = ***"),
    ("PASSWORD_FILE=/run/x TOKENIZER=bert MONKEY=banana BYPASS=1", "PASSWORD_FILE=/run/x TOKENIZER=bert MONKEY=banana BYPASS=1"),
    # 伏せない例
    ("mkdir -p dir", "mkdir -p dir"),
    ("ssh -p 22 host", "ssh -p 22 host"),
    ("cp -p a b && cp -pr a b && tar -pxvf a.tar", "cp -p a b && cp -pr a b && tar -pxvf a.tar"),
    ("grep -P 'a+' f", "grep -P 'a+' f"),
    ("git add -u && sort -u f && ps -u root && curl -u bob h", "git add -u && sort -u f && ps -u root && curl -u bob h"),
    ("mysql --port 3306 -P3306", "mysql --port 3306 -P3306"),
    ("http://host:8080/path", "http://host:8080/path"),
    ("api_keys are rotated; DB_PASSWORD_FILE=/run/x --token-file /x", "api_keys are rotated; DB_PASSWORD_FILE=/run/x --token-file /x"),
]
texts += [a for a, _b in REDACT_CASES]
same = True
for s in texts:
    for fn, args in (("redact", (s,)), ("head", (s,)), ("head", (s, 30)), ("tail", (s,)), ("tail", (s, 10)),
                     ("safe_name", (s,)), ("slug_of", ({"cwd": s},)), ("slug_of", ({"transcript_path": s, "cwd": "/x"},))):
        a, b = getattr(W, fn)(*args), getattr(C, fn)(*args)
        if a != b:
            same = False
            print("    differ:", fn, repr(args)[:60], repr(a)[:60], repr(b)[:60])
    for tool, ti in (("Bash", {"command": s}), ("Write", {"file_path": s}), ("NotebookEdit", {"notebook_path": s}),
                     ("Read", {"file_path": s}), ("Grep", {"pattern": s}), ("Glob", {"pattern": s}), ("WebFetch", {"url": s}),
                     ("Agent", {"description": s}), ("Other", {"x": s}), ("Bash", s)):
        if W.tool_target(tool, ti) != C.tool_target(tool, ti):
            same = False
            print("    differ: tool_target", tool, repr(s)[:40])
saved = {k: os.environ.get(k) for k in ("AGENTMAP_DIR", "AGENTFLOW_DIR", "XDG_DATA_HOME")}
for env in ({}, {"AGENTMAP_DIR": "/a"}, {"AGENTFLOW_DIR": "/b"}, {"XDG_DATA_HOME": "/x"}):
    for k in saved:
        os.environ.pop(k, None)
    os.environ.update(env)
    for argv in ([], ["--root", "/r"], ["--root=~/r"], ["--root"], ["--root", ""], ["x", "--root", "/q"]):
        if W.root_dir(argv) != C.root_dir(argv):
            same = False
            print("    differ: root_dir", env, argv)
for k, v in saved.items():
    os.environ.pop(k, None)
    if v is not None:
        os.environ[k] = v
check(same, "(m) redact / head / tail / safe_name / slug_of / root_dir / tool_target: same output as the collector (20 inputs)")
bad_cases = [(a, W.redact(a), C.redact(a)) for a, b in REDACT_CASES if not (W.redact(a) == C.redact(a) == b)]
for x in bad_cases:
    print("    redact:", repr(x)[:160])
check(not bad_cases and not any(k in W.redact(a) for a, _b in REDACT_CASES for k in ("hunter2", "AbC123")),
      "(m) redact: review finding 12 forms masked, ordinary -p / -u left alone, same in wrap and collector (%d cases)" % len(REDACT_CASES))
class Boom:
    def sub(self, *a):
        raise RuntimeError("boom")
fail_ok = True
for M in (W, C):
    saved_kv = M.SECRET_KV
    M.SECRET_KV = Boom()
    try:
        fail_ok = fail_ok and M.redact("token=hunter2") == "***"
    finally:
        M.SECRET_KV = saved_kv
check(fail_ok, "(m) redact: an error while masking returns *** (never the unmasked text)")
check(len(W.now_iso()) == len(C.now_iso()) == 24 and W.now_iso().endswith("Z"), "(m) now_iso: same shape")
pa, pb = os.path.join(tmp, "ap_w"), os.path.join(tmp, "ap_c")
W.append(pa, b"x"); W.append(pa, b"y"); C.append(pb, b"x"); C.append(pb, b"y")
check(open(pa, "rb").read() == open(pb, "rb").read() == b"x\ny\n" and os.stat(pa).st_mode & 0o777 == os.stat(pb).st_mode & 0o777,
      "(m) append: same bytes and mode")

# ---- (n) time / R10 environment and working folder
stdin = json.dumps(payload("n1")).encode()
def avg(fn, n=5):
    t0 = time.time()
    for _ in range(n):
        fn()
    return (time.time() - t0) / n * 1000
fn_direct = lambda: direct("cat >/dev/null", stdin)
fn_wrap = lambda: wrap("cat >/dev/null", stdin)
fn_direct(); fn_wrap()
d_ms, w_ms = avg(fn_direct), avg(fn_wrap)
# CI の機械（特に macOS）は遅くて揺れるので、そこでは上限をゆるめる
LIMIT = 250 if os.environ.get("CI") else 60
check(w_ms - d_ms < LIMIT, "(n) the wrapper adds %.1f ms (direct %.1f ms, wrapped %.1f ms; limit %d)" % (w_ms - d_ms, d_ms, w_ms, LIMIT))
wd = os.path.join(os.path.realpath(tmp), "work dir")  # macOS: /var は /private/var へのリンク。sh の $PWD は実体のほう
os.makedirs(wd)
env = dict(os.environ, CLAUDE_PROJECT_DIR="/home/user/work/demo")
real = 'cat >/dev/null; printf "%s|%s" "$CLAUDE_PROJECT_DIR" "$PWD"'
got = wrap(real, stdin, cwd=wd, env=env)
check(got == direct(real, stdin, cwd=wd, env=env) and got[1] == ("/home/user/work/demo|" + wd).encode(),
      "(n) R10: environment variables and the working folder reach the hook")

# ---- (o) Python < 3.11 (process_group が無い版) の道を、包みを書き換えずに通す
HARNESS = os.path.join(tmp, "harness.py")
open(HARNESS, "w").write("""
import sys, runpy, subprocess, time
mode, n = sys.argv[1], int(sys.argv[2])
sys.argv = sys.argv[3:]
if mode == "old":
    sys.version_info = (3, 10, 0, "final", 0)
def boom(orig):
    k = [0]
    def f(*a, **kw):
        k[0] += 1
        if k[0] == n:
            raise RuntimeError("injected")
        return orig(*a, **kw)
    return f
if mode == "communicate":
    subprocess.Popen.communicate = boom(subprocess.Popen.communicate)
if mode == "time":
    time.time = boom(time.time)
runpy.run_path(sys.argv[0], run_name="__main__")
""")
def via(mode, n=0):
    return ["python3", HARNESS, mode, str(n), WRAP]
def killall(pat):
    for pid in pgrep(pat):
        try:
            os.kill(int(pid), signal.SIGKILL)
        except OSError:
            pass
for mode in ("old", "now"):
    pre = via("old") if mode == "old" else ["python3", WRAP]
    for what, real, pat, limit in (("piped grandchild ends too", "cat >/dev/null; sleep 41.4 | cat", "sleep 41.4", 3),
                                   ("detached grandchild holds the output", "cat >/dev/null; setsid sleep 41.6 & sleep 41.5", "sleep 41.5", 2)):
        p = subprocess.Popen(pre + ["--root", ROOT, "--name", "t", "--", real], stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        p.stdin.write(b"{}")
        p.stdin.close()
        time.sleep(0.6)
        t0 = time.time()
        p.send_signal(signal.SIGTERM)
        try:
            p.wait(timeout=8)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
        dt = time.time() - t0
        time.sleep(0.2)
        left = pgrep(pat)
        check(p.returncode == 143 and dt < limit and not left,
              "(o) %s path, %s: exit 143 in %.1f s (limit %d), %s left" % (mode, what, dt, limit, "nothing" if not left else "process"))
        killall(pat)
    killall("sleep 41.6")
real = "x=$(cat); printf '%s' \"$x\" | head -c 4; echo e >&2; exit 2"
check(run(via("old") + ["--", real], b"{abc}") == direct(real, b"{abc}"), "(o) old path: same exit / stdout / stderr as direct")

# ---- (p) 子を起動した後の故障。本物の結果を返す。0 と 2 を作らない（R7）
STDIN = json.dumps(payload("p1")).encode()
ok_all, worst = True, ""
for code in (0, 1, 2):
    for slow in ("", "sleep 1.2; "):
        real = "x=$(cat); %sprintf '%%s' \"$x\" | head -c 20; echo err >&2; exit %d" % (slow, code)
        exp = direct(real, STDIN)
        for mode in ("communicate", "time"):
            for n in range(1, 9):
                got = run(via(mode, n) + ["--root", ROOT, "--name", "p", "--", real], STDIN)
                if (got[0] == 0 and exp[0] != 0) or (got[0] == 2 and exp[0] != 2):
                    ok_all, worst = False, "invented %d (%s %d, real %d)" % (got[0], mode, n, exp[0])
                elif got != exp and ok_all:
                    ok_all, worst = False, "differs (%s %d, real %d): %r" % (mode, n, exp[0], got)
check(ok_all, "(p) a fault after the hook started: same exit / stdout / stderr as direct, never 0 or 2 invented " + worst)

# ---- (q) R10: C ロケール（LANG 無し・LANG=C・LC_CTYPE=C）で、Python が足す LC_CTYPE を子に渡さない
real = "cat >/dev/null; env | LC_ALL=C sort"
base = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": tmp}
for what, extra in (("no LANG", {}), ("LANG=C", {"LANG": "C"}), ("LC_CTYPE=C", {"LC_CTYPE": "C"}),
                    ("LC_CTYPE=C.UTF-8 set by the user", {"LC_CTYPE": "C.UTF-8"}), ("LANG=C.UTF-8", {"LANG": "C.UTF-8"})):
    env = dict(base, **extra)
    got, exp = wrap(real, b"{}", env=env), direct(real, b"{}", env=env)
    if not os.path.exists("/proc/self/environ"):
        # /proc の無い OS（macOS）では包みは元の環境を知れない。Python が足す 2 つは比べない
        drop = lambda r: (r[0], b"".join(l for l in r[1].splitlines(True)
                                         if not l.startswith((b"__CF_USER_TEXT_ENCODING=", b"LC_CTYPE="))), r[2])
        got, exp = drop(got), drop(exp)
    check(got == exp, "(q) %s: the hook sees the same environment as direct%s" % (
        what, "" if got == exp else " got=%r exp=%r" % (got[1][-200:], exp[1][-200:])))

# ---- (r) B1: 裏に子を残す hook。本体が終わった時点の結果を、待たずに返す（直に登録したときと同じ）
def direct_files(real, stdin):
    """直に動かし、出力はファイルで受ける（本体の終了だけを待つ。Claude Code が直に動かしたときと同じ線）"""
    with open(os.path.join(tmp, "d.out"), "w+b") as fo, open(os.path.join(tmp, "d.err"), "w+b") as fe:
        p = subprocess.run(["sh", "-c", real], input=stdin, stdout=fo, stderr=fe)
        fo.seek(0); fe.seek(0)
        return (128 - p.returncode if p.returncode < 0 else p.returncode), fo.read(), fe.read()
def timed(argv, stdin):
    t = time.time()
    got = run(argv, stdin)
    return got, time.time() - t
DENY = HSO(permissionDecision="deny", permissionDecisionReason="no")
big = "head -c 200000 /dev/zero | tr '\\0' x; "
for mode in ("now", "old"):
    pre = via("old") if mode == "old" else ["python3", WRAP]
    for i, (what, real, letter) in enumerate((
            ("deny JSON", "cat >/dev/null; (sleep 5.11 &); printf '%%s' '%s'" % json.dumps(DENY), b"B"),
            ("exit 2 + stderr", "cat >/dev/null; (sleep 5.12 &); echo 'blocked here' >&2; exit 2", b"B"),
            ("pass", "cat >/dev/null; (sleep 5.13 &); exit 0", b"P"),
            ("200 KB before exit, late output after", "cat >/dev/null; " + big + "(sleep 0.6; echo late; sleep 5.14) & exit 0", b"P"))):
        sid = "r%s%d" % (mode, i)
        stdin = json.dumps(payload(sid)).encode()
        got, dt = timed(pre + ["--root", ROOT, "--name", "t", "--", real], stdin)
        exp = direct_files(real, stdin)
        if i == 3:  # 本体の終了の後に書かれた "late" は拾わなくてよい
            same = got[0] == exp[0] and got[1][:200000] == exp[1][:200000] and len(got[1]) in (200000, 200005)
        else:
            same = got == exp
        check(same and dt < 1.0 and (cnt(sid) or b" ")[:1] == letter,
              "(r) %s path, background child left, %s: same result as direct in %.2f s (limit 1), .cnt %r" % (
                  mode, what, dt, (cnt(sid) or b"")[:1]))
    check(len(pgrep("sleep 5.13")) > 0, "(r) %s path: the background child a passing hook left is not killed (same as direct)" % mode)
    for pat in ("sleep 5.11", "sleep 5.12", "sleep 5.13", "sleep 5.14", "sleep 0.6"):
        killall(pat)

# ---- (s) R4: 信号で止めた hook の下に SIGTERM を無視する孫が残っても、包みはそれを SIGKILL して終わる
for mode in ("now", "old"):
    pre = via("old") if mode == "old" else ["python3", WRAP]
    for what, real, pat in (("grandchild holds the output", "cat >/dev/null; sh -c \"trap '' TERM; sleep 42.1\" & sleep 42.2", "sleep 42.1"),
                            ("grandchild with its output closed", "cat >/dev/null; sh -c \"trap '' TERM; sleep 42.3\" >/dev/null 2>&1 & sleep 42.4", "sleep 42.3")):
        p = subprocess.Popen(pre + ["--root", ROOT, "--name", "t", "--", real], stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        p.stdin.write(b"{}")
        p.stdin.close()
        time.sleep(0.6)
        t0 = time.time()
        p.send_signal(signal.SIGTERM)
        try:
            p.wait(timeout=8)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
        dt = time.time() - t0
        time.sleep(0.2)
        left = pgrep(pat)
        check(p.returncode == 143 and dt < 1.5 and not left,
              "(s) %s path, %s: exit 143 in %.1f s, %s" % (mode, what, dt, "grandchild killed" if not left else "grandchild LEFT"))
        killall(pat)
        killall(pat.replace(".1", ".2").replace(".3", ".4"))

check(not os.path.exists(os.path.join(cfg, "bin", "__pycache__")), "no __pycache__ in the plugin's bin/")

sys.exit(1 if bad else 0)
PY
code=$?
if [ $code -eq 0 ]; then echo "PASS test_wrap.sh"; else echo "FAIL test_wrap.sh"; exit 1; fi
