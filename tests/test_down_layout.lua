-- Tests for the top-to-bottom box map (DESIGN-v0.2-vertical §3, §4, §5.2, §7, §8, §9.1 items 1-15).
--   実行: nvim --headless --clean -u tests/minimal_init.lua -l tests/test_down_layout.lua
--   制御の数は state.control_summary を差し替えて与える（s._cs = { [id] = { pass, block, unknown, live } }）
local t = require("t")
local graph = require("agentmap.graph")
local stm = require("agentmap.state")
local renderer = require("agentmap.renderer")
local config = require("agentmap.config")
local i18n = require("agentmap.i18n")
i18n.setup("en")
config.setup({})

local NOW = 1790600000
local FIX = vim.g.agentmap_test_dir .. "/fixtures"
local function iso(sec) return os.date("!%Y-%m-%dT%H:%M:%S.000Z", sec) end
local dw = vim.fn.strdisplaywidth

-- ---------------------------------------------------------------- 制御の数の差し替え
local real_summary, real_totals = stm.control_summary, stm.control_totals
stm.control_summary = function(s, id)
  if s._cs then
    local c = s._cs[id] or {}
    return { pass = c.pass or 0, block = c.block or 0, unknown = c.unknown or 0, live = c.live or 0,
      total = 0, rows = {}, own = c.own or 0, own_rows = {} }
  end
  return real_summary(s, id)
end
stm.control_totals = function(s)
  if s._cs then
    local r = { pass = 0, block = 0, unknown = 0, live = 0, total = 0, rows = {}, own = 0, own_rows = {}, boxes = {}, own_boxes = {} }
    for _, c in pairs(s._cs) do
      for _, k in ipairs({ "pass", "block", "unknown", "live", "own" }) do r[k] = r[k] + (c[k] or 0) end
    end
    return r
  end
  return real_totals(s)
end

-- ---------------------------------------------------------------- 場面（probe-vertical/demo.lua と同じ作り）
local function base(title)
  return {
    v = 1, run_id = "c0ffee01-0000-4000-8000-000000000001", cwd = "/home/user/work/demo", title = title,
    started_at = iso(NOW - 600), order = { "ROOT" }, next_index = 1, spawn_requests = {}, counts = {}, last_seq = 0,
    agents = { ROOT = { id = "ROOT", status = "RUNNING", model = "claude-fable-5-1", children = {},
      attempts = { { n = 1, started_at = iso(NOW - 600) } }, attempt = 1, review_count = 0, rework_count = 0,
      started_at = iso(NOW - 600), tools = {}, tool_counts = {}, files = {} } },
    _cs = {},
  }
end
local function add(s, parent, name, status, st, fin, extra)
  local n = s.next_index
  s.next_index = n + 1
  local id = "a" .. n
  local a = { id = id, index = n, name = name, agent_type = "general-purpose", model = "claude-opus-5-5",
    task = extra and extra.task or ("task " .. n), parent_id = parent, children = {}, status = status,
    attempts = { { n = 1, started_at = iso(NOW - st), finished_at = fin and iso(NOW - fin) or nil } }, attempt = 1,
    review_count = 0, rework_count = 0, started_at = iso(NOW - st), finished_at = fin and iso(NOW - fin) or nil,
    tools = {}, tool_counts = {}, files = {} }
  for k, v in pairs(extra or {}) do a[k] = v end
  s.agents[id] = a
  table.insert(s.agents[parent].children, id)
  s.order[#s.order + 1] = id
  return id
end
local function fan(n)
  local s = base("fan out " .. n)
  local names = { "fix tests", "update docs", "refactor graph", "write changelog", "check i18n", "review hooks" }
  for i = 1, n do
    local id = add(s, "ROOT", names[(i - 1) % #names + 1], i % 3 == 0 and "DONE" or "RUNNING", 300,
      i % 3 == 0 and 100 or nil, { batch = "b1" })
    if i == 1 then s._cs[id] = { pass = 12, block = 3, unknown = 1, live = 0 } end
    if i == 2 then s._cs[id] = { pass = 4, block = 0, unknown = 0, live = 0 } end
  end
  s._cs.ROOT = { pass = 120, block = 13, unknown = 1, live = 0 }
  return s
end
local function pipe()
  local s = base("build the feature")
  local w1 = add(s, "ROOT", "worker: graph", "DONE", 500, 300, { batch = "b1" })
  add(s, "ROOT", "worker: keys", "DONE", 500, 320, { batch = "b1" })
  add(s, "ROOT", "worker: docs", "DONE", 500, 310, { batch = "b1" })
  add(s, "ROOT", "first review", "DONE", 290, 150, { effort = "max" })
  add(s, "ROOT", "final check", "RUNNING", 140, nil, { model = "claude-fable-5-1" })
  s._cs[w1] = { pass = 31, block = 2, unknown = 0, live = 0 }
  s._cs.ROOT = { pass = 8, block = 0, unknown = 0, live = 0 }
  return s
end
local function nest()
  local s = base("nested")
  local a = add(s, "ROOT", "research", "RUNNING", 500, nil, { batch = "b1" })
  add(s, "ROOT", "implement", "RUNNING", 500, nil, { batch = "b1" })
  add(s, a, "read config", "DONE", 480, 400, { batch = "b2" })
  add(s, a, "read keymaps", "RUNNING", 480, nil, { batch = "b2" })
  s._cs[a] = { pass = 12, block = 3, unknown = 0, live = 0 }
  return s
end
-- 門（retry あり）・HUMAN CHECK・親不明
local function mix()
  local s = base("mixed")
  local a = add(s, "ROOT", "implement", "REWORK", 500, 300, { review_count = 1, rework_count = 1 })
  s.agents[a].attempts = { { n = 1, started_at = iso(NOW - 500), finished_at = iso(NOW - 300), submitted_at = iso(NOW - 300),
    verdict = "RETRY", decided_by = "human", reason = "tests missing" } }
  local b = add(s, "ROOT", "implement again", "RUNNING", 280, nil, {})
  s.agents[a].attempts[1].retried_by = b
  s.agents[b].attempts[1].retry_of = a
  s.checks = { ["check:toolu_Q"] = { id = "check:toolu_Q", tool_use_id = "toolu_Q", owner_id = "ROOT", n = 1,
    status = "WAITING", asked_at = iso(NOW - 100),
    questions = { { question = "Which layout should be the default?", header = "layout",
      options = { { label = "right" }, { label = "down" } } } } } }
  s.check_order = { "check:toolu_Q" }
  s.agents.ROOT.checks = { "check:toolu_Q" }
  s.agents.u1 = { id = "u1", index = 9, name = "orphan", parent_id = nil, children = {}, status = "RUNNING",
    started_at = iso(NOW - 50), attempts = { { n = 1, started_at = iso(NOW - 50) } } }
  s.order[#s.order + 1] = "u1"
  return s
end
-- 入れ子 d 段（各段 2 人）
local function deep(d)
  local s = base("deep " .. d)
  local parent = "ROOT"
  for i = 1, d do
    local a = add(s, parent, "L" .. i .. " a", "RUNNING", 500 - i, nil, { batch = "b" .. i })
    add(s, parent, "L" .. i .. " b", "RUNNING", 500 - i, nil, { batch = "b" .. i })
    parent = a
  end
  return s
end
-- 乱数の木（probe-vertical/check.lua と同じ作り。門の PASS も混ぜる）
local function random_state(max_nodes)
  local s = base("random")
  local ids = { "ROOT" }
  local n = math.random(1, max_nodes)
  for i = 1, n do
    local parent = ids[math.random(1, math.min(#ids, 6))]
    local st = math.random(50, 550)
    local running = math.random() < 0.4
    local fin = (not running) and math.max(1, st - math.random(10, 200)) or nil
    local id = add(s, parent, "agent " .. i, running and "RUNNING" or "DONE", st, fin,
      { batch = math.random() < 0.5 and ("b" .. math.random(1, 4) .. parent) or nil })
    ids[#ids + 1] = id
    if math.random() < 0.3 then
      s._cs[id] = { pass = math.random(0, 2000), block = math.random(0, 30), unknown = math.random(0, 3), live = 0 }
    end
    if math.random() < 0.1 then
      local a = s.agents[id]
      a.review_count = 1
      a.attempts[1].submitted_at = a.attempts[1].finished_at or iso(NOW)
      a.attempts[1].verdict = "PASS"
    end
  end
  return s
end

local function lay(s, view)
  return graph.layout(s, vim.tbl_extend("force", { now = NOW }, view or {}))
end
local function rstrip(l) return (l:gsub("%s+$", "")) end
local function body(L)
  local out = {}
  for i = 4, #L.lines do out[#out + 1] = rstrip(L.lines[i]) end
  while #out > 0 and out[#out] == "" do out[#out] = nil end
  return table.concat(out, "\n")
end
-- 行 line（文字列）の表示桁 x にある字
local function at(line, x)
  local w = 0
  for _, c in ipairs(vim.fn.split(line or "", "\\zs")) do
    if w == x then return c end
    w = w + dw(c)
    if w > x then return nil end
  end
end
-- 表示桁 x から n 桁ぶんの文字列
local function cut(line, x, n)
  local out, w = {}, 0
  for _, c in ipairs(vim.fn.split(line or "", "\\zs")) do
    if w >= x and w < x + n then out[#out + 1] = c end
    w = w + dw(c)
  end
  return table.concat(out)
end
local function cx_of(nd) return nd.x + math.floor((nd.w - 1) / 2) end
local function count_keys(tbl) local n = 0 for _ in pairs(tbl) do n = n + 1 end return n end
local function boxes_on_row(L, y)
  local n = 0
  for id, nd in pairs(L.nodes) do
    if nd.y == y and id ~= "START" and id ~= "END" then n = n + 1 end
  end
  return n
end

-- ---------------------------------------------------------------- 1. 子 1・3・6 個 × 幅 39・59・79
t.run("1. 幅ごとの列の数", function()
  local per_row = { [39] = 1, [59] = 2, [79] = 2 }
  for _, n in ipairs({ 1, 3, 6 }) do
    for _, w in ipairs({ 39, 59, 79 }) do
      local L = lay(fan(n), { width = w })
      local tag = ("子 %d・幅 %d"):format(n, w)
      t.eq(L.mode, "box", tag .. ": mode")
      t.eq(L.dir, "down", tag .. ": dir")
      t.ok(L.width <= w, tag .. ": width <= 幅")
      t.eq(boxes_on_row(L, L.nodes.a1.y), math.min(n, per_row[w]), tag .. ": 1 行の箱の数")
      t.ok(L.nodes.START.y < L.nodes.ROOT.y and L.nodes.ROOT.y < L.nodes.a1.y and L.nodes["a" .. n].y < L.nodes.END.y,
        tag .. ": START・ROOT・子・END の順に下へ")
    end
  end
end)

-- ---------------------------------------------------------------- 2. 図そのものの照合（§3.3）
local FIG_3_39 = [[
         ┌────────────┐
         │   START    │
         └─────┬──────┘
               │
               ▼
  ┌──────────────────────────┐
  │ ROOT  c0ffee01           │
  │ fable-5-1 · main         │
  │ fan out 3                │
  │ [RUNNING] ~66.6% 10:00   │
  └ ✓120 ✗13 ?1 ─────────────┘
┌──────────────┤
│              ▼
│ ┌──────────────────────────┐
│ │ fix tests            [1] │
│ │ opus-5-5 · general-purp… │
│ │ task: task 1             │
│ │ [RUNNING] ~50.0% 5:00    │
│ └ ✓12 ✗3 ?1 ───────────────┘
├──────────────┐
│              ▼
│ ┌──────────────────────────┐
│ │ update docs          [2] │
│ │ opus-5-5 · general-purp… │
│ │ task: task 2             │
│ │ [RUNNING] ~50.0% 5:00    │
│ └ ✓4 ──────────────────────┘
├──────────────┐
│              ▼
│ ┌──────────────────────────┐
│ │ refactor graph       [3] │
│ │ opus-5-5 · general-purp… │
│ │ task: task 3             │
│ │ [DONE] 100.0% 3:20       │
│ └──────────────────────────┘
└──────────────┐
               ▼
         ┌────────────┐
         │   END …    │
         └────────────┘]]
local FIG_3_59 = [[
                       ┌────────────┐
                       │   START    │
                       └─────┬──────┘
                             │
                             ▼
                ┌──────────────────────────┐
                │ ROOT  c0ffee01           │
                │ fable-5-1 · main         │
                │ fan out 3                │
                │ [RUNNING] ~66.6% 10:00   │
                └ ✓120 ✗13 ?1 ─────────────┘
┌──────────────┬─────────────┴──────────────┐
│              ▼                            ▼
│ ┌──────────────────────────┐ ┌──────────────────────────┐
│ │ fix tests            [1] │ │ update docs          [2] │
│ │ opus-5-5 · general-purp… │ │ opus-5-5 · general-purp… │
│ │ task: task 1             │ │ task: task 2             │
│ │ [RUNNING] ~50.0% 5:00    │ │ [RUNNING] ~50.0% 5:00    │
│ └ ✓12 ✗3 ?1 ───────────────┘ └ ✓4 ──────────────────────┘
├──────────────┐
│              ▼
│ ┌──────────────────────────┐
│ │ refactor graph       [3] │
│ │ opus-5-5 · general-purp… │
│ │ task: task 3             │
│ │ [DONE] 100.0% 3:20       │
│ └──────────────────────────┘
└────────────────────────────┐
                             ▼
                       ┌────────────┐
                       │   END …    │
                       └────────────┘]]
t.run("2. 図の照合", function()
  t.eq(body(lay(fan(3), { width = 39 })), FIG_3_39:gsub("^\n", ""), "子 3 個・幅 39 の図が §3.3 と同じ")
  t.eq(body(lay(fan(3), { width = 59 })), FIG_3_59:gsub("^\n", ""), "子 3 個・幅 59 の図が §3.3 と同じ")
end)

-- ---------------------------------------------------------------- 3. 3 人 → レビュー → 最終確認・幅 99
t.run("3. 合流", function()
  local L = lay(pipe(), { width = 99 })
  t.eq(L.dir, "down", "幅 99 は縦")
  local y1 = L.nodes.a1.y
  t.ok(L.nodes.a2.y == y1 and L.nodes.a3.y == y1, "1 段目の 3 人が 1 行")
  local merge = L.lines[y1 + 6 + 1] -- 3 人の箱の下の縁の 1 行下
  t.eq(vim.trim((merge:gsub("─", ""))), "└┼┘", "3 人の出口が 1 本の横線に合流する")
  local c = cx_of(L.nodes.ROOT)
  t.eq(cx_of(L.nodes.a4), c, "レビューの真ん中の桁 = ROOT")
  t.eq(cx_of(L.nodes.a5), c, "最終確認の真ん中の桁 = ROOT")
  t.eq(cx_of(L.nodes.END), c, "END の真ん中の桁 = ROOT")
end)

-- ---------------------------------------------------------------- 4. edges は横と縦で集合として同じ
local function edge_set(L)
  local out = {}
  for _, e in ipairs(L.edges) do out[#out + 1] = e.from .. ">" .. e.to .. ":" .. e.kind .. ":" .. tostring(e.label) end
  table.sort(out)
  return out
end
t.run("4. edges", function()
  for name, mk in pairs({ fan3 = function() return fan(3) end, pipe = pipe, nest = nest, mix = mix }) do
    local R = lay(mk(), { width = 59, mode = "box", direction = "right" })
    local D = lay(mk(), { width = 59, mode = "box", direction = "down" })
    t.eq(R.dir, "right", name .. ": 横")
    t.eq(edge_set(D), edge_set(R), name .. ": edges が横と縦で同じ")
  end
end)

-- ---------------------------------------------------------------- 5. 制御の印との同居（§4.2）
t.run("5. 縁の印", function()
  local s = fan(1)
  s._cs.a1 = { pass = 12, block = 3, unknown = 1, live = 0 }
  local D = lay(s, { width = 39 })
  local R = lay(fan(1), { width = 400, mode = "box", direction = "right" })
  local nd, nr = D.nodes.a1, R.nodes.a1
  local bot = D.lines[nd.y + nd.h]
  local rbot = R.lines[nr.y + nr.h]
  t.eq(at(bot, cx_of(nd)), "┬", "印が短い箱は縁に ┬")
  t.eq(cut(bot, nd.x, 12), cut(rbot, nr.x, 12), "印の字は横向きの同じ箱の下の縁と同じ")
  t.matches(bot, "✓12 ✗3 %?1", "縦向きでも印が出る")
  -- 印が真ん中まで届く箱：ROOT（✓120 ✗13 ?1）と、a1 に ✓999+ ✗130 ?12 …2
  local s2 = fan(1)
  s2._cs.a1 = { pass = 5000, block = 130, unknown = 12, live = 2 }
  local D2 = lay(s2, { width = 39 })
  local R2 = lay(s2, { width = 400, mode = "box", direction = "right" })
  for _, id in ipairs({ "ROOT", "a1" }) do
    local d, r = D2.nodes[id], R2.nodes[id]
    local dbot, rb = D2.lines[d.y + d.h], R2.lines[r.y + r.h]
    -- 横向きの縁は右端が ├（出口）になるので、それを除いた 27 桁を比べる
    t.eq(cut(dbot, d.x, d.w - 1), cut(rb, r.x, r.w - 1), id .. ": 下の縁が横向きと全く同じ（┬ なし）")
    t.ok(not cut(dbot, d.x, d.w):find("┬", 1, true), id .. ": 縁に ┬ が無い")
    t.eq(at(dbot, d.x + d.w - 1), "┘", id .. ": 縁の右端は ┘")
  end
  local rt = D2.nodes.ROOT
  t.eq(at(D2.lines[rt.y + rt.h + 1], cx_of(rt)), "│", "ROOT の縁の 1 行下が │")
  local a1 = D2.nodes.a1
  t.eq(at(D2.lines[a1.y + a1.h + 1], cx_of(a1)), "│", "a1 の縁の 1 行下が │")
  -- a1 の通り道の最初のセルは ROOT の縁の 1 行下（縁の印のセルは光らせない）
  local p = D2.paths.a1
  t.eq(p[1][1], rt.y + rt.h, "通り道の最初のセルが ROOT の縁の 1 行下")
  -- 本人の操作だけの箱は印を出さない（v0.2 の決まり。縁の件数は自動の分だけ）
  local s3 = fan(1)
  s3._cs = { a1 = { own = 3 } }
  local D3 = lay(s3, { width = 39 })
  local n3 = D3.nodes.a1
  t.eq(rstrip(cut(D3.lines[n3.y + n3.h], n3.x, n3.w)), "└────────────┬─────────────┘", "本人の操作だけの箱は縁が線だけ")
end)

-- ---------------------------------------------------------------- 6. 光の通り道
local LINEC = {}
for _, c in ipairs({ "─", "│", "┌", "┐", "└", "┘", "├", "┤", "┬", "┴", "┼", "▼" }) do LINEC[c] = true end
local function check_paths(L, tag)
  for id, nd in pairs(L.nodes) do
    local want = nd.kind == "agent" and id ~= "ROOT" or nd.kind == "check"
    local p = L.paths[id]
    if not want then
      t.ok(p == nil, tag .. ": " .. id .. " に通り道が無い")
    else
      t.ok(p ~= nil and #p >= 2, tag .. ": " .. id .. " に通り道がある")
      if p then
        local prev, good, cont = nil, true, true
        for _, e in ipairs(p) do
          local ch = L.lines[e[1] + 1]:sub(e[2] + 1, e[3])
          if not LINEC[ch] then good = false end
          local col = dw(L.lines[e[1] + 1]:sub(1, e[2]))
          if prev and math.abs(e[1] - prev[1]) + math.abs(col - prev[2]) ~= 1 then cont = false end
          prev = { e[1], col }
        end
        t.ok(good, tag .. ": " .. id .. " のセルは線の字だけ")
        t.ok(cont, tag .. ": " .. id .. " のセルは隣どうしで続く")
        local last = p[#p]
        t.ok(L.lines[last[1] + 1]:sub(last[2] + 1, last[3]) == "▼" and last[1] == nd.y - 1,
          tag .. ": " .. id .. " の最後は箱の 1 行上の ▼")
      end
    end
  end
end
t.run("6. 光の通り道", function()
  check_paths(lay(fan(3), { width = 59 }), "fan3@59")
  check_paths(lay(mix(), { width = 59 }), "mix@59")
  check_paths(lay(nest(), { width = 59 }), "nest@59")
  -- 折り返した 2 行目の箱（a3）の道は幹（左端の桁 0）を通る
  local L = lay(fan(3), { width = 59 })
  local on_rail = false
  for _, e in ipairs(L.paths.a3) do
    if dw(L.lines[e[1] + 1]:sub(1, e[2])) == 0 and e[1] > L.nodes.a1.y then on_rail = true end
  end
  t.ok(on_rail, "折り返した 2 行目の箱の道が幹を通る")
  t.ok(L.paths.ROOT == nil and L.paths.END == nil and L.paths.START == nil, "ROOT・START・END に道が無い")
  local M = lay(mix(), { width = 59 })
  t.ok(M.paths["check:toolu_Q"] ~= nil, "HUMAN CHECK に道がある")
  t.ok(M.paths["gate:a1"] == nil, "門に道が無い")
end)

-- ---------------------------------------------------------------- 7. 折りたたみ・ズーム
t.run("7. 折りたたみとズーム", function()
  local L = lay(nest(), { width = 59, collapsed = { a1 = true } })
  t.eq(L.dir, "down", "畳んでも縦")
  t.ok(L.nodes.a3 == nil and L.nodes.a4 == nil, "畳んだ親の子が nodes に無い")
  t.matches(L.nodes.a1.lines[4], "%[%+2%]", "4 行目に [+2]")
  local Z = lay(nest(), { width = 59, root = "a1" })
  t.eq(Z.dir, "down", "ズームも縦")
  t.ok(Z.nodes.START == nil and Z.nodes.END == nil, "ズームでは START / END が無い")
  t.ok(Z.nodes.a3 and Z.nodes.a3.y > Z.nodes.a1.y, "ズームした箱の子が下")
end)

-- ---------------------------------------------------------------- 8. 門・HUMAN CHECK・Workflow・親不明
t.run("8. いろいろな箱", function()
  local L = lay(mix(), { width = 59 })
  local g = L.nodes["gate:a1"]
  t.ok(g ~= nil, "門がある")
  t.ok(not table.concat(L.lines, "\n"):find("retry ─▶", 1, true), "門の下に retry ─▶ の行が無い")
  t.matches(g.lines[4], "→ retry %[2%]", "門の 4 行目に → retry [2]")
  local found = false
  for _, e in ipairs(L.edges) do if e.kind == "retry" and e.from == "gate:a1" and e.to == "a2" then found = true end end
  t.ok(found, "edges に kind = retry")
  t.ok(L.nodes["check:toolu_Q"] ~= nil, "HUMAN CHECK の箱")
  local grp, orphan = L.nodes.UNKNOWN_PARENT, L.nodes.u1
  t.ok(grp and orphan and orphan.y > grp.y, "親不明の箱と、その下に中の箱")
  t.eq(grp.y, L.nodes.END.y + L.nodes.END.h + 1, "親不明は本体の下、空き 1 行")
  t.eq(cx_of(L.nodes.END), cx_of(L.nodes.ROOT), "END の真ん中の桁 = ROOT の真ん中の桁")
  -- Workflow：縁の印を描かない
  local s = dofile(FIX .. "/state_small.lua")
  local wf = { id = "wf1", kind = "workflow", wf_id = "wf_12345678", wf_name = "flow", parent_id = "ROOT", children = {},
    status = "RUNNING", started_at = s.agents.ROOT.started_at, attempts = { { n = 1, started_at = s.agents.ROOT.started_at } } }
  s.agents.wf1 = wf
  table.insert(s.agents.ROOT.children, "wf1")
  s.order[#s.order + 1] = "wf1"
  s._cs = { wf1 = { pass = 9, block = 9 } }
  local W = lay(s, { width = 59 })
  local wn = W.nodes.wf1
  t.ok(wn ~= nil, "Workflow の箱がある")
  if wn then t.ok(not cut(W.lines[wn.y + wn.h], wn.x, wn.w):find("✓", 1, true), "Workflow の縁に印が無い") end
end)

-- ---------------------------------------------------------------- 9. 日本語
t.run("9. 日本語", function()
  i18n.setup("ja")
  local s = dofile(FIX .. "/state_small.lua")
  local L = lay(s, { width = 39 })
  t.eq(L.dir, "down", "日本語・幅 39 は縦")
  for id, nd in pairs(L.nodes) do
    local right = {}
    for r = nd.y, nd.y + nd.h - 1 do right[#right + 1] = at(L.lines[r + 1], nd.x + nd.w - 1) end
    local same = true
    for _, c in ipairs(right) do if not (c == "┐" or c == "│" or c == "┘") then same = false end end
    t.ok(same, id .. ": 右の枠が全部の行で同じ桁（" .. table.concat(right, "") .. "）")
  end
  for i = 4, #L.lines do t.ok(dw(L.lines[i]) <= 39, "行 " .. i .. " の表示幅が 39 以下") end
  i18n.setup("en")
end)

-- ---------------------------------------------------------------- 10. 選び方の表（§5.2）
t.run("10. 選び方", function()
  local s = fan(3)
  local function pick(view) local L = lay(s, view) return L.mode .. ":" .. tostring(L.dir) end
  local wide, narrow, tiny = 400, 59, 20
  -- tree
  t.eq(pick({ width = wide, mode = "tree", direction = "right" }), "tree:nil", "tree は一覧")
  -- auto / auto
  t.eq(pick({ width = wide, mode = "auto", direction = "auto" }), "box:right", "auto/auto 入る → 横")
  t.eq(pick({ width = narrow, mode = "auto", direction = "auto" }), "box:down", "auto/auto 横に入らない → 縦")
  t.eq(pick({ width = tiny, mode = "auto", direction = "auto" }), "tree:nil", "auto/auto どちらも入らない → 一覧")
  -- auto / right
  t.eq(pick({ width = wide, mode = "auto", direction = "right" }), "box:right", "auto/right 入る → 横")
  t.eq(pick({ width = narrow, mode = "auto", direction = "right" }), "tree:nil", "auto/right 入らない → 一覧")
  -- auto / down
  t.eq(pick({ width = narrow, mode = "auto", direction = "down" }), "box:down", "auto/down 入る → 縦")
  t.eq(pick({ width = tiny, mode = "auto", direction = "down" }), "tree:nil", "auto/down 入らない → 一覧")
  -- box / auto
  t.eq(pick({ width = wide, mode = "box", direction = "auto" }), "box:right", "box/auto 入る → 横")
  t.eq(pick({ width = tiny, mode = "box", direction = "auto" }), "box:down", "box/auto 入らない → 縦")
  -- box / right
  t.eq(pick({ width = tiny, mode = "box", direction = "right" }), "box:right", "box/right 入らなくても横")
  -- box / down
  t.eq(pick({ width = tiny, mode = "box", direction = "down" }), "box:down", "box/down 入らなくても縦")
  t.eq(pick({ width = wide, mode = "box", direction = "down" }), "box:down", "box/down 広くても縦")
  -- 既定（設定なし）は down
  t.eq(pick({ width = wide }), "box:down", "既定は縦（付録 F）")
  t.eq(pick({ width = wide, direction = "sideways" }), "box:down", "知らない向きは既定の縦")
  -- 設定の direction も読む
  config.setup({ direction = "right" })
  t.eq(pick({ width = wide }), "box:right", "設定 right → 横")
  t.eq(pick({ width = narrow }), "tree:nil", "設定 right で入らない → 一覧（0.1.2 と同じ）")
  t.eq(pick({ width = narrow, direction = "down" }), "box:down", "view.direction が設定より勝つ")
  -- view.direction が知らない値なら設定の値に戻る（view → 設定 → 既定。レビューの指摘 5）
  t.eq(pick({ width = wide, direction = "sideways" }), "box:right", "知らない view.direction → 設定の right")
  t.eq(pick({ width = narrow, direction = 7 }), "tree:nil", "文字列でない view.direction → 設定の right（入らなければ一覧）")
  config.setup({ direction = "auto" })
  t.eq(pick({ width = narrow }), "box:down", "設定 auto で横に入らない → 縦")
  t.eq(pick({ width = wide, direction = "sideways" }), "box:right", "知らない view.direction → 設定の auto（入れば横）")
  config.setup({})
  -- 入れ子 5 段は幅 39 に入り、6 段で一覧（P3）。box なら 7 段でも縦のままはみ出す
  t.eq(lay(deep(5), { width = 39 }).dir, "down", "入れ子 5 段・幅 39 → 縦")
  t.eq(lay(deep(6), { width = 39 }).mode, "tree", "入れ子 6 段・幅 39・自動 → 一覧")
  local F = lay(deep(7), { width = 39, mode = "box" })
  t.ok(F.mode == "box" and F.dir == "down" and F.width > 39, "mode = box・入れ子 7 段 → 縦のままはみ出す")
end)

-- ---------------------------------------------------------------- 11. 横向きは変わらない
local function stage_state()
  -- test_stage_layout.lua の mk(true) と同じ形
  local function T(n) return string.format("2026-09-29T10:%02d:%02d.000Z", math.floor(n / 60), n % 60) end
  local function agent(n, parent, st, fin, kids)
    return { id = "a" .. n, index = n, name = "agent " .. n, agent_type = "general-purpose", model = "claude-opus-4-8",
      task = "task " .. n, parent_id = parent, children = kids or {}, status = "DONE",
      started_at = T(st), finished_at = T(fin), review_count = 0, rework_count = 0,
      attempts = { { n = 1, started_at = T(st), finished_at = T(fin) } } }
  end
  return {
    v = 1, run_id = "stage000-0000-4000-8000-000000000001", cwd = "/tmp/x", started_at = T(0), finished_at = T(99),
    order = { "ROOT", "a1", "a2", "a3", "a4", "a5", "a6", "a7" },
    agents = {
      ROOT = { id = "ROOT", status = "DONE", model = "claude-fable-5", children = { "a1", "a2", "a3", "a4", "a5" },
        started_at = T(0), finished_at = T(99), attempts = { { n = 1, started_at = T(0), finished_at = T(99) } } },
      a1 = agent(1, "ROOT", 1, 10), a2 = agent(2, "ROOT", 11, 30), a3 = agent(3, "ROOT", 12, 40, { "a6", "a7" }),
      a4 = agent(4, "ROOT", 13, 25), a5 = agent(5, "ROOT", 45, 60), a6 = agent(6, "a3", 14, 20), a7 = agent(7, "a3", 21, 30),
    },
  }
end
t.run("11. 横向きは変わらない", function()
  local states = {
    small = function() return dofile(FIX .. "/state_small.lua") end,
    check = function() return dofile(FIX .. "/state_check.lua") end,
    stage = stage_state,
  }
  for name, mk in pairs(states) do
    for _, w in ipairs({ 160, 200, 300, 400 }) do
      local A = lay(mk(), { width = w, direction = "auto" })
      local R = lay(mk(), { width = w, direction = "right" })
      local tag = name .. "@" .. w
      if R.mode == "box" then
        t.eq(A.dir, "right", tag .. ": auto で入れば横")
        t.ok(vim.deep_equal(A.lines, R.lines) and vim.deep_equal(A.marks, R.marks) and vim.deep_equal(A.paths, R.paths)
          and vim.deep_equal(A.line_map, R.line_map), tag .. ": auto と right の lines・marks・paths・line_map が同じ")
        -- 設定 right（0.1.2 までの動き）と view.direction = right も同じ
        config.setup({ direction = "right" })
        local C = lay(mk(), { width = w })
        config.setup({})
        t.ok(vim.deep_equal(C.lines, R.lines) and vim.deep_equal(C.marks, R.marks), tag .. ": 設定 right と同じ")
        t.ok(not table.concat(R.lines, "\n"):find("V flow (down)", 1, true), tag .. ": 横の凡例に V flow (down) が無い")
      end
    end
  end
  -- 縦のときだけ凡例に案内
  local D = lay(fan(3), { width = 59 })
  t.matches(D.lines[2], "V flow %(down%)", "縦の凡例に V flow (down)")
  -- 縦向きの案内は凡例の先頭（40 桁の窓でも左端から見える。レビューの指摘 3）
  local D40 = lay(fan(1), { width = 39 })
  t.eq(D40.dir, "down", "40 桁の窓で縦")
  t.eq(D40.lines[2]:sub(1, #"V flow (down)"), "V flow (down)", "縦の凡例は V flow (down) で始まる")
  t.ok(vim.fn.strdisplaywidth(D40.lines[2]:sub(1, #"V flow (down)")) <= 39, "案内は 40 桁の窓に入る")
  i18n.setup("ja")
  local J40 = lay(fan(1), { width = 39 })
  local jv = "V 流れの向き（縦）"
  t.eq(J40.lines[2]:sub(1, #jv), jv, "縦の凡例は「V 流れの向き（縦）」で始まる（ja）")
  i18n.setup("en")
  t.ok(vim.fn.strdisplaywidth("V flow (down)") <= vim.fn.strdisplaywidth(jv), "英語の案内は日本語より広くない")
  local T = lay(fan(3), { width = 59, mode = "tree" })
  t.ok(not T.lines[2]:find("V flow", 1, true), "一覧の凡例に V flow が無い")
end)

-- ---------------------------------------------------------------- 12. 計画の幅 = 描いた幅
t.run("12. 計画の幅", function()
  math.randomseed(20261128)
  local function both(s, cfg, tag)
    local view = { now = NOW, width = 59 }
    local fr = graph.visible(s, view)
    local P = graph._right_plan(s, view, fr, cfg)
    local R = graph._right_draw(s, view, P, cfg)
    t.eq(P.width, R.width, tag .. ": right_plan の幅 = right_draw の幅")
    local fd = graph.visible(s, view)
    local Q = graph._down_plan(view, fd, cfg, 59)
    local D = graph._down_draw(s, view, Q)
    t.eq(Q.width, D.width, tag .. ": down_plan の幅 = down_draw の幅")
  end
  for i = 1, 100 do both(random_state(14), graph._config(), "乱数 " .. i) end
  both(mix(), graph._config(), "門 retry")
  config.setup({ box_w = 10 })
  both(mix(), graph._config(), "門 retry・box_w 10")
  for i = 1, 20 do both(random_state(10), graph._config(), "box_w 10・乱数 " .. i) end
  config.setup({})
end)

-- ---------------------------------------------------------------- 13. 描くのは 1 つ
t.run("13. 描くのは 1 つ", function()
  local orig = graph.box_spec
  local calls = 0
  graph.box_spec = function(...) calls = calls + 1 return orig(...) end
  local ok, err = pcall(function()
    calls = 0
    local L = lay(fan(6), { width = 20, direction = "auto" })
    t.eq(L.mode, "tree", "auto で一覧に落ちた")
    t.eq(calls, 0, "一覧に落ちたとき box_spec は 0 回")
    calls = 0
    L = lay(fan(6), { width = 20, direction = "down" })
    t.eq(calls, 0, "down で一覧に落ちたとき box_spec は 0 回")
    calls = 0
    L = lay(fan(6), { width = 59, direction = "auto" })
    t.eq(L.dir, "down", "縦が選ばれた")
    t.ok(calls <= 2 * count_keys(L.nodes), ("縦のとき box_spec は箱 1 つにつき 2 回以下（%d 回 / 箱 %d）"):format(calls, count_keys(L.nodes)))
  end)
  graph.box_spec = orig
  t.ok(ok, tostring(err))
end)

-- ---------------------------------------------------------------- 14. 性質の検査（probe-vertical/check.lua）
t.run("14. 性質", function()
  math.randomseed(1128)
  local bad = 0
  local function chk(c, msg) if not c then bad = bad + 1 if bad <= 10 then t.ok(false, msg) end end end
  local nbox = 0
  for trial = 1, 100 do
    local s = random_state(14)
    for _, w in ipairs({ 39, 59, 79 }) do
      local L = lay(s, { width = w, direction = "down" })
      if L.mode == "box" then
        nbox = nbox + 1
        local tag = ("t%d w%d"):format(trial, w)
        chk(L.dir == "down" and L.width <= w, tag .. ": 幅に収まる")
        local list = {}
        for _, nd in pairs(L.nodes) do list[#list + 1] = nd end
        for i = 1, #list do
          for j = i + 1, #list do
            local a, b = list[i], list[j]
            chk(a.x + a.w <= b.x or b.x + b.w <= a.x or a.y + a.h <= b.y or b.y + b.h <= a.y,
              tag .. ": 箱が重なる " .. a.id .. " / " .. b.id)
          end
        end
        for _, nd in pairs(L.nodes) do
          local top, bot = L.lines[nd.y + 1], L.lines[nd.y + nd.h]
          chk(at(top, nd.x) == "┌" and at(top, nd.x + nd.w - 1) == "┐", tag .. ": 上の角 " .. nd.id)
          chk(at(bot, nd.x) == "└" and at(bot, nd.x + nd.w - 1) == "┘", tag .. ": 下の角 " .. nd.id)
          if nd.id ~= "START" and nd.kind ~= "group" then
            chk(at(L.lines[nd.y], cx_of(nd)) == "▼", tag .. ": 1 行上に ▼ " .. nd.id)
          end
        end
        local maxw = 0
        for i = 4, #L.lines do maxw = math.max(maxw, dw(L.lines[i])) end
        chk(maxw == L.width, tag .. ": 描いた幅 = width")
      end
    end
  end
  t.ok(bad == 0, ("性質の検査で崩れ %d 件"):format(bad))
  t.ok(nbox >= 200, "縦で描けた図が 200 以上（" .. nbox .. "）")
end)

-- ---------------------------------------------------------------- 15. box_w = 23 で 3 列、node_at
t.run("15. 3 列と node_at", function()
  config.setup({ box_w = 23 })
  local L = lay(fan(3), { width = 79 })
  t.eq(L.dir, "down", "box_w 23・幅 79 は縦")
  t.ok(L.nodes.a1.y == L.nodes.a2.y and L.nodes.a2.y == L.nodes.a3.y, "3 列で 1 行")
  t.ok(L.width <= 79, "幅 79 に入る")
  config.setup({})
  local L2 = lay(fan(3), { width = 59 })
  local buf = vim.api.nvim_create_buf(false, true)
  local cache = renderer.new_cache()
  renderer.render(buf, L2, cache)
  local row = L2.nodes.a1.y + 2 -- 1 始まりの行（箱の 2 行目）
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
  local b1 = vim.fn.byteidx(line, L2.nodes.a1.x + 3)
  local b2 = vim.fn.byteidx(line, L2.nodes.a2.x + 3)
  t.eq(renderer.node_at(cache, row, b1), "a1", "2 列の行の左の箱 → a1")
  t.eq(renderer.node_at(cache, row, b2), "a2", "2 列の行の右の箱 → a2")
end)

-- ---------------------------------------------------------------- order（n / p の順）
t.run("order", function()
  local L = lay(fan(6), { width = 59 })
  t.eq(L.order, { "START", "ROOT", "a1", "a2", "a3", "a4", "a5", "a6", "END" }, "order は親 → 子、行は左から右")
end)

t.done()
