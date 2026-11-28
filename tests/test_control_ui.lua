-- Controls from the map (DESIGN-v0.2-controls §6.4, §6.5, §3.3, §11.2 W3): `c` (box, gate, HUMAN CHECK,
-- UNKNOWN_PARENT), `C`, `c` in a side view, Enter / f / BS in the lists, reading the transcripts of ended boxes
-- one per call when a run is opened (events.scan_controls is replaced and counted), :AgentMapControls (3 forms),
-- :AgentMapWrap (the text and the register; no file written), and the bounce notices (once, folded "(+n more)",
-- nothing for what was there when the map opened, notify = false).
local t = require("t")
local ui = require("agentmap.ui")
ui.tick = function() end -- 毎秒の描き直しは止める（vim.wait の間に知らせを試験の外で走らせない）
local events = require("agentmap.events")
local config = require("agentmap.config")
local keymaps = require("agentmap.keymaps")
local i18n = require("agentmap.i18n")
local T = i18n.t
local cv = require("agentmap.views.controls")
local agentmap = require("agentmap")

local notes = {}
vim.notify = function(msg) notes[#notes + 1] = tostring(msg) end
local function noted(s)
  for _, m in ipairs(notes) do if m:find(s, 1, true) then return true end end
  return false
end
local function count_noted(s)
  local n = 0
  for _, m in ipairs(notes) do if m:find(s, 1, true) then n = n + 1 end end
  return n
end

-- transcript は読まない（差し替え）。呼ばれた回数を数え、1 回に 1 箱だけ「読んだ」にする
local scans = 0
events.scan_controls = function(run)
  scans = scans + 1
  local st = require("agentmap.state")
  for _, id in ipairs(run.state.order) do
    local a = run.state.agents[id]
    if st.ctl_needs_scan(a) then
      a.ctl_scanned = true
      break
    end
  end
  return st.controls_unscanned(run.state)
end
events.poll_steps = function() return false end
events.enrich = function() return false end

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/work", "p")
local function new_run(run_id)
  local s = dofile(vim.g.agentmap_test_dir .. "/fixtures/state_small.lua")
  for k, v in pairs(s._controls) do s[k] = v end
  s.cwd = tmp .. "/work"
  s.run_id = run_id or s.run_id
  s.checks = { ["check:q1"] = { id = "check:q1", owner_id = "a1", asker_id = "ROOT" } }
  local dir = vim.env.AGENTMAP_DIR .. "/projects/-tmp-ctl/runs/" .. s.run_id
  vim.fn.mkdir(dir, "p")
  return { dir = dir, sid = s.run_id, slug = "-tmp-ctl", state = s, off = { hooks = 0, events = 0 } }
end

local function kind_here() return vim.b[vim.api.nvim_get_current_buf()].agentmap_kind end
local function id_here() return vim.b[vim.api.nvim_get_current_buf()].agentmap_id end
local function lines_here() return vim.api.nvim_buf_get_lines(0, 0, -1, false) end
local function text_here() return table.concat(lines_here(), "\n") end
local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
end
local function row_with(pat)
  for i, l in ipairs(lines_here()) do if l:find(pat, 1, true) then return i end end
end

local run = new_run()
ui.open_map(run)
-- 開いたとき、終わった箱 2 つ（[2] REWORK・[3] DONE）を 1 回ずつ読む
t.run("scan on open", function()
  t.eq(require("agentmap.state").controls_unscanned(run.state), 2, "終わっていて読んでいない箱が 2 つ")
  vim.wait(2000, function() return require("agentmap.state").controls_unscanned(run.state) == 0 end, 20)
  vim.wait(300, function() return false end, 20)
  t.eq(scans, 2, "残りが 0 になるまで 1 回ずつ（2 回）")
end)

-- 1. 図の c（カーソルの箱）
t.run("c on the map", function()
  vim.api.nvim_set_current_win(ui.win)
  ui._place = "a1" -- 描き直しでカーソルを a1 の箱へ
  ui.refresh({ aux = false })
  t.eq(ui.current_id(), "a1", "カーソルは a1")
  press("c")
  t.eq(kind_here(), "controls", "c で制御の一覧")
  t.eq(id_here(), "a1", "a1 の一覧")
  t.matches(lines_here()[1], "^Controls of %[1%]", "見出し")
  t.ok(text_here():find("hook protect-folders", 1, true) ~= nil, "制御ごとの行")
  ui.close_aux()
end)

-- 2. 門・HUMAN CHECK・UNKNOWN_PARENT・START
t.run("c on gate / human check / unknown parent", function()
  t.ok(ui.controls("gate:a1"), "門")
  t.eq({ kind_here(), id_here() }, { "controls", "a1" }, "門は元の Agent の一覧")
  ui.close_aux()
  t.ok(ui.controls("check:q1"), "HUMAN CHECK")
  t.eq({ kind_here(), id_here() }, { "controls", "a1" }, "HUMAN CHECK は箱が付いている Agent")
  ui.close_aux()
  notes = {}
  t.eq(ui.controls("UNKNOWN_PARENT"), false, "UNKNOWN_PARENT は開かない")
  t.ok(noted(T("ui.unknown_parent_info")), "その旨を知らせる")
  notes = {}
  t.eq(ui.controls("START"), false, "START は開かない")
  t.ok(noted(T("ui.pseudo_info")), "疑似の箱")
  notes = {}
  t.eq(ui.controls(nil), false, "カーソルに何も無い")
  t.ok(noted(T("keymaps.no_agent_at_cursor")), "その旨を知らせる")
end)

-- 3. 図の C、run 全体の画面で Enter → 箱の一覧、BS → run 全体
t.run("C and the run view", function()
  vim.api.nvim_set_current_win(ui.win)
  press("C")
  t.eq(kind_here(), "controls_run", "C で run 全体")
  t.matches(lines_here()[1], "^Controls in this run", "見出し")
  local row = row_with("[1] ")
  t.ok(row ~= nil, "「跳ね返された箱」に [1]")
  vim.api.nvim_win_set_cursor(0, { row, 0 })
  press("<CR>")
  t.eq({ kind_here(), id_here() }, { "controls", "a1" }, "Enter でその箱の一覧")
  press("<BS>")
  t.eq(kind_here(), "controls_run", "BS で run 全体に戻る")
  ui.close_aux()
end)

-- 4. 一覧で Enter → 1 件、f で絞り込み、1 件の「箱」の行で Enter → 詳細、BS
t.run("Enter / f / BS in the box list", function()
  ui.controls("a1")
  local b = vim.api.nvim_get_current_buf()
  t.eq(cv.filters[b], "all", "絞り込みは all から")
  press("f")
  t.eq(cv.filters[b], "block", "f で bounced")
  t.ok(lines_here()[1]:find("filter: bounced", 1, true) ~= nil, "見出しに今の絞り込み")
  press("f")
  t.eq(cv.filters[b], "unknown", "f でもう 1 回 no verdict")
  press("f")
  t.eq(cv.filters[b], "own", "f でもう 1 回 本人の操作（関門・一時停止・修正指示）")
  t.ok(lines_here()[1]:find("filter: gates, pauses, instructions", 1, true) ~= nil, "見出しに本人の操作の絞り込み")
  t.ok(row_with("Events (newest first)") == nil, "本人の操作の絞り込みでは、自動の判定の出来事を出さない")
  press("f")
  t.eq(cv.filters[b], "all", "1 周して all")
  local row = row_with("✗ hook protect-folders")
  t.ok(row ~= nil, "出来事の行")
  vim.api.nvim_win_set_cursor(0, { row, 0 })
  press("<CR>")
  t.eq(kind_here(), "control", "Enter で 1 件")
  t.eq(id_here(), "a1", "1 件の画面の Agent は a1（t / d / c が向かう先）")
  t.ok(text_here():find("rm -rf ./build/cache", 1, true) ~= nil, "見たもの")
  t.ok(text_here():find("Effect", 1, true) ~= nil, "結果の行")
  local arow = row_with("Agent ")
  vim.api.nvim_win_set_cursor(0, { arow, 0 })
  press("<CR>")
  t.eq({ kind_here(), id_here() }, { "detail", "a1" }, "「箱」の行で Enter → 詳細")
  press("<BS>")
  t.eq(kind_here(), "control", "BS で 1 件に戻る")
  press("<BS>")
  t.eq(kind_here(), "controls", "BS で一覧に戻る")
  t.eq(cv.filters[vim.api.nvim_get_current_buf()], "all", "絞り込みは覚えている")
  press("q")
  t.ok(ui.aux_win == nil, "q で閉じる")
end)

-- 5. 詳細の画面の c
t.run("c in a side view", function()
  ui.open_detail("a2")
  t.eq(kind_here(), "detail", "詳細")
  press("c")
  t.eq({ kind_here(), id_here() }, { "controls", "a2" }, "詳細の c でその箱の一覧")
  press("<BS>")
  t.eq({ kind_here(), id_here() }, { "detail", "a2" }, "BS で詳細へ")
  ui.close_aux()
end)

-- 6. ? の一覧に 2 行、AUX_KEYS に c
t.run("help lines", function()
  local help = table.concat(keymaps.help_lines(), "\n")
  t.ok(help:find("c        " .. T("keymaps.help_controls"), 1, true) ~= nil, "c の行")
  t.ok(help:find("C        " .. T("keymaps.help_controls_run"), 1, true) ~= nil, "C の行")
  local aux = false
  for _, k in ipairs(keymaps.AUX_KEYS) do if k[1] == "c" then aux = true end end
  t.ok(aux, "補助画面のキーに c")
end)

-- 7. :AgentMapControls の 3 通り
t.run(":AgentMapControls", function()
  vim.api.nvim_set_current_win(ui.win)
  ui._place = "a2"
  ui.refresh({ aux = false })
  t.eq(ui.current_id(), "a2", "カーソルは a2")
  vim.cmd("AgentMapControls")
  t.eq({ kind_here(), id_here() }, { "controls", "a2" }, "引数なし = カーソルの箱")
  ui.close_aux()
  vim.cmd("AgentMapControls 1")
  t.eq({ kind_here(), id_here() }, { "controls", "a1" }, "番号")
  ui.close_aux()
  vim.cmd("AgentMapControls run")
  t.eq(kind_here(), "controls_run", "run = 全体")
  ui.close_aux()
  notes = {}
  vim.cmd("AgentMapControls 99")
  t.ok(noted(T("init.agent_not_found", { arg = "99" })), "無い番号は知らせる")
end)

-- 8. controls = false では開かない
t.run("controls off", function()
  config.setup({ controls = false })
  notes = {}
  t.eq(ui.controls("a1"), false, "開かない")
  t.eq(ui.controls_run(), false, "run 全体も開かない")
  t.ok(noted(T("ui.controls_off")), "切ってあると知らせる")
  config.setup({})
end)

-- 9. 終わった run を後から開いたときの読み込み：transcript = false なら呼ばない、c / C で残りを読む
t.run("scan: transcript off, and c / C", function()
  config.setup({ controls = { transcript = false } })
  scans = 0
  local r2 = new_run("c0ffee01-0000-4000-8000-0000000000aa")
  ui.open_map(r2)
  vim.wait(500, function() return false end, 20)
  t.eq(scans, 0, "transcript = false なら scan_controls を呼ばない")
  ui.controls("a1")
  vim.wait(300, function() return false end, 20)
  t.eq(scans, 0, "c でも呼ばない")
  ui.close_aux()
  config.setup({})
  ui.controls_run()
  vim.wait(2000, function() return require("agentmap.state").controls_unscanned(r2.state) == 0 end, 20)
  vim.wait(300, function() return false end, 20)
  t.eq(scans, 2, "C で残りの 2 箱を 1 回ずつ")
  ui.close_aux()
end)

-- 10. :AgentMapWrap
t.run(":AgentMapWrap", function()
  local hooks = require("agentmap.hooks")
  local settings = vim.env.CLAUDE_CONFIG_DIR .. "/settings.json"
  local before = vim.fn.filereadable(settings) == 1 and table.concat(vim.fn.readfile(settings), "\n") or nil
  t.eq({ agentmap._wrap_split("protect-folders python3 /x/protect.py") }, { "protect-folders", "python3 /x/protect.py" },
    "最初の語が名前")
  t.eq({ agentmap._wrap_split("python3 /x/protect.py") }, { nil, "python3 /x/protect.py" },
    "最初の語が PATH のプログラムなら command")
  t.eq({ agentmap._wrap_split("/x/protect.py") }, { nil, "/x/protect.py" }, "1 語なら command")
  notes = {}
  vim.cmd("AgentMapWrap protect-folders python3 /x/protect-folders.py")
  local want = hooks.wrap_command("python3 /x/protect-folders.py", { name = "protect-folders" })
  t.ok(want ~= nil, "wrap_command が command を作る")
  t.eq(#notes, 1, "1 回だけ知らせる")
  local msg = notes[1] or ""
  t.ok(msg:find(want, 1, true) ~= nil, "包んだ command を出す")
  t.ok(msg:find('"protect-folders"', 1, true) ~= nil, "名前")
  t.ok(msg:find('{"command":', 1, true) ~= nil or msg:find('"type":"command"', 1, true) ~= nil, "hook 1 件の JSON")
  local entry = msg:match("\n({.-})\n")
  t.ok(entry ~= nil and vim.json.decode(entry).command == want, "JSON の command は包んだ command（読み直せる）")
  t.ok(not msg:find("\\/", 1, true), "JSON の / をエスケープしない")
  local reg_ok = vim.fn.getreg("+") == want
  t.ok(reg_ok or vim.fn.getreg('"') == want, "+ レジスタ（使えなければ無名レジスタ）に入る")
  t.ok(msg:find(reg_ok and T("ui.wrap_copied") or T("init.wrap_unnamed"), 1, true) ~= nil, "どこに入れたかを言う")
  local after = vim.fn.filereadable(settings) == 1 and table.concat(vim.fn.readfile(settings), "\n") or nil
  t.eq(after, before, "settings.json は書かない")
  notes = {}
  agentmap.wrap("")
  t.ok(noted(T("init.wrap_usage")), "command が無ければ使い方")
  local orig = hooks.wrap_command
  hooks.wrap_command = function() return nil, "python" end
  notes = {}
  t.eq(agentmap.wrap("x /bin/true"), nil, "Python が無い")
  t.ok(noted(T("init.wrap_no_python")), "Python が無いと言う")
  hooks.wrap_command = orig
end)

-- 11. 跳ね返しの知らせ
t.run("bounce notices", function()
  local r3 = new_run("c0ffee01-0000-4000-8000-0000000000bb")
  local s = r3.state
  ui.open_map(r3)
  local clock = 1790600000
  ui.clock = function() return clock end
  local saved_wait = ui._ctl_reason_wait
  ui._ctl_reason_wait = 0 -- 数だけを増やす試験なので、理由の行を待たせない（待つ動きは最後に確かめる）
  local key = "a1\0protect-folders\0c0ffee02-0000-4000-8000-000000000002"
  local function bump(n)
    s.control_counts[key].b = s.control_counts[key].b + n
    s.control_counts[key].n = s.control_counts[key].n + n
    s.ctl_rev = s.ctl_rev + 1
  end
  local bounced = T("ui.controls_bounced", { label = ui._steer_label("a1"), who = "protect-folders", reason = "" })
  bounced = bounced:sub(1, #bounced - 2) -- 「: 」の手前まで
  notes = {}
  t.eq(ui.notify_controls(), 0, "最初の 1 回は数を覚えるだけ")
  t.eq(ui.notify_controls(), 0, "開いた時点の分（✗3）は知らせない")
  t.eq(#notes, 0, "何も出ない")
  bump(1)
  t.eq(ui.notify_controls(), 1, "✗ が 1 増えた → 1 回")
  t.ok(noted(bounced), "誰が誰に跳ね返されたか")
  t.ok(noted("protect-folders: rm -rf ./build/cache"), "理由の先頭")
  t.ok(not noted("(+"), "まとめは無い")
  notes = {}
  clock = clock + 1
  bump(2)
  t.eq(ui.notify_controls(), 0, "5 秒以内は出さない")
  clock = clock + 2
  bump(2)
  t.eq(ui.notify_controls(), 0, "まだ 5 秒以内")
  t.eq(#notes, 0, "何も出ていない")
  clock = clock + 3
  t.eq(ui.notify_controls(), 1, "5 秒たったら 1 回")
  t.eq(count_noted(T("ui.controls_more", { n = 3 })), 1, "その間の 4 件は 1 件を名指しし、残り (+3 more) にまとめる")
  notes = {}
  t.eq(ui.notify_controls(), 0, "増えていなければ出さない")
  -- 自分で決めた関門の Fix（agentmap 自身）は知らせない
  s.steers["a1-fix"] = { id = "a1-fix", agent_id = "a1", text = "直して", status = "DELIVERED", kind = "steer",
    delivered_at = "2026-09-28T04:40:00.000Z", prompt_id = "c0ffee02-0000-4000-8000-000000000002" }
  s.steer_order[#s.steer_order + 1] = "a1-fix"
  s.ctl_rev = s.ctl_rev + 1
  clock = clock + 10
  t.eq(ui.notify_controls(), 0, "agentmap 自身の Fix は知らせない")
  -- notify = false
  config.setup({ controls = { notify = false } })
  clock = clock + 10
  bump(1)
  t.eq(ui.notify_controls(), 0, "notify = false なら出さない")
  t.eq(#notes, 0, "何も出ていない")
  -- "all" は判定なし（?）も
  config.setup({ controls = { notify = "all" } })
  clock = clock + 10
  s.control_counts[key].t = s.control_counts[key].t + 1
  s.control_counts[key].n = s.control_counts[key].n + 1
  s.ctl_rev = s.ctl_rev + 1
  t.eq(ui.notify_controls(), 1, "all：判定なしも知らせる")
  t.ok(noted(T("ui.controls_unchecked", { label = ui._steer_label("a1"), who = "protect-folders", reason = "" }):sub(1, 20)),
    "判定なしの文")
  config.setup({})
  clock = clock + 10
  s.control_counts[key].t = s.control_counts[key].t + 1
  s.ctl_rev = s.ctl_rev + 1
  notes = {}
  t.eq(ui.notify_controls(), 0, "bounce（既定）では判定なしは知らせない")
  -- 数（.cnt）が理由の行より先に届いたとき：1 回だけ待ち、次の呼び出しで知らせる
  ui._ctl_reason_wait = 600
  clock = clock + 10
  notes = {}
  bump(1)
  t.eq(ui.notify_controls(), 0, "理由の行がまだ → 待つ")
  t.eq(#notes, 0, "待っている間は何も出ない")
  t.eq(ui.notify_controls(), 1, "待った後は（行が来なくても）1 回知らせる")
  t.ok(noted(bounced), "待った後の知らせの文")
  ui._ctl_reason_wait = saved_wait
end)

-- 12. prune / theme が無いときは何も足さない
t.run("optional modules", function()
  local has_prune = #vim.api.nvim_get_runtime_file("lua/agentmap/prune.lua", false) > 0
  local has_theme = #vim.api.nvim_get_runtime_file("lua/agentmap/theme.lua", false) > 0
  t.eq(vim.fn.exists(":AgentMapPrune") == 2, has_prune, ":AgentMapPrune は prune.lua があるときだけ")
  t.eq(vim.fn.exists(":AgentMapColors") == 2, has_theme, ":AgentMapColors は theme.lua があるときだけ")
  t.eq(vim.fn.exists(":AgentMapControls"), 2, ":AgentMapControls")
  t.eq(vim.fn.exists(":AgentMapWrap"), 2, ":AgentMapWrap")
end)

ui.close()
t.done()
