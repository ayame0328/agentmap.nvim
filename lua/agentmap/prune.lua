-- ============================================================
--  agentmap/prune.lua -- remove old run folders (DESIGN-v0.2-controls §14.3 W4)
--
--  prune.plan(opts)    -> { runs = { {slug, sid, dir, bytes, mtime} }, bytes, days, keep_runs, not_records } | nil, err
--  prune.run(plan)     -> { removed, bytes, skipped, errors }
--  prune.command(opts) -> :AgentMapPrune [days] (always asks once with vim.fn.confirm, even with !)
--  prune.auto(opts)    -> once a day, only when retention.days is a number (default nil: nothing)
--
--  消してよいのは <root>/projects/<slug>/runs/<sid> の形のフォルダだけ。root の外・形の違うパス・
--  シンボリックリンク（またはリンクを通った先）は消さずに skipped に数える。project.json と
--  <root> 直下のファイルには触らない（例外は auto() の日付の印 <root>/.last-prune だけ）。
--
--  「今図に出している run」は package.loaded["agentmap.ui"] の ui.run.dir を見るだけで、
--  ui を require しない（ui・init はこのファイルを知らなくてよく、依存の輪ができない）。
-- ============================================================
local config = require("agentmap.config")
local store = require("agentmap.store")
local util = require("agentmap.util")

local M = {}
local uv = vim.uv or vim.loop
local DAY = 86400

M.clock = os.time -- 「今」（秒）。試験で差し替える
M.LIVE_S = DAY -- SessionEnd が無い run を守る時間

-- ------------------------------------------------------------ 文言（英日。lang/* は他の作業者の持ち物なのでここに持つ）
local MSG = {
  en = {
    need_days = "AgentMap: give the age in days (:AgentMapPrune 30) or set retention.days",
    bad_days = "AgentMap: days must be a positive number: %{v}",
    none = "AgentMap: no runs older than %{days} days to remove (keeping the newest %{keep} per project)",
    ask = "AgentMap: remove %{n} runs older than %{days} days (%{mb} MB)?\nThe newest %{keep} runs of each project, the shown run, paused runs and live runs are kept.",
    yes_no = "&Yes\n&No",
    cancelled = "AgentMap: nothing removed",
    removed = "AgentMap: removed %{n} runs older than %{days} days (%{mb} MB)",
    skipped = " (%{k} skipped)",
  },
  ja = {
    need_days = "AgentMap: 日数を渡すか（:AgentMapPrune 30）、retention.days を設定してください",
    bad_days = "AgentMap: 日数は正の数で指定してください: %{v}",
    none = "AgentMap: %{days} 日より古い run はありません（プロジェクトごとに新しい %{keep} 件は残します）",
    ask = "AgentMap: %{days} 日より古い run を %{n} 件（%{mb} MB）消しますか？\nプロジェクトごとの新しい %{keep} 件・表示中の run・一時停止中の run・動いている run は残します。",
    yes_no = "&Yes\n&No",
    cancelled = "AgentMap: 何も消していません",
    removed = "AgentMap: %{days} 日より古い run を %{n} 件消しました（%{mb} MB）",
    skipped = "（%{k} 件は消さずに残しました）",
  },
}

local function msg(key, vars)
  local lang = (package.loaded["agentmap.i18n"] or {}).lang
  local s = (MSG[lang] or MSG.en)[key] or MSG.en[key] or key
  return (s:gsub("%%{([%w_]+)}", function(k)
    local v = vars and vars[k]
    if v == nil then return nil end
    return tostring(v)
  end))
end

local function mb(bytes)
  return string.format("%.1f", (bytes or 0) / 1048576)
end

local function fmt_days(d)
  if d == math.floor(d) then return tostring(math.floor(d)) end
  return tostring(d)
end

local function notify(text, level)
  vim.notify(text, level or vim.log.levels.INFO)
end

-- ------------------------------------------------------------ 安全の確かめ
--- 1 つのパスの部品として使ってよい名前か（"/"・"\"・NUL を含まない、"."・".." でない）
local function component_ok(s)
  return type(s) == "string" and s ~= "" and s ~= "." and s ~= ".."
    and not s:find("[/\\%z]")
end

--- 実在する root の正規化した絶対パス（無い・"/" のときは nil）
local function root_real()
  local r = uv.fs_realpath(config.root())
  if not r or r == "/" or r == "" then return nil end
  return r
end

--- 消してよい run なら、その正規化したパスを返す。だめなら nil, 理由
---@param e table { slug, sid, dir }
---@param rr string root_real()
local function safe_target(e, rr)
  if type(e) ~= "table" or not component_ok(e.slug) or not component_ok(e.sid) or type(e.dir) ~= "string" then
    return nil, "shape"
  end
  local expected = rr .. "/projects/" .. e.slug .. "/runs/" .. e.sid
  -- 渡されたパスそのものがリンクなら消さない
  local lst = uv.fs_lstat(e.dir)
  if not lst then return nil, "missing" end
  if lst.type ~= "directory" then return nil, lst.type == "link" and "link" or "shape" end
  -- 正規化した先が <root>/projects/<slug>/runs/<sid> と一字一句同じか（途中にリンクがあれば違う先になる）
  local real = uv.fs_realpath(e.dir)
  if real ~= expected then return nil, "outside" end
  local lst2 = uv.fs_lstat(expected)
  if not lst2 or lst2.type ~= "directory" then return nil, "shape" end
  return expected
end

M._race_hook = nil -- 試験用: function(stage, path)。"remove"（消す直前）と "enter"（フォルダに入る直前）で呼ぶ

--- dir の下を消す。リンクは辿らずリンクそのものを消す（先は触らない）。
--- real は p の正規化したパスのはずの値。フォルダに入る前ごとに fs_realpath(p) と比べ、違えば
--- （確かめた後で途中がリンクに差し替えられ、root の外を指している）入らずに止める（初回レビューの指摘 9）
local function remove_tree(p, real, depth)
  if depth > 64 then return false, "too deep: " .. p end
  local st = uv.fs_lstat(p)
  if not st then return true end
  if st.type == "directory" then
    if M._race_hook then M._race_hook("enter", p) end
    if uv.fs_realpath(p) ~= real then return false, "changed during removal: " .. p end
    local h = uv.fs_scandir(p)
    if h then
      while true do
        local name = uv.fs_scandir_next(h)
        if not name then break end
        local ok, err = remove_tree(p .. "/" .. name, real .. "/" .. name, depth + 1)
        if not ok then return false, err end
      end
    end
    local ok, err = uv.fs_rmdir(p)
    if not ok then return false, err end
    return true
  end
  local ok, err = uv.fs_unlink(p)
  if not ok then return false, err end
  return true
end

--- agentmap の記録のフォルダか（hooks.jsonl も events.jsonl も無いフォルダは agentmap の run ではない。
--- runs/ の下に人が置いた別のフォルダを消さない。初回レビューの指摘 5）
local function is_record(st)
  return st ~= nil and (st.hooks_mtime ~= nil or st.events_mtime ~= nil)
end

-- ------------------------------------------------------------ 除外の判定
--- 今図に出している run の正規化したパス（ui が読み込まれていなければ無し）
local function shown_dirs(extra)
  local out = {}
  local ui = package.loaded["agentmap.ui"]
  local d = type(ui) == "table" and type(ui.run) == "table" and ui.run.dir or nil
  if type(d) == "string" then out[uv.fs_realpath(d) or d] = true end
  for _, x in ipairs(extra or {}) do
    if type(x) == "string" then out[uv.fs_realpath(x) or x] = true end
  end
  return out
end

--- <run>/pause/ に止まれのファイル（<target>.json。.hit.json・GATE は数えない）が残っているか
local function paused(dir)
  local h = uv.fs_scandir(dir .. "/pause")
  if not h then return false end
  while true do
    local name = uv.fs_scandir_next(h)
    if not name then return false end
    if name:match("^[%w_%-]+%.json$") then return true end
  end
end

--- SessionEnd（hooks.jsonl）か run_ended（events.jsonl）の記録があるか
local function ended(dir)
  local h = util.read_file(dir .. "/hooks.jsonl") or ""
  if h:find('"SessionEnd"', 1, true) then return true end
  local e = util.read_file(dir .. "/events.jsonl") or ""
  return e:find('"run_ended"', 1, true) ~= nil
end

--- その run を今消してはいけない理由（nil なら消してよい）
local function held(dir, mtime, now, shown)
  if shown[uv.fs_realpath(dir) or dir] then return "shown" end
  if paused(dir) then return "paused" end
  if now - mtime < M.LIVE_S and not ended(dir) then return "live" end
  return nil
end

local function resolve_days(v)
  if v == nil then
    local r = config.get().retention
    v = type(r) == "table" and r.days or nil
  end
  if type(v) == "string" then v = tonumber(vim.trim(v)) end
  if type(v) ~= "number" or v ~= v or v <= 0 or v == math.huge then return nil end
  return v
end

local function resolve_keep(v)
  if v == nil then
    local r = config.get().retention
    v = type(r) == "table" and r.keep_runs or nil
  end
  v = tonumber(v) or 20
  if v ~= v or v < 0 then v = 0 end
  return math.floor(v)
end

-- ------------------------------------------------------------ 公開
--- List the runs that may be removed. Nothing is deleted here.
--- Kept: the newest `keep_runs` runs of each project, the run shown in the map (and `opts.skip`),
--- runs with a pause file left in <run>/pause/, and runs without SessionEnd whose last record is
--- younger than 24 hours. Age is the newer mtime of hooks.jsonl / events.jsonl. Folders under runs/
--- that have neither file are not agentmap records: they are never listed and are counted in `not_records`.
---@param opts? { days?: number, keep_runs?: integer, now?: number, skip?: string[] }
---@return { runs: { slug: string, sid: string, dir: string, bytes: integer, mtime: number }[], bytes: integer, days: number, keep_runs: integer, not_records: integer }|nil plan
---@return string? err "days" when no age is given and retention.days is not set
function M.plan(opts)
  opts = opts or {}
  local days = resolve_days(opts.days)
  if not days then return nil, "days" end
  local keep = resolve_keep(opts.keep_runs)
  local now = opts.now or M.clock()
  local shown = shown_dirs(opts.skip)
  local out = { runs = {}, bytes = 0, days = days, keep_runs = keep, not_records = 0 }
  for _, p in ipairs(store.project_dirs()) do
    local list = {}
    for _, r in ipairs(store.runs(p.slug)) do
      local st = store.run_stat(r.dir)
      if st and not is_record(st) then
        out.not_records = out.not_records + 1 -- agentmap の記録ではない：候補にも keep_runs の数にも入れない
      elseif st then
        list[#list + 1] = { slug = p.slug, sid = r.sid, dir = r.dir, bytes = st.bytes, mtime = st.mtime }
      end
    end
    table.sort(list, function(a, b)
      if a.mtime ~= b.mtime then return a.mtime > b.mtime end
      return a.sid < b.sid
    end)
    for i, r in ipairs(list) do
      if i > keep and now - r.mtime > days * DAY and not held(r.dir, r.mtime, now, shown) then
        out.runs[#out.runs + 1] = r
        out.bytes = out.bytes + r.bytes
      end
    end
  end
  return out
end

--- Remove the run folders of a plan. Only real folders whose resolved path is exactly
--- <root>/projects/<slug>/runs/<sid> are removed; anything else (outside root, other shapes,
--- symbolic links, folders without hooks.jsonl / events.jsonl) is left alone and counted in `skipped`.
--- Each run is checked again just before removal (shown / paused / live / grown since the plan), the
--- path is checked once more right before removing, and every folder is re-resolved before entering it.
---@param plan table from plan()
---@param opts? { now?: number, skip?: string[] }
---@return { removed: integer, bytes: integer, skipped: integer, errors: string[] }
function M.run(plan, opts)
  opts = opts or {}
  local res = { removed = 0, bytes = 0, skipped = 0, errors = {} }
  if type(plan) ~= "table" or type(plan.runs) ~= "table" then return res end
  local rr = root_real()
  if not rr then
    res.skipped = #plan.runs
    return res
  end
  local now = opts.now or M.clock()
  local shown = shown_dirs(opts.skip)
  for _, e in ipairs(plan.runs) do
    local target = safe_target(e, rr)
    local st = target and store.run_stat(target)
    if not target or not st or not is_record(st)
      or (type(e.mtime) == "number" and st.mtime > e.mtime + 1)
      or held(target, st.mtime, now, shown) then
      res.skipped = res.skipped + 1
    else
      if M._race_hook then M._race_hook("remove", target) end
      -- 確かめてから消すまでの間に runs/ などがリンクに差し替えられていないか、消す直前にもう一度（指摘 9）
      local again = safe_target(e, rr)
      if again ~= target then
        res.skipped = res.skipped + 1
      else
        local ok, err = remove_tree(target, target, 0)
        if ok then
          res.removed = res.removed + 1
          res.bytes = res.bytes + (st.bytes or 0)
        else
          res.errors[#res.errors + 1] = tostring(err)
        end
      end
    end
  end
  return res
end

local function result_text(r, days)
  local s = msg("removed", { n = r.removed, days = fmt_days(days), mb = mb(r.bytes) })
  if r.skipped > 0 then s = s .. msg("skipped", { k = r.skipped }) end
  return s
end

--- :AgentMapPrune [days]. Shows the count and size and asks with vim.fn.confirm; removes only on Yes.
--- A bang (`!`) does not skip the question.
---@param opts? { days?: number, args?: string, bang?: boolean, keep_runs?: integer, now?: number }
---@return table|nil result of run(), or nil when nothing was removed
function M.command(opts)
  opts = opts or {}
  local days = opts.days
  if days == nil and type(opts.args) == "string" and vim.trim(opts.args) ~= "" then
    days = tonumber(vim.trim(opts.args))
    if not days or days <= 0 or days ~= days then
      notify(msg("bad_days", { v = opts.args }), vim.log.levels.ERROR)
      return nil
    end
  end
  local plan = M.plan({ days = days, keep_runs = opts.keep_runs, now = opts.now })
  if not plan then
    notify(msg("need_days"), vim.log.levels.WARN)
    return nil
  end
  if #plan.runs == 0 then
    notify(msg("none", { days = fmt_days(plan.days), keep = plan.keep_runs }))
    return nil
  end
  local q = msg("ask", { n = #plan.runs, days = fmt_days(plan.days), mb = mb(plan.bytes), keep = plan.keep_runs })
  local ok, choice = pcall(vim.fn.confirm, q, msg("yes_no"), 2, "Question")
  if not ok or choice ~= 1 then
    notify(msg("cancelled"))
    return nil
  end
  local r = M.run(plan, { now = opts.now })
  notify(result_text(r, plan.days), #r.errors > 0 and vim.log.levels.WARN or vim.log.levels.INFO)
  return r
end

--- Automatic removal, at most once a day. Does nothing unless retention.days is a number.
--- The day is remembered in <root>/.last-prune (written even when nothing was removed).
--- Notifies once when at least one run was removed.
---@param opts? { now?: number }
---@return table|nil result of run(), or nil when it did not run or removed nothing
function M.auto(opts)
  opts = opts or {}
  local r = config.get().retention
  local days = type(r) == "table" and r.days or nil
  if type(days) ~= "number" or days ~= days or days <= 0 then return nil end
  local root = config.root()
  local rst = uv.fs_stat(root)
  if not rst or rst.type ~= "directory" then return nil end
  local now = opts.now or M.clock()
  local today = os.date("%Y-%m-%d", now)
  local stamp = root .. "/.last-prune"
  if vim.trim(util.read_file(stamp) or "") == today then return nil end
  util.write_atomic(stamp, today .. "\n")
  local plan = M.plan({ days = days, now = now })
  if not plan or #plan.runs == 0 then return nil end
  local res = M.run(plan, { now = now })
  if res.removed > 0 then
    notify(result_text(res, days), #res.errors > 0 and vim.log.levels.WARN or vim.log.levels.INFO)
    return res
  end
  return nil
end

return M
