-- 図の描画のテスト（箱の図・一覧・差分書き換え・カーソル→Agent）
--   実行: nvim --headless --clean -l tests/test_render.lua
local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local cfgdir = vim.fn.fnamemodify(here, ":h:h")
vim.opt.rtp:prepend(cfgdir)

local fails, passes = 0, 0
local function ok(cond, msg)
  if cond then passes = passes + 1 else
    fails = fails + 1
    io.stderr:write("  NG: " .. msg .. "\n")
  end
end

local graph = require("agentmap.graph")
require("agentmap.config").setup({ direction = "right" }) -- 横向きの図と flowchart LR を前提にした試験（DESIGN-v0.2-vertical 付録 F の 2）
local renderer = require("agentmap.renderer")
local function fixture() return dofile(here .. "/fixtures/state_small.lua") end
local NOW = 1790600000 -- 固定の「今」（経過時間の表示を安定させる）

local function text(L) return table.concat(L.lines, "\n") end
local function row_of(L, pat)
  for i, l in ipairs(L.lines) do if l:find(pat, 1, true) then return i, l end end
end

-- 1. 箱の図（幅 160）
local s = fixture()
local L = graph.layout(s, { width = 160, now = NOW })
ok(L.mode == "box", "幅160では箱の図になる（実際: " .. L.mode .. "）")
local T = text(L)
for _, id in ipairs({ "ROOT", "a1", "a2", "g1", "gate:a2" }) do
  ok(L.nodes[id] ~= nil, "箱がある: " .. id)
end
for _, tag in ipairs({ "[RUNNING]", "[DONE]", "[REWORK]", "[RETRY]" }) do
  ok(T:find(tag, 1, true) ~= nil, "状態の文字がある: " .. tag)
end
for n = 1, 3 do ok(T:find("[" .. n .. "]", 1, true) ~= nil, "番号タグ [" .. n .. "]") end
-- 各子の箱の左隣に ▶ がある（線が子につながっている）
for _, id in ipairs({ "a1", "a2", "g1", "gate:a2" }) do
  local n = L.nodes[id]
  local line = L.lines[n.y + 2 + 1]
  local before = vim.fn.strcharpart(line, 0, vim.fn.strchars(line))
  -- 表示幅で n.x-1 の文字を取る
  local w, ch = 0, nil
  for _, c in ipairs(vim.fn.split(before, "\\zs")) do
    if w == n.x - 1 then ch = c break end
    w = w + vim.fn.strdisplaywidth(c)
  end
  ok(ch == "▶", "子 " .. id .. " の左に ▶（実際: " .. tostring(ch) .. "）")
end
-- 進み具合（DESIGN-v0.2 §2.6）。決まった値は 9. で確かめる（fixture の版に依らないよう、ここでは形だけ）
--   ROOT は手順表か子の平均で推定（~）、DONE の箱は 100.0%（事実、~ なし）、事実の無い REWORK には出さない
ok(L.nodes.ROOT.lines[4]:find("~%d+%.%d%%") ~= nil, "ROOT の箱に推定の %（実際: " .. L.nodes.ROOT.lines[4] .. "）")
ok(L.nodes.g1.lines[4]:find("[DONE] 100.0%", 1, true) ~= nil, "DONE の箱は 100.0%（実際: " .. L.nodes.g1.lines[4] .. "）")
for _, l in ipairs(L.nodes.a2.lines) do ok(not l:find("%%"), "事実の無い REWORK の a2 には % を出さない: " .. l) end
-- 日本語が混じっても、箱の右端が縦にそろう（表示幅で数える）
for _, id in ipairs({ "a1", "a2", "g1" }) do
  local n = L.nodes[id]
  local widths = {}
  for i = n.y, n.y + 5 do
    local line = L.lines[i + 1]
    local w, right = 0, nil
    for _, c in ipairs(vim.fn.split(line, "\\zs")) do
      w = w + vim.fn.strdisplaywidth(c)
      if w == n.x + n.w then right = c end
    end
    widths[#widths + 1] = right
  end
  local okw = true
  for _, c in ipairs(widths) do if not (c == "│" or c == "┐" or c == "┘" or c == "├" or c == "┤") then okw = false end end
  ok(okw, "箱 " .. id .. " の右の枠が同じ桁（" .. table.concat(vim.tbl_map(tostring, widths), "") .. "）")
end
-- 色：状態ごとの色の印がある
local hls = {}
for _, m in ipairs(L.marks) do hls[m[4]] = true end
for _, h in ipairs({ "AgentMapRunning", "AgentMapDone", "AgentMapRework", "AgentMapEdge", "AgentMapIndex" }) do
  ok(hls[h], "色の印: " .. h)
end

-- 2. 幅が足りなければ一覧（幅 40）
local L2 = graph.layout(fixture(), { width = 40, now = NOW })
ok(L2.mode == "tree", "幅40では一覧になる")
local T2 = text(L2)
ok(T2:find("├─ [1]", 1, true) and T2:find("│  └─ [3]", 1, true) and T2:find("└─ [2]", 1, true), "一覧の枝（├─ └─）")
ok(T2:find("[RETRY]", 1, true) ~= nil, "一覧にもレビュー結果")
for i = 4, #L2.lines do
  ok(vim.fn.strdisplaywidth(L2.lines[i]) <= 40, "一覧の行が幅40に収まる: " .. L2.lines[i])
end

-- 3. 差し戻し先が別の Agent のとき、retry の線と親不明のまとまり
local s3 = fixture()
s3.agents.a4 = { id = "a4", index = 4, name = "実装：やり直し", parent_id = "ROOT", children = {},
  status = "RUNNING", attempts = { { n = 1, retry_of = "a2" } }, model = "claude-opus-5-5" }
table.insert(s3.agents.ROOT.children, "a4")
s3.agents.a2.attempts[1].retried_by = "a4"
s3.agents.u1 = { id = "u1", index = 5, name = "親不明", parent_id = nil, children = {}, status = "RUNNING" }
local L3 = graph.layout(s3, { width = 200, now = NOW })
local T3 = text(L3)
ok(T3:find("└─ retry ─▶ [4]", 1, true) ~= nil, "retry の線が [4] を指す")
local has_retry_edge = false
for _, e in ipairs(L3.edges) do if e.kind == "retry" and e.to == "a4" then has_retry_edge = true end end
ok(has_retry_edge, "edges に retry がある")
ok(L3.nodes.UNKNOWN_PARENT ~= nil and T3:find("UNKNOWN_PARENT", 1, true), "親不明は UNKNOWN_PARENT にまとまる")
ok(L3.nodes.ROOT.lines[4]:find("~%d+%.%d%%") ~= nil, "ROOT の進み具合は推定（~）")

-- 4. 畳む・部分表示
local L4 = graph.layout(fixture(), { width = 160, now = NOW, collapsed = { a1 = true } })
ok(L4.nodes.g1 == nil and L4.nodes.a1.lines[4]:find("] [+1]", 1, true), "畳むと子が隠れて、札のすぐ後ろに [+1]（実際: " .. L4.nodes.a1.lines[4] .. "）")
local L5 = graph.layout(fixture(), { width = 160, now = NOW, root = "a1" })
ok(L5.nodes.ROOT == nil and L5.nodes.a1 and L5.nodes.g1, "部分表示は a1 から下だけ")

-- 5. バッファへ描く：2回目は変わった行だけ書き換える
renderer.setup_highlights()
local buf = vim.api.nvim_create_buf(false, true)
local st = fixture()
local cache = renderer.render(buf, graph.layout(st, { width = 160, now = NOW }), nil)
local got = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
ok(#got == #L.lines, "初回は全部書く")
local marks = vim.api.nvim_buf_get_extmarks(buf, renderer.ns, 0, -1, {})
ok(#marks > 20, "extmark で色が付いている（" .. #marks .. " 個）")

local calls = {}
local orig = vim.api.nvim_buf_set_lines
vim.api.nvim_buf_set_lines = function(b, a, e, strict, rep)
  calls[#calls + 1] = { a, e, #rep }
  return orig(b, a, e, strict, rep)
end
-- 何も変わらなければ書き換えない
cache = renderer.render(buf, graph.layout(st, { width = 160, now = NOW }), cache)
ok(#calls == 0, "変化なしなら書き換え0回（実際: " .. #calls .. "）")
-- g1 の状態だけ変える
st.agents.g1.status = "FAILED"
local Lc = graph.layout(st, { width = 160, now = NOW })
cache = renderer.render(buf, Lc, cache)
vim.api.nvim_buf_set_lines = orig
local touched = 0
for _, c in ipairs(calls) do touched = touched + (c[2] - c[1]) end
ok(#calls >= 1 and touched <= 3, "状態変更で書き換えた行は少しだけ（" .. touched .. " 行 / " .. #Lc.lines .. " 行）")
local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
ok(table.concat(after, "\n") == table.concat(Lc.lines, "\n"), "書き換え後の中身が新しい図と一致")
ok(table.concat(after, "\n"):find("[FAILED]", 1, true) ~= nil, "[FAILED] が出ている")
-- 印も正しく付け直されている（FAILED の色がある）
local ext = vim.api.nvim_buf_get_extmarks(buf, renderer.ns, 0, -1, { details = true })
local failed_hl = false
for _, e in ipairs(ext) do if e[4].hl_group == "AgentMapFailed" then failed_hl = true end end
ok(failed_hl, "FAILED の色が付いた")

-- 6. カーソル位置 → Agent
local n = Lc.nodes.a2
local row = n.y + 2 -- 箱の中の行（0始まり）
local r2 = renderer.rows_of(cache, "a2")
ok(r2 and r2[1] == n.y + 1, "rows_of が箱の先頭行を返す")
local id = renderer.node_at(cache, row + 1, r2.starts[row + 1] + 5)
ok(id == "a2", "node_at: 箱の中 → a2（実際: " .. tostring(id) .. "）")
-- ROOT の箱は START の右にある（列 → バイト位置に直して聞く）
local rl = after[L.nodes.ROOT.y + 3] or ""
ok(renderer.node_at(cache, L.nodes.ROOT.y + 3, vim.fn.byteidx(rl, L.nodes.ROOT.x + 2)) == "ROOT", "node_at: ROOT の箱")
-- 線の上は同じ行で一番近い箱
local eid = renderer.node_at(cache, L.nodes.a1.y + 3, #after[L.nodes.a1.y + 3] - 1)
ok(eid ~= nil, "node_at: 行末でも近い箱を返す")
ok(renderer.node_at(cache, 1, 0) == nil, "見出しの行は nil")

-- 7. 一覧でも node_at
local bt = vim.api.nvim_create_buf(false, true)
local ct = renderer.render(bt, graph.layout(fixture(), { width = 40, now = NOW }), nil)
local tl = vim.api.nvim_buf_get_lines(bt, 0, -1, false)
local rr
for i, l in ipairs(tl) do if l:find("[3]", 1, true) then rr = i end end
ok(rr and renderer.node_at(ct, rr, #tl[rr] - 1) == "g1", "一覧: [3] の行 → g1")

-- 8. 空っぽの state でも落ちない
local okE = pcall(function() return graph.layout({ run_id = "x", agents = {} }, { width = 80 }) end)
ok(okE, "空の state でも落ちない")


-- 9. 進み具合（v0.2）：固定の now・固定の stats で決まった値（DESIGN-v0.2 §6 の (b)・§9.3 の 9）
--   fixture を直接書き換える（W1 の fixture の更新を待たない・どちらでも同じ値になる）
local function iso(sec) return os.date("!%Y-%m-%dT%H:%M:%S.000Z", sec) end
local STATS = { agents = { ["general-purpose|opus"] = { n = 10, median_ms = 360000 } }, steps = {},
  all = { agents = { n = 10, median_ms = 360000 }, steps = { n = 0 } } }
local function progress_fixture()
  local p = fixture()
  local a1 = p.agents.a1
  a1.status, a1.finished_at, a1.elapsed_ms = "RUNNING", nil, nil
  a1.attempts[1].finished_at = nil
  a1.steps = { source = "transcript", listed_at = iso(NOW - 600), items = {
    { n = 1, text = "Read the current code", done_at = iso(NOW - 400) },
    { n = 2, text = "Write the design", done_at = iso(NOW - 70) },
    { n = 3, text = "Run the tests", started_at = iso(NOW - 60) },
  } }
  p.agents.ROOT.tasks = { order = { "1", "2" }, items = {
    ["1"] = { id = "1", subject = "Plan", status = "completed", created_at = iso(NOW - 900), done_at = iso(NOW - 800) },
    ["2"] = { id = "2", subject = "Delegate", status = "in_progress", started_at = iso(NOW - 700) },
  } }
  return p
end
local PV = { width = 200, now = NOW, stats = STATS, progress = { enabled = true, no_steps = "time", default_ms = 600000, min_samples = 3 } }
local P = graph.layout(progress_fixture(), PV)
ok(P.nodes.a1.lines[4]:find("[RUNNING] ~83.3% ", 1, true) == 1, "a1：手順 2/3 ＋ 60 s / 120 s → ~83.3%（実際: " .. P.nodes.a1.lines[4] .. "）")
ok(P.nodes.ROOT.lines[4]:find("~91.6%", 1, true) ~= nil, "ROOT：手順 1/2 ＋ 動いている子 83.3 → ~91.6%（実際: " .. P.nodes.ROOT.lines[4] .. "）")
for _, id in ipairs({ "ROOT", "a1", "a2", "g1" }) do
  ok(vim.fn.strdisplaywidth(P.nodes[id].lines[4]) == 24, id .. " の 4 行目は 24 桁")
end
-- W1 の fixture（state_small.lua に steps / tasks が入った版）そのままでも同じ値
local PW = graph.layout(fixture(), PV)
ok(PW.nodes.a1.lines[4]:find("~83.3%", 1, true) ~= nil and PW.nodes.ROOT.lines[4]:find("~91.6%", 1, true) ~= nil,
  "fixture そのまま：a1 ~83.3%・ROOT ~91.6%（実際: " .. PW.nodes.a1.lines[4] .. " / " .. PW.nodes.ROOT.lines[4] .. "）")
ok(P.lines[2]:find("~% estimate (steps/time)", 1, true) ~= nil, "凡例に ~% の意味")
-- 事実だけ（REVIEW：k/n ちょうど）なら ~ が無い
local pf = progress_fixture()
pf.agents.a1.status = "REVIEW"
local PF = graph.layout(pf, PV)
ok(PF.nodes.a1.lines[4]:find("[REVIEW] 66.6%", 1, true) == 1, "事実だけなら ~ 無し（実際: " .. PF.nodes.a1.lines[4] .. "）")
-- progress.enabled = false で箱の % が消える（経過時間は残る）
local PO = graph.layout(progress_fixture(), vim.tbl_extend("force", PV, { progress = { enabled = false } }))
local anypct = false
for _, id in ipairs({ "ROOT", "a1", "g1" }) do
  if PO.nodes[id].lines[4]:find("%%") then anypct = true end
end
ok(not anypct, "progress.enabled = false なら箱に % が無い")
ok(PO.nodes.a1.lines[4]:find("^%[RUNNING%]  %d+:%d%d") == 1, "経過時間は残る（実際: " .. PO.nodes.a1.lines[4] .. "）")
ok(not PO.lines[2]:find("estimate", 1, true), "凡例の ~% も消える")
-- 手順表の無い RUNNING の箱は時間だけで推定（付録 D）
local pt = fixture()
pt.agents.a2.status = "RUNNING"
pt.agents.a2.started_at = iso(NOW - 120)
pt.agents.a2.finished_at, pt.agents.a2.attempts = nil, { { n = 1 } }
pt.agents.a2.review_count, pt.agents.a2.rework_count = 0, 0
local PTm = graph.layout(pt, PV)
ok(PTm.nodes.a2.lines[4]:find("[RUNNING] ~33.3% 2:00", 1, true) == 1, "時間だけ：120 s / 360 s → ~33.3%（実際: " .. PTm.nodes.a2.lines[4] .. "）")

-- 10. 光の通り道（DESIGN-v0.2 §3.2）
local function cell(Lx, e) return Lx.lines[e[1] + 1]:sub(e[2] + 1, e[3]) end
local pa = L.paths.a1
ok(type(pa) == "table" and #pa > 3, "paths.a1 がある")
if pa then
  local first, last = pa[1], pa[#pa]
  ok(first[1] == L.nodes.ROOT.y + 2 and cell(L, first) == "├", "最初は親の右枠の ├（実際: " .. cell(L, first) .. "）")
  local rootline = L.lines[L.nodes.ROOT.y + 3]
  ok(vim.fn.strdisplaywidth(rootline:sub(1, first[2])) == L.nodes.ROOT.x + L.nodes.ROOT.w - 1, "├ のバイト桁は親の右端の桁")
  ok(last[1] == L.nodes.a1.y + 2 and cell(L, last) == "▶", "最後は子の左の ▶（実際: " .. cell(L, last) .. "）")
  local okc = true
  for _, e in ipairs(pa) do
    if not vim.tbl_contains({ "─", "│", "┌", "┐", "└", "┘", "├", "┤", "┬", "┴", "┼", "▶" }, cell(L, e)) then okc = false end
    if e[3] - e[2] < 1 or e[3] - e[2] > 3 then okc = false end
  end
  ok(okc, "通り道のセルは全部線の文字（1〜3 バイト）")
end
ok(L.paths.g1 ~= nil and cell(L, L.paths.g1[#L.paths.g1]) == "▶", "孫 g1 にも通り道")
ok(L.paths["gate:a2"] == nil and L.paths.ROOT == nil, "門と START → ROOT には作らない")
-- 段 2 の箱：前の段で一番近い箱の出口から
local s2 = fixture()
s2.agents.a5 = { id = "a5", index = 5, name = "後の段", parent_id = "ROOT", children = {}, status = "RUNNING",
  started_at = "2026-09-28T04:30:00.000Z", attempts = { { n = 1, started_at = "2026-09-28T04:30:00.000Z" } },
  model = "claude-opus-5-5" }
table.insert(s2.agents.ROOT.children, "a5")
table.insert(s2.order, "a5")
local L2b = graph.layout(s2, { width = 300, now = NOW })
local p5 = L2b.paths.a5
ok(p5 ~= nil, "段 2 の a5 に通り道")
if p5 then
  local near
  for _, id in ipairs({ "a1", "a2" }) do
    local n = L2b.nodes[id]
    if not near or math.abs(n.y - L2b.nodes.a5.y) < math.abs(L2b.nodes[near].y - L2b.nodes.a5.y) then near = id end
  end
  ok(p5[1][1] == L2b.nodes[near].y + 2, "始点は前の段で一番近い箱（" .. near .. "）の行")
  ok(cell(L2b, p5[#p5]) == "▶" and p5[#p5][1] == L2b.nodes.a5.y + 2, "終点は a5 の ▶")
end
-- HUMAN CHECK の箱へも（答え待ちの線に紫の光を流すため。付録 D Q6）
local sc = dofile(here .. "/fixtures/state_check.lua")
local LC = graph.layout(sc, { width = 400, now = NOW, mode = "box" })
ok(LC.paths["check:toolu_Q"] ~= nil and cell(LC, LC.paths["check:toolu_Q"][#LC.paths["check:toolu_Q"]]) == "▶", "check の箱にも通り道")
-- 一覧では {}
ok(vim.deep_equal(graph.layout(fixture(), { width = 40, now = NOW }).paths, {}), "一覧（tree）では paths == {}")

-- 11. 修正指示の印（DESIGN-v0.2-steer §6.3）
local mk = graph.steer_mark()
local function with_steers(list)
  local x = fixture()
  x.steers, x.steer_order = {}, {}
  x.agents.a2.steers = {}
  for i, st in ipairs(list) do
    local id = "a2-" .. i
    st.id, st.agent_id = id, "a2"
    x.steers[id] = st
    table.insert(x.steer_order, id)
    table.insert(x.agents.a2.steers, id)
  end
  return x
end
local function line4_marks(Lx, id)
  local row = Lx.nodes[id].y + 4
  local hl = {}
  for _, m in ipairs(Lx.marks) do if m[1] == row then hl[#hl + 1] = m[4] end end
  return Lx.nodes[id].lines[4], hl
end
local Ls = graph.layout(with_steers({ { status = "PENDING" }, { status = "DELIVERED", delivered_at = iso(NOW - 5) } }), { width = 200, now = NOW })
local l4, hl4 = line4_marks(Ls, "a2")
ok(l4:find("[REWORK] " .. mk .. "1", 1, true) == 1, "未配達 1 件 → 札の直後に ✎1（実際: " .. l4 .. "）")
ok(vim.tbl_contains(hl4, "AgentMapWaiting"), "✎1 は紫")
local Ld = graph.layout(with_steers({ { status = "DELIVERED", delivered_at = iso(NOW - 5) } }), { width = 200, now = NOW })
ok(Ld.nodes.a2.lines[4]:find("[REWORK] " .. mk .. " ", 1, true) == 1, "配達済み（60 秒以内）→ ✎（実際: " .. Ld.nodes.a2.lines[4] .. "）")
local Lo = graph.layout(with_steers({ { status = "DELIVERED", delivered_at = iso(NOW - 120) } }), { width = 200, now = NOW })
ok(not Lo.nodes.a2.lines[4]:find(mk, 1, true), "配達から 60 秒を過ぎたら印は消える")
local Le = graph.layout(with_steers({ { status = "EXPIRED" }, { status = "CANCELLED" } }), { width = 200, now = NOW })
local le4, hle = line4_marks(Le, "a2")
ok(le4:find("[REWORK] " .. mk .. "!", 1, true) == 1, "届かないまま終了 → ✎!（実際: " .. le4 .. "）")
ok(vim.tbl_contains(hle, "AgentMapRework"), "✎! は赤")
local Lnh = graph.layout(with_steers({ { status = "DELIVERED", delivered_at = iso(NOW - 5), delivered_via = "SubagentStop", mode = "block",
  held = false } }), { width = 200, now = NOW })
local lnh4, hlnh = line4_marks(Lnh, "a2")
ok(lnh4:find("[REWORK] " .. mk .. "!", 1, true) == 1, "届けたが止められなかった（held = false）→ ✎!（実際: " .. lnh4 .. "）")
ok(vim.tbl_contains(hlnh, "AgentMapRework"), "止められなかった ✎! は赤")
local Lh = graph.layout(with_steers({ { status = "DELIVERED", delivered_at = iso(NOW - 5), delivered_via = "SubagentStop", mode = "block",
  held = true } }), { width = 200, now = NOW })
ok(Lh.nodes.a2.lines[4]:find("[REWORK] " .. mk .. " ", 1, true) == 1, "止められた（held = true）→ ✎（実際: " .. Lh.nodes.a2.lines[4] .. "）")
ok(Ls.lines[2]:find(mk .. " steer", 1, true) ~= nil, "凡例に ✎ steer")
local Lt = graph.layout(with_steers({ { status = "PENDING" } }), { width = 200, now = NOW, mode = "tree" })
local trow
for _, l in ipairs(Lt.lines) do if l:find("[2]", 1, true) then trow = l end end
ok(trow and trow:find(mk .. "1", 1, true) ~= nil, "一覧でも ✎1")

-- 11b. 親経由の印（DESIGN-v0.1.2-steer2 §7.2）：打ったがまだ渡っていない → ✎1、渡した → ✎、渡らず → ✎!
local Lr = graph.layout(with_steers({ { status = "DELIVERED", via = "relay", delivered_at = iso(NOW - 300), delivered_via = "terminal" } }),
  { width = 200, now = NOW })
local lr4, hlr = line4_marks(Lr, "a2")
ok(lr4:find("[REWORK] " .. mk .. "1", 1, true) == 1, "relay 打った・未中継 → ✎1（実際: " .. lr4 .. "）")
ok(vim.tbl_contains(hlr, "AgentMapWaiting"), "relay 未中継の ✎1 は紫")
local Lrr = graph.layout(with_steers({ { status = "DELIVERED", via = "relay", delivered_at = iso(NOW - 300), confirmed_at = iso(NOW - 299),
  delivered_via = "UserPromptSubmit" } }), { width = 200, now = NOW })
ok(Lrr.nodes.a2.lines[4]:find("[REWORK] " .. mk .. "1", 1, true) == 1, "relay 読まれた・未中継 → ✎1")
local Lrd = graph.layout(with_steers({ { status = "DELIVERED", via = "relay", delivered_at = iso(NOW - 300), relayed_at = iso(NOW - 5),
  delivered_via = "SendMessage" } }), { width = 200, now = NOW })
local lrd4, hlrd = line4_marks(Lrd, "a2")
ok(lrd4:find("[REWORK] " .. mk .. " ", 1, true) == 1, "relay 渡した（60 秒以内、打ったのは 5 分前）→ ✎（実際: " .. lrd4 .. "）")
ok(vim.tbl_contains(hlrd, "AgentMapDone"), "渡した ✎ は緑")
local Lro = graph.layout(with_steers({ { status = "DELIVERED", via = "relay", delivered_at = iso(NOW - 300), relayed_at = iso(NOW - 120),
  delivered_via = "SendMessage" } }), { width = 200, now = NOW })
ok(not Lro.nodes.a2.lines[4]:find(mk, 1, true), "渡してから 60 秒を過ぎたら印は消える")
local Lrx = graph.layout(with_steers({ { status = "EXPIRED", via = "relay", delivered_at = iso(NOW - 300), confirmed_at = iso(NOW - 299),
  end_reason = "not_relayed" } }), { width = 200, now = NOW })
local lrx4, hlrx = line4_marks(Lrx, "a2")
ok(lrx4:find("[REWORK] " .. mk .. "!", 1, true) == 1, "not_relayed → ✎!（実際: " .. lrx4 .. "）")
ok(vim.tbl_contains(hlrx, "AgentMapRework"), "✎! は赤")
local Lrc = graph.layout(with_steers({ { status = "CANCELLED", via = "relay" }, { status = "PENDING", via = "relay" } }), { width = 200, now = NOW })
ok(Lrc.nodes.a2.lines[4]:find("[REWORK] " .. mk .. "1", 1, true) == 1, "取り消した relay は数えず、打つ前の relay は ✎1")
ok(graph.relay_waiting({ via = "relay", status = "DELIVERED" }) and not graph.relay_waiting({ via = "hook", status = "PENDING" })
  and not graph.relay_waiting({ via = "relay", status = "DELIVERED", relayed_at = "x" }), "relay_waiting の規則")
for id, nd in pairs(Lr.nodes) do
  if nd.lines then
    for _, l in ipairs(nd.lines) do ok(vim.fn.strdisplaywidth(l) <= 24, "箱の内側は 24 桁: " .. id .. " " .. l) end
  end
end

-- 12. 一時停止（DESIGN-v0.1.2-pause §6.3）：札・橙・枠・印・凡例・一覧・止まっていた時間を引いた %
local pmk = graph.pause_mark()
-- fixture に止まれが入っていても入っていなくても同じ結果になるよう、毎回作り直す
local function with_pause(p)
  local x = fixture()
  x.pauses, x.pause_order = {}, {}
  for _, a in pairs(x.agents) do a.pauses, a.pause = nil, nil end
  if p then
    p.id = p.id or "a1-1"
    p.agent_id = p.agent_id or "a1"
    x.pauses[p.id] = p
    x.pause_order = { p.id }
    x.agents[p.agent_id].pauses = { p.id }
    if p.status == "REQUESTED" or p.status == "PAUSED" then x.agents[p.agent_id].pause = p.id end
  end
  return x
end
local function hls_on_row(Lx, row)
  local out = {}
  for _, m in ipairs(Lx.marks) do if m[1] == row then out[m[4]] = true end end
  return out
end
local Lp = graph.layout(with_pause({ status = "PAUSED", kind = "pause", at = "next", requested_at = iso(NOW - 50),
  hit_at = iso(NOW - 40), hit_via = "PreToolUse:Read", deadline = iso(NOW + 560) }), { width = 200, now = NOW })
local p4 = Lp.nodes.a1.lines[4]
ok(p4:find("[PAUSED] ~", 1, true) == 1, "PAUSED → 札 [PAUSED] と推定 %（実際: " .. p4 .. "）")
ok(p4:find("%d:%d%d") ~= nil, "[PAUSED] でも経過時間が箱に収まる（実際: " .. p4 .. "）")
ok(vim.fn.strdisplaywidth(p4) <= 24, "4 行目は内側 24 桁に収まる")
ok(hls_on_row(Lp, Lp.nodes.a1.y + 4).AgentMapPaused, "[PAUSED] は橙（AgentMapPaused）")
ok(hls_on_row(Lp, Lp.nodes.a1.y).AgentMapPaused, "止まっている箱は枠も橙")
ok(not hls_on_row(Lp, Lp.nodes.a1.y).AgentMapRunning, "枠は RUNNING の黄ではない")
ok(not p4:find(pmk, 1, true), "PAUSED では ⏸ の印は出さない（札で分かる）")
ok(Lp.nodes.ROOT.lines[4]:find("[RUNNING]", 1, true) == 1, "ほかの箱は今までどおり")
ok(Lp.lines[2]:find("[PAUSED] [GATE]", 1, true) ~= nil, "凡例に [PAUSED] [GATE]")
local legend_hl = hls_on_row(Lp, 1)
ok(legend_hl.AgentMapPaused, "凡例の [PAUSED] [GATE] は橙")
ok(Lp.lines[2]:find("[WAITING]", 1, true) < Lp.lines[2]:find("[PAUSED]", 1, true), "凡例では [WAITING] の後ろ")
ok(graph.STATUS_HL.PAUSED == "AgentMapPaused" and graph.STATUS_HL.GATE == "AgentMapPaused", "STATUS_HL.PAUSED / GATE")
ok(graph.status_tag("PAUSED") == "[PAUSED]" and graph.status_tag("GATE") == "[GATE]", "札は英語のまま")

local Lg = graph.layout(with_pause({ status = "PAUSED", kind = "gate", at = "stop", requested_at = iso(NOW - 50),
  hit_at = iso(NOW - 10), hit_via = "SubagentStop", deadline = iso(NOW + 590) }), { width = 200, now = NOW })
ok(Lg.nodes.a1.lines[4]:find("[GATE] ", 1, true) == 1, "関門で止まっている → [GATE]（実際: " .. Lg.nodes.a1.lines[4] .. "）")
ok(hls_on_row(Lg, Lg.nodes.a1.y).AgentMapPaused, "[GATE] の箱も枠が橙")

local Lr = graph.layout(with_pause({ status = "REQUESTED", kind = "pause", at = "next", requested_at = iso(NOW - 5) }),
  { width = 200, now = NOW })
local r4 = Lr.nodes.a1.lines[4]
ok(r4:find("[RUNNING] " .. pmk, 1, true) == 1, "REQUESTED → 札は [RUNNING] のまま、直後に ⏸（実際: " .. r4 .. "）")
ok(hls_on_row(Lr, Lr.nodes.a1.y + 4).AgentMapPaused, "⏸ は橙")
ok(hls_on_row(Lr, Lr.nodes.a1.y).AgentMapRunning, "REQUESTED の枠は黄のまま")

-- 印の順：止まれ → 人の番 → 指示
local xo = with_pause({ status = "REQUESTED", requested_at = iso(NOW - 5) })
xo.steers = { ["a1-s"] = { id = "a1-s", agent_id = "a1", status = "PENDING" } }
xo.steer_order = { "a1-s" }
xo.agents.a1.steers = { "a1-s" }
local o4 = graph.layout(xo, { width = 200, now = NOW }).nodes.a1.lines[4]
local ip, is = o4:find(pmk, 1, true), o4:find(graph.steer_mark() .. "1", 1, true)
ok(ip and is and ip < is, "⏸ は ✎ の前（実際: " .. o4 .. "）")

-- 再開・取り下げ後は普通に戻る
for _, st in ipairs({ "RESUMED", "EXPIRED" }) do
  local Lx = graph.layout(with_pause({ status = st, requested_at = iso(NOW - 50), hit_at = st == "RESUMED" and iso(NOW - 40) or nil,
    released_at = st == "RESUMED" and iso(NOW - 10) or nil }), { width = 200, now = NOW })
  local l = Lx.nodes.a1.lines[4]
  ok(l:find("[RUNNING]", 1, true) == 1 and not l:find(pmk, 1, true), st .. " → [RUNNING]・印なし（実際: " .. l .. "）")
end

-- 終わる直前で止まっている（記録は先に DONE）→ [GATE]。道具の直前で止まったまま DONE なら DONE
local xe = with_pause({ status = "PAUSED", kind = "gate", at = "stop", requested_at = iso(NOW - 50), hit_at = iso(NOW - 10),
  hit_via = "SubagentStop" })
xe.agents.a1.status, xe.agents.a1.finished_at = "DONE", iso(NOW - 10)
ok(graph.display_status(xe, "a1") == "GATE", "終わる直前で止まっている DONE の箱は [GATE]")
xe.pauses["a1-1"].hit_via = "PreToolUse:Read"
ok(graph.display_status(xe, "a1") == "DONE", "道具の直前の止まれが残ったまま DONE なら DONE")
-- state.lua の関数が無いときの予備（§13.2）も同じ答えを返す
do
  local st = require("agentmap.state")
  local names = { "pauses_of", "pause_of", "display_status", "paused_ms" }
  local cases = {
    with_pause({ status = "PAUSED", kind = "pause", requested_at = iso(NOW - 50), hit_at = iso(NOW - 40), hit_via = "PreToolUse:Read" }),
    with_pause({ status = "PAUSED", kind = "gate", requested_at = iso(NOW - 50), hit_at = iso(NOW - 40), hit_via = "SubagentStop" }),
    with_pause({ status = "REQUESTED", requested_at = iso(NOW - 5) }),
    with_pause({ status = "RESUMED", requested_at = iso(NOW - 55), hit_at = iso(NOW - 50), released_at = iso(NOW - 20) }),
    with_pause(nil),
  }
  local function answers()
    local out = {}
    for i, x in ipairs(cases) do
      local p = graph.pause_of(x, "a1")
      out[i] = { graph.display_status(x, "a1"), p and p.id or false, graph.paused_ms(x, "a1", NOW), graph.pauses_of(x, "a1") }
    end
    return out
  end
  local real = answers()
  local saved_fns = {}
  for _, n in ipairs(names) do saved_fns[n], st[n] = st[n], nil end
  local fallback = answers()
  for _, n in ipairs(names) do st[n] = saved_fns[n] end
  ok(vim.deep_equal(real, fallback), "予備の計算は state.lua と同じ（実際: " .. vim.inspect({ real, fallback }) .. "）")
end

-- 一覧（tree）：札は同じ、印は札と印の並びの後ろ
local Lpt = graph.layout(with_pause({ status = "PAUSED", requested_at = iso(NOW - 50), hit_at = iso(NOW - 40),
  hit_via = "PreToolUse:Read" }), { width = 200, now = NOW, mode = "tree" })
local prow
for _, l in ipairs(Lpt.lines) do if l:find("[1]", 1, true) then prow = l end end
ok(prow and prow:find("[PAUSED]", 1, true) ~= nil, "一覧でも [PAUSED]")
local Lrt = graph.layout(with_pause({ status = "REQUESTED", requested_at = iso(NOW - 5) }), { width = 200, now = NOW, mode = "tree" })
local rrow
for _, l in ipairs(Lrt.lines) do if l:find("[1]", 1, true) then rrow = l end end
ok(rrow and rrow:find("[RUNNING]", 1, true) and rrow:find(pmk, 1, true), "一覧でも ⏸（実際: " .. tostring(rrow) .. "）")
ok(rrow and rrow:find(pmk, 1, true) < rrow:find("既存の Neovim", 1, true), "一覧の ⏸ は薄い task の文の手前")

-- 見出しの ROOT が止まっていれば [PAUSED]
local Lroot = graph.layout(with_pause({ agent_id = "ROOT", id = "ROOT-1", status = "PAUSED", requested_at = iso(NOW - 50),
  hit_at = iso(NOW - 40), hit_via = "PreToolUse:Bash" }), { width = 200, now = NOW })
ok(Lroot.lines[1]:find("[PAUSED]", 1, true) ~= nil, "見出しの ROOT の札も [PAUSED]")
ok(Lroot.nodes.ROOT.lines[4]:find("[PAUSED]", 1, true) == 1, "ROOT の箱も [PAUSED]")

-- 止まっていた時間は推定の % から引く（時計は NOW に固定。a1 の手順 3 は NOW-60 に始まり、目安は 200 秒）
local progress = require("agentmap.progress")
local base = progress.compute(with_pause(nil), "a1", { now = NOW })
ok(base.cur_elapsed_ms == 60000, "止まれ無し：手順 3 の経過 60 秒（実際: " .. tostring(base.cur_elapsed_ms) .. "）")
ok(base.pct == 76.6, "止まれ無し：76.6%（実際: " .. tostring(base.pct) .. "）")
local done30 = progress.compute(with_pause({ status = "RESUMED", requested_at = iso(NOW - 55), hit_at = iso(NOW - 50),
  released_at = iso(NOW - 20) }), "a1", { now = NOW })
ok(done30.cur_elapsed_ms == 30000, "30 秒止まって再開 → 経過は 30 秒（実際: " .. tostring(done30.cur_elapsed_ms) .. "）")
ok(done30.pct == 71.6, "30 秒止まって再開 → 71.6%（実際: " .. tostring(done30.pct) .. "）")
local still = progress.compute(with_pause({ status = "PAUSED", requested_at = iso(NOW - 45), hit_at = iso(NOW - 40) }), "a1", { now = NOW })
ok(still.cur_elapsed_ms == 20000 and still.pct == 70.0, "40 秒止まったまま → 経過 20 秒・70.0%（実際: " .. tostring(still.cur_elapsed_ms) .. ", " .. tostring(still.pct) .. "）")
local later = progress.compute(with_pause({ status = "PAUSED", requested_at = iso(NOW - 45), hit_at = iso(NOW - 40) }), "a1", { now = NOW + 30 })
ok(later.pct == 70.0, "止まっている間は時計が進んでも % は伸びない（実際: " .. tostring(later.pct) .. "）")
local before = progress.compute(with_pause({ status = "RESUMED", requested_at = iso(NOW - 300), hit_at = iso(NOW - 200),
  released_at = iso(NOW - 100) }), "a1", { now = NOW })
ok(before.cur_elapsed_ms == 60000, "今の手順より前の止まりは引かない（実際: " .. tostring(before.cur_elapsed_ms) .. "）")
local half = progress.compute(with_pause({ status = "RESUMED", requested_at = iso(NOW - 100), hit_at = iso(NOW - 90),
  released_at = iso(NOW - 40) }), "a1", { now = NOW })
ok(half.cur_elapsed_ms == 40000, "手順の開始をまたぐ止まりは、開始後の分（20 秒）だけ引く（実際: " .. tostring(half.cur_elapsed_ms) .. "）")
-- 手順表の無い箱（時間だけの推定）
local xt = with_pause({ status = "RESUMED", requested_at = iso(NOW - 130), hit_at = iso(NOW - 120), released_at = iso(NOW - 60) })
xt.agents.a1.steps, xt.agents.a1.tasks, xt.agents.a1.children = nil, nil, {}
xt.agents.a1.started_at = iso(NOW - 180)
for _, c in pairs(xt.agents) do if c.parent_id == "a1" then c.parent_id = "ROOT" end end
local tp = progress.compute(xt, "a1", { now = NOW })
ok(tp and tp.basis == "time" and tp.cur_elapsed_ms == 120000, "時間だけの推定も止まった 60 秒を引く（実際: " .. vim.inspect(tp and { tp.basis, tp.cur_elapsed_ms }) .. "）")
-- 経過時間の表示は壁時計のまま
ok(graph.util.elapsed_ms(xt.agents.a1, NOW) == 180000, "経過時間の表示は止まっていた時間を引かない")
-- paused_ms：止まったまま終わった（EXPIRED、解放時刻なし）は数えない、since で切る
local xm = with_pause({ status = "PAUSED", requested_at = iso(NOW - 45), hit_at = iso(NOW - 40) })
ok(graph.paused_ms(xm, "a1", NOW) == 40000, "paused_ms：PAUSED は今まで")
ok(graph.paused_ms(xm, "a1", NOW, NOW - 10) == 10000, "paused_ms：since より後だけ")
ok(graph.paused_ms(with_pause({ status = "EXPIRED", hit_at = iso(NOW - 40) }), "a1", NOW) == 0, "paused_ms：EXPIRED で解放時刻なし → 0")
ok(graph.paused_ms(with_pause(nil), "a1", NOW) == 0, "paused_ms：止まれ無し → 0")
-- 流れの写しで ROOT に付け替えた（owner_id）流れの外の宛先の止まれは、ROOT の止まっていた時間に数えない
local xo = with_pause(nil)
xo.pauses = { ["zz-1"] = { id = "zz-1", agent_id = "zz", owner_id = "ROOT", status = "RESUMED",
  requested_at = iso(NOW - 60), hit_at = iso(NOW - 50), released_at = iso(NOW - 20) } }
xo.pause_order = { "zz-1" }
ok(graph.paused_ms(xo, "ROOT", NOW, NOW - 100) == 0, "paused_ms：ROOT に付けた別の宛先の止まれは数えない")

-- 所要時間の文
require("agentmap.i18n").setup("en")
ok(graph.fmt_duration(45000) == "45 s" and graph.fmt_duration(211000) == "3 min 31 s" and graph.fmt_duration(600000) == "10 min"
  and graph.fmt_duration(3900000) == "1 h 5 min", "fmt_duration（英語）")
require("agentmap.i18n").setup("ja")
ok(graph.fmt_duration(211000) == "3 分 31 秒", "fmt_duration（日本語）")
require("agentmap.i18n").setup("en")

-- 色の定義（橙。default = true なので利用者の定義が勝つ）
vim.api.nvim_set_hl(0, "AgentMapPaused", {})
graph.setup_highlights()
local ph = vim.api.nvim_get_hl(0, { name = "AgentMapPaused" })
ok(ph.ctermfg == 208 and ph.fg ~= nil, "AgentMapPaused：暗い背景では ctermfg 208（実際: " .. vim.inspect(ph) .. "）")
vim.o.background = "light"
vim.api.nvim_set_hl(0, "AgentMapPaused", {})
graph.setup_highlights()
ok(vim.api.nvim_get_hl(0, { name = "AgentMapPaused" }).ctermfg == 166, "明るい背景では濃い橙（ctermfg 166）")
vim.o.background = "dark"
vim.api.nvim_set_hl(0, "AgentMapPaused", { fg = "#123456" })
graph.setup_highlights()
ok(vim.api.nvim_get_hl(0, { name = "AgentMapPaused" }).fg == 0x123456, "利用者の定義があればそちらが勝つ")

-- 13. 制御の印（DESIGN-v0.2-controls §6.1・§11.1 W2）：箱の下の縁に組ごとの印と数
--   s.controls / s.control_counts を直に書く（数えるのは state.lua の問い合わせ。無い間は 0 件として描く）
local config = require("agentmap.config")
config.setup({ direction = "right" })
local function clean()
  local x = fixture()
  x.pauses, x.pause_order, x.steers, x.steer_order = {}, {}, {}, {}
  for _, a in pairs(x.agents) do a.pauses, a.pause, a.steers = nil, nil, nil end
  x.controls, x.control_order, x.control_counts, x.control_gone, x.ctl_rev = {}, {}, {}, {}, 0
  return x
end
local function add_count(x, agent, name, f)
  local e = { agent_id = agent, name = name, prompt_id = "none", p = 0, b = 0, a = 0, e = 0, t = 0, u = 0, n = 0, lines = 1,
    ms_sum = 0, ms_max = 0 }
  for k, v in pairs(f) do e[k] = v end
  e.n = e.p + e.b + e.a + e.e + e.t + e.u
  x.control_counts[agent .. "\0" .. name .. "\0none"] = e
  x.ctl_rev = x.ctl_rev + 1
end
local function add_item(x, c)
  x.controls[c.id] = c
  x.control_order[#x.control_order + 1] = c.id
  x.ctl_rev = x.ctl_rev + 1
end
local function with_a1()
  local x = clean()
  add_count(x, "a1", "protect-folders", { p = 12, b = 2, ms_sum = 42, ms_max = 5 })
  add_item(x, { id = "p:toolu_02", kind = "permission", by = "auto_mode", verdict = "deny", reason = "[Expose Local Services]",
    agent_id = "a1", tool_name = "Bash", target = "python3 -m http.server 8000", ts = iso(NOW - 30), sources = { hook = true } })
  return x
end
-- 表示桁 c0 から幅 w を切り出す（全角を含む行でも桁で数える）
local function slice(line, c0, w)
  local out, col = {}, 0
  for _, ch in ipairs(vim.fn.split(line, "\\zs")) do
    local cw = vim.fn.strdisplaywidth(ch)
    if col >= c0 and col + cw <= c0 + w then out[#out + 1] = ch end
    col = col + cw
  end
  return table.concat(out)
end
local function bottom(Lx, id)
  local n = Lx.nodes[id]
  return slice(Lx.lines[n.y + n.h], n.x, n.w)
end
local stm = require("agentmap.state")
local have_state = type(stm.control_summary) == "function" and type(stm.control_totals) == "function"
local plain_bottom = "└" .. string.rep("─", 26) .. "┘"

-- 0 件：今と 1 字も違わない（state.lua の問い合わせが無いときの図と同じ行・同じ色）
local L0 = graph.layout(clean(), { width = 200, now = NOW })
for _, id in ipairs({ "ROOT", "a1", "a2", "g1" }) do ok(bottom(L0, id) == plain_bottom, "0 件：" .. id .. " の下の縁は線だけ（実際: " .. bottom(L0, id) .. "）") end
do
  local saved_s, saved_t = stm.control_summary, stm.control_totals
  stm.control_summary, stm.control_totals = nil, nil
  local Lnone = graph.layout(clean(), { width = 200, now = NOW })
  stm.control_summary, stm.control_totals = saved_s, saved_t
  ok(vim.deep_equal(L0.lines, Lnone.lines) and vim.deep_equal(L0.marks, Lnone.marks), "0 件の図は制御の機能が無いときと同じ（行と色）")
  -- 問い合わせが無い間は、明細があっても 0 件として描く（§14.2）
  stm.control_summary, stm.control_totals = nil, nil
  local Lmiss = graph.layout(with_a1(), { width = 200, now = NOW })
  stm.control_summary, stm.control_totals = saved_s, saved_t
  ok(bottom(Lmiss, "a1") == plain_bottom, "state.control_summary が無い間は印なし")
end
ok(not L0.lines[1]:find("controls", 1, true) and not L0.lines[2]:find("passed", 1, true), "0 件：見出しの合計も凡例も出さない")

if not have_state then
  ok(false, "state.control_summary / control_totals が無い（W1b の実装が要る）")
else
  -- a1：包み越しの p 12・b 2 と権限の拒否 1 → └ ✓12 ✗3 で始まり ┘ で終わる
  local L1 = graph.layout(with_a1(), { width = 200, now = NOW })
  local b1 = bottom(L1, "a1")
  ok(b1:find("^└ ✓12 ✗3 ─") ~= nil and b1:find("┘$") ~= nil, "a1 の下の縁 └ ✓12 ✗3 …┘（実際: " .. b1 .. "）")
  ok(vim.fn.strdisplaywidth(b1) == 28, "箱の幅は変わらない（28 桁）")
  local r1 = L1.nodes.a1.y + L1.nodes.a1.h
  ok(vim.fn.strdisplaywidth(L1.lines[r1]) == vim.fn.strdisplaywidth(L0.lines[r1]), "印のある行の表示幅は印なしのときと同じ")
  ok(vim.deep_equal({ L1.nodes.a1.x, L1.nodes.a1.y, L1.nodes.a1.w, L1.nodes.a1.h }, { L0.nodes.a1.x, L0.nodes.a1.y, L0.nodes.a1.w, L0.nodes.a1.h }),
    "箱の位置と大きさは同じ")
  ok(#L1.lines == #L0.lines, "図の行数は同じ")
  for _, id in ipairs({ "ROOT", "a2", "g1" }) do ok(bottom(L1, id) == plain_bottom, "制御の無い " .. id .. " は線だけ") end
  local hr = hls_on_row(L1, r1 - 1)
  ok(hr.AgentMapCtlPass and hr.AgentMapCtlBlock, "✓ は AgentMapCtlPass、✗ は AgentMapCtlBlock の色")
  -- 色の範囲が印の字にかかっている
  local okr = false
  for _, m in ipairs(L1.marks) do
    if m[1] == r1 - 1 and m[4] == "AgentMapCtlBlock" and L1.lines[r1]:sub(m[2] + 1, m[3]) == "✗3" then okr = true end
  end
  ok(okr, "AgentMapCtlBlock の範囲は「✗3」")
  -- 見出しの合計と凡例
  ok(L1.lines[1]:find(" · 3 agents · controls ✓12 ✗3 · updated", 1, true) ~= nil, "見出しに run の合計（実際: " .. L1.lines[1] .. "）")
  ok(L1.lines[2]:find("✓ passed  ✗ bounced  ? no verdict", 1, true) ~= nil, "凡例に ✓ passed  ✗ bounced  ? no verdict")
  ok(L1.lines[2]:find("no verdict", 1, true) < L1.lines[2]:find("? keys", 1, true), "凡例はキーの案内の手前")
  -- 判定なしの ? とキーの一覧の ? を見分けられる：制御の印は「controls:」の組にまとめ、│ でキーの案内と分ける（指摘 16）
  ok(L1.lines[2]:find("controls: ✓ passed  ✗ bounced  ? no verdict │ ? keys", 1, true) ~= nil,
    "凡例: controls: の組と │ の後ろの ? keys（実際: " .. L1.lines[2] .. "）")
  require("agentmap.i18n").setup("ja")
  local Lj = graph.layout(with_a1(), { width = 200, now = NOW })
  require("agentmap.i18n").setup("en")
  ok(Lj.lines[2]:find("制御: ✓ 通過  ✗ 跳ね返し  ? 判定なし │ ? キー一覧", 1, true) ~= nil,
    "ja の凡例: 制御: の組と │ の後ろの ? キー一覧（実際: " .. Lj.lines[2] .. "）")
  config.setup({ direction = "right", controls = { marks = { pass = "o", block = "x", unknown = "!" } } })
  local Lm = graph.layout(with_a1(), { width = 200, now = NOW })
  config.setup({ direction = "right" })
  ok(Lm.lines[2]:find("controls: o passed  x bounced  ! no verdict │ ? keys", 1, true) ~= nil,
    "印の字を替えても凡例は崩れない（実際: " .. Lm.lines[2] .. "）")

  -- W1b の fixture（state_small.lua の _controls を写す）でも a1 は ✓12 ✗3
  local xf = fixture()
  if type(xf._controls) == "table" then
    for k, v in pairs(xf._controls) do xf[k] = v end
    local bf = bottom(graph.layout(xf, { width = 200, now = NOW }), "a1")
    ok(bf:find("^└ ✓12 ✗3 ─") ~= nil, "fixture の _controls を写すと a1 は ✓12 ✗3（実際: " .. bf .. "）")
  end
  -- ? と …（判定なし 1・実行中 1）
  local xq = with_a1()
  add_count(xq, "a1", "run-tests", { p = 0, t = 1, ms_sum = 30012, ms_max = 30012 })
  add_item(xq, { id = "w:run-tests-1", kind = "hook", wrapped = true, name = "run-tests", agent_id = "a1", hook_event = "Stop",
    live = true, started_at = iso(os.time() - 5), sources = { wrap = true } })
  local bq = bottom(graph.layout(xq, { width = 200, now = NOW }), "a1")
  ok(bq:find("^└ ✓12 ✗3 %?1 …1 ─") ~= nil, "✓ ✗ ? … の順（実際: " .. bq .. "）")
  -- 999 を超えたら 999+
  local xb = clean()
  add_count(xb, "a1", "protect-folders", { p = 1500, b = 1 })
  local bb = bottom(graph.layout(xb, { width = 200, now = NOW }), "a1")
  ok(bb:find("^└ ✓999%+ ✗1 ─") ~= nil, "1500 → ✓999+（実際: " .. bb .. "）")
  -- 幅に入らないとき：? → ✓ → … の順に落とし、✗ も入らなければ何も出さない
  local a1q = xq.agents.a1
  local function txt(segs)
    local p = {}
    for _, sg in ipairs(segs) do p[#p + 1] = sg[1] end
    return table.concat(p)
  end
  ok(txt(graph.control_marks(xq, a1q, nil, 25)) == " ✓12 ✗3 ?1 …1 ", "幅 25：全部")
  ok(txt(graph.control_marks(xq, a1q, nil, 13)) == " ✓12 ✗3 …1 ", "幅 13：? を落とす（実際: " .. txt(graph.control_marks(xq, a1q, nil, 13)) .. "）")
  ok(txt(graph.control_marks(xq, a1q, nil, 7)) == " ✗3 …1 ", "幅 7：? と ✓ を落とす")
  ok(txt(graph.control_marks(xq, a1q, nil, 4)) == " ✗3 ", "幅 4：… も落とす")
  ok(#graph.control_marks(xq, a1q, nil, 3) == 0, "幅 3：✗ も入らなければ何も描かない")
  config.setup({ direction = "right", box_w = 10 })
  local Lw = graph.layout(xq, { width = 200, now = NOW, mode = "box" })
  local bw = bottom(Lw, "a1")
  ok(bw == "└ ✗3 …1 ───┘", "box_w = 10（使える幅 9）→ ? と ✓ を落とす（実際: " .. bw .. "）")
  config.setup({ direction = "right", box_w = 11 })
  local bw2 = bottom(graph.layout(with_a1(), { width = 200, now = NOW, mode = "box" }), "a1")
  ok(bw2 == "└ ✓12 ✗3 ───┘", "box_w = 11 → ✓12 ✗3 が入る（実際: " .. bw2 .. "）")
  config.setup({ direction = "right" })
  -- 印の字を ASCII に替える（表示幅 1〜2 でない字は既定に戻す）
  config.setup({ direction = "right", controls = { marks = { pass = "o", block = "x", unknown = "abc" } } })
  local bm = bottom(graph.layout(xq, { width = 200, now = NOW }), "a1")
  ok(bm:find("^└ o12 x3 %?1 …1 ─") ~= nil, "marks = o / x、幅 3 の字は既定の ?（実際: " .. bm .. "）")
  config.setup({ direction = "right" })
  -- Workflow・HUMAN CHECK・門には出さない
  local xw = with_a1()
  xw.agents.a1.kind = "workflow"
  ok(#graph.control_marks(xw, xw.agents.a1, nil) == 0, "Workflow の箱には印なし")
  local xg = clean()
  add_count(xg, "a2", "protect-folders", { b = 4 })
  local Lg2 = graph.layout(xg, { width = 200, now = NOW })
  ok(bottom(Lg2, "a2"):find("^└ ✗4 ─") ~= nil, "a2 の箱には ✗4")
  ok(not bottom(Lg2, "gate:a2"):find("✗", 1, true), "門（Review）の箱には出さない（実際: " .. bottom(Lg2, "gate:a2") .. "）")
  local sc2 = dofile(here .. "/fixtures/state_check.lua")
  sc2.controls, sc2.control_order, sc2.control_counts, sc2.ctl_rev = {}, {}, {}, 0
  for _, aid in ipairs({ "ROOT", "a1", "a2" }) do add_count(sc2, aid, "protect-folders", { b = 1 }) end
  local LC2 = graph.layout(sc2, { width = 400, now = NOW, mode = "box" })
  for id, nd in pairs(LC2.nodes) do
    if nd.kind == "check" then ok(not bottom(LC2, id):find("✗", 1, true), "HUMAN CHECK の箱には出さない: " .. id) end
  end
  ok(bottom(LC2, "a2"):find("✗1", 1, true) ~= nil, "同じ図の Agent の箱には出る")
  -- 木の表示：行の最後に同じ印
  local Lt2 = graph.layout(with_a1(), { width = 200, now = NOW, mode = "tree" })
  local trow2
  for _, l in ipairs(Lt2.lines) do if l:find("[1]", 1, true) then trow2 = l end end
  ok(trow2 and trow2:find(" ✓12 ✗3$") ~= nil, "木の行の最後に ✓12 ✗3（実際: " .. tostring(trow2) .. "）")
  local Lt0 = graph.layout(clean(), { width = 200, now = NOW, mode = "tree" })
  ok(vim.deep_equal(Lt0.lines, graph.layout(clean(), { width = 200, now = NOW, mode = "tree" }).lines)
    and not table.concat(Lt0.lines, "\n"):find("✓", 1, true), "0 件の木には印なし")
  -- controls = false：印・見出し・凡例とも出さない
  config.setup({ direction = "right", controls = false })
  local Lf = graph.layout(with_a1(), { width = 200, now = NOW })
  ok(bottom(Lf, "a1") == plain_bottom and not Lf.lines[1]:find("controls", 1, true) and not Lf.lines[2]:find("bounced", 1, true),
    "controls = false なら何も出さない")
  config.setup({ direction = "right" })
end

-- 4 つの色（default = true。利用者の定義が勝つ）
--   （図を描いたときに ensure_highlights が一度定義している。リンクの既定はそれを見る）
graph.setup_highlights()
ok(vim.api.nvim_get_hl(0, { name = "AgentMapCtlPass" }).link == "DiagnosticOk", "AgentMapCtlPass → DiagnosticOk（実際: " .. vim.inspect(vim.api.nvim_get_hl(0, { name = "AgentMapCtlPass" })) .. "）")
ok(vim.api.nvim_get_hl(0, { name = "AgentMapCtlBlock" }).link == "DiagnosticError", "AgentMapCtlBlock → DiagnosticError")
ok(vim.api.nvim_get_hl(0, { name = "AgentMapCtlUnknown" }).link == "DiagnosticWarn", "AgentMapCtlUnknown → DiagnosticWarn")
ok(vim.api.nvim_get_hl(0, { name = "AgentMapCtlLive" }).link == "AgentMapRunning", "AgentMapCtlLive → AgentMapRunning")
vim.api.nvim_set_hl(0, "AgentMapCtlBlock", { fg = "#abcdef" })
graph.setup_highlights()
ok(vim.api.nvim_get_hl(0, { name = "AgentMapCtlBlock" }).fg == 0xabcdef, "利用者の AgentMapCtlBlock が勝つ")

io.write(string.format("test_render: %d ok, %d NG\n", passes, fails))
os.exit(fails == 0 and 0 or 1)
