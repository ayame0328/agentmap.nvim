-- agentmap/views/controls.lua ... the controls views shown in the side window (DESIGN-v0.2-controls §6.3).
--   A "control" is one event where something let an agent's action (or its finishing) through, bounced it,
--   or held it: a check hook (wrapped by bin/agentmap-wrap, or seen in the transcript), a permission
--   denial, or AgentMap's own gate / pause / steer.
--   Only what a check hook or a permission decided is counted as ✓ ✗ ? …. AgentMap's own gates, pauses
--   and instructions are the user's own actions: class "own", listed in a group of their own with the
--   pause / steering mark, never counted on the box edge (2026-11-28, the user's decision).
--   Three views: the list of one box (c), the whole run (C) and one control (Enter on a list row).
--   lines_box / lines_run / lines_item are pure (state -> { lines, marks, links }); open_* write a buffer.
--   The counting itself is state.lua's (control_summary / control_totals / controls_of …). While those
--   functions are missing, every count is 0 (DESIGN-v0.2-controls §14.2).
--   Also the shared formatting used by views/detail.lua ("■ Controls") and export.lua ("## Controls").
local graph = require("agentmap.graph")
local renderer = require("agentmap.renderer")
local H = graph.util
local t = require("agentmap.i18n").t

local M = {}

--- Per buffer: row (1-based) → { kind = "control", id = control_id } | { kind = "agent", id = agent_id }.
M.links = {}
--- Per buffer: the list filter of the box view ("all" | "block" | "unknown" | "own").
M.filters = {}

M.FILTERS = { "all", "block", "unknown", "own" }

--- The filter after `f` in the cycle all → block (bounced) → unknown (no verdict) → own (the user's own
--- gates, pauses and instructions) → all.
function M.next_filter(f)
  for i, x in ipairs(M.FILTERS) do
    if x == f then return M.FILTERS[i % #M.FILTERS + 1] end
  end
  return "all"
end

-- ------------------------------------------------------------
-- state.lua の問い合わせ（W1b）。無い・失敗したら空
-- ------------------------------------------------------------
local function state_call(name, ...)
  local ok, st = pcall(require, "agentmap.state")
  if not ok or type(st) ~= "table" or type(st[name]) ~= "function" then return nil end
  local ok2, r = pcall(st[name], ...)
  if ok2 then return r end
  return nil
end

-- §2 の表（state.CONTROL_CLASS が無いときの予備）。agentmap 自身の制御はこの表を引かず "own"
local CLASS = {
  pass = "pass",
  block = "block", deny = "block",
  ask = "unknown", error = "unknown", aborted = "unknown", unknown = "unknown", cancelled = "unknown",
}

--- Mark class of control `c`: "pass" | "block" | "unknown" | "live", or "own" for AgentMap's own
--- gate / pause / instruction (the user's action; never ✓ ✗ ?).
function M.class_of(state, c, now)
  if type(c) ~= "table" then return "unknown" end
  if c.kind == "agentmap" then return "own" end
  local k = state_call("control_class", state, c, now or os.time())
  if type(k) == "string" then return k end
  if c.live and c.verdict == nil then
    local live = state_call("control_live", state, c, now or os.time())
    if live == nil then live = true end
    return live and "live" or "unknown"
  end
  local ok, st = pcall(require, "agentmap.state")
  local tbl = ok and type(st) == "table" and type(st.CONTROL_CLASS) == "table" and st.CONTROL_CLASS or CLASS
  return tbl[c.verdict] or CLASS[c.verdict] or "unknown"
end

--- Details of box `id`, newest first (state.controls_of), filtered: "all" | "block" | "unknown" | "own".
function M.controls_of(state, id, filter)
  local r = state_call("controls_of", state, id, { filter = filter or "all" })
  return type(r) == "table" and r or {}
end

--- One detail by id (state.control_by_id), or nil.
function M.by_id(state, cid)
  local r = state_call("control_by_id", state, cid)
  if type(r) == "table" then return r end
  local all = type(state) == "table" and state.controls
  return type(all) == "table" and all[cid] or nil
end

-- ------------------------------------------------------------
-- 文の部品
-- ------------------------------------------------------------
--- Duration text: "3 ms" under a second, else "21.4 s".
function M.fmt_ms(ms)
  ms = tonumber(ms)
  if not ms then return nil end
  if ms < 1000 then return ("%d ms"):format(math.floor(ms + 0.5)) end
  return ("%.1f s"):format(ms / 1000)
end

function M.mark(class)
  return graph.control_mark_chars()[class] or "?"
end

--- Mark and highlight of control `c` in a list: ✓ ✗ ? … in their colors for what a hook or a permission
--- decided; the pause / steering mark (orange / purple, never red or green) for the user's own.
function M.mark_of(state, c, now)
  local cls = M.class_of(state, c, now)
  if cls == "own" then return graph.own_mark(c) end
  return M.mark(cls), graph.CONTROL_HL[cls]
end

--- What the user did, for one of AgentMap's own controls: "gate: let through", "instruction delivered" …
function M.own_label(c)
  if type(c) ~= "table" then return "?" end
  local k = "controls.own_" .. tostring(c.name or "?") .. "_" .. tostring(c.verdict or "?")
  local v = t(k)
  if v ~= k then return v end
  return M.own_name(c.name)
end

--- Name of a kind of the user's own controls: "gate" / "pause" / "instruction".
function M.own_name(name)
  local k = "controls.own_name_" .. tostring(name or "?")
  local v = t(k)
  return v ~= k and v or tostring(name or "?")
end

--- "gate 1 · instruction 2" from own_rows ({ name, n }).
function M.own_list(rows)
  local parts = {}
  for _, r in ipairs(type(rows) == "table" and rows or {}) do
    if (tonumber(r.n) or 0) > 0 then parts[#parts + 1] = M.own_name(r.name) .. " " .. r.n end
  end
  return table.concat(parts, " · ")
end

local function by_text(by)
  local k = "controls.by_" .. tostring(by or "other")
  local v = t(k)
  if v == k then return t("controls.by_other") end
  return v
end

-- command の最後の語のファイル名（"/home/user/bin/fmt.sh --x" → "fmt.sh"）。読めなければ後ろ n 字
local function cmd_name(cmd, n)
  local c = vim.trim(H.oneline(cmd or ""))
  local base
  for w in c:gmatch("%S+") do
    local b = w:gsub("^['\"]", ""):gsub("['\"]$", ""):match("([^/\\]+)$")
    if b and not b:match("^%-") then base = base or (w:find("[/\\]") and b) end
  end
  base = base or c:match("^(%S+)")
  if not base or base == "" then return nil end
  if vim.fn.strchars(base) <= n then return base end
  return "…" .. vim.fn.strcharpart(base, vim.fn.strchars(base) - n + 1)
end

local function tail(s, n)
  s = H.oneline(s or "")
  if vim.fn.strchars(s) <= n then return s end
  return "…" .. vim.fn.strcharpart(s, vim.fn.strchars(s) - n + 1)
end

--- Short name of a control (or of a control_summary row): "hook protect-folders", "permission (auto mode)",
--- "gate (agentmap)", "hook …/fmt.sh (not wrapped)".
function M.label(x)
  if type(x) ~= "table" then return "?" end
  if x.kind == "permission" then return t("controls.kind_permission") .. " (" .. by_text(x.by) .. ")" end
  if x.kind == "agentmap" then
    if x.verdict then return M.own_label(x) end
    return M.own_name(x.name)
  end
  if x.wrapped == false then
    -- 包んでいない hook には名前が無い（transcript には command しか無い）。集計の行は name に command が入る
    -- command も合図の名前も無いときは「?」にしない（判定なしの印 ? と紛れるため）
    local who = cmd_name(x.cmd or x.name, 24) or x.hook_event or t("controls.cmd_unknown")
    return t("controls.kind_hook") .. " " .. who .. " (" .. t("controls.not_wrapped") .. ")"
  end
  return t("controls.kind_hook") .. " " .. tostring(x.name or "?")
end

--- Name used in the short lists ("protect-folders", "auto mode", "gate").
function M.short_name(x)
  if type(x) ~= "table" then return "?" end
  if x.kind == "permission" then return by_text(x.by) end
  if x.kind == "hook" and x.wrapped == false then
    return cmd_name(x.cmd or x.name, 20) or x.hook_event or t("controls.cmd_unknown")
  end
  return tostring(x.name or "?")
end

--- The reason text of `c` (one line). For a hook that timed out without a reason: "timed out after N s".
--- nil when there is none.
function M.reason_of(c)
  local r = type(c) == "table" and c.reason or nil
  if type(r) == "string" and r:match("%S") then return H.oneline(r) end
  if type(c) == "table" and c.verdict == "aborted" then
    local ms = tonumber(c.ms) or tonumber(c.timeout_ms)
    if ms then return t("controls.timeout_reason", { s = ("%.1f"):format(ms / 1000) }) end
  end
  return nil
end

--- "why:" text of `c` for lists: the reason, and for an unchecked hook that Claude Code went on without it.
function M.why_of(c)
  local r = M.reason_of(c)
  if r and c.kind == "hook" and c.verdict == "aborted" and not (type(c.reason) == "string" and c.reason:match("%S")) then
    r = r .. t("controls.went_on_without")
  end
  return r
end

local TOOL_EVENTS = { PreToolUse = true, PostToolUse = true, PostToolUseFailure = true, PermissionRequest = true, PermissionDenied = true }

--- What the control looked at, for list rows: tool (or event) and target.
function M.looked_at(c)
  return c.tool_name or c.hook_event or (c.kind == "agentmap" and "" or "?"), c.target
end

--- How the hook answered ("answered with JSON permissionDecision \"deny\""), or nil.
function M.via_text(c)
  if type(c) ~= "table" or not c.via then return nil end
  local k = "controls.via_" .. c.via
  local v = t(k, { n = c.via == "exit" and (c.exit or "?") or (c.signal or "?") })
  if v == k then return tostring(c.via) end
  return v
end

-- 修正指示の結果の文：届け方 → 鍵（end = 終わり際の block、tool = 道具の直前、relay = 親経由、terminal = 端末）
local STEER_EFFECT = {
  ["end"] = "controls.effect_steer_end", tool = "controls.effect_steer_tool",
  relay = "controls.effect_steer_relay", terminal = "controls.effect_steer_terminal",
}

--- i18n key of the "Effect" line (DESIGN-v0.2-controls §6.3), from kind, hook event and verdict
--- (for an instruction of the user's, from how it was delivered when the records tell).
function M.effect_key(state, c, now)
  local cls = M.class_of(state, c, now)
  if c.kind == "agentmap" then
    if c.verdict == "held" then return "controls.effect_waiting" end
    if c.verdict == "pass" then return "controls.effect_went_on" end
    if c.verdict == "fix" then
      -- 届け方（state.steer_delivery）ごとの文。分からなければ届け方に触れない文（レビューの指摘 10）
      local by = STEER_EFFECT[c.delivery or ""]
      return by or "controls.effect_steer"
    end
    if c.verdict == "not_held" then return "controls.effect_not_held" end
    return "controls.effect_other"
  end
  if c.kind == "permission" then
    if c.verdict == "deny" then return "controls.effect_not_run" end
    if c.verdict == "cancelled" then return "controls.effect_cancelled" end
    return "controls.effect_other"
  end
  if cls == "live" then return "controls.effect_running" end
  local ev = c.hook_event
  if c.verdict == "error" then return "controls.effect_unchecked_error" end
  if c.verdict == "aborted" then return "controls.effect_unchecked_timeout" end
  if c.verdict == "ask" then return "controls.effect_asked" end
  if c.verdict == "block" then
    if ev == "Stop" or ev == "SubagentStop" then return "controls.effect_kept_working" end
    if ev == "PostToolUse" or ev == "PostToolUseFailure" then return "controls.effect_told_after" end
    if ev == "UserPromptSubmit" then return "controls.effect_prompt_blocked" end
    if ev == nil or ev == "PreToolUse" or ev == "PermissionRequest" then return "controls.effect_not_run" end
    return "controls.effect_other"
  end
  if c.verdict == "pass" then return "controls.effect_let_through" end
  return "controls.effect_other"
end

local SOURCE_ORDER = { "wrap", "hook", "transcript", "state" }
local function source_text(c)
  local src = type(c.sources) == "table" and c.sources or {}
  if c.kind == "agentmap" and not next(src) then src = { state = true } end
  local parts = {}
  for _, k in ipairs(SOURCE_ORDER) do
    if src[k] then parts[#parts + 1] = t("controls.source_" .. k) end
  end
  if #parts == 0 and c.source then parts[1] = t("controls.source_" .. c.source) end
  return #parts > 0 and table.concat(parts, " + ") or nil
end

local function label_of(state, id)
  if id == nil or id == "ROOT" then return "ROOT" end
  local a = state.agents and state.agents[id]
  if not a then return "[?] " .. tostring(id) end
  return "[" .. (a.index or "?") .. "] \"" .. H.oneline(a.name or a.task or H.short_id(id)) .. "\""
end
M.agent_label = label_of

--- "✓ 12 passed · ✗ 3 bounced · ? 1 no verdict" (marks from controls.marks).
function M.summary_text(sum)
  local mk = graph.control_mark_chars()
  local s = t("detail.controls_summary", { pass = tonumber(sum.pass) or 0, block = tonumber(sum.block) or 0,
    unknown = tonumber(sum.unknown) or 0 })
  -- 文言の既定の字（✓ ✗ ?）を、設定の字に置き換える
  local function lit(x) return (x:gsub("%%", "%%%%")) end
  s = s:gsub("✓", lit(mk.pass)):gsub("✗", lit(mk.block))
  s = s:gsub("%? ", lit(mk.unknown) .. " ", 1)
  return s
end

local function count_col(mark, n, show)
  if not show then return string.rep(" ", H.dw(mark) + 1 + 2) end
  return mark .. " " .. ("%2s"):format(graph.control_count_text(n))
end

-- 「制御ごと」の 1 行（集計の行 r）。last は {mark, text} か nil
local function row_segs(r, last, with_last)
  local mk = graph.control_mark_chars()
  local full = r.kind == "hook" and r.wrapped ~= false
  local p, b, u = tonumber(r.pass) or 0, tonumber(r.block) or 0, tonumber(r.unknown) or 0
  local segs = { { "  " .. H.fit(M.label(r), 34) .. "  " } }
  segs[#segs + 1] = { count_col(mk.pass, p, full or p > 0), (p > 0) and graph.CONTROL_HL.pass or nil }
  segs[#segs + 1] = { "  " }
  segs[#segs + 1] = { count_col(mk.block, b, full or b > 0), (b > 0) and graph.CONTROL_HL.block or nil }
  segs[#segs + 1] = { "  " }
  segs[#segs + 1] = { count_col(mk.unknown, u, full or u > 0), (u > 0) and graph.CONTROL_HL.unknown or nil }
  local avg = r.kind == "hook" and M.fmt_ms(r.ms_avg) or nil
  local avg_text = avg and t("controls.avg", { ms = avg }) or ""
  if with_last and last then
    segs[#segs + 1] = { "   " .. H.fit(avg_text, 11) }
    segs[#segs + 1] = { " " .. t("controls.last", { mark = last[1], text = last[2] }), "AgentMapDim" }
  elseif avg then
    segs[#segs + 1] = { "   " .. avg_text }
  end
  -- 行末の空白は落とす（空の数の欄で終わるとき）
  while #segs > 0 and not (segs[#segs][1] or ""):match("%S") do table.remove(segs) end
  if #segs > 0 then segs[#segs][1] = segs[#segs][1]:gsub("%s+$", "") end
  return segs
end

-- 明細を「制御ごと」の行に結びつける鍵（集計の行と同じ分け方：検査の名前／権限の by／agentmap の name）
local function group_key(x)
  if x.kind == "permission" then return "permission\0" .. tostring(x.by or "other") end
  if x.kind == "agentmap" then return "agentmap\0" .. tostring(x.name or "?") end
  return "hook\0" .. tostring(x.wrapped ~= false) .. "\0" .. tostring(x.name or x.cmd or x.hook_event or "?")
end

local function clip(segs, width)
  local out, used = {}, 0
  for _, s in ipairs(segs) do
    local txt = s[1] or ""
    if used >= width then break end
    if used + H.dw(txt) > width then txt = H.truncate(txt, width - used) end
    out[#out + 1] = { txt, s[2] }
    used = used + H.dw(txt)
  end
  return out
end

-- 出来事の 1 行： "  05:14:02 ✗ permission (auto mode)   Bash  python3 -m http.server …"
local function event_segs(state, c, now)
  local cls = M.class_of(state, c, now)
  local tool, target = M.looked_at(c)
  local mark, mhl = M.mark_of(state, c, now)
  local segs = {
    { "  " .. H.fmt_clock(c.ts or c.started_at) .. " " },
    { mark, mhl },
    { " " .. H.fit(M.label(c), 28) .. " " .. H.fit(tool, 5) },
  }
  if cls == "own" then
    -- 本人の操作：見たものの代わりに、指示の本文（fix）・従わなかった訳（not_held）を薄く
    segs[#segs][1] = " " .. H.fit(M.label(c), 28)
    local r = (c.verdict == "fix" or c.verdict == "not_held") and M.reason_of(c) or nil
    if r then
      segs[#segs + 1] = { "  " .. r, "AgentMapDim" }
    else
      segs[#segs][1] = segs[#segs][1]:gsub("%s+$", "")
    end
  elseif target and target ~= "" then
    segs[#segs + 1] = { "  " .. H.oneline(target) }
  elseif cls ~= "pass" and M.reason_of(c) then
    segs[#segs + 1] = { "  " .. string.rep(" ", 20) .. M.reason_of(c), "AgentMapDim" }
  else
    segs[#segs][1] = segs[#segs][1]:gsub("%s+$", "")
  end
  return segs
end
M.event_segs = event_segs

local function title_segs(left, right, width)
  local pad = math.max(2, width - H.dw(left) - H.dw(right))
  return { { left, "AgentMapHeader" }, { string.rep(" ", pad) }, { right, "AgentMapDim" } }
end

local function footnotes(b, state)
  if (tonumber(state.controls_dropped) or 0) > 0 then
    b:add({ { "  " .. t("controls.dropped", { n = state.controls_dropped }), "AgentMapDim" } })
  end
  if state.controls_truncated then b:add({ { "  " .. t("controls.truncated"), "AgentMapDim" } }) end
  -- transcript を読まない設定では scan_controls が何もしないので、残りの数は減らない（出さない）
  local cc = H.config().controls
  local reads = not (type(cc) == "table" and (cc.enabled == false or cc.transcript == false))
  local un = reads and tonumber(state_call("controls_unscanned", state)) or 0
  if un > 0 then b:add({ { "  " .. t("controls.unscanned", { n = un }), "AgentMapWaiting" } }) end
end

-- ------------------------------------------------------------
-- 箱の一覧（c）
-- ------------------------------------------------------------
--- Lines of the controls list of box `id` (pure). opts = { filter = "all"|"block"|"unknown"|"own", width, now }.
--- links[row] = { kind = "control", id = control_id } on event rows.
--- What hooks and permissions decided ("By control", "Events") and the user's own gates, pauses and
--- instructions (a group of its own, after the events) are listed apart.
function M.lines_box(state, id, opts)
  opts = opts or {}
  local width = math.max(60, opts.width or 100)
  local filter = opts.filter or "all"
  local now = opts.now or os.time()
  local b = renderer.builder()
  local sum = graph.control_summary(state, id)
  local counts = graph.control_counts_of(state, id)
  local mk = graph.control_mark_chars()

  b:add(title_segs(t("controls.title_box", { label = label_of(state, id) }),
    t("controls.keys_box", { filter = t("controls.filter_" .. filter) }), width))
  local sline = M.summary_text(sum) .. " · " .. t("controls.running", { n = counts.live }):gsub("…", (mk.live:gsub("%%", "%%%%")), 1)
  b:add({ { sline } })
  footnotes(b, state)

  -- 制御ごと（最後の跳ね返し・判定なしの理由つき）。本人の操作は下の別の組
  local all, own = {}, {}
  for _, c in ipairs(M.controls_of(state, id, "all")) do
    if M.class_of(state, c, now) == "own" then own[#own + 1] = c else all[#all + 1] = c end
  end
  local last = {}
  for _, c in ipairs(all) do
    local cls = M.class_of(state, c, now)
    local k = group_key(c)
    if cls ~= "pass" and cls ~= "live" and not last[k] then
      last[k] = { M.mark(cls), H.truncate(M.reason_of(c) or t("detail.controls_no_reason"), 60) }
    end
  end
  b:add("")
  b:add({ { t("controls.by_control"), "AgentMapHeader" } })
  local rows = type(sum.rows) == "table" and sum.rows or {}
  if #rows == 0 then b:add({ { t("controls.none"), "AgentMapDim" } }) end
  for _, r in ipairs(rows) do
    b:add(clip(row_segs(r, last[group_key(r)], true), width))
  end

  -- 出来事（仕組みが自動で下した判定）
  if filter ~= "own" then
    b:add("")
    b:add({ { t("controls.events"), "AgentMapHeader" } })
    local list = filter == "all" and all or M.controls_of(state, id, filter)
    local listed_pass = 0
    for _, c in ipairs(list) do
      if M.class_of(state, c, now) == "pass" then listed_pass = listed_pass + 1 end
      b:add(clip(event_segs(state, c, now), width), { kind = "control", id = c.id })
    end
    if #list == 0 then b:add({ { t("controls.none"), "AgentMapDim" } }) end
    local hidden = (tonumber(sum.pass) or 0) - listed_pass
    if filter == "all" and hidden > 0 then
      b:add({ { "  " .. t("controls.passes_not_listed", { n = hidden }), "AgentMapDim" } })
    end
  end
  -- 本人の操作（関門・一時停止・修正指示）。✓ ✗ ? には数えない別の組
  if filter == "own" or (filter == "all" and #own > 0) then
    b:add("")
    b:add({ { t("controls.own_title"), "AgentMapHeader" } })
    for _, c in ipairs(own) do
      b:add(clip(event_segs(state, c, now), width), { kind = "control", id = c.id })
    end
    if #own == 0 then b:add({ { t("controls.none"), "AgentMapDim" } }) end
  end
  return b:result()
end

-- ------------------------------------------------------------
-- run 全体（C）
-- ------------------------------------------------------------
-- settings.json の hook の一覧の控え。C の画面は 1 秒ごとに描き直すので、読み直すのは画面を開いたとき
-- （foreign_reset）と、3 つの settings の更新日時・大きさが変わったときだけ（初回レビューの指摘 15）
local fh_cache = nil

--- Forget the cached hook list (called when the run screen C is opened).
function M.foreign_reset() fh_cache = nil end

local function fh_sig(hooks, cwd)
  local uv = vim.uv or vim.loop
  local okp, user = pcall(hooks.default_path)
  local base = (cwd or vim.fn.getcwd()):gsub("[/\\]+$", "")
  local parts = {}
  for _, p in ipairs({ okp and user or "", base .. "/.claude/settings.json", base .. "/.claude/settings.local.json" }) do
    local st = p ~= "" and uv.fs_stat(p) or nil
    parts[#parts + 1] = st and table.concat({ p, st.mtime.sec, st.mtime.nsec or 0, st.size, st.ino or 0 }, ":") or (p .. ":-")
  end
  return table.concat(parts, "|")
end

local function foreign_hooks(opts)
  if opts.foreign ~= nil then return opts.foreign end
  local ok, hooks = pcall(require, "agentmap.hooks")
  if not ok or type(hooks.foreign_hooks) ~= "function" then return {} end
  local sig = fh_sig(hooks, opts.cwd)
  if fh_cache and fh_cache.fn == hooks.foreign_hooks and fh_cache.sig == sig then return fh_cache.list end
  local ok2, r = pcall(hooks.foreign_hooks, opts.cwd and { cwd = opts.cwd } or nil)
  local list = ok2 and type(r) == "table" and r or {}
  fh_cache = { fn = hooks.foreign_hooks, sig = sig, list = list }
  return list
end
M.foreign_hooks = foreign_hooks

--- Lines of the controls of the whole run (pure apart from reading the hooks in settings.json, which
--- opts.foreign replaces). opts = { width, now, foreign = hooks.foreign_hooks() result, cwd }.
--- links[row] = { kind = "agent", id = agent_id } on the "Where agents were bounced" rows and on the rows of
--- the user's own gates, pauses and instructions.
function M.lines_run(state, opts)
  opts = opts or {}
  local width = math.max(60, opts.width or 100)
  local b = renderer.builder()
  local tot = graph.control_totals(state)
  local mk = graph.control_mark_chars()

  b:add(title_segs(t("controls.title_run"), t("controls.keys_run"), width))
  b:add({ { M.summary_text(tot) } })
  footnotes(b, state)

  b:add("")
  b:add({ { t("controls.where"), "AgentMapHeader" } })
  local boxes = {}
  for _, x in ipairs(type(tot.boxes) == "table" and tot.boxes or {}) do
    if (tonumber(x.block) or 0) + (tonumber(x.unknown) or 0) > 0 then boxes[#boxes + 1] = x end
  end
  table.sort(boxes, function(x, y)
    local nx, ny = (x.block or 0) + (x.unknown or 0), (y.block or 0) + (y.unknown or 0)
    if nx ~= ny then return nx > ny end
    return tostring(x.id) < tostring(y.id)
  end)
  if #boxes == 0 then b:add({ { t("controls.where_none"), "AgentMapDim" } }) end
  for _, x in ipairs(boxes) do
    local a = x.id ~= "ROOT" and state.agents and state.agents[x.id]
    local lab = x.id == "ROOT" and "ROOT" or ("[" .. ((a and a.index) or "?") .. "] " .. H.oneline(a and (a.name or a.task) or H.short_id(x.id)))
    local who = {}
    for _, r in ipairs(graph.control_summary(state, x.id).rows or {}) do
      if (tonumber(r.block) or 0) > 0 then who[#who + 1] = M.short_name(r) .. " " .. r.block end
    end
    local segs = { { "  " .. H.fit(lab, 24) .. " " } }
    segs[#segs + 1] = { count_col(mk.block, x.block or 0, (x.block or 0) > 0), (x.block or 0) > 0 and graph.CONTROL_HL.block or nil }
    segs[#segs + 1] = { "  " }
    segs[#segs + 1] = { count_col(mk.unknown, x.unknown or 0, (x.unknown or 0) > 0), (x.unknown or 0) > 0 and graph.CONTROL_HL.unknown or nil }
    segs[#segs + 1] = { "   " .. table.concat(who, " · "), "AgentMapDim" }
    b:add(clip(segs, width), { kind = "agent", id = x.id })
  end

  b:add("")
  b:add({ { t("controls.by_control"), "AgentMapHeader" } })
  local rows = type(tot.rows) == "table" and tot.rows or {}
  if #rows == 0 then b:add({ { t("controls.none"), "AgentMapDim" } }) end
  for _, r in ipairs(rows) do b:add(clip(row_segs(r, nil, false), width)) end

  -- 本人の操作（箱ごとの件数。✓ ✗ ? には数えない）。0 件なら節ごと出さない
  local own_boxes = type(tot.own_boxes) == "table" and tot.own_boxes or {}
  if #own_boxes > 0 then
    b:add("")
    b:add({ { t("controls.own_title"), "AgentMapHeader" } })
    for _, x in ipairs(own_boxes) do
      local a = x.id ~= "ROOT" and state.agents and state.agents[x.id]
      local lab = x.id == "ROOT" and "ROOT" or ("[" .. ((a and a.index) or "?") .. "] " .. H.oneline(a and (a.name or a.task) or H.short_id(x.id)))
      local list = M.own_list(graph.control_summary(state, x.id).own_rows)
      b:add(clip({ { "  " .. H.fit(lab, 24) .. " " }, { list, "AgentMapDim" } }, width), { kind = "agent", id = x.id })
    end
  end

  b:add("")
  b:add({ { t("controls.settings_hooks"), "AgentMapHeader" } })
  local fh = foreign_hooks(opts)
  if #fh == 0 then b:add({ { t("controls.settings_none"), "AgentMapDim" } }) end
  local any_plain = false
  for _, h in ipairs(fh) do
    local name = h.wrapped and (h.name or "?") or tail(h.command or h.real or ("(" .. tostring(h.type or "?") .. ")"), 22)
    if not h.wrapped then any_plain = true end
    local m = (h.matcher == nil or h.matcher == "") and "*" or tostring(h.matcher)
    b:add(clip({
      { "  " .. H.fit(tostring(h.event or "?"), 11) .. " " .. H.fit(m, 14) .. " " .. H.fit(name, 22) .. " " },
      { t(h.wrapped and "controls.wrapped" or "controls.not_wrapped"), h.wrapped and graph.CONTROL_HL.pass or "AgentMapDim" },
    }, width))
  end
  if any_plain then
    for _, l in ipairs(require("agentmap.views.detail").wrap(t("controls.not_wrapped_note"), width - 2)) do
      b:add({ { l, "AgentMapDim" } })
    end
  end
  return b:result()
end

-- ------------------------------------------------------------
-- 1 件
-- ------------------------------------------------------------
local LW = 12
local function kv(b, width, label, value, hl)
  local body = require("agentmap.views.detail").wrap(H.oneline(value), width - 2 - LW)
  for i, l in ipairs(body) do
    b:add({ { i == 1 and ("  " .. H.fit(label, LW)) or string.rep(" ", 2 + LW) }, { l, hl } })
  end
end

local function datetime(iso)
  local s = H.parse_iso(iso)
  if not s then return "-" end
  return os.date("%Y-%m-%d %H:%M:%S", s)
end

--- Lines of one control `c` (pure). opts = { width, now }.
function M.lines_item(state, c, opts)
  opts = opts or {}
  local width = math.max(60, opts.width or 100)
  local now = opts.now or os.time()
  local b = renderer.builder()
  if type(c) ~= "table" then
    b:add({ { t("controls.title_item"), "AgentMapHeader" } })
    b:add("")
    b:add({ { "  " .. t("controls.not_found"), "AgentMapDim" } })
    return b:result()
  end
  local cls = M.class_of(state, c, now)
  local mark, mhl = M.mark_of(state, c, now)
  local head = cls == "own" and M.own_label(c) or t("controls.class_" .. cls)
  b:add({ { t("controls.title_item"), "AgentMapHeader" }, { "  " },
    { mark .. " " .. head, mhl },
    { "   " .. t("controls.keys_item"), "AgentMapDim" } })
  b:add("")

  -- いつ
  local when
  if cls == "live" then
    when = t("controls.started_at", { time = datetime(c.started_at or c.ts) })
  else
    when = datetime(c.ts or c.started_at)
    local took = M.fmt_ms(c.ms)
    if took then when = when .. "   (" .. t("controls.took", { ms = took }) .. ")" end
  end
  kv(b, width, t("controls.item_when"), when)
  -- 箱
  local ag = label_of(state, c.agent_id)
  if c.hook_event then ag = ag .. "   " .. t("controls.at_event", { event = c.hook_event }) end
  b:add({ { "  " .. H.fit(t("controls.item_agent"), LW) }, { ag }, { "   " .. t("common.enter_for_detail"), "AgentMapDim" } },
    { kind = "agent", id = c.agent_id or "ROOT" })
  -- 制御
  local ctl
  if c.kind == "hook" then
    ctl = t("controls.kind_hook") .. (c.name and (" \"" .. c.name .. "\"") or "")
      .. " (" .. t(c.wrapped == false and "controls.not_wrapped" or "controls.wrapped") .. ")"
  elseif c.kind == "permission" then
    ctl = t("controls.kind_permission") .. " (" .. by_text(c.by) .. ")"
  else
    ctl = t("controls.kind_agentmap") .. " \"" .. tostring(c.name or "?") .. "\""
  end
  kv(b, width, t("controls.item_control"), ctl)
  if c.cmd and c.cmd ~= "" then kv(b, width, "", c.cmd, "AgentMapDim") end
  -- 見たもの
  if c.tool_name or c.target then
    kv(b, width, t("controls.item_looked"), (c.tool_name or t("controls.tool_unknown")) .. (c.target and ("   " .. c.target) or ""))
  elseif c.kind == "permission" or TOOL_EVENTS[c.hook_event or ""] then
    kv(b, width, t("controls.item_looked"), t("controls.tool_unknown"), "AgentMapDim")
  end
  -- 判定
  local verdict = tostring(c.verdict or "?")
  local how
  if c.kind == "permission" then
    how = by_text(c.by)
    if c.sub then
      local sk = "controls.sub_" .. tostring(c.sub)
      local sv = t(sk)
      how = how .. ", " .. (sv ~= sk and sv or tostring(c.sub))
    end
  else
    how = M.via_text(c)
  end
  kv(b, width, t("controls.item_verdict"), verdict .. (how and ("  — " .. how) or ""), graph.CONTROL_HL[cls])
  -- 理由
  local why = M.why_of(c)
  if why then
    kv(b, width, t("controls.item_why"), why)
  elseif cls ~= "pass" and cls ~= "live" and cls ~= "own" then
    kv(b, width, t("controls.item_why"), t("detail.controls_no_reason"), "AgentMapDim")
  end
  -- 結果
  local eff = t(M.effect_key(state, c, now))
  if c.changed_input then eff = eff .. " " .. t("controls.changed_input") end
  kv(b, width, t("controls.item_effect"), eff)
  local src = source_text(c)
  if src then kv(b, width, t("controls.item_source"), src, "AgentMapDim") end
  -- 注
  local notes = {}
  if type(c.note) == "string" and c.note:match("%S") then notes[#notes + 1] = { H.oneline(c.note) } end
  if c.kind == "hook" then notes[#notes + 1] = { t("controls.note_answer"), "AgentMapDim" } end
  if c.via == "exit2" then notes[#notes + 1] = { t("controls.note_exit2"), "AgentMapDim" } end
  for i, n in ipairs(notes) do kv(b, width, i == 1 and t("controls.item_note") or "", n[1], n[2]) end
  return b:result()
end

-- ------------------------------------------------------------
-- 書き出し（バッファへ）
-- ------------------------------------------------------------
local function width_of(buf, opts)
  if opts.width then return opts.width end
  local win = vim.fn.bufwinid(buf)
  if win and win > 0 then return vim.api.nvim_win_get_width(win) - 1 end
  return 100
end

local function put(buf, res)
  renderer.set_all(buf, res.lines, res.marks)
  M.links[buf] = res.links
  return res
end

--- Render the controls list of box `agent_id` of run.state into `buf`.
--- opts = { filter, width, now }; without opts.filter the buffer's last filter (M.filters[buf]) is kept.
function M.open_box(run, agent_id, buf, opts)
  opts = opts or {}
  local filter = opts.filter or M.filters[buf] or "all"
  M.filters[buf] = filter
  return put(buf, M.lines_box(run.state, agent_id, { filter = filter, width = width_of(buf, opts), now = opts.now }))
end

--- Render the controls of the whole run into `buf`. opts = { width, now, foreign, cwd }.
function M.open_run(run, buf, opts)
  opts = opts or {}
  return put(buf, M.lines_run(run.state, { width = width_of(buf, opts), now = opts.now, foreign = opts.foreign,
    cwd = opts.cwd or (run.state and run.state.cwd) }))
end

--- Render one control (by id) of run.state into `buf`. opts = { width, now }.
function M.open_item(run, control_id, buf, opts)
  opts = opts or {}
  return put(buf, M.lines_item(run.state, M.by_id(run.state, control_id), { width = width_of(buf, opts), now = opts.now }))
end

--- The link of row `lnum` (1-based) in `buf`, or nil.
function M.link_at(buf, lnum)
  return (M.links[buf] or {})[lnum]
end

return M
