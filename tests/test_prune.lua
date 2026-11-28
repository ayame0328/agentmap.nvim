-- ============================================================
--  test_prune.lua -- removing old runs (prune.lua, DESIGN-v0.2-controls §14.3 W4)
--    plan    : older than N days, kept = newest keep_runs per project / shown run / pause file / live run
--    run     : only <root>/projects/<slug>/runs/<sid>; outside root, odd shapes and symlinks are skipped
--    command : 0 runs (no question), confirm No, ! still asks, Yes removes
--    auto    : nothing when retention.days is nil; once a day via <root>/.last-prune
--  記録の保存先は一時フォルダ（tests/run.sh と minimal_init.lua の AGENTMAP_DIR）。本物の記録には触らない。
--  実行: nvim --headless --clean -u tests/minimal_init.lua -l tests/test_prune.lua
-- ============================================================
local t = require("t")
local config = require("agentmap.config")
config.setup({})
local prune = require("agentmap.prune")
local store = require("agentmap.store")
local ui = require("agentmap.ui")
local uv = vim.uv or vim.loop

local ROOT = config.root()
local REAL = vim.fn.expand("~/.local/share/nvim/agentflow")
-- 偽の root で走っていることを先に確かめる（違えば何もせず落ちる）
local root_real = uv.fs_realpath(ROOT) or ROOT
local tmp_base = uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h:h")) or "/tmp"
if root_real == (uv.fs_realpath(REAL) or REAL)
  or not (root_real:find("/tmp", 1, true) or root_real:find(tmp_base, 1, true) or root_real:find("agentmap", 1, true)) then
  io.stderr:write("refusing to run: root is not a temporary folder: " .. root_real .. "\n")
  os.exit(1)
end
t.ok(root_real ~= (uv.fs_realpath(REAL) or REAL), "root is not the real record store")

local DAY = 86400
local NOW = os.time()
local function sid(n) return ("c0ffee%02d-0000-4000-8000-0000000000%02d"):format(n % 100, n % 100) end

local function write(p, s)
  vim.fn.mkdir(vim.fn.fnamemodify(p, ":h"), "p")
  local f = assert(io.open(p, "wb"))
  f:write(s)
  f:close()
end
local function exists(p) return uv.fs_lstat(p) ~= nil end
local function age(p, sec) uv.fs_utime(p, NOW - sec, NOW - sec) end

--- 1 つの run を作る。opts.ended で SessionEnd を書く。opts.pause で止まれのファイル
local function mk_run(slug, n, age_s, opts)
  opts = opts or {}
  local dir = ROOT .. "/projects/" .. slug .. "/runs/" .. sid(n)
  local h = '{"hook_event_name":"UserPromptSubmit","session_id":"' .. sid(n) .. '"}\n'
  if opts.ended then h = h .. '{"hook_event_name":"SessionEnd","session_id":"' .. sid(n) .. '"}\n' end
  write(dir .. "/hooks.jsonl", h .. string.rep("x", opts.pad or 1000) .. "\n")
  write(dir .. "/state.json", "{}")
  if opts.pause then write(dir .. "/pause/" .. opts.pause, "{}") end
  age(dir .. "/hooks.jsonl", age_s)
  return dir
end

local function wipe() vim.fn.delete(ROOT .. "/projects", "rf") end
local function sids(plan)
  local out = {}
  for _, r in ipairs(plan.runs) do out[#out + 1] = r.sid end
  table.sort(out)
  return out
end

-- ------------------------------------------------------------ store.run_stat
t.run("run_stat", function()
  wipe()
  local d = mk_run("-p-stat", 1, 5 * DAY, { pad = 2000 })
  local st = store.run_stat(d)
  t.ok(st and st.bytes > 2000, "bytes counts files")
  t.ok(st and math.abs(st.mtime - (NOW - 5 * DAY)) < 2, "mtime is hooks.jsonl")
  t.eq(store.run_stat(d .. "/nope"), nil, "missing → nil")
  local outside = vim.fn.tempname() .. "-out"
  write(outside .. "/big", string.rep("y", 50000))
  uv.fs_symlink(outside, d .. "/ln")
  local st2 = store.run_stat(d)
  t.ok(st2.bytes < 50000 and st2.link, "symlink not followed")
  vim.fn.delete(outside, "rf")
end)

-- ------------------------------------------------------------ plan: 除外の 4 つ
t.run("plan: keep_runs per project", function()
  wipe()
  for i = 1, 22 do mk_run("-p-a", i, (40 + i) * DAY) end -- 1 が新しい
  for i = 1, 3 do mk_run("-p-b", 50 + i, (40 + i) * DAY) end
  local p = prune.plan({ days = 30, now = NOW })
  t.eq(sids(p), { sid(21), sid(22) }, "default keep_runs = 20; project b keeps all 3")
  local p2 = prune.plan({ days = 30, keep_runs = 1, now = NOW })
  t.eq(#p2.runs, 21 + 2, "keep_runs = 1")
  local p3 = prune.plan({ days = 45, keep_runs = 0, now = NOW })
  t.eq(#p3.runs, 17, "only older than days (a: 46..62 days; b: none)")
  t.ok(p.bytes > 0 and p.bytes == p.runs[1].bytes + p.runs[2].bytes, "bytes is the sum")
  t.ok(p.runs[1].slug == "-p-a" and p.runs[1].dir and p.runs[1].mtime, "entry shape")
end)

t.run("plan: no days", function()
  local p, err = prune.plan({})
  t.eq(p, nil, "retention.days nil and no days → nil")
  t.eq(err, "days", "err")
end)

t.run("plan: shown run is kept", function()
  wipe()
  local d1 = mk_run("-p-c", 1, 40 * DAY)
  mk_run("-p-c", 2, 41 * DAY)
  local saved = ui.run
  ui.run = { dir = d1, sid = sid(1), slug = "-p-c" }
  local p = prune.plan({ days = 30, keep_runs = 0, now = NOW })
  t.eq(sids(p), { sid(2) }, "shown run excluded")
  -- plan を作った後で図に出した run も、run() の直前の確かめで残る
  ui.run = nil
  local p2 = prune.plan({ days = 30, keep_runs = 0, now = NOW })
  t.eq(#p2.runs, 2, "both listed when nothing shown")
  ui.run = { dir = d1 }
  local r = prune.run(p2, { now = NOW })
  t.eq({ r.removed, r.skipped }, { 1, 1 }, "shown run skipped at run()")
  t.ok(exists(d1), "shown run still there")
  ui.run = saved
end)

t.run("plan: pause file keeps the run", function()
  wipe()
  mk_run("-p-d", 1, 40 * DAY, { pause = "ROOT.json" })
  mk_run("-p-d", 2, 40 * DAY, { pause = "ROOT.hit.json" })
  mk_run("-p-d", 3, 40 * DAY, { pause = "GATE" })
  local p = prune.plan({ days = 30, keep_runs = 0, now = NOW })
  t.eq(sids(p), { sid(2), sid(3) }, "only <target>.json holds the run")
end)

t.run("plan: live run (no SessionEnd, < 24h) is kept", function()
  wipe()
  mk_run("-p-e", 1, 2 * 3600)
  mk_run("-p-e", 2, 2 * 3600, { ended = true })
  mk_run("-p-e", 3, 25 * 3600)
  local p = prune.plan({ days = 0.05, keep_runs = 0, now = NOW })
  t.eq(sids(p), { sid(2), sid(3) }, "live run excluded, ended / older ones listed")
end)

-- ------------------------------------------------------------ run: root の外を消さない
t.run("run: removes only run folders, leaves project.json and root files", function()
  wipe()
  write(ROOT .. "/projects/-p-f/project.json", '{"cwd":"/x"}')
  write(ROOT .. "/review_log.jsonl", "{}\n")
  local d1 = mk_run("-p-f", 1, 40 * DAY)
  local d2 = mk_run("-p-f", 2, 10 * DAY)
  local p = prune.plan({ days = 30, keep_runs = 0, now = NOW })
  local r = prune.run(p, { now = NOW })
  t.eq({ r.removed, r.skipped, #r.errors }, { 1, 0, 0 }, "one removed")
  t.ok(not exists(d1), "old run gone")
  t.ok(exists(d2), "young run stays")
  t.ok(exists(ROOT .. "/projects/-p-f/project.json"), "project.json stays")
  t.ok(exists(ROOT .. "/projects/-p-f/runs"), "runs/ stays")
  t.ok(exists(ROOT .. "/review_log.jsonl"), "root file stays")
  t.ok(r.bytes > 0, "bytes reported")
end)

t.run("run: never deletes outside root", function()
  wipe()
  local outside = vim.fn.tempname() .. "-outside"
  -- 外のフォルダは「パスの検査のほかは全部通る」形にしておく（終わっていて古く、止まれも無い）
  local ENDED = '{"hook_event_name":"SessionEnd"}\n'
  write(outside .. "/keep.txt", "precious")
  write(outside .. "/hooks.jsonl", ENDED)
  write(outside .. "/runs/" .. sid(9) .. "/hooks.jsonl", ENDED)
  age(outside .. "/hooks.jsonl", 90 * DAY)
  age(outside .. "/runs/" .. sid(9) .. "/hooks.jsonl", 90 * DAY)
  local FUT = NOW + DAY -- plan の mtime を未来にして「plan の後で増えた」の確かめに頼らない
  local function intact()
    return exists(outside .. "/keep.txt") and exists(outside .. "/runs/" .. sid(9) .. "/hooks.jsonl")
  end
  -- (1) 偽の plan: root の外のパスをそのまま
  local r = prune.run({ runs = { { slug = "-x", sid = sid(9), dir = outside, bytes = 1, mtime = FUT } } }, { now = NOW })
  t.eq({ r.removed, r.skipped }, { 0, 1 }, "outside dir skipped")
  t.ok(intact(), "outside intact (1)")
  -- (2) .. で外へ出るパス
  mk_run("-p-g", 1, 40 * DAY)
  local rel = ROOT .. "/projects/-p-g/runs/../../../../" .. vim.fn.fnamemodify(outside, ":t")
  r = prune.run({ runs = {
    { slug = "-p-g", sid = sid(1), dir = rel, bytes = 1, mtime = FUT },
    { slug = "..", sid = "..", dir = outside, bytes = 1, mtime = FUT },
    { slug = "-p-g/../..", sid = sid(1), dir = outside, bytes = 1, mtime = FUT },
    { slug = "-p-g", sid = "", dir = ROOT .. "/projects/-p-g/runs", bytes = 1, mtime = FUT },
    { slug = "-p-g", sid = sid(1), dir = ROOT .. "/projects/-p-g", bytes = 1, mtime = FUT },
    { slug = "-p-g", sid = sid(1), dir = ROOT, bytes = 1, mtime = FUT },
  } }, { now = NOW })
  t.eq({ r.removed, r.skipped }, { 0, 6 }, "odd shapes skipped")
  t.ok(intact(), "outside intact (2)")
  t.ok(exists(ROOT .. "/projects/-p-g/runs/" .. sid(1) .. "/hooks.jsonl"), "root itself intact")
  -- (3) run のフォルダがリンク
  local link_run = ROOT .. "/projects/-p-g/runs/" .. sid(9)
  uv.fs_symlink(outside .. "/runs/" .. sid(9), link_run)
  r = prune.run({ runs = { { slug = "-p-g", sid = sid(9), dir = link_run, bytes = 1, mtime = FUT } } }, { now = NOW })
  t.eq({ r.removed, r.skipped }, { 0, 1 }, "symlinked run skipped")
  t.ok(intact() and exists(link_run), "link and its target intact")
  local p = prune.plan({ days = 30, keep_runs = 0, now = NOW })
  for _, e in ipairs(p.runs) do t.ok(e.sid ~= sid(9), "symlinked run not planned") end
  -- (4) プロジェクトのフォルダがリンク（projects/-evil -> outside）
  uv.fs_symlink(outside, ROOT .. "/projects/-evil")
  r = prune.run({ runs = { { slug = "-evil", sid = sid(9), dir = ROOT .. "/projects/-evil/runs/" .. sid(9), bytes = 1, mtime = FUT } } }, { now = NOW })
  t.eq({ r.removed, r.skipped }, { 0, 1 }, "run under symlinked project skipped")
  t.ok(intact(), "outside intact (4)")
  -- (5) run の中のリンク: リンクだけ消え、先は残る
  local d = mk_run("-p-h", 1, 40 * DAY)
  uv.fs_symlink(outside, d .. "/ln")
  uv.fs_symlink(outside .. "/keep.txt", d .. "/ln2")
  r = prune.run(prune.plan({ days = 30, keep_runs = 0, now = NOW, skip = { ROOT .. "/projects/-p-g/runs/" .. sid(1) } }), { now = NOW })
  t.eq({ r.removed, #r.errors }, { 1, 0 }, "run with links inside removed")
  t.ok(not exists(d), "run gone")
  t.ok(intact(), "link targets intact (5)")
  t.eq(io.open(outside .. "/keep.txt"):read("*a"), "precious", "content intact")
  vim.fn.delete(ROOT .. "/projects/-evil")
  vim.fn.delete(outside, "rf")
end)

t.run("run: a run that grew since the plan is skipped", function()
  wipe()
  local d = mk_run("-p-i", 1, 40 * DAY)
  local p = prune.plan({ days = 30, keep_runs = 0, now = NOW })
  age(d .. "/hooks.jsonl", 0)
  local r = prune.run(p, { now = NOW })
  t.eq({ r.removed, r.skipped }, { 0, 1 }, "skipped")
  t.ok(exists(d), "still there")
end)

-- ------------------------------------------------------------ agentmap の記録ではないフォルダ（初回レビューの指摘 5）
t.run("plan / run: folders without hooks.jsonl and events.jsonl are not records", function()
  wipe()
  local others = {}
  for i = 1, 3 do
    local d = ROOT .. "/projects/pB/runs/exp" .. i
    write(d .. "/events.out.tfevents.123", "tensorboard")
    uv.fs_utime(d, NOW - 90 * DAY, NOW - 90 * DAY)
    others[i] = d
  end
  local rec = mk_run("pB", 1, 90 * DAY, { ended = true })
  local p = prune.plan({ days = 30, keep_runs = 0, now = NOW })
  t.eq(sids(p), { sid(1) }, "only the agentmap run is planned")
  t.eq(p.not_records, 3, "the other folders are counted, not planned")
  -- keep_runs = 1 でも、記録でないフォルダは「新しい方から 1 件」に数えない
  local p1 = prune.plan({ days = 30, keep_runs = 1, now = NOW })
  t.eq(#p1.runs, 0, "keep_runs counts agentmap runs only")
  -- 手で作った計画に入っていても消さない
  local fake = { runs = {} }
  for i = 1, 3 do fake.runs[i] = { slug = "pB", sid = "exp" .. i, dir = others[i], bytes = 1, mtime = NOW + DAY } end
  local r = prune.run(fake, { now = NOW })
  t.eq({ r.removed, r.skipped }, { 0, 3 }, "run skips folders that are not records")
  for i = 1, 3 do t.ok(exists(others[i] .. "/events.out.tfevents.123"), "exp" .. i .. " intact") end
  r = prune.run(p, { now = NOW })
  t.eq(r.removed, 1, "the agentmap run is removed")
  t.ok(not exists(rec), "agentmap run gone")
end)

-- ------------------------------------------------------------ 確かめてから消すまでの差し替え（初回レビューの指摘 9）
t.run("run: a folder swapped for a link after the check is not followed", function()
  wipe()
  local outside = vim.fn.tempname() .. "-race"
  local ENDED = '{"hook_event_name":"SessionEnd"}\n'
  local function bait()
    write(outside .. "/" .. sid(1) .. "/hooks.jsonl", ENDED)
    write(outside .. "/" .. sid(1) .. "/keep.txt", "precious")
    write(outside .. "/sub/keep.txt", "precious")
  end
  local function intact()
    return exists(outside .. "/" .. sid(1) .. "/keep.txt") and exists(outside .. "/sub/keep.txt")
  end
  bait()
  -- (1) 消す直前に runs/ を外へのリンクに差し替える
  local d = mk_run("-p-race", 1, 40 * DAY, { ended = true })
  local runs = ROOT .. "/projects/-p-race/runs"
  local p = prune.plan({ days = 30, keep_runs = 0, now = NOW })
  t.eq(sids(p), { sid(1) }, "planned")
  prune._race_hook = function(stage)
    if stage == "remove" then
      vim.fn.rename(runs, runs .. ".moved")
      uv.fs_symlink(outside, runs)
    end
  end
  local r = prune.run(p, { now = NOW })
  prune._race_hook = nil
  t.eq({ r.removed, r.skipped }, { 0, 1 }, "swapped runs/ → skipped")
  t.ok(intact(), "outside intact (runs/ swapped)")
  vim.fn.delete(runs)
  vim.fn.rename(runs .. ".moved", runs)
  t.ok(exists(d .. "/hooks.jsonl"), "the real run is still there")
  -- (2) 消している途中で、中のフォルダを外へのリンクに差し替える
  write(d .. "/sub/a.txt", "x")
  local sub_real = uv.fs_realpath(d .. "/sub")
  p = prune.plan({ days = 30, keep_runs = 0, now = NOW })
  prune._race_hook = function(stage, path)
    -- macOS では一時フォルダがリンク越し（/var → /private/var）なので、実体のパスでも比べる
    if stage == "enter" and (path == d .. "/sub" or path == sub_real) then
      vim.fn.delete(path, "rf")
      uv.fs_symlink(outside .. "/sub", path)
    end
  end
  r = prune.run(p, { now = NOW })
  prune._race_hook = nil
  t.eq({ r.removed, #r.errors }, { 0, 1 }, "swapped sub folder → stops with an error")
  t.ok(intact(), "outside intact (sub folder swapped)")
  vim.fn.delete(outside, "rf")
end)

-- ------------------------------------------------------------ command
local notes = {}
local orig_notify, orig_confirm = vim.notify, vim.fn.confirm
vim.notify = function(m, l) notes[#notes + 1] = { m, l } end
local asked, answer = 0, 2
vim.fn.confirm = function() asked = asked + 1; return answer end

t.run("command: zero runs → no question", function()
  wipe()
  mk_run("-p-j", 1, 1 * DAY, { ended = true })
  asked, notes = 0, {}
  t.eq(prune.command({ args = "30", now = NOW }), nil, "returns nil")
  t.eq(asked, 0, "not asked")
  t.matches(notes[1] and notes[1][1], "no runs older than 30 days", "told")
end)

t.run("command: confirm No (and ! still asks)", function()
  wipe()
  local d = mk_run("-p-k", 1, 40 * DAY)
  local saved = config.get().retention.keep_runs
  config.get().retention.keep_runs = 0
  asked, answer, notes = 0, 2, {}
  t.eq(prune.command({ args = "30", bang = true, now = NOW }), nil, "nothing on No")
  t.eq(asked, 1, "asked once even with !")
  t.ok(exists(d), "still there")
  asked, answer = 0, 0 -- <Esc>
  prune.command({ days = 30, now = NOW })
  t.ok(exists(d) and asked == 1, "Esc keeps")
  asked, answer, notes = 0, 1, {}
  local r = prune.command({ args = "30", now = NOW })
  t.eq(asked, 1, "asked")
  t.ok(r and r.removed == 1 and not exists(d), "Yes removes")
  t.matches(notes[#notes][1], "removed 1 runs older than 30 days %(%d+%.%d MB%)", "result message")
  config.get().retention.keep_runs = saved
end)

t.run("command: bad or missing days", function()
  asked, notes = 0, {}
  t.eq(prune.command({ args = "abc" }), nil, "bad")
  t.eq(prune.command({}), nil, "missing")
  t.eq(asked, 0, "not asked")
  t.eq(#notes, 2, "two messages")
end)

-- ------------------------------------------------------------ auto
t.run("auto: nil days does nothing", function()
  wipe()
  local d = mk_run("-p-l", 1, 400 * DAY)
  config.setup({ retention = { keep_runs = 0 } })
  t.eq(prune.auto({ now = NOW }), nil, "nil")
  t.ok(exists(d) and not exists(ROOT .. "/.last-prune"), "untouched, no stamp")
end)

t.run("auto: once a day", function()
  wipe()
  config.setup({ retention = { days = 30, keep_runs = 0 } })
  local d1 = mk_run("-p-m", 1, 40 * DAY)
  local d2 = mk_run("-p-m", 2, 10 * DAY)
  notes, asked = {}, 0
  local r = prune.auto({ now = NOW })
  t.ok(r and r.removed == 1, "removed one")
  t.ok(not exists(d1) and exists(d2), "old gone, young stays")
  t.eq(asked, 0, "auto does not ask")
  t.eq(#notes, 1, "one notice")
  t.matches(notes[1][1], "^AgentMap: removed 1 runs older than 30 days %(", "notice text")
  t.eq(vim.trim(io.open(ROOT .. "/.last-prune"):read("*a")), os.date("%Y-%m-%d", NOW), "stamp")
  -- 同じ日の 2 回目は何もしない
  local d3 = mk_run("-p-m", 3, 50 * DAY)
  t.eq(prune.auto({ now = NOW }), nil, "second call same day")
  t.ok(exists(d3), "kept until tomorrow")
  t.eq(#notes, 1, "no second notice")
  -- 次の日は動く
  r = prune.auto({ now = NOW + DAY })
  t.ok(r and r.removed == 1 and not exists(d3), "next day removes")
  -- 消す物が無い日は知らせない（日付は書く）
  notes = {}
  t.eq(prune.auto({ now = NOW + 2 * DAY }), nil, "nothing to remove")
  t.eq(#notes, 0, "silent")
  t.eq(vim.trim(io.open(ROOT .. "/.last-prune"):read("*a")), os.date("%Y-%m-%d", NOW + 2 * DAY), "stamp updated")
  config.setup({})
end)

vim.notify, vim.fn.confirm = orig_notify, orig_confirm
t.done()
