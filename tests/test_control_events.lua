-- ============================================================
--  test_control_events.lua -- controls on the Neovim side (events.lua, DESIGN-v0.2-controls §3.3・§4.2・§4.3)
--    .cnt（包み越しの hook の数）: poll_steps で読む・増えたら増える・events.jsonl に書かない・load し直しても同じ
--    transcript から拾う: control_seen が 1 回ずつ（2 回 poll しても増えない）
--    scan_controls: 終わった箱を 1 回に 1 箱（2・1・0）、transcript の無い箱は missing
--    上限: 501 件目で controls_truncated。controls.transcript = false で control_seen が出ない
--    包みとの往復（bin/agentmap-wrap と python3 があるときだけ）
--  記録の保存先は一時フォルダ（minimal_init.lua の AGENTMAP_DIR）。
--  実行: nvim --headless --clean -u tests/minimal_init.lua -l tests/test_control_events.lua
--  requires: python3（包みとの往復の節。無ければ SKIP）
-- ============================================================
local t = require("t")
local events = require("agentmap.events")
local state = require("agentmap.state")
local util = require("agentmap.util")
local config = require("agentmap.config")

local ROOT = vim.env.AGENTMAP_DIR
local FIX = vim.g.agentmap_test_dir .. "/fixtures"
local REPO = vim.fn.fnamemodify(vim.g.agentmap_test_dir, ":h")
local SLUG = "-tmp-agentmap-test-ctl"
local P = "f1c00000-0000-4000-8000-0000000000aa"
local A, B1, B2, B3 = "afeed000000000071", "afeed000000000072", "afeed000000000073", "afeed000000000074"
local T0 = os.time() - 600
local function iso(sec) return os.date("!%Y-%m-%dT%H:%M:%S.000Z", sec) end

local n_run = 0
--- 一時の run を作る（SessionStart・指示・子 A）。extra は hooks.jsonl に足す行
local function new_run(extra)
  n_run = n_run + 1
  local sid = ("f1c0ffee-0000-4000-8000-%012d"):format(n_run)
  local dir = ROOT .. "/projects/" .. SLUG .. "/runs/" .. sid
  vim.fn.mkdir(dir, "p")
  local function hook(ev, sec, f)
    local r = { session_id = sid, hook_event_name = ev, cwd = "/tmp/agentmap-test/ctl", prompt_id = P,
      transcript_path = "/tmp/agentmap-test/claude/projects/" .. SLUG .. "/" .. sid .. ".jsonl",
      _v = 1, _ts = iso(T0 + sec), _src = "claude_hook" }
    for k, v in pairs(f or {}) do r[k] = v end
    return vim.json.encode(r)
  end
  local lines = {
    hook("SessionStart", 0, { source = "startup" }),
    hook("UserPromptSubmit", 1, { prompt_head = "work" }),
    hook("SubagentStart", 2, { agent_id = A, agent_type = "general-purpose" }),
  }
  for _, x in ipairs(extra and extra(hook) or {}) do lines[#lines + 1] = x end
  local f = assert(io.open(dir .. "/hooks.jsonl", "wb"))
  for _, l in ipairs(lines) do f:write(l .. "\n") end
  f:close()
  return dir, sid
end

local function evs_of(dir, name)
  local out = {}
  for _, e in ipairs(util.json_lines(dir .. "/events.jsonl", 0)) do
    if e.event == name then out[#out + 1] = e end
  end
  return out
end

local function write(p, s, mode)
  local f = assert(io.open(p, mode or "wb"))
  f:write(s)
  f:close()
end

-- ---------- 1. .cnt（§4.2） ----------
do
  local dir = new_run()
  local run = events.load(dir)
  t.eq(state.control_summary(run.state, A).total, 0, "no .cnt → 0")
  vim.fn.mkdir(dir .. "/controls", "p")
  local cnt = dir .. "/controls/" .. A .. "~protect-folders~" .. P .. ".cnt"
  write(cnt, "P000003\np000002\nB000004\n")
  write(dir .. "/controls/ROOT~run-tests~none.cnt", "t030012\n")
  events.poll_steps(run)
  local sm = state.control_summary(run.state, A)
  t.eq({ sm.pass, sm.block, sm.unknown }, { 2, 1, 0 }, "poll_steps reads .cnt → counts")
  t.eq(sm.rows[1] and { sm.rows[1].key, sm.rows[1].ms_avg, sm.rows[1].ms_max }, { "hook:protect-folders", 3, 4 }, "row: ms_avg / ms_max")
  local e = run.state.control_counts[A .. "\0protect-folders\0" .. P]
  t.eq(e and { e.n, e.lines, e.prompt_id }, { 3, 2, P }, "control_counts entry: n, lines (upper case), prompt_id")
  t.eq(state.control_summary(run.state, "ROOT").unknown, 1, "ROOT~…~none.cnt → ROOT, aborted → unknown")
  t.eq(run.state.control_counts["ROOT\0run-tests\0"].prompt_id, nil, "pid none → prompt_id nil")
  -- 通過の平均は通過の回だけ（時間切れの 5 秒を入れない）。詳細の「passes」の行はこれを出す
  write(dir .. "/controls/ROOT~slow-check~none.cnt", "P000800\np000800\nt005000\n")
  events.poll_steps(run)
  local slow
  for _, r in ipairs(state.control_summary(run.state, "ROOT").rows) do
    if r.key == "hook:slow-check" then slow = r end
  end
  t.eq(slow and { slow.ms_avg, slow.ms_pass_avg }, { 2200, 800 }, "slow-check: ms_avg 2200 (all runs), ms_pass_avg 800 (passes only)")
  t.eq(state.control_summary(run.state, "ROOT").rows[1] and true, true, "ROOT rows")
  -- 増えたら増える（書きかけの 1 回は次に回す）
  write(cnt, "b000005\nb00", "ab")
  events.poll_steps(run)
  t.eq(state.control_summary(run.state, A).block, 2, ".cnt grew → block 2 (a partial record waits)")
  write(cnt, "0001\n", "ab")
  events.poll_steps(run)
  t.eq(state.control_summary(run.state, A).block, 3, "the partial record completes → block 3")
  local rev = run.state.ctl_rev
  events.poll_steps(run)
  t.eq(run.state.ctl_rev, rev, "nothing changed → ctl_rev unchanged")
  t.eq(#evs_of(dir, "control_counts"), 0, "control_counts is never written to events.jsonl")
  -- load し直しても同じ数（state.json の控えから読んでも、.cnt を読み直す）
  local again = events.load(dir)
  local sa = state.control_summary(again.state, A)
  t.eq({ sa.pass, sa.block }, { 2, 3 }, "events.load again → same counts")
  local third = events.load(dir)
  t.ok(vim.deep_equal(again.state, third.state), "events.load twice → the same state (vim.deep_equal)")
  -- 控えを消して作り直しても同じ
  os.remove(dir .. "/state.json")
  local fresh = events.load(dir)
  local sf = state.control_summary(fresh.state, A)
  t.eq({ sf.pass, sf.block, sf.unknown }, { 2, 3, 0 }, "rebuilt without state.json → same counts")
  t.ok(vim.deep_equal(fresh.state.control_counts, third.state.control_counts), "rebuilt control_counts = cached control_counts")
  t.ok(vim.deep_equal(fresh.state, events.load(dir).state), "rebuilt then loaded from state.json → the same state")
end

-- ---------- 2. transcript から拾う（§3.3・§4.3） ----------
do
  local dir = new_run()
  local run = events.load(dir)
  local tp = dir .. "/agent-" .. A .. ".jsonl"
  vim.fn.writefile(vim.fn.readfile(FIX .. "/transcript_controls.jsonl"), tp)
  events.emit(run, { event = "agent_updated", agent_id = A, transcript_path = tp, src = "system" })
  events.poll_steps(run)
  local seen = evs_of(dir, "control_seen")
  t.eq(#seen, 16, "control_seen once per control in the transcript")
  t.eq(seen[1] and { seen[1].agent_id, seen[1].source, seen[1].src }, { A, "transcript", "system" }, "control_seen: agent_id / source / src")
  local ids = {}
  for _, e in ipairs(seen) do ids[e.control_id] = (ids[e.control_id] or 0) + 1 end
  local dup = false
  for _, n in pairs(ids) do if n > 1 then dup = true end end
  t.ok(not dup, "no id twice")
  events.poll_steps(run)
  t.eq(#evs_of(dir, "control_seen"), 16, "poll again → no new control_seen")
  local sm = state.control_summary(run.state, A)
  -- block: C1・C2・C3・C8（hook）＋ rule・user×3・auto_mode×4・other（permission）= 4 + 9 / unknown: C5・C6・cancelled
  t.eq({ sm.block, sm.unknown, sm.pass }, { 13, 3, 0 }, "summary from the transcript")
  -- Neovim を開き直して読み直しても増えない
  local run2 = events.load(dir)
  run2.state.agents[A].transcript_path = tp
  events.poll_steps(run2)
  t.eq(#evs_of(dir, "control_seen"), 16, "reopened and re-read → no new control_seen")
  -- 箱が終わった直後の最後の 1 回で controls_scanned
  write(dir .. "/hooks.jsonl", vim.json.encode({ session_id = run.sid, hook_event_name = "SubagentStop", agent_id = A,
    prompt_id = P, _v = 1, _ts = iso(T0 + 100), _src = "claude_hook" }) .. "\n", "ab")
  events.poll(run2)
  t.eq(run2.state.agents[A].status, "DONE", "A is DONE")
  events.poll_steps(run2)
  local sc = evs_of(dir, "controls_scanned")
  t.eq(#sc, 1, "the last read after the end → controls_scanned")
  t.eq(sc[1] and sc[1].agent_id, A, "controls_scanned agent_id")
  t.eq(run2.state.agents[A].ctl_scanned, true, "a.ctl_scanned")
  -- 終わった箱の道具の呼び出しの輪（8 行 × 最大 64 KB）はメモリに残さない（初回レビューの指摘 13）
  local memo = run2._steps and run2._steps[A]
  t.eq(memo and memo.final, true, "memo.final after the last read")
  t.eq(memo and memo.idx and #(memo.idx.tool_ring or {}), 0, "tool_ring emptied once the box has ended")
  t.eq(events.scan_controls(run2), 0, "nothing left for scan_controls")
end

-- ---------- 3. scan_controls（終わった箱を 1 回に 1 箱） ----------
do
  local tp
  local dir = new_run(function(hook)
    return {
      hook("SubagentStart", 3, { agent_id = B1, agent_type = "general-purpose" }),
      hook("SubagentStart", 4, { agent_id = B2, agent_type = "general-purpose" }),
      hook("SubagentStart", 5, { agent_id = B3, agent_type = "general-purpose" }),
      hook("SubagentStop", 6, { agent_id = B1 }),
      hook("SubagentStop", 7, { agent_id = B2 }),
      hook("SubagentStop", 8, { agent_id = B3 }),
    }
  end)
  tp = dir .. "/agent-" .. B1 .. ".jsonl"
  vim.fn.writefile(vim.fn.readfile(FIX .. "/transcript_controls.jsonl"), tp)
  local run = events.load(dir)
  events.emit(run, { event = "agent_updated", agent_id = B1, transcript_path = tp, src = "system" })
  t.eq(state.controls_unscanned(run.state), 3, "3 ended boxes not read yet")
  t.eq(events.scan_controls(run), 2, "scan_controls → 2 left")
  t.eq(#evs_of(dir, "control_seen"), 16, "B1's transcript read in one call")
  t.eq(run.state.agents[B1].ctl_scanned, true, "B1 scanned")
  t.eq(events.scan_controls(run), 1, "scan_controls → 1 left")
  t.eq(events.scan_controls(run), 0, "scan_controls → 0 left")
  t.eq(events.scan_controls(run), 0, "nothing left → 0")
  local sc = evs_of(dir, "controls_scanned")
  t.eq(#sc, 3, "one controls_scanned per box")
  t.eq({ sc[2].agent_id, sc[2].missing, sc[3].agent_id, sc[3].missing }, { B2, true, B3, true }, "boxes without a transcript → missing")
  t.eq(state.controls_unscanned(run.state), 0, "controls_unscanned → 0")
  t.eq(state.control_summary(run.state, B1).block, 13, "B1's controls are on B1")
end

-- ---------- 4. 501 件目で controls_truncated ----------
do
  local dir = new_run()
  local run = events.load(dir)
  local tp = dir .. "/many.jsonl"
  local f = assert(io.open(tp, "wb"))
  for i = 1, 501 do
    f:write(vim.json.encode({ type = "user", promptId = P, uuid = "u" .. i, timestamp = iso(T0 + 200 + i),
      toolDenialKind = "permission-rule",
      message = { role = "user", content = { { type = "tool_result", is_error = true, tool_use_id = "toolu_m" .. i,
        content = "Permission to use Bash with command rm " .. i .. " has been denied." } } } }) .. "\n")
  end
  f:close()
  events.emit(run, { event = "agent_updated", agent_id = A, transcript_path = tp, src = "system" })
  events.poll_steps(run)
  t.eq(#evs_of(dir, "control_seen"), 500, "500 control_seen at most")
  local tr = evs_of(dir, "controls_truncated")
  t.eq(#tr, 1, "controls_truncated once")
  t.eq(tr[1] and tr[1].n, 500, "controls_truncated n = 500")
  t.eq(run.state.controls_truncated, true, "state: controls_truncated")
  write(tp, vim.json.encode({ type = "user", promptId = P, uuid = "u502", timestamp = iso(T0 + 800), toolDenialKind = "cancelled",
    message = { role = "user", content = { { type = "tool_result", tool_use_id = "toolu_m502", content = "x" } } } }) .. "\n", "ab")
  events.poll_steps(run)
  t.eq(#evs_of(dir, "control_seen"), 500, "after the cap → no more control_seen")
  t.eq(#evs_of(dir, "controls_truncated"), 1, "controls_truncated still once")
end

-- ---------- 5. controls.transcript = false ----------
do
  config.setup({ controls = { transcript = false } })
  local dir = new_run()
  local run = events.load(dir)
  local tp = dir .. "/agent-" .. A .. ".jsonl"
  vim.fn.writefile(vim.fn.readfile(FIX .. "/transcript_controls.jsonl"), tp)
  events.emit(run, { event = "agent_updated", agent_id = A, transcript_path = tp, src = "system" })
  events.poll_steps(run)
  t.eq(#evs_of(dir, "control_seen"), 0, "controls.transcript = false → no control_seen")
  t.eq(events.scan_controls(run), 0, "controls.transcript = false → scan_controls does nothing")
  config.setup({ controls = false })
  events.poll_steps(run)
  t.eq(#evs_of(dir, "control_seen"), 0, "controls = false → no control_seen")
  config.setup({})
end

-- ---------- 6. 包みとの往復（bin/agentmap-wrap → hooks.jsonl と .cnt → poll → state） ----------
do
  local wrap = REPO .. "/bin/agentmap-wrap"
  if vim.fn.executable("python3") ~= 1 or vim.fn.filereadable(wrap) ~= 1 then
    t.skip("round trip with bin/agentmap-wrap (python3 or the wrapper is missing)")
  else
    local dir, sid = new_run()
    local run = events.load(dir)
    local payload = vim.json.encode({ session_id = sid, hook_event_name = "PreToolUse", cwd = "/tmp/agentmap-test/ctl",
      transcript_path = "/tmp/agentmap-test/claude/projects/" .. SLUG .. "/" .. sid .. ".jsonl", prompt_id = P,
      agent_id = A, tool_name = "Bash", tool_use_id = "toolu_wrap1", tool_input = { command = "rm -rf build" } })
    local r = vim.system({ "python3", wrap, "--root", ROOT, "--name", "rt-check", "--", "echo nope-from-check >&2; exit 2" },
      { stdin = payload, text = true }):wait(20000)
    t.eq(r.code, 2, "the wrapper returns the real hook's exit code (2)")
    t.eq(r.stderr, "nope-from-check\n", "the wrapper passes stderr through")
    events.poll(run)
    events.poll_steps(run)
    local sm = state.control_summary(run.state, A)
    t.eq(sm.block, 1, "round trip: block == 1 on the box (from .cnt)")
    local items = state.controls_of(run.state, A)
    t.eq(#items, 1, "round trip: one item")
    t.eq(items[1] and { items[1].name, items[1].verdict, items[1].via, items[1].wrapped, items[1].tool_use_id },
      { "rt-check", "block", "exit2", true, "toolu_wrap1" }, "round trip: the item")
    t.matches(items[1] and items[1].reason, "nope%-from%-check", "round trip: reason = stderr")
    t.eq(#evs_of(dir, "control_counts"), 0, "round trip: nothing about counts in events.jsonl")
  end
end

t.done()
