-- ============================================================
--  agentmap/state.lua ... folds the records into the current state (pure; no files, no screens).
--
--  ファイルも画面も触らない「計算だけ」の部品。
--    reduce(events)  … 記録の全部から状態を作る
--    apply(s, ev)    … 1 件ずつ足す（画面の自動更新で使う）
--
--  状態の名前：PENDING（依頼だけ出た）/ RUNNING / REVIEW / DONE / REWORK（差し戻し）/ FAILED
--  親が分からない Agent は parent_id = nil のまま（推測で埋めない）。
--  進み具合の事実は手順表だけ（a.tasks = TaskCreate/TaskUpdate/TaskList、a.steps = "## Steps" の目印）。
--  % の数字は state に保存しない（progress.lua が毎回計算する。progress_facts がその材料）。
--  修正指示（steer）は s.steers に持つ（DESIGN-v0.2-steer §5.2、親経由は DESIGN-v0.1.2-steer2 §6.4）。
--  一時停止（pause）は s.pauses に持つ（DESIGN-v0.1.2-pause §5.2）。a.status は変えず、表示だけ display_status。
-- ============================================================
local util = require("agentmap.util")
local brief = require("agentmap.brief")

local M = {}

M.SV = 13 -- 状態の形の版（控え state.json の作り直しの判断に使う）。8 で HUMAN CHECK・任せた理由・報告、9 で手順表と修正指示、10 で一時停止、
           -- 11 で親経由の修正指示（expect / relay_line / relayed_at …、DESIGN-v0.1.2-steer2 §6.4）、
           -- 12 で報告を SubagentHandback で返す子（permission_mode / a.handback / skipped_at / rerouted_to …、
           -- DESIGN-v0.1.2-handback §4.4）、13 で制御（s.controls / control_counts / a.ctl_scanned …、
           -- DESIGN-v0.2-controls §4.6）が増えた

M.STATUSES = { "PENDING", "RUNNING", "REVIEW", "DONE", "REWORK", "FAILED" }
-- HUMAN CHECK（AskUserQuestion）の状態。Agent の状態とは別の箱で持つ（Agent の STATUSES は変えない）
--   WAITING = 質問を出して答え待ち / ANSWERED = 答えが出た / ABANDONED = 答えが無いまま終わった
M.CHECK_STATUSES = { "WAITING", "ANSWERED", "ABANDONED" }
-- 修正指示（steer）の状態。PENDING = 未配達 / DELIVERED = 配達した（端末へ送った）/ CANCELLED = 取り消した / EXPIRED = 届かないまま終わった
--   親経由（via = "relay"）は DELIVERED の中の段階を delivered_via で分ける：
--   terminal（端末に打った）→ UserPromptSubmit（Claude Code が読んだ）→ SendMessage（親が子へ渡した。relayed_at）
M.STEER_STATUSES = { "PENDING", "DELIVERED", "CANCELLED", "EXPIRED" }
-- 一時停止（pause）の状態。REQUESTED = 止まれを置いた / PAUSED = hook が止めて待っている / RESUMED = 抜けた /
-- EXPIRED = 止まらないまま宛先が終わった・取り下げた
M.PAUSE_STATUSES = { "REQUESTED", "PAUSED", "RESUMED", "EXPIRED" }
-- 端末へ送る修正指示の先頭の印（固定。DESIGN-v0.2-steer §4.2）。この印で始まる指示は新しい流れを作らない
M.STEER_PREFIX = "[AgentMap] "
local LINK_GRACE = 1.0 -- 子の終了と質問の時刻の比べに許すずれ（秒）。hooks の到着順のずれ（ACTIVITY_GRACE と同じ考え）
local CLOSED = { DONE = true, REWORK = true, FAILED = true }
local ACTIVE = { PENDING = true, RUNNING = true, REVIEW = true }
local WRITE_TOOLS = { Write = true, Edit = true, MultiEdit = true, NotebookEdit = true }
local TOOLS_MAX = 500
local ACTIVITY_GRACE = 1.0 -- 完了直後 1 秒以内のツール記録は「やり直し」と見なさない（hook の到着順のずれ）

-- ---------- 作る ----------

local function new_agent(id, index, status)
  return {
    id = id, index = index, status = status or "PENDING",
    children = {}, attempts = {}, attempt = 0,
    review_count = 0, rework_count = 0,
    tools = {}, tool_counts = {}, files = {},
  }
end

--- Empty state.
--- 空の状態
function M.new(run_id)
  local s = {
    v = 1, run_id = run_id,
    agents = {}, order = {}, next_index = 1,
    spawn_requests = {}, by_tool_use = {},
    counts = {}, last_seq = 0,
    -- 指示（ユーザーの 1 回の入力）ごとの「流れ」。Agent は a.prompt_id でどれかの流れに属する
    sv = M.SV, flows = {}, prompt_alias = {},
    -- HUMAN CHECK（人への確認）。id = "check:<tool_use_id>"。check_order は出てきた順
    checks = {}, check_order = {},
  }
  s.agents.ROOT = new_agent("ROOT", 0, "PENDING")
  s.order[1] = "ROOT"
  return s
end

-- ---------- 内部の道具 ----------

local function remove_value(list, v)
  for i = #list, 1, -1 do
    if list[i] == v then table.remove(list, i) end
  end
end

local function contains(list, v)
  for _, x in ipairs(list) do if x == v then return true end end
  return false
end

local function get(s, id) return s.agents[id] end
local H = {}

--- Workflow のまとめ役の箱（id = "wf:<wf_id>"）。本物の Agent ではないので番号は振らない
local function get_or_create_workflow(s, id)
  local a = s.agents[id]
  if a then return a, false end
  a = new_agent(id, nil, "RUNNING")
  a.kind = "workflow"
  a.wf_id = id:sub(4)
  a.name = "Workflow " .. a.wf_id:gsub("^wf_", ""):sub(1, 8)
  s.agents[id] = a
  s.order[#s.order + 1] = id
  return a, true
end

--- 無ければ作る（番号は出てきた順）
local function get_or_create(s, id, status)
  local a = s.agents[id]
  if a then return a, false end
  if type(id) == "string" and id:sub(1, 3) == "wf:" then return get_or_create_workflow(s, id) end
  -- 仮の箱に取り込まれて空いた番号があれば、その一番小さいものを使う（番号に穴を作らない）
  local idx
  if type(s.free_index) == "table" and #s.free_index > 0 then
    table.sort(s.free_index)
    idx = table.remove(s.free_index, 1)
  else
    idx = s.next_index
    s.next_index = s.next_index + 1
  end
  a = new_agent(id, idx, status)
  s.agents[id] = a
  s.order[#s.order + 1] = id
  return a, true
end

local set_parent
set_parent = function(s, a, parent_id, source)
  if not parent_id or parent_id == a.id then return end
  if a.parent_id == parent_id then
    a.link_source = a.link_source or source
    return
  end
  if a.parent_id and s.agents[a.parent_id] then
    remove_value(s.agents[a.parent_id].children, a.id)
  end
  a.parent_id = parent_id
  a.link_source = source
  local p = get_or_create(s, parent_id, "PENDING")
  if not contains(p.children, a.id) then p.children[#p.children + 1] = a.id end
  -- 指示の分からない子は、親と同じ流れに入れる（親から子へだけ。逆はしない）
  if not a.prompt_id and p.prompt_id and a.id ~= "ROOT" then a.prompt_id = p.prompt_id end
  -- Workflow のまとめ役だけは、最初の子の流れに入る（子 → 親の受け継ぎはここだけ）
  if p.kind == "workflow" and not p.prompt_id and a.prompt_id then p.prompt_id = a.prompt_id end
  -- Workflow を呼んだ Agent が分からないときは ROOT の下（あとで workflow_started が来れば付け替わる）
  if p.kind == "workflow" and not p.parent_id then set_parent(s, p, "ROOT", "default") end
end

--- Workflow の Agent を、その Workflow のまとめ役の下に付ける
---   親がまだ分からないか、meta.json の spawnDepth だけで ROOT にしていたときだけ付け替える
local function link_workflow(s, a, ev)
  if not ev.wf_id or not a or a.id == "ROOT" or a.kind == "workflow" then return end
  if a.wf_id == nil then a.wf_id = ev.wf_id end
  local wid = "wf:" .. ev.wf_id
  if not a.parent_id or (a.parent_id == "ROOT" and a.link_source == "meta_depth") then
    set_parent(s, a, wid, "workflow")
  end
end

local function fill(a, k, v)
  if a[k] == nil and v ~= nil then a[k] = v end
end

local function cur_attempt(a)
  return a.attempts[a.attempt]
end

local function open_attempt(a, ts, extra)
  local n = #a.attempts + 1
  local at = { n = n, started_at = ts }
  for k, v in pairs(extra or {}) do at[k] = v end
  a.attempts[n] = at
  a.attempt = n
  return at
end

local function secs(ts) return util.parse_iso(ts) end

local function elapsed(from, to)
  local a, b = secs(from), secs(to)
  if a and b and b >= a then return math.floor((b - a) * 1000 + 0.5) end
  return nil
end

--- 終わりを止めて届けた後の決着（a.end_held）。held: 子が続けた（道具・2 回目の終わり）／続けずに終わった（親の記録）
local function settle_end_held(s, a, held, ev, reason)
  local eh = a.end_held
  if not eh then return end
  a.end_held = nil
  local st = s.steers and s.steers[eh.steer_id]
  if st and st.status == "DELIVERED" then
    st.held = held
    -- 止められなかった理由（"handback"：子はもう SubagentHandback で報告を返していた。DESIGN-v0.1.2-handback §3.7）
    if not held and reason then st.held_reason = reason end
  end
  if held then return end
  -- 止められなかった：取り消した「完了」を元に戻す（終わりの時刻は 1 回目の終わりのまま）
  local cur = cur_attempt(a)
  if cur and not cur.finished_at then cur.finished_at = eh.finished_at or ev.ts end
  if a.status == "RUNNING" then a.status = "DONE" end
  a.finished_at = a.finished_at or eh.finished_at or ev.ts
  local started = a.started_at or (a.attempts[1] and a.attempts[1].started_at)
  a.elapsed_ms = elapsed(started, a.finished_at) or a.elapsed_ms
end

--- 依頼だけ出ていた仮の箱（pending:<tool_use_id>）を、本物の Agent に取り込む
local function adopt(s, id, tuid, status_if_new)
  local req = tuid and s.spawn_requests[tuid]
  local ph_id = req and req.placeholder_id
  local ph = ph_id and s.agents[ph_id]
  local a = s.agents[id]
  if ph and ph ~= a then
    if not a then
      -- 仮の箱をそのまま本物に付け替える（番号・並び順・親子をそのまま引き継ぐ）
      s.agents[ph_id] = nil
      ph.id = id
      ph.placeholder = nil
      s.agents[id] = ph
      for i, x in ipairs(s.order) do if x == ph_id then s.order[i] = id end end
      if ph.parent_id and s.agents[ph.parent_id] then
        local ch = s.agents[ph.parent_id].children
        for i, x in ipairs(ch) do if x == ph_id then ch[i] = id end end
      end
      a = ph
    else
      -- 両方あるとき：仮の箱の番号と中身を引き継いで、仮の箱は消す
      for _, k in ipairs({ "name", "task", "agent_type", "model_requested", "isolation", "prompt_head", "prompt_id",
        "brief", "brief_src", "lead" }) do
        fill(a, k, ph[k])
      end
      -- 本物が先に取った番号は返す（SubagentStart → PostToolUse の順で必ずここを通るため、
      -- 返さないと [1] [3] [5] … と番号が飛んで数字キーの半分が使えなくなる）
      if a.index and a.index ~= ph.index then
        s.free_index = s.free_index or {}
        s.free_index[#s.free_index + 1] = a.index
      end
      a.index = ph.index
      if ph.parent_id and s.agents[ph.parent_id] then remove_value(s.agents[ph.parent_id].children, ph_id) end
      local pos
      for i, x in ipairs(s.order) do if x == ph_id then pos = i end end
      remove_value(s.order, id)
      if pos then
        for i, x in ipairs(s.order) do if x == ph_id then s.order[i] = id end end
      else
        s.order[#s.order + 1] = id
      end
      s.agents[ph_id] = nil
      if not a.parent_id and ph.parent_id then set_parent(s, a, ph.parent_id, "spawn_request") end
    end
    req.placeholder_id = nil
    req.agent_id = id
  end
  if not a then a = get_or_create(s, id, status_if_new) end
  local ph = s.phantoms and s.phantoms[id]
  if ph then s.phantoms[id] = nil; H.agent_finished(s, ph) end
  if tuid then
    a.tool_use_id = a.tool_use_id or tuid
    s.by_tool_use[tuid] = id
    if req then fill(a, "batch", req.batch) end
  end
  return a
end

-- ---------- 指示ごとの流れ ----------

local function flow_of(s, id)
  if not id or type(s.flows) ~= "table" then return nil end
  for _, f in ipairs(s.flows) do
    if f.id == id then return f end
  end
  return nil
end
M.flow_of = flow_of

--- お知らせ（task_notification）の prompt_id は、続きになる本物の指示の id に読み替える
local function resolve_pid(s, pid)
  return (s.prompt_alias and s.prompt_alias[pid]) or pid
end

--- 始まった順に並べ直して、番号（n）を振り直す
local function sort_flows(s)
  local key = {}
  for _, f in ipairs(s.flows) do key[f] = secs(f.started_at) or 0 end
  table.sort(s.flows, function(a, b)
    local ta, tb = key[a], key[b]
    if ta ~= tb then return ta < tb end
    return (a.seq or 0) < (b.seq or 0)
  end)
  for i, f in ipairs(s.flows) do f.n = i end
end

--- 流れを探す。無ければ作る（指示の記録より Agent の記録が先に来たときは、本文なしの入れ物だけ作る）
local function ensure_flow(s, pid, ts, head)
  if not pid then return nil end
  s.flows = s.flows or {}
  s.prompt_alias = s.prompt_alias or {}
  pid = resolve_pid(s, pid)
  local f = flow_of(s, pid)
  local moved = false
  if not f then
    s.flow_seq = (s.flow_seq or 0) + 1
    f = { id = pid, started_at = ts, seq = s.flow_seq, agents = 0, status = "RUNNING" }
    s.flows[#s.flows + 1] = f
    moved = true
  end
  fill(f, "prompt_head", head)
  if ts and ts ~= f.started_at then
    local a, b = secs(f.started_at), secs(ts)
    if b and (not a or b < a) then f.started_at = ts; moved = true end
  end
  -- 並べ直すのは、流れが増えたか開始時刻が早まったときだけ（ツールの記録ごとには並べ直さない）
  if moved then sort_flows(s) end
  return f
end

--- Agent をその記録の指示の流れに入れる（最初に決まった流れは変えない）
local function tag(s, a, pid, ts)
  if not a or a.id == "ROOT" or not pid then return end
  pid = resolve_pid(s, pid)
  if a.prompt_id == nil then a.prompt_id = pid end
  if a.prompt_id == pid then ensure_flow(s, pid, ts) end
end

--- 再実行（新しい回を始める）
local function start_rework(s, a, ts, retry_of, trigger)
  local at = open_attempt(a, ts, { retry_of = retry_of, trigger = trigger })
  a.status = "RUNNING"
  a.finished_at = nil
  if retry_of and retry_of ~= a.id and s.agents[retry_of] then
    local old = s.agents[retry_of]
    local last = old.attempts[#old.attempts]
    if not last then last = open_attempt(old, nil) end
    last.retried_by = a.id
    a.retry_of = a.retry_of or retry_of
  end
  return at
end

-- ---------- 任せた理由・報告・HUMAN CHECK の道具 ----------

--- 記録の出どころ → brief_src / report_src の値（hooks で取れたか、transcript から読んだか）
local function src_of(ev)
  return ev.src == "hook" and "hook" or "transcript"
end

--- 任せた理由（【目的】など）と親の直前の発言を、空欄だけ埋める
local function fill_brief(a, ev)
  if a.brief == nil and type(ev.brief) == "table" and next(ev.brief) ~= nil then
    a.brief = ev.brief
    a.brief_src = src_of(ev)
  end
  fill(a, "lead", ev.lead)
end

--- 文字数（バイトではなく文字。UTF-8 の続きのバイトは数えない）
local function nchars(str)
  if type(str) ~= "string" then return 0 end
  local _, n = str:gsub("[^\128-\191]", "")
  return n
end

local function check_secs(c) return secs(c.asked_at or c.answered_at) end

--- check を付ける箱（owner）を決める。前の owner の一覧から外して、新しい owner の a.checks に足す
local function set_owner(s, c, owner_id)
  if not owner_id then return end
  if c.owner_id and c.owner_id ~= owner_id and s.agents[c.owner_id] then
    remove_value(s.agents[c.owner_id].checks or {}, c.id)
  end
  c.owner_id = owner_id
  local o = s.agents[owner_id]
  if not o then o = get_or_create(s, owner_id, "RUNNING") end
  o.checks = o.checks or {}
  if not contains(o.checks, c.id) then o.checks[#o.checks + 1] = c.id end
end

--- check と、要確認を書いた子を結びつける
local function bind(s, c, a, source)
  c.agent_id = a.id
  c.link_source = source
  a.ask_check = c.id
  set_owner(s, c, a.id)
end

--- 同じ流れか（どちらかが分からなければ同じとみなす）
local function same_flow(p1, p2)
  return p1 == nil or p2 == nil or p1 == p2
end

--- 後の方を選ぶ（finished_at が遅い方。同時刻なら番号の大きい方）
local function later(x, y)
  if not x then return true end
  local tx, ty = secs(x.finished_at) or 0, secs(y.finished_at) or 0
  if ty ~= tx then return ty > tx end
  return (y.index or 0) > (x.index or 0)
end

--- 質問（check）を、聞いた側の直接の子のうち「要確認を書いて止まった子」に結びつける（設計書 §3.5）
--   規則 1（名前）：子の名前が質問の header か question にそのまま入っている
--   規則 2（報告）：名前が無ければ、報告に「## 要確認」がある子のうち最後に終わったもの
--   どちらも無ければ結びつけない（聞いた側が直接聞いた質問）
local function link_check(s, c)
  if c.agent_id then return end
  local t = check_secs(c)
  local cands = {}
  for _, id in ipairs(s.order) do
    local a = s.agents[id]
    if a and id ~= "ROOT" and a.kind ~= "workflow" and not a.placeholder
        and a.parent_id == c.asker_id and same_flow(c.prompt_id, a.prompt_id) and a.ask_check == nil then
      local f = secs(a.finished_at)
      if f and t and f <= t + LINK_GRACE then cands[#cands + 1] = a end
    end
  end
  if #cands == 0 then return end
  local best
  for _, a in ipairs(cands) do
    local hit = false
    for _, nm in ipairs({ a.name, a.task }) do
      if type(nm) == "string" and nchars(nm) >= 3 then
        for _, q in ipairs(c.questions or {}) do
          if (type(q.header) == "string" and q.header:find(nm, 1, true))
              or (type(q.question) == "string" and q.question:find(nm, 1, true)) then
            hit = true
          end
        end
      end
    end
    if hit and later(best, a) then best = a end
  end
  if best then return bind(s, c, best, "name") end
  for _, a in ipairs(cands) do
    if a.ask ~= nil and later(best, a) then best = a end
  end
  if best then return bind(s, c, best, "report") end
end

--- 報告が質問より後に届いたとき：その子の要確認を、まだどの子とも結びついていない質問に後から結びつける
--   候補：聞いた側が親・同じ流れ・子の終了（の 1 秒前）以降に聞いた質問。いちばん早く聞いたもの 1 つ
local function link_agent(s, a)
  if a.ask_check or not a.parent_id then return end
  local f = secs(a.finished_at)
  if not f then return end
  local best, bt
  for _, cid in ipairs(s.check_order or {}) do
    local c = s.checks[cid]
    local t = c and check_secs(c)
    if c and c.agent_id == nil and c.asker_id == a.parent_id and same_flow(c.prompt_id, a.prompt_id)
        and t and t >= f - LINK_GRACE and (not bt or t < bt) then
      best, bt = c, t
    end
  end
  if best then bind(s, best, a, "report_late") end
end

--- 報告の原文から 4 項目（## 報告）か要確認（## 要確認）を作り直す。表示側で再パースしないため state で持つ
local function set_report(s, a)
  local r = brief.parse_report(a.report)
  a.report_fields, a.ask = nil, nil
  if r.kind == "report" then
    a.report_fields = { done = r.done, direction = r.direction, reason = r.reason, issues = r.issues }
  elseif r.kind == "ask" then
    a.ask = { working = r.working, stuck = r.stuck, want = r.want, options = r.options or {}, raw = a.report }
  end
  if a.ask and a.ask_check == nil then link_agent(s, a) end
end

--- 報告を入れる。hooks の報告は新しいもので上書き（差し戻し後にもう一度終わったとき、最新の報告を出すため）、
--   transcript から後で読んだ分は空欄のときだけ埋める
local function put_report(s, a, ev)
  local rep = ev.report
  if type(rep) ~= "string" or rep == "" then return end
  if a.report == rep then return end
  if a.report == nil or ev.src == "hook" then
    -- 差し戻しの後にもう一度終わった（前に結びついた質問より後に終わっている）なら、前の結びつけを外す。
    --   こうしないと新しい「## 要確認」が新しい質問と結びつかず、質問が ROOT の直接の箱になる。
    --   前の check はそのまま残す（c.agent_id・a.checks は変えない）
    local prev = a.ask_check and s.checks and s.checks[a.ask_check]
    if prev then
      local f, t = secs(a.finished_at), check_secs(prev)
      if f and t and f > t then a.ask_check = nil end
    end
    a.report = rep
    a.report_src = ev.report_src or src_of(ev)
    set_report(s, a)
  end
end

local function get_check(s, tuid)
  s.checks = s.checks or {}
  s.check_order = s.check_order or {}
  local cid = "check:" .. tuid
  local c = s.checks[cid]
  if not c then
    c = { id = cid, tool_use_id = tuid, status = "WAITING" }
    s.checks[cid] = c
    s.check_order[#s.check_order + 1] = cid
  end
  return c
end

--- 質問の記録（asked / answered 共通）：空欄を埋め、箱を付ける場所を決め、子と結びつける
local function check_common(s, c, ev)
  local asker = ev.asker_id or "ROOT"
  fill(c, "asker_id", asker)
  if c.prompt_id == nil and ev.prompt_id then
    c.prompt_id = resolve_pid(s, ev.prompt_id)
    ensure_flow(s, c.prompt_id, ev.ts)
  end
  if (c.questions == nil or #c.questions == 0) and type(ev.questions) == "table" and #ev.questions > 0 then
    c.questions = ev.questions
  end
  fill(c, "lead", ev.lead)
  if not c.owner_id then set_owner(s, c, c.asker_id) end
  link_check(s, c)
end

--- 答えが無いまま終わった印を付ける（答え待ちのものだけ）
local function abandon(c, ts, reason)
  if c.status ~= "WAITING" then return end
  c.status = "ABANDONED"
  c.ended_at = ts
  c.end_reason = reason
end

local function abandon_where(s, ts, reason, pred)
  for _, cid in ipairs(s.check_order or {}) do
    local c = s.checks[cid]
    if c and c.status == "WAITING" and pred(c) then abandon(c, ts, reason) end
  end
end

-- ---------- 記録ごとの処理 ----------

function H.run_started(s, ev)
  s.cwd = s.cwd or ev.cwd
  s.root_transcript = s.root_transcript or ev.transcript_path
  s.started_at = s.started_at or ev.ts
  s.ended_at, s.end_reason = nil, nil
  fill(s.agents.ROOT, "transcript_path", ev.transcript_path)
end

--- AgentMap が端末へ送った修正指示（先頭が "[AgentMap] "）か
local function is_steer_prompt(ev)
  return type(ev.prompt_head) == "string" and ev.prompt_head:sub(1, #M.STEER_PREFIX) == M.STEER_PREFIX
end

--- 人の指示ではない入力（裏の Agent の終わりのお知らせ・Agent からの伝言 <agent-message>・AgentMap からの修正指示）
local function is_notice(ev)
  if ev.kind == "task_notification" then return true end
  if is_steer_prompt(ev) then return true end
  local h = type(ev.prompt_head) == "string" and ev.prompt_head or ""
  return h:match("^%s*<agent%-message[%s>]") ~= nil
end

--- 空白をまとめて前後を落とす（端末へ送った文と、記録の prompt_head を比べるため）
local function squash(str)
  return (brief.trim((str:gsub("%s+", " "))))
end

--- 端末へ送った修正指示が Claude Code に受け取られた（UserPromptSubmit が来た）印を付ける。
---   本文の先頭 60 文字が "[AgentMap] " の後ろにあるものだけ（無ければ何もしない＝推測しない）。
---   親経由（via = "relay"）は、端末に打った文（relay_line）の先頭が記録の prompt_head と一致するものも
---   （prompt_head は 200 文字で切られるので、長い名前のときは本文が入りきらないことがある）
local function confirm_terminal_steer(s, ev)
  local rest = squash(ev.prompt_head:sub(#M.STEER_PREFIX + 1))
  if rest == "" then return end
  for i = #(s.steer_order or {}), 1, -1 do
    local st = s.steers[s.steer_order[i]]
    local relay = st and st.via == "relay"
    if st and (st.via == "terminal" or relay) and st.status == "DELIVERED" and not st.confirmed_at
        and (st.delivered_via == "terminal" or (relay and st.delivered_via == "SendMessage")) and type(st.text) == "string" then
      local h = squash(brief.clip(st.text, 60))
      -- 先頭が一致（ROOT への指示）か、やり直し依頼・親経由の文の中に本文がある
      local hit = h ~= "" and (rest:sub(1, #h) == h or rest:find(h, 1, true) ~= nil)
      if not hit and relay and type(st.relay_line) == "string" then
        local line = squash(st.relay_line)
        if line:sub(1, #M.STEER_PREFIX) == M.STEER_PREFIX then line = squash(line:sub(#M.STEER_PREFIX + 1)) end
        hit = #rest >= 20 and line:sub(1, #rest) == rest
      end
      if hit then
        -- 親が先に渡していた（記録の届く順の入れ替わり）なら、段階は SendMessage のまま
        if st.delivered_via == "terminal" then st.delivered_via = "UserPromptSubmit" end
        st.confirmed_at = ev.ts
        return
      end
    end
  end
end

function H.run_prompt(s, ev)
  -- 権限モード（"auto" なら子は SubagentHandback で報告を返す見込み）。最初の値だけ（後の値で上書きしない）
  if s.permission_mode == nil and type(ev.permission_mode) == "string" and ev.permission_mode ~= "" then
    s.permission_mode = ev.permission_mode
  end
  if is_steer_prompt(ev) then confirm_terminal_steer(s, ev) end
  if is_notice(ev) then
    -- 裏で動いた Agent の終わりのお知らせ・伝言：新しい流れは作らず、直前の本物の指示の続きとして扱う
    s.flows = s.flows or {}
    s.prompt_alias = s.prompt_alias or {}
    local same = flow_of(s, ev.prompt_id)
    if same and same.prompted then
      -- 指示の番の途中に差し込まれたお知らせ（prompt_id が今の指示と同じ）：その流れのまま
      return
    end
    local shell
    for i = #s.flows, 1, -1 do
      if s.flows[i].id == ev.prompt_id then shell = table.remove(s.flows, i) end
    end
    local last = s.flows[#s.flows]
    if ev.prompt_id and last and not s.prompt_alias[ev.prompt_id] then
      -- 先に Agent の記録から入れ物が作られていたら、その Agent も直前の指示の流れへ移す
      s.prompt_alias[ev.prompt_id] = last.id
      for _, id in ipairs(s.order) do
        local a = s.agents[id]
        if a and a.prompt_id == ev.prompt_id then a.prompt_id = last.id end
      end
      -- HUMAN CHECK も同じ（お知らせより先に質問の記録が届くと、消えた入れ物の流れを指したままになり図から消える）
      for _, cid in ipairs(s.check_order or {}) do
        local c = s.checks and s.checks[cid]
        if c and c.prompt_id == ev.prompt_id then
          c.prompt_id = last.id
          link_check(s, c) -- 流れが分かったので、子の要確認との結びつけをやり直す
        end
      end
    elseif shell then
      s.flows[#s.flows + 1] = shell -- まとめる先が無い：そのまま残す
    end
    sort_flows(s)
    if ev.kind == "task_notification" or is_steer_prompt(ev) then return end
    ev = { prompt_head = ev.prompt_head } -- 伝言は題名の扱いだけ今までどおり
  end
  if ev.prompt_id then
    -- 新しい指示が来た = それより前の指示の番は終わっている（Stop が届かなかったときの保険）
    for _, f in ipairs(s.flows or {}) do
      if f.id ~= ev.prompt_id and not f.ended_at then f.ended_at = ev.ts end
    end
    -- 前の指示の番で答えを待っていた質問は、答えないまま次の指示が来た
    local pid = resolve_pid(s, ev.prompt_id)
    abandon_where(s, ev.ts, "new_prompt", function(c) return c.prompt_id ~= pid end)
    local f = ensure_flow(s, ev.prompt_id, ev.ts, ev.prompt_head)
    if f then f.prompted = true end -- 本物の指示の記録から作られた流れ（入れ物ではない）
  end
  s.cwd = s.cwd or ev.cwd
  s.title = s.title or ev.prompt_head
  fill(s.agents.ROOT, "prompt_head", ev.prompt_head)
  fill(s.agents.ROOT, "task", ev.prompt_head)
end

function H.agent_spawn_requested(s, ev)
  local tuid = ev.tool_use_id
  if not tuid or s.spawn_requests[tuid] then return end
  local req = {
    parent_id = ev.parent_id, task = ev.task, agent_type = ev.agent_type,
    model_requested = ev.model_requested, isolation = ev.isolation, ts = ev.ts,
    batch = ev.batch, -- 親の同じ 1 通の返事で起動された印（message.id）。段分けで使う
    brief = ev.brief, lead = ev.lead,
  }
  s.spawn_requests[tuid] = req
  local known = s.by_tool_use[tuid]
  if known and s.agents[known] then
    -- 本物の Agent が先に見えていた（順番の入れ替わり）
    local a = s.agents[known]
    req.agent_id = known
    tag(s, a, ev.prompt_id, ev.ts)
    if not a.parent_id then set_parent(s, a, ev.parent_id, "spawn_request") end
    for _, k in ipairs({ "task", "agent_type", "model_requested", "isolation", "prompt_head", "batch" }) do
      fill(a, k, ev[k])
    end
    fill(a, "name", ev.task)
    fill_brief(a, ev)
    return
  end
  local ph_id = "pending:" .. tuid
  local a = get_or_create(s, ph_id, "PENDING")
  a.placeholder = true
  a.tool_use_id = tuid
  a.name, a.task, a.agent_type = ev.task, ev.task, ev.agent_type
  a.model_requested, a.isolation, a.prompt_head = ev.model_requested, ev.isolation, ev.prompt_head
  a.requested_at = ev.ts
  a.batch = ev.batch
  fill_brief(a, ev)
  req.placeholder_id = ph_id
  tag(s, a, ev.prompt_id, ev.ts)
  set_parent(s, a, ev.parent_id, "spawn_request")
end

function H.agent_started(s, ev)
  local id = ev.agent_id
  if not id then return end
  local tuid = ev.meta_tool_use_id
  local a
  if id == "ROOT" then
    a = s.agents.ROOT
  else
    a = adopt(s, id, tuid, "PENDING")
    tag(s, a, ev.prompt_id, ev.ts)
    local req = tuid and s.spawn_requests[tuid]
    if req and req.parent_id then
      -- meta.json の toolUseId が依頼の記録と一致 = 正確なつながり
      if not a.parent_id then set_parent(s, a, req.parent_id, "meta") end
      if a.parent_id == req.parent_id and a.link_source == "spawn_request" then a.link_source = "meta" end
    elseif ev.meta_parent_id and ev.meta_parent_id ~= "ROOT" and not a.parent_id then
      set_parent(s, a, ev.meta_parent_id, "meta") -- parentAgentId（はっきり書かれた親）
    end
    link_workflow(s, a, ev)
    if ev.meta_parent_id == "ROOT" and not a.parent_id then
      set_parent(s, a, "ROOT", "meta_depth") -- spawnDepth == 1 だけから決めた親
    end
    fill(a, "task", ev.task)
    fill(a, "name", ev.task)
    fill(a, "phase", ev.phase)
  end
  fill(a, "agent_type", ev.agent_type)
  fill(a, "cwd", ev.cwd)
  fill(a, "model", ev.model)

  if a.end_held then settle_end_held(s, a, true, ev) end -- 動き出した = 止められて続いた（見なかった間に）
  if CLOSED[a.status] and a.started_at then
    -- 一度終わった Agent がまた動き出した：同じ id の 2 回目の SubagentStart（親の SendMessage で終わった子が
    -- 再開した。DESIGN-v0.1.2-steer2 E3c・V45）や差し戻し後の再実行。新しい回を開いて RUNNING に戻す
    start_rework(s, a, ev.ts, nil, "resumed")
  elseif #a.attempts == 0 then
    open_attempt(a, ev.ts)
    a.status = "RUNNING"
  else
    -- 完了の記録が先に届いていた：1 回目の開始時刻を埋めるだけ
    local first = a.attempts[1]
    first.started_at = first.started_at or ev.ts
    if a.status == "PENDING" then a.status = "RUNNING" end
  end
  a.started_at = a.started_at or (a.attempts[1] and a.attempts[1].started_at) or ev.ts
  if a.finished_at and a.status ~= "RUNNING" then
    a.elapsed_ms = a.elapsed_ms or elapsed(a.started_at, a.finished_at)
  end
end

function H.agent_linked(s, ev)
  local id = ev.agent_id
  if not id or id == "ROOT" then return end
  local a = adopt(s, id, ev.tool_use_id, "PENDING")
  tag(s, a, ev.prompt_id, ev.ts) -- 親からの受け継ぎより、記録に書かれた指示を優先する
  if ev.parent_id then set_parent(s, a, ev.parent_id, ev.source or "post_tool_use") end
  link_workflow(s, a, ev)
  if ev.model then a.model = ev.model end -- 実際に使われたモデル（resolvedModel）を優先
  fill(a, "task", ev.task)
  fill(a, "name", ev.task)
  fill(a, "agent_type", ev.agent_type)
  fill(a, "prompt_head", ev.prompt_head)
  fill_brief(a, ev)
  if ev.is_async ~= nil then a.is_async = ev.is_async end
end

function H.agent_finished(s, ev)
  local id = ev.agent_id
  if not id then return end
  if not s.agents[id] and not ev.agent_type and not ev.wf_id then
    s.phantoms = s.phantoms or {}
    s.phantoms[id] = s.phantoms[id] or { event = "agent_finished", agent_id = id, ts = ev.ts, prompt_id = ev.prompt_id,
      transcript_path = ev.transcript_path, duration_ms = ev.duration_ms, report = ev.report, src = ev.src }
    return
  end
  local a, created = get_or_create(s, id, "DONE")
  tag(s, a, ev.prompt_id, ev.ts)
  link_workflow(s, a, ev)
  fill(a, "agent_type", ev.agent_type)
  if ev.report_via == "handback" then
    a.handback = true -- 報告を SubagentHandback で返す子（印③）
    if type(ev.report) == "string" and ev.report ~= "" then a.handback_report = ev.report end
  end
  if a.end_held then
    -- 終わりを止めて届けた後の最初の「終わり」：子自身の SubagentStop なら止められて続けた末の本当の終わり、
    -- 親の記録（同期の Agent の戻り）だけなら止められずに終わった（settle_end_held）
    settle_end_held(s, a, ev.source ~= "parent", ev)
  end
  local cur = cur_attempt(a)
  if created or not cur then
    cur = open_attempt(a, a.started_at)
    cur.finished_at = ev.ts
    cur.last_head = ev.last_head
    if a.status == "PENDING" or a.status == "RUNNING" then a.status = "DONE" end
    a.finished_at = ev.ts
  elseif cur.finished_at then
    if a.status == "REWORK" then
      -- 差し戻しのあと、途中の記録なしでまた完了した → 新しい回を開いてすぐ閉じる
      cur = open_attempt(a, ev.ts, { trigger = "activity" })
      cur.finished_at = ev.ts
      cur.last_head = ev.last_head
      a.status = "DONE"
      a.finished_at = ev.ts
      if ev.last_head then a.last_head = ev.last_head end
    elseif a.status == "FAILED" and a.error_head == "session ended" then
      -- 終了の記録が完了の記録より先に届いた（hooks は非同期なので順番が入れ替わることがある）
      cur.finished_at = ev.ts
      a.status = "DONE"
      a.error_head = nil
      a.finished_at = ev.ts
      if ev.last_head then a.last_head = ev.last_head end
    end
    -- それ以外（同期 Agent の二重の完了通知）は空欄を埋めるだけ
  else
    cur.finished_at = ev.ts
    cur.last_head = ev.last_head
    a.finished_at = ev.ts
    if a.status ~= "REVIEW" then a.status = "DONE" end
    if ev.last_head then a.last_head = ev.last_head end
  end
  fill(a, "transcript_path", ev.transcript_path)
  fill(a, "last_head", ev.last_head)
  fill(a, "duration_ms", ev.duration_ms)
  local st = a.started_at or (a.attempts[1] and a.attempts[1].started_at)
  a.elapsed_ms = elapsed(st, a.finished_at) or a.elapsed_ms or ev.duration_ms
  put_report(s, a, ev)
end

function H.agent_failed(s, ev)
  local a
  if ev.agent_id then
    a = get_or_create(s, ev.agent_id, "FAILED")
  elseif ev.tool_use_id then
    local id = s.by_tool_use[ev.tool_use_id]
        or (s.spawn_requests[ev.tool_use_id] and s.spawn_requests[ev.tool_use_id].placeholder_id)
    a = id and s.agents[id]
  end
  if not a then return end
  tag(s, a, ev.prompt_id, ev.ts)
  a.status = "FAILED"
  a.error_head = ev.error_head or a.error_head
  local cur = cur_attempt(a) or open_attempt(a, a.started_at)
  cur.finished_at = cur.finished_at or ev.ts
  a.finished_at = ev.ts
end

function H.tool_used(s, ev)
  local id = ev.agent_id or "ROOT"
  local a, created = get_or_create(s, id, "RUNNING")
  if created then open_attempt(a, ev.ts) end
  if id ~= "ROOT" then tag(s, a, ev.prompt_id, ev.ts) end
  if a.end_held then
    -- 終わりを止めて届けた後に道具を使った：止められて続けている
    local t0, t1 = secs(a.end_held.at), secs(ev.ts)
    if not (t0 and t1) or t1 >= t0 then settle_end_held(s, a, true, ev) end
  end
  if CLOSED[a.status] then
    local cur = cur_attempt(a)
    local fin = cur and secs(cur.finished_at)
    local t = secs(ev.ts)
    if not (fin and t and t <= fin + ACTIVITY_GRACE) then
      start_rework(s, a, ev.ts, nil, "activity")
    end
  elseif a.status == "PENDING" then
    a.status = "RUNNING"
    if #a.attempts == 0 then open_attempt(a, ev.ts) end
    a.started_at = a.started_at or ev.ts
  end
  local tools = a.tools
  tools[#tools + 1] = { ts = ev.ts, name = ev.tool_name, target = ev.target, duration_ms = ev.duration_ms }
  if #tools > TOOLS_MAX then table.remove(tools, 1) end
  a.tool_counts[ev.tool_name or "?"] = (a.tool_counts[ev.tool_name or "?"] or 0) + 1
  if WRITE_TOOLS[ev.tool_name] and ev.target and not contains(a.files, ev.target) then
    a.files[#a.files + 1] = ev.target
  end
  if ev.tool_name == "EnterWorktree" then a.entered_worktree = true end
  if ev.cwd and s.cwd and ev.cwd ~= s.cwd then
    a.cwd = ev.cwd
    -- フォルダが違うだけでは worktree と呼ばない（isolation の指定か EnterWorktree の記録があるときだけ）
    if a.isolation == "worktree" or a.entered_worktree then a.worktree = ev.cwd end
  end
end

function H.turn_ended(s, ev)
  if ev.last_head then s.agents.ROOT.last_head = ev.last_head end
  local f = ev.prompt_id and flow_of(s, resolve_pid(s, ev.prompt_id))
  if f then
    f.ended_at = ev.ts
    -- その指示の番の最後の返事（流れごとに持つ。セッション全体の最後の返事と混ぜない）
    if ev.last_head then f.last_head = ev.last_head end
  end
  -- 指示の番が終わった = その番で出した質問に答えは来ない（Esc で取り消したときなど）。
  -- 流れの分からない終わりの記録（transcript から組み立てたとき）なら、答え待ちを全部閉じる
  local pid = ev.prompt_id and resolve_pid(s, ev.prompt_id)
  abandon_where(s, ev.ts, "turn_ended", function(c) return pid == nil or c.prompt_id == nil or c.prompt_id == pid end)
end

function H.run_ended(s, ev)
  s.ended_at = ev.ts
  s.end_reason = ev.reason
  abandon_where(s, ev.ts, "session_ended", function() return true end)
  for _, f in ipairs(s.flows or {}) do f.ended_at = f.ended_at or ev.ts end
  for _, id in ipairs(s.order) do
    local a = s.agents[id]
    if a and id ~= "ROOT" and a.kind ~= "workflow" and (a.status == "PENDING" or a.status == "RUNNING") then
      a.status = "FAILED"
      a.error_head = a.placeholder and "no spawn record" or "session ended" -- 言語に依らない符号（表示で訳す）
      local cur = cur_attempt(a)
      if cur and not cur.finished_at then cur.finished_at = ev.ts end
      a.finished_at = a.finished_at or ev.ts
    end
  end
  local r = s.agents.ROOT
  if r.status ~= "FAILED" then
    r.status = "DONE"
    local cur = cur_attempt(r)
    if cur and not cur.finished_at then cur.finished_at = ev.ts end
    r.finished_at = ev.ts
    r.elapsed_ms = elapsed(r.started_at, ev.ts)
  end
end

function H.agent_updated(s, ev)
  local id = ev.agent_id
  if not id then return end
  local a = get_or_create(s, id, "PENDING")
  for _, k in ipairs({ "model", "cwd", "branch", "worktree", "transcript_path", "task", "phase", "batch" }) do
    fill(a, k, ev[k])
  end
  if ev.name and ev.name ~= "" then a.name = ev.name else fill(a, "name", ev.task) end
  if id == "ROOT" then s.root_transcript = s.root_transcript or ev.transcript_path end
  link_workflow(s, a, ev)
  fill_brief(a, ev)
  -- 後から transcript で読んだ報告は空欄のときだけ（hooks で同封された報告を上書きしない）
  if a.report == nil then put_report(s, a, ev) end
end

-- ---------- 手順表（進み具合の事実。DESIGN-v0.2 §2.2）----------

--- その Agent の手順表（Task ツール）。無ければ作る
local function task_item(s, a, tid, pid)
  a.tasks = a.tasks or { order = {}, items = {} }
  local T = a.tasks
  local it = T.items[tid]
  local created = false
  if not it then
    it = { id = tid, status = "pending", prompts = {} }
    T.items[tid] = it
    T.order[#T.order + 1] = tid
    created = true
  end
  it.prompts = it.prompts or {}
  if pid then it.prompts[resolve_pid(s, pid)] = true end
  return it, created
end

local function task_owner(s, ev)
  local id = ev.agent_id or "ROOT"
  local a = get_or_create(s, id, "RUNNING")
  if id ~= "ROOT" then tag(s, a, ev.prompt_id, ev.ts) end
  return a
end

function H.task_created(s, ev)
  if ev.task_id == nil then return end
  local a = task_owner(s, ev)
  local it = task_item(s, a, tostring(ev.task_id), ev.prompt_id)
  fill(it, "subject", ev.subject)
  fill(it, "active_form", ev.active_form)
  fill(it, "created_at", ev.ts)
end

function H.task_updated(s, ev)
  if ev.task_id == nil or type(ev.status_to) ~= "string" then return end
  local a = task_owner(s, ev)
  local it = task_item(s, a, tostring(ev.task_id), ev.prompt_id)
  local was = it.status
  it.status = ev.status_to
  if ev.status_to == "in_progress" then
    it.started_at = it.started_at or ev.ts
    it.done_at = nil
  elseif ev.status_to == "completed" then
    if not (was == "completed" and it.done_at) then it.done_at = ev.ts end
    it.started_at = it.started_at or it.created_at
  else
    it.done_at = nil
  end
end

function H.task_listed(s, ev)
  if type(ev.tasks) ~= "table" then return end
  local a = task_owner(s, ev)
  for _, x in ipairs(ev.tasks) do
    if type(x) == "table" and x.id ~= nil then
      -- 一覧で初めて知った id は後ろに足す。状態は一覧の値に合わせる（時刻は変えない）。一覧に無い id は消さない
      local it, created = task_item(s, a, tostring(x.id), nil)
      fill(it, "subject", x.subject)
      if type(x.status) == "string" and x.status ~= it.status then
        it.status = x.status
        created = true
      end
      if created and ev.prompt_id then it.prompts[resolve_pid(s, ev.prompt_id)] = true end
    end
  end
end

function H.steps_updated(s, ev)
  local a = ev.agent_id and s.agents[ev.agent_id]
  if not a or type(ev.steps) ~= "table" then return end
  a.steps = ev.steps -- 丸ごと置き換え（空欄埋めはしない）
end

-- ---------- 修正指示（steer。DESIGN-v0.2-steer §5.2）----------

local function get_steer(s, id)
  s.steers = s.steers or {}
  s.steer_order = s.steer_order or {}
  local st = s.steers[id]
  if not st then
    st = { id = id, status = "PENDING" }
    s.steers[id] = st
    s.steer_order[#s.steer_order + 1] = id
  end
  return st
end

--- 宛先の箱の a.steers に足す（知らない宛先なら s.steers にだけ置く）
local function attach_steer(s, st)
  local a = st.agent_id and s.agents[st.agent_id]
  if not a then return end
  a.steers = a.steers or {}
  if not contains(a.steers, st.id) then a.steers[#a.steers + 1] = st.id end
end

function H.steer_requested(s, ev)
  if not ev.steer_id then return end
  local st = get_steer(s, ev.steer_id)
  for _, k in ipairs({ "agent_id", "text", "via", "kind", "redo_of", "notice_of", "expect", "relay_line", "rerouted_from" }) do
    fill(st, k, ev[k])
  end
  fill(st, "requested_at", ev.ts)
  if st.prompt_id == nil and ev.prompt_id then st.prompt_id = resolve_pid(s, ev.prompt_id) end
  -- 親への知らせ（kind = "notice"）：元の指示に、知らせの id を付ける（同じ指示の知らせを二重に作らないため）
  local orig = st.notice_of and s.steers[st.notice_of]
  if orig then fill(orig, "notice_id", st.id) end
  if st.notice_id == nil then -- 知らせの記録が先に来ていた
    for _, k in ipairs(s.steer_order) do
      local o = s.steers[k]
      if o and o.notice_of == st.id then st.notice_id = k break end
    end
  end
  attach_steer(s, st)
end

function H.steer_delivered(s, ev)
  if not ev.steer_id then return end
  local st = get_steer(s, ev.steer_id)
  fill(st, "agent_id", ev.agent_id)
  if st.prompt_id == nil and ev.prompt_id then st.prompt_id = resolve_pid(s, ev.prompt_id) end
  if st.status ~= "DELIVERED" then
    -- 配達は他の全部に勝つ（取り消しと配達が同時に起きたら配達が事実）
    st.status = "DELIVERED"
    st.delivered_at = ev.ts
    st.delivered_via = ev.via
    st.tool_use_id = ev.tool_use_id
    st.mode = ev.mode
    st.ended_at, st.end_reason = nil, nil
    -- 終わりで止めて届けた（SubagentStop / Stop の block）：その終わりは本当の終わりではない。
    --   収集係は終わりの記録 → 配達の記録の順に書くので、直前に付けた「完了」を戻す（宛先は続けて働き、
    --   本当の終わりはもう一度来る）。戻さないと、働いている間ずっと DONE・100% に見え、
    --   s がやり直し（親の端末）に回り、2 回目の終わりの時刻と最後の返事が捨てられる
    if ev.mode == "block" then
      if st.agent_id == "ROOT" or st.agent_id == nil then
        local f = ev.prompt_id and flow_of(s, resolve_pid(s, ev.prompt_id))
        if f and f.ended_at then f.ended_at = nil end
      else
        local a = s.agents[st.agent_id]
        local cur = a and cur_attempt(a)
        if a and a.status == "DONE" and cur and cur.finished_at then
          -- 本当に止められたかは、この後の記録で分かる：子が道具を使う・2 回目の終わりが来れば止められた（held = true）。
          -- 子の記録が無いまま親に「終わった」と伝わった（背景の子のお知らせ・同期の Agent の戻り）なら、Claude Code が
          -- 連続の上限（既定 8 回）で block を無視して終わらせた（held = false。H.agent_finished / H.agent_notified）
          a.end_held = { steer_id = ev.steer_id, finished_at = cur.finished_at, at = ev.ts }
          a.status = "RUNNING"
          a.finished_at = nil
          cur.finished_at = nil
        end
      end
    end
  else
    fill(st, "delivered_at", ev.ts)
    fill(st, "delivered_via", ev.via)
  end
  attach_steer(s, st)
end

--- ROOT was told that a background sub-agent stopped (<task-notification>; the task-id is the agent id).
--- Only used to settle a held end: a sub-agent whose end was held once by a delivered instruction but
--- that was never seen working again was let go by Claude Code (consecutive block cap). Nothing else
--- is changed from a notification (the sub-agent's own SubagentStop is the record of its end).
--- kind = "handback": ROOT got the sub-agent's hand-back notice (<agent-message>[Subagent hand-back]); the
--- sub-agent had already reported through SubagentHandback, so a block at its end (0.1.2 hooks before the
--- hand-back change) was discarded by Claude Code: the held end settles as not held, reason "handback".
function H.agent_notified(s, ev)
  local a = ev.agent_id and s.agents[ev.agent_id]
  if not a then return end
  if ev.kind == "handback" then a.handback = true end
  if not a.end_held then return end
  settle_end_held(s, a, false, ev, ev.kind == "handback" and "handback" or nil)
end

--- The sub-agent reports through SubagentHandback (DESIGN-v0.1.2-handback §3.1): from its PreToolUse record
--- (with the report about to be handed back) or from the reminder at the top of its transcript.
function H.agent_handback(s, ev)
  local a = ev.agent_id and ev.agent_id ~= "ROOT" and s.agents[ev.agent_id]
  if not a then return end
  a.handback = true
  if type(ev.report) == "string" and ev.report ~= "" then a.handback_report = ev.report end
end

--- The collector did not deliver: the target ended through SubagentHandback, where a block is discarded
--- (DESIGN-v0.1.2-handback §3.2). The instruction stays PENDING (relayed or expired later).
function H.steer_skipped(s, ev)
  if not ev.steer_id then return end
  local st = get_steer(s, ev.steer_id)
  fill(st, "agent_id", ev.agent_id)
  if st.status ~= "PENDING" then return end
  st.skipped_at = ev.ts
  st.skip_reason = ev.reason or "handback"
  attach_steer(s, st)
end

function H.steer_cancelled(s, ev)
  local st = ev.steer_id and s.steers and s.steers[ev.steer_id]
  if not st or st.status ~= "PENDING" then return end
  st.status = "CANCELLED"
  st.ended_at = ev.ts
  -- 理由（"rerouted"：親経由に回した。rerouted_to = 新しい指示の id。DESIGN-v0.1.2-handback §3.6）
  if type(ev.reason) == "string" then st.end_reason = ev.reason end
  if type(ev.rerouted_to) == "string" then st.rerouted_to = ev.rerouted_to end
end

function H.steer_expired(s, ev)
  local st = ev.steer_id and s.steers and s.steers[ev.steer_id]
  if not st then return end
  -- 期限切れは未配達からだけ。ただし親経由の「渡されなかった」（not_relayed）は、端末に打てた時点で DELIVERED に
  -- なっているので、まだ親が渡していない（relayed_at の無い）ものに限って DELIVERED からも（DESIGN-v0.1.2-steer2 §6.4）
  local relay_unpassed = ev.reason == "not_relayed" and st.via == "relay" and st.status == "DELIVERED" and not st.relayed_at
  if st.status ~= "PENDING" and not relay_unpassed then return end
  st.status = "EXPIRED"
  st.ended_at = ev.ts
  st.end_reason = ev.reason
  if type(ev.skip_reason) == "string" then st.skip_reason = st.skip_reason or ev.skip_reason end
end

--- 親（や子）が SendMessage を使った（PostToolUse の記録。DESIGN-v0.1.2-steer2 §4.5）。
---   宛先 to への親経由の指示のうち、送った時刻より前に頼んだ、まだ渡っていない一番古いもの 1 件を「渡した」にする
---   （期限切れ not_relayed のものは、生きているものが無いときだけ。記録の読み込みが遅れて先に期限切れにした場合）。
---   本文が言い換えられたかは比べない（relay_head を詳細に出して人が見る）。該当が無ければ何もしない（手で打った伝言は追わない）
function H.message_sent(s, ev)
  if type(ev.to) ~= "string" or ev.to == "" or type(s.steers) ~= "table" then return end
  local t = secs(ev.ts)
  local best, best_t
  for i, sid in ipairs(s.steer_order or {}) do
    local st = s.steers[sid]
    if st and st.via == "relay" and st.agent_id == ev.to and st.status ~= "CANCELLED" and not st.relayed_at then
      local rt = secs(st.requested_at)
      if not (t and rt and rt > t) then
        -- 生きているもの（EXPIRED でない）を先に。期限切れ（not_relayed）は生きているものが無いときだけ
        local key = { st.status == "EXPIRED" and 1 or 0, rt or -math.huge, i }
        local better = not best_t or key[1] < best_t[1] or (key[1] == best_t[1] and (key[2] < best_t[2]
          or (key[2] == best_t[2] and key[3] < best_t[3])))
        if better then best, best_t = { st = st, i = i }, key end
      end
    end
  end
  if not best then return end
  local st = best.st
  -- 渡したのは事実なので、先に期限切れ（not_relayed）にしていても戻す（配達は他の全部に勝つ）
  st.status = "DELIVERED"
  st.ended_at, st.end_reason = nil, nil
  st.delivered_at = st.delivered_at or ev.ts
  st.delivered_via = "SendMessage"
  st.relayed_at = ev.ts
  st.relayed_by = ev.agent_id or "ROOT"
  st.relay_head = ev.head
  st.relay_tool_use_id = ev.tool_use_id
  attach_steer(s, st)
end

-- ---------- 一時停止（pause。DESIGN-v0.1.2-pause §5.2）----------
--   宛先の箱の a.pauses（一覧）と a.pause（生きている 1 件）は recount が s.pauses から作り直す

local function get_pause(s, id)
  s.pauses = s.pauses or {}
  s.pause_order = s.pause_order or {}
  local p = s.pauses[id]
  if not p then
    p = { id = id, status = "REQUESTED" }
    s.pauses[id] = p
    s.pause_order[#s.pause_order + 1] = id
  end
  return p
end

local LIVE_PAUSE = { REQUESTED = true, PAUSED = true }
-- hook が自分で決めた再開の理由（Neovim の理由より事実として強い）
local HOOK_OWN_REASON = { auto = true, max_wait = true, aborted = true, handback_end = true }

local function pause_common(s, p, ev)
  for _, k in ipairs({ "agent_id", "kind", "at" }) do fill(p, k, ev[k]) end
  if p.prompt_id == nil and ev.prompt_id then p.prompt_id = resolve_pid(s, ev.prompt_id) end
end

function H.pause_requested(s, ev)
  if not ev.pause_id then return end
  local p = get_pause(s, ev.pause_id)
  pause_common(s, p, ev)
  fill(p, "requested_at", ev.ts)
  fill(p, "auto_resume_s", tonumber(ev.auto_resume_s))
end

function H.pause_hit(s, ev)
  if not ev.pause_id then return end
  local p = get_pause(s, ev.pause_id)
  pause_common(s, p, ev)
  if p.status == "REQUESTED" then p.status = "PAUSED" end
  fill(p, "hit_at", ev.ts)
  fill(p, "hit_via", ev.via)
  fill(p, "tool_use_id", ev.tool_use_id)
  fill(p, "deadline", ev.deadline)
end

--- 抜けた（hook の released / aborted、Neovim の resumed）。EXPIRED にも勝つ
local function release(s, p, ev, reason, from_hook)
  p.status = "RESUMED"
  p.end_reason = nil
  fill(p, "released_at", ev.ts)
  if from_hook then
    -- hook が自分で消した（期限・上限・SIGTERM）ならその理由。ファイルが消えた（user）なら Neovim の理由を残す
    if HOOK_OWN_REASON[reason] or not p.release_reason or not p._nvim_reason then p.release_reason = reason end
    p._hook = true
    if ev.waited_ms then p.waited_ms = tonumber(ev.waited_ms) end
  else
    p._nvim_reason = true
    if not p._hook or not HOOK_OWN_REASON[p.release_reason] then p.release_reason = reason end
  end
end

function H.pause_released(s, ev)
  if not ev.pause_id then return end
  local p = get_pause(s, ev.pause_id)
  pause_common(s, p, ev)
  release(s, p, ev, ev.reason or "user", true)
  if type(ev.steer_ids) == "table" and type(ev.steer_ids[1]) == "string" then fill(p, "steer_id", ev.steer_ids[1]) end
end

function H.pause_resumed(s, ev)
  if not ev.pause_id then return end
  local p = get_pause(s, ev.pause_id)
  pause_common(s, p, ev)
  release(s, p, ev, ev.reason or "user", false)
  if type(ev.steer_id) == "string" then p.steer_id = ev.steer_id end
end

function H.pause_aborted(s, ev)
  if not ev.pause_id then return end
  local p = get_pause(s, ev.pause_id)
  pause_common(s, p, ev)
  if p._hook and p.status == "RESUMED" then return end -- もう抜けた記録がある
  release(s, p, ev, "aborted", true)
end

function H.pause_expired(s, ev)
  local p = ev.pause_id and s.pauses and s.pauses[ev.pause_id]
  if not p or not LIVE_PAUSE[p.status] then return end
  p.status = "EXPIRED"
  p.ended_at = ev.ts
  p.end_reason = ev.reason
end

function H.gate_set(s, ev)
  s.gate = ev.on == true
end

-- ---------- 制御（controls。DESIGN-v0.2-controls §4.6）----------
--   s.controls       = { [id] = c }   明細。id は "w:…"（包み）/ "p:…"（権限）/ "h:…"（transcript で見た hook）
--   s.control_order  = { id, … }      届いた順
--   s.control_tool   = { [tool_use_id] = { id, … } }
--   s.control_counts = { ["<agent>\0<name>\0<pid>"] = { agent_id, name, prompt_id, p, b, a, e, t, u, n, lines, ms_sum, ms_max,
--                        ms_pass } }  ms_pass は通過（p）の回だけの時間の合計
--                      包み越しの hook の数（.cnt から events.lua が作る。events.jsonl には書かない）
--   s.control_gone   = { ["<agent>\0<class>\0<pid>"] = n }  明細を捨てた分の数
--   s.ctl_seen       = { [id] = true }  transcript から拾って記録した id（読み直しても二重に書かないため）

-- 判定 → 印の組（§2）。表に無い判定は unknown。仕組みが自動で下した判定（検査の hook・権限）だけの表
--   agentmap 自身の制御（関門・一時停止・修正指示。判定 held / pass / fix / not_held）は、どの判定でも
--   組 "own"（本人の操作）になり、✓ ✗ ? … には数えない（2026-11-28 本人の決定：縁は自動の判定だけ）
M.CONTROL_CLASS = {
  pass = "pass",
  block = "block", deny = "block",
  ask = "unknown", error = "unknown", aborted = "unknown", unknown = "unknown", cancelled = "unknown",
}
M.OWN_CLASS = "own"
-- 明細を run ごとに何件まで持つか（config の controls.keep。events.lua が読み込みの前に合わせる）
M.controls_keep = 500
local CTL_LIVE_MAX = 15 * 60 -- 秒。始まったまま終わりの記録が無い hook を「実行中」とみなす長さ
local CTL_FIELDS = { "kind", "wrapped", "name", "agent_id", "hook_event", "tool_name", "tool_use_id", "target", "cmd",
  "verdict", "via", "by", "sub", "reason", "note", "exit", "signal", "ms", "timeout_ms", "changed_input" }
local CNT_FIELDS = { "p", "b", "a", "e", "t", "u", "n", "lines", "ms_sum", "ms_max", "ms_pass" }

local function ctl_bump(s) s.ctl_rev = (s.ctl_rev or 0) + 1 end

--- 明細の印の組（live は始まって終わっていない hook。時間切れ・箱の終わりの判断は control_live）
local function ctl_class(c)
  if c.kind == "agentmap" then return M.OWN_CLASS end
  if c.verdict == nil then return c.live and "live" or "unknown" end
  return M.CONTROL_CLASS[c.verdict] or "unknown"
end

--- 同じ tool_use_id に包み越しの「止めた」があれば、transcript で見た hook の拒否（h:<tool_use_id>）は二重なので隠す
local function ctl_shadow(s, tuid)
  if not tuid or not s.control_tool or not s.control_tool[tuid] then return end
  local wrapped_block = false
  for _, id in ipairs(s.control_tool[tuid]) do
    local c = s.controls[id]
    if c and c.wrapped == true and c.verdict == "block" then wrapped_block = true end
  end
  local h = s.controls["h:" .. tuid]
  if h and h.wrapped == false then h.shadowed = wrapped_block or nil end
end

--- 古い明細を捨てる（pass から、無ければ一番古いもの）。数は control_gone に残す
local function ctl_trim(s)
  local keep = math.max(1, tonumber(M.controls_keep) or 500)
  local order = s.control_order
  while #order > keep do
    local pick
    for i, id in ipairs(order) do
      local c = s.controls[id]
      if c and c.verdict == "pass" then pick = i break end
    end
    pick = pick or 1
    local id = table.remove(order, pick)
    local c = s.controls[id]
    s.controls[id] = nil
    s.controls_dropped = (s.controls_dropped or 0) + 1
    if c then
      -- 包み越しの hook の数は .cnt（control_counts）が正本なので、ここでは足さない
      if not c.wrapped and not c.shadowed then
        local key = (c.agent_id or "ROOT") .. "\0" .. ctl_class(c) .. "\0" .. (c.prompt_id or "")
        s.control_gone = s.control_gone or {}
        s.control_gone[key] = (s.control_gone[key] or 0) + 1
      end
      local list = c.tool_use_id and s.control_tool and s.control_tool[c.tool_use_id]
      if list then
        remove_value(list, id)
        if #list == 0 then s.control_tool[c.tool_use_id] = nil end
      end
    end
  end
end

--- 明細を探す。無ければ作る。あれば空いている項目だけ埋める
local function ctl_put(s, ev)
  local id = ev.control_id
  if type(id) ~= "string" or id == "" then return nil end
  s.controls = s.controls or {}
  s.control_order = s.control_order or {}
  s.control_tool = s.control_tool or {}
  local c = s.controls[id]
  if not c then
    c = { id = id, sources = {} }
    s.controls[id] = c
    s.control_order[#s.control_order + 1] = id
  end
  for _, k in ipairs(CTL_FIELDS) do fill(c, k, ev[k]) end
  if c.prompt_id == nil and ev.prompt_id then c.prompt_id = resolve_pid(s, ev.prompt_id) end
  if type(ev.source) == "string" then c.sources[ev.source] = true end
  -- ts は早い方
  if ev.ts then
    local a, b = secs(c.ts), secs(ev.ts)
    if not c.ts or (b and a and b < a) then c.ts = ev.ts end
  end
  if c.tool_use_id then
    local list = s.control_tool[c.tool_use_id] or {}
    s.control_tool[c.tool_use_id] = list
    if not contains(list, id) then list[#list + 1] = id end
    ctl_shadow(s, c.tool_use_id)
  end
  ctl_bump(s)
  return c
end

function H.control_started(s, ev)
  local c = ctl_put(s, ev)
  if not c then return end
  fill(c, "started_at", ev.ts)
  if c.verdict == nil then c.live = true end
  ctl_trim(s)
end

function H.control_recorded(s, ev)
  local c = ctl_put(s, ev)
  if not c then return end
  c.live = nil
  ctl_trim(s)
end

function H.control_seen(s, ev)
  local c = ctl_put(s, ev)
  if not c then return end
  c.live = nil
  s.ctl_seen = s.ctl_seen or {}
  if not s.ctl_seen[ev.control_id] then
    s.ctl_seen[ev.control_id] = true
    s.ctl_seen_n = (s.ctl_seen_n or 0) + 1
  end
  ctl_trim(s)
end

--- 包み越しの hook の数（.cnt の集計）。同じ鍵の値を置き換える（足し算にしない。何回当てても同じ）
---   ev.items = { { agent_id, name, prompt_id, p, b, a, e, t, u, n, lines, ms_sum, ms_max }, … }
function H.control_counts(s, ev)
  if type(ev.items) ~= "table" then return end
  s.control_counts = s.control_counts or {}
  local changed = false
  for _, it in ipairs(ev.items) do
    if type(it) == "table" and type(it.name) == "string" then
      local pid = it.prompt_id and resolve_pid(s, it.prompt_id) or nil
      local e = { agent_id = it.agent_id or "ROOT", name = it.name, prompt_id = pid }
      for _, k in ipairs(CNT_FIELDS) do e[k] = tonumber(it[k]) or 0 end
      local key = e.agent_id .. "\0" .. e.name .. "\0" .. (pid or "")
      if not vim.deep_equal(s.control_counts[key], e) then
        s.control_counts[key] = e
        changed = true
      end
    end
  end
  if changed then ctl_bump(s) end
end

function H.controls_scanned(s, ev)
  local a = ev.agent_id and s.agents[ev.agent_id]
  if not a then return end
  if a.ctl_scanned ~= true then ctl_bump(s) end
  a.ctl_scanned = true
  if ev.missing == true then a.ctl_missing = true end
end

function H.controls_truncated(s, ev)
  s.controls_truncated = true
  ctl_bump(s)
end

-- ---------- HUMAN CHECK（AskUserQuestion）----------

function H.check_asked(s, ev)
  if not ev.tool_use_id then return end
  local c = get_check(s, ev.tool_use_id)
  -- 記録が逆順で届いた（答えが先）ときは状態を変えず、空欄だけ埋める
  fill(c, "asked_at", ev.ts)
  check_common(s, c, ev)
end

function H.check_answered(s, ev)
  if not ev.tool_use_id then return end
  local c = get_check(s, ev.tool_use_id)
  c.answers = ev.answers
  c.answered_at = ev.ts
  -- 答え優先：先に「答えないまま終わった」にしていても、答えが届いたら答え済みにする
  c.status = "ANSWERED"
  c.ended_at, c.end_reason, c.error_head = nil, nil, nil
  check_common(s, c, ev)
end

function H.check_abandoned(s, ev)
  local c = ev.tool_use_id and s.checks and s.checks["check:" .. ev.tool_use_id]
  if not c or c.status ~= "WAITING" then return end
  abandon(c, ev.ts, "tool_failed")
  c.error_head = ev.reason
end

function H.check_updated(s, ev)
  local c = ev.tool_use_id and s.checks and s.checks["check:" .. ev.tool_use_id]
  if not c then return end
  fill(c, "lead", ev.lead)
end

--- Workflow ツールで Workflow が始まった（まとめ役の箱を作り、呼んだ側の下に付ける）
function H.workflow_started(s, ev)
  if not ev.wf_id then return end
  local w = get_or_create(s, "wf:" .. ev.wf_id)
  fill(w, "started_at", ev.ts)
  fill(w, "tool_use_id", ev.tool_use_id)
  fill(w, "wf_name", ev.name)
  fill(w, "task", ev.task)
  fill(w, "summary", ev.summary)
  w.resume_of = ev.resume_of or w.resume_of
  tag(s, w, ev.prompt_id, ev.ts)
  if ev.parent_id then set_parent(s, w, ev.parent_id, "workflow_tool") end
end

function H.review_submitted(s, ev)
  local a = s.agents[ev.agent_id]
  if not a then return end
  local cur = cur_attempt(a) or open_attempt(a, a.started_at)
  cur.submitted_at = ev.ts
  cur.note = ev.note
  a.status = "REVIEW"
  a.review_count = a.review_count + 1
end

function H.review_result(s, ev)
  local a = s.agents[ev.agent_id]
  if not a then return end
  local cur = cur_attempt(a) or open_attempt(a, a.started_at)
  if not cur.submitted_at then
    cur.submitted_at = ev.ts
    a.review_count = a.review_count + 1
  end
  cur.verdict = ev.verdict
  cur.decided_by = ev.decided_by
  cur.reason = ev.reason
  cur.decided_at = ev.ts
  cur.proposed_by = ev.proposed_by
  cur.proposed_verdict = ev.proposed_verdict
  cur.rubric_version = ev.rubric_version
  if ev.verdict == "PASS" then
    a.status = "DONE"
  elseif ev.verdict == "RETRY" then
    a.status = "REWORK"
    a.rework_count = a.rework_count + 1
  elseif ev.verdict == "ESCALATE" then
    a.status = "REVIEW"
    a.escalated_to = ev.escalate_to or a.parent_id
    cur.escalate_to = a.escalated_to
  end
end

function H.rework_started(s, ev)
  local a = s.agents[ev.agent_id]
  if not a then return end
  start_rework(s, a, ev.ts, ev.retry_of, ev.trigger or "user")
end

-- ---------- 集計 ----------

local function recount(s)
  local c = { agents = 0, done = 0, running = 0, review = 0, rework = 0, failed = 0, pending = 0, unknown_parent = 0 }
  local wfs = {}
  for _, id in ipairs(s.order) do
    local a = s.agents[id]
    if a and a.kind == "workflow" then
      wfs[#wfs + 1] = a
    elseif a and id ~= "ROOT" then
      c.agents = c.agents + 1
      local k = a.status:lower()
      c[k] = (c[k] or 0) + 1
      if not a.parent_id then c.unknown_parent = c.unknown_parent + 1 end
    end
  end
  -- 答え待ちの HUMAN CHECK が残っている流れ（流れの状態を決める前に数える）
  local waiting_in = {}
  for _, cid in ipairs(s.check_order or {}) do
    local ck = s.checks and s.checks[cid]
    if ck and ck.status == "WAITING" then waiting_in[ck.prompt_id or ""] = true end
  end
  if type(s.flows) == "table" then
    -- 流れごとの Agent 数と状態
    local cnt, active = {}, {}
    for _, id in ipairs(s.order) do
      local a = s.agents[id]
      local pid = a and id ~= "ROOT" and a.kind ~= "workflow" and a.prompt_id
      if pid then
        cnt[pid] = (cnt[pid] or 0) + 1
        if ACTIVE[a.status] then active[pid] = true end
      end
    end
    local rs = s.agents.ROOT and s.agents.ROOT.status
    for _, f in ipairs(s.flows) do
      f.agents = cnt[f.id] or 0
      if rs == "FAILED" or rs == "REWORK" or rs == "REVIEW" then
        f.status = rs
      else
        -- 人の答え待ちが残っている間は終わっていない（子を裏で動かすと、親の Stop が質問より先に来るため）
        f.status = (active[f.id] or waiting_in[f.id] or not f.ended_at) and "RUNNING" or "DONE"
      end
    end
    c.flows = #s.flows
  end
  local np = 0
  for _ in pairs(s.phantoms or {}) do np = np + 1 end
  c.phantoms = np
  -- HUMAN CHECK：総数・答え待ちの数（全体と流れごと）と、流れの中での通し番号 n（聞いた順）
  c.checks, c.waiting = 0, 0
  local fw, groups, gorder = {}, {}, {}
  for i, cid in ipairs(s.check_order or {}) do
    local ck = s.checks and s.checks[cid]
    if ck then
      c.checks = c.checks + 1
      local key = ck.prompt_id or ""
      if ck.status == "WAITING" then
        c.waiting = c.waiting + 1
        fw[key] = (fw[key] or 0) + 1
      end
      if not groups[key] then groups[key] = {}; gorder[#gorder + 1] = key end
      local g = groups[key]
      g[#g + 1] = { c = ck, t = secs(ck.asked_at), i = i }
    end
  end
  for _, key in ipairs(gorder) do
    local g = groups[key]
    table.sort(g, function(x, y)
      if x.t and y.t and x.t ~= y.t then return x.t < y.t end
      if (x.t == nil) ~= (y.t == nil) then return x.t ~= nil end -- 聞いた時刻の無いものは後ろ
      return x.i < y.i
    end)
    for n, x in ipairs(g) do x.c.n = n end
  end
  for _, f in ipairs(type(s.flows) == "table" and s.flows or {}) do f.waiting = fw[f.id] or 0 end
  -- 修正指示：総数・未配達の数と、流れの中での通し番号 n（頼んだ順）
  c.steers, c.steers_pending = 0, 0
  local sgroups, sorder = {}, {}
  for i, sid in ipairs(s.steer_order or {}) do
    local st = s.steers and s.steers[sid]
    if st then
      c.steers = c.steers + 1
      if st.status == "PENDING" then c.steers_pending = c.steers_pending + 1 end
      local key = st.prompt_id or ""
      if not sgroups[key] then sgroups[key] = {}; sorder[#sorder + 1] = key end
      local g = sgroups[key]
      g[#g + 1] = { st = st, t = secs(st.requested_at), i = i }
    end
  end
  for _, key in ipairs(sorder) do
    local g = sgroups[key]
    table.sort(g, function(x, y)
      if x.t and y.t and x.t ~= y.t then return x.t < y.t end
      if (x.t == nil) ~= (y.t == nil) then return x.t ~= nil end
      return x.i < y.i
    end)
    for n, x in ipairs(g) do x.st.n = n end
  end
  -- 一時停止：総数・止まっている数・置いただけの数、宛先の箱の一覧と生きている 1 件、流れの中での通し番号 n
  c.pauses, c.paused, c.pause_requested = 0, 0, 0
  for _, id in ipairs(s.order) do
    local a = s.agents[id]
    if a then a.pauses, a.pause = nil, nil end
  end
  local pgroups, porder = {}, {}
  for i, pid in ipairs(s.pause_order or {}) do
    local p = s.pauses and s.pauses[pid]
    if p then
      c.pauses = c.pauses + 1
      if p.status == "PAUSED" then c.paused = c.paused + 1 end
      if p.status == "REQUESTED" then c.pause_requested = c.pause_requested + 1 end
      local owner = p.owner_id or p.agent_id
      local a = owner and s.agents[owner]
      if a then
        a.pauses = a.pauses or {}
        a.pauses[#a.pauses + 1] = pid
        if LIVE_PAUSE[p.status] and owner == p.agent_id then a.pause = pid end
      end
      local key = p.prompt_id or ""
      if not pgroups[key] then pgroups[key] = {}; porder[#porder + 1] = key end
      local g = pgroups[key]
      g[#g + 1] = { p = p, t = secs(p.requested_at or p.hit_at), i = i }
    end
  end
  for _, key in ipairs(porder) do
    local g = pgroups[key]
    table.sort(g, function(x, y)
      if x.t and y.t and x.t ~= y.t then return x.t < y.t end
      if (x.t == nil) ~= (y.t == nil) then return x.t ~= nil end
      return x.i < y.i
    end)
    for n, x in ipairs(g) do x.p.n = n end
  end
  -- Workflow のまとめ役：状態と時刻は中の Agent から決める
  for _, w in ipairs(wfs) do
    local kids = {}
    for _, x in ipairs(w.children) do
      if s.agents[x] then kids[#kids + 1] = s.agents[x] end
    end
    local active, failed = false, 0
    local st0, fin0 = nil, nil
    for _, k in ipairs(kids) do
      if ACTIVE[k.status] then active = true end
      if k.status == "FAILED" then failed = failed + 1 end
      local t = secs(k.started_at)
      if t and (not st0 or t < st0[1]) then st0 = { t, k.started_at } end
      local f = secs(k.finished_at)
      if f and (not fin0 or f > fin0[1]) then fin0 = { f, k.finished_at } end
    end
    if active then
      w.status = "RUNNING"
    elseif #kids == 0 then
      w.status = s.ended_at and "DONE" or "RUNNING"
    elseif failed == #kids then
      w.status = "FAILED"
    else
      w.status = "DONE"
    end
    w.first_at = st0 and st0[2] or nil
    local started = w.started_at or w.first_at
    w.finished_at = (w.status ~= "RUNNING" and fin0) and fin0[2] or nil
    w.elapsed_ms = (started and w.finished_at) and elapsed(started, w.finished_at) or nil
  end
  s.counts = c
end

--- Apply one event (broken records are ignored).
--- 1 件足す（壊れた記録は無視する）
function M.apply(s, ev)
  if type(ev) ~= "table" then return s end
  local h = H[ev.event]
  -- 包み越しの hook の数（.cnt の集計）は記録ではないので、run の始まりや時刻には効かせない
  if h and ev.event == "control_counts" then
    pcall(h, s, ev)
    return s
  end
  if h then
    local r = s.agents.ROOT
    if r.status == "PENDING" and ev.event ~= "run_ended" then
      r.status = "RUNNING"
      if #r.attempts == 0 then open_attempt(r, ev.ts) end
      r.started_at = r.started_at or ev.ts
    end
    s.started_at = s.started_at or ev.ts
    local ok = pcall(h, s, ev)
    if not ok then s.bad_events = (s.bad_events or 0) + 1 end
  end
  if type(ev.seq) == "number" and ev.seq > s.last_seq then s.last_seq = ev.seq end
  s.updated_at = ev.ts or s.updated_at
  recount(s)
  return s
end

--- Build the state from all events (time order; hooks before events at the same time).
--- 記録の全部から状態を作る。時刻順（同じ時刻なら hooks → events、その中はファイル順）
function M.reduce(events, run_id)
  local list = {}
  for i, ev in ipairs(events or {}) do
    list[i] = { ev = ev, t = util.parse_iso(ev.ts) or 0, fo = ev._fo or 0, i = i }
  end
  table.sort(list, function(a, b)
    if a.t ~= b.t then return a.t < b.t end
    if a.fo ~= b.fo then return a.fo < b.fo end
    return a.i < b.i
  end)
  local rid = run_id
  if not rid then
    for _, x in ipairs(list) do if x.ev.run_id then rid = x.ev.run_id break end end
  end
  local s = M.new(rid)
  for _, x in ipairs(list) do M.apply(s, x.ev) end
  recount(s)
  return s
end

-- ---------- 指示ごとの流れを見る ----------

--- Id of the newest flow that has at least one agent, or nil.
--- いちばん新しく始まった流れ（Agent が 1 つ以上あるもの）の id。無ければ nil
function M.latest_flow_id(s)
  if type(s) ~= "table" or type(s.flows) ~= "table" then return nil end
  local best, bt, bn
  for _, f in ipairs(s.flows) do
    if (f.agents or 0) > 0 then
      local t, n = secs(f.started_at) or 0, f.n or 0
      if not best or t > bt or (t == bt and n > bn) then best, bt, bn = f.id, t, n end
    end
  end
  return best
end

--- Find a flow by a prefix of its prompt_id (only when unique).
--- prompt_id の先頭の数文字から流れを探す（候補が 1 つのときだけ）
function M.flow_by_prefix(s, prefix)
  if type(s) ~= "table" or type(s.flows) ~= "table" or not prefix or prefix == "" then return nil end
  local hit
  for _, f in ipairs(s.flows) do
    if f.id:sub(1, #prefix) == prefix then
      if hit then return nil end
      hit = f
    end
  end
  return hit
end

--- A display copy of the state that contains only one flow (the original is not changed).
--- 1 つの流れだけを取り出した「見せる用」の状態を作る（元の状態は変えない）
---   ROOT は指示の本文を題名にした写し。Agent の番号は流れの中で 1 から振り直す。
---   Agent の id はそのままなので、レビューなどの記録は元の状態に向けて書ける。
function M.flow_view(s, flow_id)
  local f = s and flow_of(s, flow_id)
  if not f then return nil end
  local members, is_member = {}, {}
  for _, id in ipairs(s.order) do
    local a = s.agents[id]
    -- どの指示のものか分からない Agent は、隠さずにどの流れにも出す（hooks の記録なら起きない）
    if a and id ~= "ROOT" and (a.prompt_id == flow_id or a.prompt_id == nil) then
      members[#members + 1] = id
      is_member[id] = true
    end
  end
  table.sort(members, function(x, y)
    local ix, iy = s.agents[x].index or 1e9, s.agents[y].index or 1e9
    if ix ~= iy then return ix < iy end
    return x < y
  end)
  local function copy(a)
    local c = {}
    for k, v in pairs(a) do c[k] = v end
    local ch = {}
    for _, x in ipairs(a.children or {}) do
      if is_member[x] then ch[#ch + 1] = x end
    end
    c.children = ch
    return c
  end
  local v = {}
  for k, val in pairs(s) do v[k] = val end
  v.flows, v.prompt_alias, v.flow_seq, v.phantoms = nil, nil, nil, nil
  v.agents, v.order = {}, { "ROOT" }
  local n = 0
  for _, id in ipairs(members) do
    local c = copy(s.agents[id])
    if c.kind ~= "workflow" then
      n = n + 1
      c.index = n
    end
    v.agents[id] = c
    v.order[#v.order + 1] = id
  end
  v.next_index = n + 1
  -- HUMAN CHECK：この流れのものだけ写す。箱を付ける先（owner）が流れの外なら ROOT に付け替えた写しにする
  local in_flow = {}
  v.checks, v.check_order = {}, {}
  for _, cid in ipairs(s.check_order or {}) do
    local ck = s.checks and s.checks[cid]
    -- どの指示のものか分からない check は、Agent と同じく隠さずにどの流れにも出す
    if ck and (ck.prompt_id == flow_id or ck.prompt_id == nil) then
      local cc = {}
      for k, val in pairs(ck) do cc[k] = val end
      if cc.owner_id ~= "ROOT" and not is_member[cc.owner_id] then cc.owner_id = "ROOT" end
      if cc.agent_id and not is_member[cc.agent_id] then cc.agent_id = nil end
      v.checks[cid] = cc
      v.check_order[#v.check_order + 1] = cid
      in_flow[cid] = true
    end
  end
  local function flow_checks(id)
    local out = {}
    for _, cid in ipairs(v.check_order) do
      if v.checks[cid].owner_id == id then out[#out + 1] = cid end
    end
    return out
  end
  for _, id in ipairs(members) do
    if v.agents[id].checks then v.agents[id].checks = flow_checks(id) end
  end
  -- 修正指示：この流れのもの（流れの分からないものも）だけ写す。宛先が流れの外なら ROOT に付けた写し
  v.steers, v.steer_order = {}, {}
  for _, sid in ipairs(s.steer_order or {}) do
    local st = s.steers and s.steers[sid]
    if st and (st.prompt_id == nil or resolve_pid(s, st.prompt_id) == flow_id) then
      local sc = {}
      for k, val in pairs(st) do sc[k] = val end
      local target = sc.agent_id
      sc.owner_id = (target == "ROOT" or is_member[target]) and target or "ROOT"
      v.steers[sid] = sc
      v.steer_order[#v.steer_order + 1] = sid
    end
  end
  local function flow_steers(id)
    local out = {}
    for _, sid in ipairs(v.steer_order) do
      if v.steers[sid].owner_id == id then out[#out + 1] = sid end
    end
    return out
  end
  for _, id in ipairs(members) do
    local list = flow_steers(id)
    v.agents[id].steers = #list > 0 and list or nil
  end
  -- 一時停止：修正指示と同じ（宛先が流れの外なら ROOT に付けた写し。生きている 1 件は宛先そのものの箱だけ）
  v.pauses, v.pause_order = {}, {}
  for _, pid in ipairs(s.pause_order or {}) do
    local p = s.pauses and s.pauses[pid]
    if p and (p.prompt_id == nil or resolve_pid(s, p.prompt_id) == flow_id) then
      local pc = {}
      for k, val in pairs(p) do pc[k] = val end
      local target = pc.agent_id
      pc.owner_id = (target == "ROOT" or is_member[target]) and target or "ROOT"
      v.pauses[pid] = pc
      v.pause_order[#v.pause_order + 1] = pid
    end
  end
  -- 制御：この流れのもの（prompt_id がこの流れか、無いもの）。子の箱は 1 つの流れにしか属さないので全部。
  --   明細の表は写しを作らず参照（DESIGN-v0.2-controls §4.6）。流れの外の子の分は写さない
  local function ctl_in(agent_id, pid)
    agent_id = agent_id or "ROOT"
    if agent_id ~= "ROOT" then return is_member[agent_id] == true end
    return pid == nil or pid == "" or resolve_pid(s, pid) == flow_id
  end
  v.controls, v.control_order, v.control_tool, v.control_counts, v.control_gone = {}, {}, {}, {}, {}
  for _, id in ipairs(s.control_order or {}) do
    local c = s.controls and s.controls[id]
    if c and ctl_in(c.agent_id, c.prompt_id) then
      v.controls[id] = c
      v.control_order[#v.control_order + 1] = id
      if c.tool_use_id then
        local list = v.control_tool[c.tool_use_id] or {}
        v.control_tool[c.tool_use_id] = list
        list[#list + 1] = id
      end
    end
  end
  for key, e in pairs(s.control_counts or {}) do
    if type(e) == "table" and ctl_in(e.agent_id, e.prompt_id) then v.control_counts[key] = e end
  end
  for key, n in pairs(s.control_gone or {}) do
    local aid, _, pid = key:match("^(.-)%z(.-)%z(.*)$")
    if aid and ctl_in(aid, pid) then v.control_gone[key] = n end
  end
  local r = copy(s.agents.ROOT)
  r.checks = flow_checks("ROOT")
  local rs = flow_steers("ROOT")
  r.steers = #rs > 0 and rs or nil
  -- ROOT の手順表（Task ツール）は、この流れで作った・状態を変えた項目だけ（id はセッション通しなので流れをまたいで残る）
  if type(r.tasks) == "table" then
    local T = { order = {}, items = {} }
    for _, tid in ipairs(r.tasks.order or {}) do
      local it = r.tasks.items and r.tasks.items[tid]
      local hit = false
      for pid in pairs(it and it.prompts or {}) do
        if resolve_pid(s, pid) == flow_id then hit = true end
      end
      if hit then
        T.order[#T.order + 1] = tid
        T.items[tid] = it
      end
    end
    r.tasks = #T.order > 0 and T or nil
  end
  -- ROOT の手順の目印（## Steps）は、一覧を書いた時刻がこの流れの間にあるものだけ
  if type(r.steps) == "table" then
    local lt = secs(r.steps.listed_at)
    local owner
    for _, fl in ipairs(s.flows) do
      local st0 = secs(fl.started_at)
      if lt and st0 and st0 <= lt and (not owner or st0 >= secs(owner.started_at)) then owner = fl end
    end
    if not owner or owner.id ~= flow_id then r.steps = nil end
  end
  if f.prompt_head then
    r.task, r.prompt_head = f.prompt_head, f.prompt_head
  end
  r.started_at = f.started_at
  r.status = f.status or "RUNNING"
  -- 人の答え待ちで RUNNING のままの流れは、親の Stop の時刻を終わりとして出さない（経過時間が止まって見えるため）
  r.finished_at = f.ended_at
  if r.status == "RUNNING" and (f.waiting or 0) > 0 then r.finished_at = nil end
  r.last_head = f.last_head -- この指示の番の最後の返事（無ければ空）
  r.elapsed_ms = (f.ended_at and r.status ~= "RUNNING") and elapsed(f.started_at, f.ended_at) or nil
  v.agents.ROOT = r
  v.title = f.prompt_head or require("agentmap.i18n").t("common.no_prompt")
  v.started_at = f.started_at
  if r.status == "RUNNING" then
    v.ended_at, v.end_reason = nil, nil
  else
    v.ended_at = f.ended_at or s.ended_at
  end
  v.flow = {
    id = f.id, n = f.n, total = #s.flows, prompt_head = f.prompt_head,
    started_at = f.started_at, ended_at = f.ended_at, agents = n,
  }
  -- 写しの元（run 全体）。transcript を読む残りの数は run 全体で数える（ui.scan_controls が run 全体を読むため。
  -- 写しの ROOT は流れの状態で DONE になり、run の ROOT が RUNNING の間は読まれないので、写しで数えると減らない）
  v.run_whole = s.run_whole or s
  recount(v)
  return v
end

-- ---------- 見る道具 ----------

local function by_index_cmp(s)
  return function(x, y)
    local a, b = s.agents[x], s.agents[y]
    return (a and a.index or 1e9) < (b and b.index or 1e9)
  end
end

--- Child ids in display-number order ("UNKNOWN_PARENT" lists agents without a known parent).
--- 子の id 一覧（番号順）。id = "UNKNOWN_PARENT" なら親の分からない Agent
function M.children(s, id)
  local out = {}
  if id == "UNKNOWN_PARENT" then
    for _, x in ipairs(s.order) do
      local a = s.agents[x]
      if a and x ~= "ROOT" and not a.parent_id then out[#out + 1] = x end
    end
  else
    local a = s.agents[id]
    if not a then return out end
    for _, x in ipairs(a.children) do if s.agents[x] then out[#out + 1] = x end end
  end
  table.sort(out, by_index_cmp(s))
  return out
end

--- Ancestor ids, nearest first; ends with "UNKNOWN_PARENT" when the parent is unknown.
--- 親をたどった id 一覧（近い順。自分は含まない）。親が分からなければ "UNKNOWN_PARENT" で終わる
function M.parent_chain(s, id)
  local out, seen = {}, { [id] = true }
  local a = s.agents[id]
  while a and a.id ~= "ROOT" do
    local p = a.parent_id
    if not p then out[#out + 1] = "UNKNOWN_PARENT" break end
    if seen[p] then break end
    seen[p] = true
    out[#out + 1] = p
    a = s.agents[p]
  end
  return out
end

--- Agent with display number `n` (0 is ROOT).
--- 表示番号から Agent を探す（0 は ROOT）
function M.by_index(s, n)
  n = tonumber(n)
  if not n then return nil end
  for _, id in ipairs(s.order) do
    local a = s.agents[id]
    if a and a.index == n then return a end
  end
  return nil
end

--- Progress { done, total, pct } when the agent has children, else nil.
--- 進み具合：子がいるときだけ { done, total, pct }。いなければ nil
function M.progress(s, id)
  local ch = M.children(s, id)
  if #ch == 0 then return nil end
  local done = 0
  for _, x in ipairs(ch) do
    if s.agents[x].status == "DONE" then done = done + 1 end
  end
  return { done = done, total = #ch, pct = math.floor(100 * done / #ch) }
end

--- Number of descendants (for the collapsed [+n] mark).
--- 子孫の数（折りたたみ表示の [+n] 用）
function M.descendants_count(s, id)
  local n, seen = 0, { [id] = true }
  local function walk(x)
    for _, c in ipairs(M.children(s, x)) do
      if not seen[c] then
        seen[c] = true
        n = n + 1
        walk(c)
      end
    end
  end
  walk(id)
  return n
end

--- Rows to show in order { {id, depth, collapsed_count?}, ... }.
--- 表示する順の一覧 { {id, depth, collapsed_count?}, ... }
--- view_root から下だけ。collapsed_set[id] が true の Agent は子を出さない
function M.visible_tree(s, view_root, collapsed_set)
  view_root = view_root or "ROOT"
  collapsed_set = collapsed_set or {}
  local out, seen = {}, {}
  local function walk(id, depth)
    if seen[id] then return end
    seen[id] = true
    local item = { id = id, depth = depth }
    out[#out + 1] = item
    if collapsed_set[id] then
      local n = M.descendants_count(s, id)
      if n > 0 then item.collapsed_count = n end
      return
    end
    for _, c in ipairs(M.children(s, id)) do walk(c, depth + 1) end
  end
  if view_root == "UNKNOWN_PARENT" or s.agents[view_root] then walk(view_root, 0) end
  return out
end

--- Top-level entries: ROOT, plus UNKNOWN_PARENT when needed.
--- 図のいちばん上に並べるもの：ROOT と、親の分からない Agent があれば UNKNOWN_PARENT
function M.roots(s)
  local r = { "ROOT" }
  if #M.children(s, "UNKNOWN_PARENT") > 0 then r[2] = "UNKNOWN_PARENT" end
  return r
end

--- Summary of the whole run.
--- run 全体のまとめ
function M.summary(s)
  recount(s)
  local c = vim.deepcopy(s.counts)
  local reviews, reworks = 0, 0
  for _, id in ipairs(s.order) do
    local a = s.agents[id]
    if a then
      reviews = reviews + (a.review_count or 0)
      reworks = reworks + (a.rework_count or 0)
    end
  end
  c.reviews, c.reworks = reviews, reworks
  c.status = s.agents.ROOT and s.agents.ROOT.status or "PENDING"
  c.started_at, c.ended_at = s.started_at, s.ended_at
  c.elapsed_ms = s.ended_at and elapsed(s.started_at, s.ended_at) or nil
  c.title = s.title
  return c
end

--- Ids of the HUMAN CHECKs attached after a box, in the order asked.
--- その箱（Agent / ROOT）の後ろに付く HUMAN CHECK の id 一覧（聞いた順。実在するものだけ）
function M.checks_of(s, id)
  local a = s and s.agents and s.agents[id]
  local out = {}
  if not a or type(a.checks) ~= "table" then return out end
  local pos = {}
  for i, cid in ipairs(s.check_order or {}) do pos[cid] = i end
  for _, cid in ipairs(a.checks) do
    if s.checks and s.checks[cid] then out[#out + 1] = cid end
  end
  table.sort(out, function(x, y)
    local tx, ty = secs(s.checks[x].asked_at), secs(s.checks[y].asked_at)
    if tx and ty and tx ~= ty then return tx < ty end
    if (tx == nil) ~= (ty == nil) then return tx ~= nil end
    return (pos[x] or 0) < (pos[y] or 0)
  end)
  return out
end

--- Progress facts of a box: its step list (Task tools first, then "## Steps" marks), or nil when it has none.
---   { source = "tasks"|"steps", n = all steps, k = finished steps,
---     cur = { started_at = ts|nil, text = "…" }|nil  -- the running step (in_progress, else the first unfinished)
---     all_done_at = ts|nil }                          -- when every step was finished (k == n)
--- 進み具合の事実（DESIGN-v0.2 §2.2）。数字は計算しない（progress.lua が使う材料）
function M.progress_facts(s, id)
  local a = s and s.agents and s.agents[id]
  if not a then return nil end
  local T = type(a.tasks) == "table" and a.tasks or nil
  if T and #(T.order or {}) > 0 then
    local n, k, cur, last_done = 0, 0, nil, nil
    local first_open
    for _, tid in ipairs(T.order) do
      local it = T.items and T.items[tid]
      if it then
        n = n + 1
        if it.status == "completed" then
          k = k + 1
          local d = it.done_at
          if d and (not last_done or (secs(d) or 0) > (secs(last_done) or 0)) then last_done = d end
        else
          if it.status == "in_progress" then
            local st0 = it.started_at or it.created_at
            if not cur or (secs(st0) or math.huge) < (secs(cur.started_at) or math.huge) then
              cur = { started_at = st0, text = it.active_form or it.subject }
            end
          end
          first_open = first_open or it
        end
      end
    end
    if n == 0 then return nil end
    if not cur and first_open then
      -- 実行中の印が無い：済んでいない最初の項目。始まりは直前に済んだ時刻（無ければ作られた時刻）
      cur = { started_at = first_open.started_at or last_done or first_open.created_at,
        text = first_open.active_form or first_open.subject }
    end
    return { source = "tasks", n = n, k = k, cur = cur, all_done_at = (k == n) and last_done or nil }
  end
  local S = type(a.steps) == "table" and a.steps or nil
  if S and #(S.items or {}) > 0 then
    local n, k, cur, last_done = #S.items, 0, nil, nil
    for _, it in ipairs(S.items) do
      if it.done_at then
        k = k + 1
        if not last_done or (secs(it.done_at) or 0) > (secs(last_done) or 0) then last_done = it.done_at end
      end
    end
    for _, it in ipairs(S.items) do
      if not it.done_at then
        cur = { started_at = it.started_at or last_done or S.listed_at, text = it.text }
        break
      end
    end
    return { source = "steps", n = n, k = k, cur = cur, all_done_at = (k == n) and last_done or nil }
  end
  return nil
end

--- Steering instruction ids shown on a box, in the order requested (existing ones only).
--- その箱（Agent / ROOT）宛ての修正指示の id 一覧（頼んだ順）
function M.steers_of(s, id)
  local out = {}
  if not s or type(s.steers) ~= "table" then return out end
  local pos = {}
  for i, sid in ipairs(s.steer_order or {}) do
    local st = s.steers[sid]
    if st and (st.owner_id or st.agent_id) == id then
      out[#out + 1] = sid
      pos[sid] = i
    end
  end
  table.sort(out, function(x, y)
    local tx, ty = secs(s.steers[x].requested_at), secs(s.steers[y].requested_at)
    if tx and ty and tx ~= ty then return tx < ty end
    if (tx == nil) ~= (ty == nil) then return tx ~= nil end
    return pos[x] < pos[y]
  end)
  return out
end

--- Number of PENDING steering instructions for a box.
--- その箱宛ての未配達の修正指示の数
function M.pending_steers(s, id)
  local n = 0
  for _, sid in ipairs(M.steers_of(s, id)) do
    if s.steers[sid].status == "PENDING" then n = n + 1 end
  end
  return n
end

--- Number of relayed instructions for a box (via = "relay") that the main agent has not passed on yet:
--- no relayed_at, not EXPIRED / CANCELLED (DESIGN-v0.1.2-steer2 §6.4; used for the box mark and notices).
---@return integer
function M.relay_pending(s, id)
  local n = 0
  for _, sid in ipairs(M.steers_of(s, id)) do
    local st = s.steers[sid]
    if st.via == "relay" and not st.relayed_at and st.status ~= "EXPIRED" and st.status ~= "CANCELLED" then n = n + 1 end
  end
  return n
end

--- Steering instruction by id, or nil.
function M.steer_of(s, sid)
  return s and s.steers and s.steers[sid] or nil
end

--- Pause ids of a box (Agent or ROOT), in the order requested.
---@return string[]
function M.pauses_of(s, id)
  local out = {}
  if not s or type(s.pauses) ~= "table" then return out end
  local pos = {}
  for i, pid in ipairs(s.pause_order or {}) do
    local p = s.pauses[pid]
    if p and (p.owner_id or p.agent_id) == id then
      out[#out + 1] = pid
      pos[pid] = i
    end
  end
  table.sort(out, function(x, y)
    local px, py = s.pauses[x], s.pauses[y]
    local tx, ty = secs(px.requested_at or px.hit_at), secs(py.requested_at or py.hit_at)
    if tx and ty and tx ~= ty then return tx < ty end
    if (tx == nil) ~= (ty == nil) then return tx ~= nil end
    return pos[x] < pos[y]
  end)
  return out
end

--- The live pause (REQUESTED or PAUSED) of an agent, or nil.
---@return table|nil
function M.pause_of(s, id)
  if not s or type(s.pauses) ~= "table" then return nil end
  local a = s.agents and s.agents[id]
  local p = a and a.pause and s.pauses[a.pause]
  if p and LIVE_PAUSE[p.status] then return p end
  for i = #(s.pause_order or {}), 1, -1 do
    local q = s.pauses[s.pause_order[i]]
    if q and q.agent_id == id and LIVE_PAUSE[q.status] then return q end
  end
  return nil
end

--- Pause by id, or nil.
function M.pause_by_id(s, pid)
  return s and s.pauses and s.pauses[pid] or nil
end

--- True when a PAUSED pause was hit at the end of its agent (SubagentStop / Stop, or PreToolUse:SubagentHandback
--- for a sub-agent that reports through that tool, DESIGN-v0.1.2-handback §3.4). At SubagentStop / Stop the
--- collector writes the ordinary stop record before it waits, so the agent already looks DONE while the hook
--- still holds its end.
---@return boolean
function M.held_at_end(p)
  local via = p and p.hit_via
  return p ~= nil and p.status == "PAUSED"
    and (via == "SubagentStop" or via == "Stop" or via == "PreToolUse:SubagentHandback")
end

--- Whether a sub-agent likely reports through SubagentHandback (DESIGN-v0.1.2-handback §3.4): a.handback is
--- true (one of the three marks was seen), or nothing is known yet (a.handback == nil) and the run's
--- permission mode is "auto" and the agent is not a fork. Always false for ROOT.
---@param s table state
---@param a table|string agent or agent id
---@return boolean
function M.handback_likely(s, a)
  if type(a) == "string" then a = s and s.agents and s.agents[a] end
  if type(a) ~= "table" or a.id == "ROOT" then return false end
  if a.handback == true then return true end
  return a.handback == nil and type(s) == "table" and s.permission_mode == "auto" and a.agent_type ~= "fork"
end

--- Status shown on a box: "GATE" / "PAUSED" while a hook holds the agent (kind gate / pause), else a.status.
--- a.status itself is not changed (progress, elapsed time and the light keep working). A pause held at the
--- end shows even though the stop record already made the agent DONE.
---@return string|nil
function M.display_status(s, id)
  local a = s and s.agents and s.agents[id]
  if not a then return nil end
  local p = M.pause_of(s, id)
  if p and p.status == "PAUSED" and (not CLOSED[a.status] or M.held_at_end(p)) then
    return p.kind == "gate" and "GATE" or "PAUSED"
  end
  return a.status
end

--- Milliseconds an agent spent paused: the sum of (released_at or now) - hit_at over its PAUSED / RESUMED
--- pauses (waited_ms when there is no hit time). For subtracting from the time-based progress estimate.
---@param now? number epoch seconds (default os.time())
---@return integer
function M.paused_ms(s, id, now)
  if not s or type(s.pauses) ~= "table" then return 0 end
  now = now or os.time()
  local total = 0
  for _, pid in ipairs(s.pause_order or {}) do
    local p = s.pauses[pid]
    if p and p.agent_id == id and (p.status == "PAUSED" or p.status == "RESUMED") then
      local h = secs(p.hit_at)
      if h then
        local r = p.status == "PAUSED" and now or (secs(p.released_at) or now)
        total = total + math.max(0, r - h) * 1000
      elseif p.waited_ms then
        total = total + math.max(0, tonumber(p.waited_ms) or 0)
      end
    end
  end
  return math.floor(total + 0.5)
end

--- HUMAN CHECK by id, or nil.
--- HUMAN CHECK を id から引く。無ければ nil
function M.check_of(s, cid)
  return s and s.checks and s.checks[cid] or nil
end

-- ---------- 制御の問い合わせ（DESIGN-v0.2-controls §4.6。W2・W3 が使う契約）----------

local function head_chars(str, n)
  if type(str) ~= "string" then return nil end
  str = str:gsub("[\r\n]+", " ")
  return brief.clip(str, n)
end

--- 修正指示がどう届いたか（記録から分かる分だけ）: "end"（終わり際。Stop / SubagentStop の block）/
--- "tool"（道具の直前。PreToolUse の deny / context）/ "relay"（親経由）/ "terminal"（端末に打った）/ nil（分からない）
function M.steer_delivery(st)
  if type(st) ~= "table" then return nil end
  if st.via == "relay" then return "relay" end
  if st.mode == "block" then return "end" end
  if st.mode == "deny" or st.mode == "context" then return "tool" end
  if st.via == "terminal" or st.delivered_via == "terminal" or st.delivered_via == "UserPromptSubmit" then return "terminal" end
  return nil
end

--- agentmap 自身の制御（関門・一時停止・修正指示。§3.4）を s.pauses / s.steers から作る。記録は足さない
---   箱 id を渡せばその箱の分だけ、nil なら全部の箱の分。組はどれも "own"（本人の操作。✓ ✗ ? には数えない）
---   修正指示の分（name = "steer"、関門の「直す」）には steer_id と delivery（M.steer_delivery）を付ける
local function agentmap_controls(s, id)
  local out = {}
  local used = {}
  for _, pid in ipairs(s.pause_order or {}) do
    local p = s.pauses and s.pauses[pid]
    if p and p.steer_id then used[p.steer_id] = true end
  end
  for _, pid in ipairs(s.pause_order or {}) do
    local p = s.pauses and s.pauses[pid]
    local owner = p and (p.owner_id or p.agent_id)
    if p and owner and (id == nil or owner == id) then
      local c = { id = "a:pause:" .. pid, kind = "agentmap", name = p.kind or "pause", agent_id = owner,
        prompt_id = p.prompt_id, tool_use_id = p.tool_use_id, sources = { state = true } }
      if p.status == "PAUSED" then
        c.verdict, c.ts = "held", p.hit_at
      elseif p.status == "RESUMED" and p.hit_at and not p.steer_id then
        c.verdict, c.ts, c.reason, c.ms = "pass", p.hit_at, p.release_reason, tonumber(p.waited_ms)
      elseif p.status == "RESUMED" and p.hit_at and p.steer_id then
        local st = s.steers and s.steers[p.steer_id]
        c.verdict, c.ts, c.ms = "fix", p.hit_at, tonumber(p.waited_ms)
        c.reason = head_chars(st and st.text, 120)
        c.steer_id, c.delivery = p.steer_id, M.steer_delivery(st)
      else
        c = nil -- REQUESTED / EXPIRED（止まらなかった）は出さない
      end
      if c then out[#out + 1] = c end
    end
  end
  for _, sid in ipairs(s.steer_order or {}) do
    local st = s.steers and s.steers[sid]
    local owner = st and (st.owner_id or st.agent_id)
    if st and owner and (id == nil or owner == id) and st.status == "DELIVERED" and not used[sid] and st.kind ~= "notice" then
      local c = { id = "a:steer:" .. sid, kind = "agentmap", name = "steer", agent_id = owner, prompt_id = st.prompt_id,
        ts = st.delivered_at, tool_use_id = st.tool_use_id, sources = { state = true },
        steer_id = sid, delivery = M.steer_delivery(st) }
      if st.held == false then
        c.verdict, c.reason = "not_held", st.held_reason
      else
        c.verdict, c.reason = "fix", head_chars(st.text, 120)
      end
      out[#out + 1] = c
    end
  end
  return out
end

--- Whether a hook that started (and has no end record) is still running: started less than 15 minutes ago
--- and its box has not ended.
---@param now? number epoch seconds (default os.time())
---@return boolean
function M.control_live(s, c, now)
  if type(c) ~= "table" or not c.live or c.verdict ~= nil then return false end
  now = now or os.time()
  local t = secs(c.started_at or c.ts)
  if t and now - t > CTL_LIVE_MAX then return false end
  local a = s and s.agents and s.agents[c.agent_id or "ROOT"]
  if a and CLOSED[a.status] then return false end
  return true
end

--- Class of one control item: "pass" | "block" | "unknown" | "live" for what a check hook or a permission
--- decided (a stale live hook counts as unknown), "own" for AgentMap's own gate / pause / instruction.
function M.control_class(s, c, now)
  local k = ctl_class(c)
  if k == "live" and not M.control_live(s, c, now) then return "unknown" end
  return k
end

-- pass〜total は仕組みが自動で下した判定だけ。own は本人の操作（関門・一時停止・修正指示）の件数、
-- own_rows はその name（gate / pause / steer）ごとの件数
local function zero() return { pass = 0, block = 0, unknown = 0, live = 0, total = 0, rows = {}, own = 0, own_rows = {} } end
local OWN_ORDER = { gate = 1, pause = 2, steer = 3 }

-- 集計の控え（state ごと。弱参照なので state を捨てれば消える。state には入れない）
local ctl_cache = setmetatable({}, { __mode = "k" })

--- 全部の箱ぶんの集計を作る（§4.6 の数え方）
---   包み越しの hook は control_counts から、それ以外（権限・包んでいない hook）は明細と control_gone から。
---   agentmap 自身の制御（本人の操作）は own / own_rows にだけ数える（s.pauses / s.steers から作る分なので、
---   控え state.json の形は変わらない。SV は 13 のまま）
local function ctl_build(s, now)
  local boxes = {}
  local rowmaps = {}
  local function box(id)
    id = id or "ROOT"
    if not boxes[id] then
      boxes[id] = zero()
      rowmaps[id] = {}
    end
    return boxes[id], rowmaps[id]
  end
  local function row(id, key, init)
    local _, rm = box(id)
    local r = rm[key]
    if not r then
      r = { key = key, kind = init.kind, wrapped = init.wrapped, name = init.name, by = init.by, hook_event = init.hook_event,
        pass = 0, block = 0, unknown = 0, live = 0, _ms_sum = 0, _ms_n = 0, _msp_sum = 0, _msp_n = 0 }
      rm[key] = r
    end
    return r
  end
  local function row_key(c)
    if c.kind == "permission" then return "permission:" .. tostring(c.by or "other"), { kind = "permission", by = c.by or "other" } end
    if c.wrapped then return "hook:" .. tostring(c.name), { kind = "hook", wrapped = true, name = c.name } end
    -- command の記録が無い hook は合図の名前で分ける（名前を "?" にすると判定なしの印と紛れる）
    local nm = c.name or c.cmd
    if nm then return "hook~:" .. nm, { kind = "hook", wrapped = false, name = nm } end
    return "hook~:\0" .. tostring(c.hook_event or ""), { kind = "hook", wrapped = false, hook_event = c.hook_event }
  end
  local function last(r, c, k)
    if k == "pass" then return end
    local t = secs(c.ts)
    if not r._last_t or (t and t >= r._last_t) then
      r._last_t, r.last_reason, r.last_ts, r.last_class = t or r._last_t, c.reason, c.ts, k
    end
  end
  -- 包み越しの hook の数
  for _, e in pairs(s.control_counts or {}) do
    if type(e) == "table" then
      local b = box(e.agent_id)
      local r = row(e.agent_id, "hook:" .. tostring(e.name), { kind = "hook", wrapped = true, name = e.name })
      local p, bl, u = e.p or 0, e.b or 0, (e.a or 0) + (e.e or 0) + (e.t or 0) + (e.u or 0)
      r.pass, r.block, r.unknown = r.pass + p, r.block + bl, r.unknown + u
      b.pass, b.block, b.unknown = b.pass + p, b.block + bl, b.unknown + u
      r._ms_sum, r._ms_n = r._ms_sum + (e.ms_sum or 0), r._ms_n + (e.n or 0)
      r._msp_sum, r._msp_n = r._msp_sum + (e.ms_pass or 0), r._msp_n + p
      r.ms_max = math.max(r.ms_max or 0, e.ms_max or 0)
    end
  end
  -- 明細
  local items = {}
  for _, id in ipairs(s.control_order or {}) do
    local c = s.controls and s.controls[id]
    if c and not c.shadowed then items[#items + 1] = c end
  end
  -- 本人の操作（関門・一時停止・修正指示）は別の組。✓ ✗ ? … にも rows にも入れない
  local own_maps = {}
  for _, c in ipairs(agentmap_controls(s, nil)) do
    local b = box(c.agent_id)
    local aid = c.agent_id or "ROOT"
    own_maps[aid] = own_maps[aid] or {}
    local nm = tostring(c.name or "?")
    local r = own_maps[aid][nm]
    if not r then
      r = { key = "agentmap:" .. nm, kind = "agentmap", name = nm, n = 0 }
      own_maps[aid][nm] = r
      b.own_rows[#b.own_rows + 1] = r
    end
    r.n = r.n + 1
    b.own = b.own + 1
  end
  for _, c in ipairs(items) do
    local k = M.control_class(s, c, now)
    local key, init = row_key(c)
    local b = box(c.agent_id)
    local r = row(c.agent_id, key, init)
    if c.wrapped then
      -- 包み越しの hook は数を .cnt から取る。明細から足すのは「実行中」だけ（.cnt は終わってから書かれる）
      if k == "live" then
        r.live, b.live = r.live + 1, b.live + 1
      elseif c.verdict == nil then
        -- 始まったまま 15 分を過ぎた・箱が終わった：終わりの記録（.cnt）が無いので判定なしに数える
        r.unknown, b.unknown = r.unknown + 1, b.unknown + 1
      end
      last(r, c, k)
    else
      r[k], b[k] = r[k] + 1, b[k] + 1
      if c.ms then
        r._ms_sum, r._ms_n = r._ms_sum + c.ms, r._ms_n + 1
        if k == "pass" then r._msp_sum, r._msp_n = r._msp_sum + c.ms, r._msp_n + 1 end
        r.ms_max = math.max(r.ms_max or 0, c.ms)
      end
      last(r, c, k)
    end
  end
  -- 明細を捨てた分の数
  for key, n in pairs(s.control_gone or {}) do
    local aid, cls = key:match("^(.-)%z(.-)%z")
    if aid and type(n) == "number" then
      local b = box(aid)
      if cls == "live" then cls = "unknown" end
      if b[cls] then b[cls] = b[cls] + n end
    end
  end
  -- 仕上げ：行を並べ、合計を出す
  local totals = zero()
  totals.boxes = {}
  totals.own_boxes = {}
  local allrows = {}
  local all_own = {}
  local function sort_own(list)
    table.sort(list, function(x, y)
      local ox, oy = OWN_ORDER[x.name] or 9, OWN_ORDER[y.name] or 9
      if ox ~= oy then return ox < oy end
      return x.name < y.name
    end)
  end
  local ids = {}
  for id in pairs(boxes) do ids[#ids + 1] = id end
  local function idx_of(id)
    local a = s.agents and s.agents[id]
    return (id == "ROOT" and 0) or (a and a.index) or 1e9
  end
  table.sort(ids, function(x, y)
    local ix, iy = idx_of(x), idx_of(y)
    if ix ~= iy then return ix < iy end
    return x < y
  end)
  local function sort_rows(list)
    table.sort(list, function(x, y)
      if x.block ~= y.block then return x.block > y.block end
      local tx, ty = x.pass + x.block + x.unknown + x.live, y.pass + y.block + y.unknown + y.live
      if tx ~= ty then return tx > ty end
      return x.key < y.key
    end)
  end
  local function finish(r)
    r.ms_avg = r._ms_n > 0 and math.floor(r._ms_sum / r._ms_n + 0.5) or nil
    -- 通過の回だけの平均（時間切れの回を入れない。詳細の「passes」の行が使う）
    r.ms_pass_avg = r._msp_n > 0 and math.floor(r._msp_sum / r._msp_n + 0.5) or nil
    r._ms_sum, r._ms_n, r._msp_sum, r._msp_n, r._last_t, r.last_class = nil, nil, nil, nil, nil, nil
  end
  for _, id in ipairs(ids) do
    local b, rm = boxes[id], rowmaps[id]
    b.total = b.pass + b.block + b.unknown + b.live
    for _, r in pairs(rm) do
      -- run 全体の行（同じ鍵を足し合わせる）
      local ar = allrows[r.key]
      if not ar then
        ar = { key = r.key, kind = r.kind, wrapped = r.wrapped, name = r.name, by = r.by, hook_event = r.hook_event,
          pass = 0, block = 0, unknown = 0, live = 0, _ms_sum = 0, _ms_n = 0, _msp_sum = 0, _msp_n = 0 }
        allrows[r.key] = ar
      end
      ar.pass, ar.block, ar.unknown, ar.live = ar.pass + r.pass, ar.block + r.block, ar.unknown + r.unknown, ar.live + r.live
      ar._ms_sum, ar._ms_n = ar._ms_sum + r._ms_sum, ar._ms_n + r._ms_n
      ar._msp_sum, ar._msp_n = ar._msp_sum + r._msp_sum, ar._msp_n + r._msp_n
      if r.ms_max then ar.ms_max = math.max(ar.ms_max or 0, r.ms_max) end
      local rt = r._last_t
      if r.last_ts and (not ar._last_t or (rt and rt >= ar._last_t)) then
        ar._last_t, ar.last_reason, ar.last_ts = rt or ar._last_t, r.last_reason, r.last_ts
      end
      b.rows[#b.rows + 1] = r
    end
    for _, r in ipairs(b.rows) do finish(r) end
    sort_rows(b.rows)
    for _, k in ipairs({ "pass", "block", "unknown", "live" }) do totals[k] = totals[k] + b[k] end
    if b.total > 0 then
      totals.boxes[#totals.boxes + 1] = { id = id, pass = b.pass, block = b.block, unknown = b.unknown, live = b.live }
    end
    sort_own(b.own_rows)
    for _, r in ipairs(b.own_rows) do
      local ar = all_own[r.name]
      if not ar then
        ar = { key = r.key, kind = "agentmap", name = r.name, n = 0 }
        all_own[r.name] = ar
        totals.own_rows[#totals.own_rows + 1] = ar
      end
      ar.n = ar.n + r.n
    end
    totals.own = totals.own + b.own
    if b.own > 0 then totals.own_boxes[#totals.own_boxes + 1] = { id = id, own = b.own } end
  end
  sort_own(totals.own_rows)
  for _, r in pairs(allrows) do
    finish(r)
    totals.rows[#totals.rows + 1] = r
  end
  sort_rows(totals.rows)
  totals.total = totals.pass + totals.block + totals.unknown + totals.live
  return { boxes = boxes, totals = totals }
end

--- 集計の控えを引く。(last_seq, ctl_rev, 明細の数, 一時停止・修正指示の数, updated_at, 分) が変わったときだけ作り直す
local function ctl_agg(s, now)
  now = now or os.time()
  local sig = table.concat({
    tostring(s.last_seq), tostring(s.ctl_rev), tostring(#(s.control_order or {})),
    tostring(#(s.pause_order or {})), tostring(#(s.steer_order or {})), tostring(s.updated_at),
    tostring(math.floor(now / 60)),
  }, "|")
  local hit = ctl_cache[s]
  if hit and hit.sig == sig then return hit.agg end
  local agg = ctl_build(s, now)
  ctl_cache[s] = { sig = sig, agg = agg }
  return agg
end

--- Control items of one box (s.controls plus agentmap's own gates / pauses / instructions), newest first.
--- filter "own" keeps only agentmap's own (class "own"); "pass" / "block" / "unknown" never include them.
---@param opts? { filter?: "all"|"pass"|"block"|"unknown"|"own", now?: number }
---@return table[] items (shadowed items are left out)
function M.controls_of(s, id, opts)
  opts = opts or {}
  local out = {}
  if type(s) ~= "table" then return out end
  id = id or "ROOT"
  local filter = opts.filter or "all"
  local pos = {}
  local function add(c, i)
    if filter ~= "all" and M.control_class(s, c, opts.now) ~= filter then return end
    out[#out + 1] = c
    pos[c] = i
  end
  for i, cid in ipairs(s.control_order or {}) do
    local c = s.controls and s.controls[cid]
    if c and not c.shadowed and (c.agent_id or "ROOT") == id then add(c, i) end
  end
  local base = #(s.control_order or {})
  for i, c in ipairs(agentmap_controls(s, id)) do add(c, base + i) end
  table.sort(out, function(x, y)
    local tx, ty = secs(x.ts), secs(y.ts)
    if tx and ty and tx ~= ty then return tx > ty end
    if (tx == nil) ~= (ty == nil) then return tx ~= nil end
    return pos[x] > pos[y]
  end)
  return out
end

--- Counts for one box: { pass, block, unknown, live, total, rows = { {key, kind, wrapped, name, by, pass, block,
--- unknown, live, ms_avg, ms_pass_avg, ms_max, last_reason, last_ts}, … }, own, own_rows = { {key, kind, name, n}, … } }
--- (rows: most blocks first). pass … total and rows hold only what a check hook or a permission decided;
--- AgentMap's own gates / pauses / instructions (the user's actions) are only in own / own_rows.
function M.control_summary(s, id, now)
  if type(s) ~= "table" then return zero() end
  local b = ctl_agg(s, now).boxes[id or "ROOT"]
  return b or zero()
end

--- Counts for the whole state passed in (a flow view counts only its flow): same shape as control_summary
--- plus boxes = { { id, pass, block, unknown, live }, … } (boxes with at least one automatic verdict) and
--- own_boxes = { { id, own }, … } (boxes with at least one gate / pause / instruction of the user's).
function M.control_totals(s, now)
  if type(s) ~= "table" then
    local z = zero()
    z.boxes, z.own_boxes = {}, {}
    return z
  end
  return ctl_agg(s, now).totals
end

--- One control item by id ("w:…" / "p:…" / "h:…", or "a:pause:<id>" / "a:steer:<id>" for agentmap's own).
function M.control_by_id(s, cid)
  if type(s) ~= "table" or type(cid) ~= "string" then return nil end
  if s.controls and s.controls[cid] then return s.controls[cid] end
  if cid:sub(1, 2) == "a:" then
    for _, c in ipairs(agentmap_controls(s, nil)) do
      if c.id == cid then return c end
    end
  end
  return nil
end

--- 終わっていて transcript をまだ読み切っていない箱か（events.scan_controls と同じ判断）
function M.ctl_needs_scan(a)
  return type(a) == "table" and a.kind ~= "workflow" and not a.placeholder and CLOSED[a.status] == true
    and a.ctl_scanned ~= true
end

--- Number of ended boxes whose transcript has not been read for controls yet (in the whole run, also when
--- given a flow_view copy).
---@return integer
function M.controls_unscanned(s)
  if type(s) == "table" and type(s.run_whole) == "table" then s = s.run_whole end -- 流れの写しなら run 全体
  local n = 0
  for _, id in ipairs(type(s) == "table" and s.order or {}) do
    if M.ctl_needs_scan(s.agents[id]) then n = n + 1 end
  end
  return n
end

--- Status label such as "[DONE]".
--- "[DONE]" のような状態の札
function M.status_tag(agent)
  return "[" .. ((agent and agent.status) or "PENDING") .. "]"
end

return M
