-- 本人の操作（関門・一時停止・修正指示）を縁の件数から外し、一覧にだけ出す決まりの試験（2026-11-28 本人の決定）
--   (a) 本人の操作だけがある run は、縁・見出し・凡例が制御 0 件の図と同じ
--   (b) 自動の判定と本人の操作が両方ある箱で、縁の数は自動の分だけ
--   (c) 一覧（c）・run 全体（C）・詳細で組が分かれて出る。印は ✓ ✗ ? でなく、色も赤・緑でない
--   (d) 修正指示の結果の文が届け方（終わり際／道具の直前／親経由／分からない）ごとに合っている
--   (e) 通知は本人の操作では出ない
--   (f) 書き出し：概要と各 Agent の件数は自動の分だけ、本人の操作は ## Controls の別の小見出し
--   実行: nvim --headless --clean -u tests/minimal_init.lua -l tests/test_control_own.lua
local t = require("t")
local here = vim.g.agentmap_test_dir
local cv = require("agentmap.views.controls")
local graph = require("agentmap.graph")
local stm = require("agentmap.state")
local renderer = require("agentmap.renderer")
require("agentmap.i18n").setup("en")
require("agentmap.config").setup({})

local NOW = 1790600000
local PID = "c0ffee02-0000-4000-8000-000000000002"
local function iso(sec) return os.date("!%Y-%m-%dT%H:%M:%S.000Z", sec) end
local function text(res) return table.concat(res.lines, "\n") end
local function has(res, s, msg) t.ok(text(res):find(s, 1, true) ~= nil, (msg or "") .. "：「" .. s .. "」がある\n" .. text(res)) end
local function hasnt(res, s, msg) t.ok(text(res):find(s, 1, true) == nil, (msg or "") .. "：「" .. s .. "」が無い\n" .. text(res)) end
local function row_of(res, s)
  for i, l in ipairs(res.lines) do if l:find(s, 1, true) then return i, l end end
end
local function hl_on_row(res, row)
  local out = {}
  for _, m in ipairs(res.marks) do if m[1] == row - 1 then out[#out + 1] = m[4] end end
  return out
end

-- state_small（ROOT に再開済みの一時停止、[2] に配達済みの修正指示）に、[1] の本人の操作を足す：
--   関門で待っている（held）・関門を通した（pass）・関門の「直す」（fix、終わり際）・道具の直前の修正指示・
--   親経由の修正指示・届け方の分からない修正指示・従わずに終わった修正指示
local function with_own()
  local s = dofile(here .. "/fixtures/state_small.lua")
  s.controls, s.control_order, s.control_counts, s.control_gone, s.ctl_rev = {}, {}, {}, {}, 0
  local function pause(id, f)
    local p = { id = id, agent_id = "a1", kind = "gate", prompt_id = PID }
    for k, v in pairs(f) do p[k] = v end
    s.pauses[id] = p
    s.pause_order[#s.pause_order + 1] = id
  end
  local function steer(id, f)
    local st = { id = id, agent_id = "a1", kind = "steer", status = "DELIVERED", prompt_id = PID }
    for k, v in pairs(f) do st[k] = v end
    s.steers[id] = st
    s.steer_order[#s.steer_order + 1] = id
  end
  pause("g-pass", { status = "RESUMED", hit_at = iso(NOW - 500), release_reason = "user", waited_ms = 4000 })
  steer("s-gate", { text = "fix the failing test first", via = "hook", mode = "block", delivered_at = iso(NOW - 400) })
  pause("g-fix", { status = "RESUMED", hit_at = iso(NOW - 410), steer_id = "s-gate", waited_ms = 9000 })
  steer("s-tool", { text = "use docs/v3", via = "hook", mode = "deny", delivered_at = iso(NOW - 300) })
  steer("s-relay", { text = "also update the README", via = "relay", delivered_via = "SendMessage", delivered_at = iso(NOW - 200),
    relayed_at = iso(NOW - 190) })
  steer("s-plain", { text = "keep it short", via = "hook", delivered_at = iso(NOW - 150) })
  steer("s-nh", { text = "stop now", via = "hook", mode = "block", delivered_at = iso(NOW - 100), held = false,
    held_reason = "handback" })
  pause("g-held", { status = "PAUSED", hit_at = iso(NOW - 50) })
  return s
end

-- 包み越しの hook の数と権限の拒否（自動の判定）を [1] に足す
local function add_auto(s)
  s.control_counts["a1\0protect-folders\0none"] = { agent_id = "a1", name = "protect-folders", prompt_id = "none",
    p = 12, b = 2, a = 0, e = 0, t = 0, u = 0, n = 14, lines = 1, ms_sum = 42, ms_max = 5 }
  s.controls["p:toolu_02"] = { id = "p:toolu_02", kind = "permission", by = "auto_mode", verdict = "deny",
    reason = "[Expose Local Services]", agent_id = "a1", tool_name = "Bash", target = "python3 -m http.server 8000",
    ts = iso(NOW - 30), sources = { hook = true } }
  s.control_order[#s.control_order + 1] = "p:toolu_02"
  s.ctl_rev = s.ctl_rev + 1
  return s
end

-- 制御の問い合わせを外した図（＝制御 0 件の図）
local function layout_without_controls(s)
  local saved_s, saved_t = stm.control_summary, stm.control_totals
  stm.control_summary, stm.control_totals = nil, nil
  local L = graph.layout(s, { width = 200, now = NOW })
  stm.control_summary, stm.control_totals = saved_s, saved_t
  return L
end

-- ------------------------------------------------------------
-- (a) 本人の操作だけ → 縁・見出し・凡例は制御 0 件の図と同じ
-- ------------------------------------------------------------
t.run("(a) own only: the map is the same as with no controls", function()
  local s = with_own()
  local sum = stm.control_summary(s, "a1")
  t.eq({ sum.pass, sum.block, sum.unknown, sum.live, sum.total }, { 0, 0, 0, 0, 0 }, "a1 の自動の判定は 0")
  t.eq(sum.own, 7, "a1 の本人の操作は 7 件（関門 3・修正指示 4。関門の「直す」に使った指示は二重に数えない）")
  local tot = stm.control_totals(s)
  t.eq({ tot.total, tot.own }, { 0, 9 }, "run 全体：自動の判定 0、本人の操作 9（ROOT の一時停止と [2] の修正指示を含む）")
  local L = graph.layout(s, { width = 200, now = NOW })
  local L0 = layout_without_controls(s)
  t.ok(vim.deep_equal(L.lines, L0.lines), "行が同じ")
  t.ok(vim.deep_equal(L.marks, L0.marks), "色が同じ")
  t.ok(not L.lines[1]:find("controls", 1, true), "見出しに controls が無い")
  t.ok(not L.lines[2]:find("passed", 1, true), "凡例に passed が無い")
  for _, id in ipairs({ "ROOT", "a1", "a2" }) do
    t.eq(graph.control_marks(s, graph.agent(s, id), nil), {}, id .. " の縁の印は空")
  end
end)

-- ------------------------------------------------------------
-- (b) 両方ある箱：縁の数は自動の分だけ
-- ------------------------------------------------------------
t.run("(b) both: the edge counts only the automatic verdicts", function()
  local s = add_auto(with_own())
  local c = graph.control_counts_of(s, "a1")
  t.eq({ c.pass, c.block, c.unknown, c.live }, { 12, 3, 0, 0 }, "a1 の縁は ✓12 ✗3（本人の操作の 7 件は入らない）")
  local segs = graph.control_marks(s, graph.agent(s, "a1"), nil, 100)
  local txt = ""
  for _, x in ipairs(segs) do txt = txt .. x[1] end
  t.eq(txt, " ✓12 ✗3 ", "縁の印")
  t.eq(graph.control_totals_text(s), "✓12 ✗3", "見出しの合計も自動の分だけ")
  t.eq(graph.control_marks(s, graph.agent(s, "ROOT"), nil), {}, "本人の一時停止だけの ROOT は何も描かない")
  local L = graph.layout(s, { width = 200, now = NOW })
  t.ok(L.lines[1]:find("controls ✓12 ✗3 ·", 1, true) ~= nil, "見出し（実際: " .. L.lines[1] .. "）")
end)

-- ------------------------------------------------------------
-- (c) 一覧・run 全体・詳細で組が分かれる
-- ------------------------------------------------------------
t.run("(c) lists show the user's own in a group of their own", function()
  local s = add_auto(with_own())
  local B = cv.lines_box(s, "a1", { width = 140, now = NOW })
  local ev = row_of(B, "Events (newest first)")
  local own = row_of(B, "Your gates, pauses and instructions (not counted in ✓ ✗ ?)")
  t.ok(ev and own and ev < own, "出来事の後ろに本人の操作の組")
  t.eq(B.lines[2], "✓ 12 passed · ✗ 3 bounced · ? 0 no verdict · … 0 running", "集計の行は自動の分だけ")
  -- 出来事の組に本人の操作が混ざらない
  for i = ev + 1, own - 1 do
    local l = B.lines[i]
    t.ok(not l:find("gate:", 1, true) and not l:find("instruction", 1, true), "出来事に本人の操作が無い: " .. l)
  end
  hasnt(B, "(agentmap)", "制御ごとに agentmap の行が無い")
  -- 本人の操作の行
  local want = {
    "gate: waiting for you", "instruction not applied", "instruction delivered", "gate: sent back to fix", "gate: let through",
  }
  for _, w in ipairs(want) do has(B, w, "本人の操作の行") end
  local r_fix, l_fix = row_of(B, "gate: sent back to fix")
  t.ok(r_fix > own, "関門の「直す」は本人の操作の組の中")
  t.ok(l_fix:find(graph.pause_mark(), 1, true) ~= nil, "関門は一時停止の印")
  t.ok(l_fix:find("fix the failing test first", 1, true) ~= nil, "指示の本文が付く")
  local r_st, l_st = row_of(B, "instruction delivered")
  t.ok(l_st:find(graph.steer_mark(), 1, true) ~= nil, "修正指示は修正の印")
  for _, r in ipairs({ r_fix, r_st, (row_of(B, "instruction not applied")) }) do
    local l = B.lines[r]
    t.ok(not l:find("✓", 1, true) and not l:find("✗", 1, true), "✓ ✗ を使わない: " .. l)
    for _, h in ipairs(hl_on_row(B, r)) do
      t.ok(h ~= "AgentMapCtlPass" and h ~= "AgentMapCtlBlock" and h ~= "AgentMapCtlUnknown", "赤・緑・黄の印の色を使わない: " .. h)
    end
    t.eq(B.links[r] and B.links[r].kind, "control", "Enter で 1 件")
  end
  -- 絞り込み
  local Bb = cv.lines_box(s, "a1", { width = 140, now = NOW, filter = "block" })
  hasnt(Bb, "gate: sent back to fix", "跳ね返しの絞り込みに本人の操作は出ない")
  hasnt(Bb, "Your gates, pauses and instructions", "跳ね返しの絞り込みでは本人の操作の組を出さない")
  local Bo = cv.lines_box(s, "a1", { width = 140, now = NOW, filter = "own" })
  has(Bo, "filter: gates, pauses, instructions (f)", "絞り込みの名前")
  hasnt(Bo, "Events (newest first)", "本人の操作の絞り込みでは自動の判定を出さない")
  has(Bo, "instruction not applied", "本人の操作は出る")
  -- 1 件
  local I = cv.lines_item(s, stm.control_by_id(s, "a:pause:g-fix"), { width = 120, now = NOW })
  t.eq(I.lines[1], "Control  " .. graph.pause_mark() .. " gate: sent back to fix   BS: back   q: close", "1 件の見出し")
  hasnt(I, "(the hook gave no reason)", "本人の操作に「hook が理由を書かなかった」を出さない")
  -- run 全体
  local R = cv.lines_run(s, { width = 140, now = NOW, foreign = {} })
  t.eq(R.lines[2], "✓ 12 passed · ✗ 3 bounced · ? 0 no verdict", "run の集計は自動の分だけ")
  local ro = row_of(R, "Your gates, pauses and instructions")
  t.ok(ro ~= nil, "run 全体にも本人の操作の組")
  local _, l1 = row_of(R, "  [1] ")
  local r1 = select(1, row_of(R, "gate 3 · instruction 4"))
  t.ok(r1 and r1 > ro, "[1] の行に 関門 3・修正指示 4（実際: " .. tostring(l1) .. "）")
  t.eq(R.links[r1], { kind = "agent", id = "a1" }, "行で Enter → その箱")
  local ww = row_of(R, "Where agents were bounced")
  local wroot = row_of(R, "  ROOT ")
  t.ok(not (wroot and wroot > ww and wroot < (row_of(R, "By control"))), "本人の一時停止だけの ROOT は「跳ね返された箱」に出ない")
  -- 詳細
  local detail = require("agentmap.views.detail")
  local b = renderer.builder()
  detail.controls_section(b, s, graph.agent(s, "a1"), 120, NOW, { wrapped_hooks = 1 })
  local D = b:result()
  has(D, "■ Controls   ✓ 12 passed · ✗ 3 bounced · ? 0 no verdict", "詳細の見出しは自動の分だけ")
  has(D, "Your gates, pauses and instructions: gate 3 · instruction 4 (c: all)", "詳細に本人の操作の 1 行")
  hasnt(D, "sent back", "詳細の跳ね返しの一覧に本人の操作は出ない")
  local b2 = renderer.builder()
  detail.controls_section(b2, s, graph.agent(s, "ROOT"), 120, NOW, { wrapped_hooks = 1 })
  local D2 = b2:result()
  has(D2, "Your gates, pauses and instructions: pause 1", "本人の操作だけの ROOT：その 1 行")
  hasnt(D2, "passed", "本人の操作だけの ROOT：✓ ✗ ? の数を出さない")
  -- 日本語
  require("agentmap.i18n").setup("ja")
  local Bj = cv.lines_box(s, "a1", { width = 140, now = NOW })
  has(Bj, "本人の操作（関門・一時停止・修正指示。✓ ✗ ? には数えません）", "ja の組の名前")
  has(Bj, "関門: 直すよう差し戻した", "ja の行")
  require("agentmap.i18n").setup("en")
end)

-- ------------------------------------------------------------
-- (d) 修正指示の結果の文：届け方ごと
-- ------------------------------------------------------------
t.run("(d) the effect of an instruction follows how it was delivered", function()
  local s = with_own()
  local function effect(cid)
    local c = stm.control_by_id(s, cid)
    return cv.effect_key(s, c, NOW), c and c.delivery
  end
  t.eq({ effect("a:pause:g-fix") }, { "controls.effect_steer_end", "end" }, "関門の「直す」を終わり際に届けた")
  t.eq({ effect("a:steer:s-tool") }, { "controls.effect_steer_tool", "tool" }, "道具の直前（deny）")
  t.eq({ effect("a:steer:s-relay") }, { "controls.effect_steer_relay", "relay" }, "親経由")
  t.eq({ effect("a:steer:s-plain") }, { "controls.effect_steer" }, "届け方が分からない → 届け方に触れない文")
  t.eq({ effect("a:steer:s-nh") }, { "controls.effect_not_held", "end" }, "従わずに終わった")
  local function eff_line(cid)
    local I = cv.lines_item(s, stm.control_by_id(s, cid), { width = 160, now = NOW })
    local _, l = row_of(I, "Effect")
    return l
  end
  t.ok(eff_line("a:steer:s-tool"):find("just before a tool call", 1, true) ~= nil, "道具の直前の文")
  t.ok(eff_line("a:steer:s-relay"):find("main agent", 1, true) ~= nil, "親経由の文")
  t.ok(not eff_line("a:steer:s-relay"):find("finish", 1, true), "親経由の文に「終わらせてもらえず」が無い")
  t.ok(not eff_line("a:steer:s-tool"):find("finish", 1, true), "道具の直前の文に「終わらせてもらえず」が無い")
  local plain = eff_line("a:steer:s-plain")
  t.ok(plain:find("delivered to the agent", 1, true) ~= nil, "分からないときの文（実際: " .. plain .. "）")
  for _, w in ipairs({ "finish", "tool", "main agent", "terminal" }) do
    t.ok(not plain:find(w, 1, true), "分からないときの文は届け方に触れない: " .. w)
  end
  t.ok(eff_line("a:pause:g-fix"):find("not allowed to finish yet", 1, true) ~= nil, "終わり際の文")
end)

-- ------------------------------------------------------------
-- (e) 通知：本人の操作では出ない
-- ------------------------------------------------------------
t.run("(e) no notice for the user's own", function()
  local ui = require("agentmap.ui")
  local notes = {}
  local saved_notify = vim.notify
  vim.notify = function(msg) notes[#notes + 1] = tostring(msg) end
  local s = add_auto(with_own())
  local saved_run, saved_clock = ui.run, ui.clock
  local clock = NOW
  ui.clock = function() return clock end
  ui.run = { sid = "own-notice-test", state = s }
  ui._ctl_reason_wait = 0 -- 数だけを増やす試験なので、理由の行を待たせない
  require("agentmap.config").setup({ controls = { notify = "all" } })
  t.eq(ui.notify_controls(), 0, "最初の 1 回は数を覚えるだけ")
  -- 本人の操作を増やす：関門の「直す」・修正指示・従わずに終わった指示
  s.steers["s-more"] = { id = "s-more", agent_id = "a1", kind = "steer", status = "DELIVERED", prompt_id = PID,
    text = "one more", via = "hook", mode = "block", delivered_at = iso(NOW - 5) }
  s.steer_order[#s.steer_order + 1] = "s-more"
  s.steers["s-nh2"] = { id = "s-nh2", agent_id = "a1", kind = "steer", status = "DELIVERED", prompt_id = PID,
    text = "and stop", via = "hook", mode = "block", delivered_at = iso(NOW - 4), held = false, held_reason = "cap" }
  s.steer_order[#s.steer_order + 1] = "s-nh2"
  s.ctl_rev = s.ctl_rev + 1
  clock = clock + 10
  t.eq(ui.notify_controls(), 0, "本人の操作が増えても知らせない（notify = all でも）")
  t.eq(#notes, 0, "何も出ていない")
  -- 自動の判定が増えたら知らせる（比べのため）
  local e = s.control_counts["a1\0protect-folders\0none"]
  e.b, e.n = e.b + 1, e.n + 1
  s.ctl_rev = s.ctl_rev + 1
  clock = clock + 10
  t.eq(ui.notify_controls(), 1, "自動の跳ね返しは知らせる")
  require("agentmap.config").setup({})
  ui.run, ui.clock = saved_run, saved_clock
  vim.notify = saved_notify
end)

-- ------------------------------------------------------------
-- (f) 書き出し
-- ------------------------------------------------------------
t.run("(f) export", function()
  local export = require("agentmap.export")
  local s = add_auto(with_own())
  local md = export.to_markdown(s, { source = "hooks", stats = false })
  t.ok(md:find("| Controls | ✓ 12 passed · ✗ 3 bounced · ? 0 no verdict |", 1, true) ~= nil, "概要の行は自動の分だけ")
  t.ok(md:find("> Controls: ✓ 12 · ✗ 3\n", 1, true) ~= nil, "[1] の > Controls: は自動の分だけ")
  local sec = md:match("## Controls\n(.-)\n## ") or md:match("## Controls\n(.*)$") or ""
  local own_at = sec:find("### Your gates, pauses and instructions (not counted in ✓ ✗ ?)", 1, true)
  local ev_at = sec:find("### Bounced and no verdict", 1, true)
  t.ok(own_at and ev_at and ev_at < own_at, "## Controls の中に、自動の判定の後ろに本人の操作の小見出し")
  t.ok(sec:find("| Time | Agent | What you did | Instruction or note |", 1, true) ~= nil, "本人の操作の表の見出し")
  t.ok(sec:find("gate: sent back to fix | fix the failing test first |", 1, true) ~= nil, "関門の「直す」と指示の本文")
  t.ok(sec:find("instruction not applied | handback |", 1, true) ~= nil, "従わずに終わった指示")
  local evs = sec:sub(ev_at, own_at - 1)
  t.ok(not evs:find("gate:", 1, true) and not evs:find("instruction", 1, true), "跳ね返しの表に本人の操作が無い")
  -- 本人の操作だけの run
  local s0 = with_own()
  local md0 = export.to_markdown(s0, { source = "hooks", stats = false })
  t.ok(not md0:find("| Controls |", 1, true), "本人の操作だけ：概要に Controls の行が無い")
  t.ok(not md0:find("> Controls:", 1, true), "本人の操作だけ：各 Agent に > Controls: が無い")
  local sec0 = md0:match("## Controls\n(.-)\n## ") or md0:match("## Controls\n(.*)$") or ""
  t.ok(sec0:find("### Your gates, pauses and instructions", 1, true) ~= nil, "本人の操作だけ：小見出しは出る")
  t.ok(not sec0:find("No controls recorded.", 1, true), "本人の操作だけ：「記録なし」とは書かない")
  -- 0 件
  local sc = with_own()
  sc.pauses, sc.pause_order, sc.steers, sc.steer_order = {}, {}, {}, {}
  for _, a in pairs(sc.agents) do a.pauses, a.pause, a.steers = nil, nil, nil end
  local mdc = export.to_markdown(sc, { source = "hooks", stats = false })
  local secc = mdc:match("## Controls\n(.-)\n## ") or mdc:match("## Controls\n(.*)$") or ""
  t.ok(secc:find("No controls recorded.", 1, true) ~= nil, "0 件：記録なし")
  t.ok(not secc:find("Your gates", 1, true), "0 件：本人の操作の小見出しは出さない")
end)

t.done()
