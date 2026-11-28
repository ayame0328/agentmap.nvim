-- ============================================================
--  test_check_provider.lua … HUMAN CHECK と「任せた理由・報告」を Claude の記録から読む部分（providers/claude.lua, events.lua）
--    normalize_hook（AskUserQuestion の Pre/Post/Failure、Agent の brief、SubagentStop の report）
--    agent_report / agent_notes / agent_batches の lead・ask_lead
--    backfill（transcript からの取り込み）と enrich（後読み）
--  Claude のフォルダは使わない。transcript は fixtures を一時フォルダに写して読む。
--  実行: nvim --headless --clean -u tests/minimal_init.lua -l tests/test_check_provider.lua
-- ============================================================
local t = require("t")
local claude = require("agentmap.providers.claude")
local state = require("agentmap.state")
local config = require("agentmap.config")

local FIX = vim.g.agentmap_test_dir .. "/fixtures"
local SID = "ask00000-0000-0000-0000-000000000001"
local SLUG = "-tmp-agentmap-test-ask"
local REPORT_ASK = "## 要確認\n- 今の作業: orders.sql の拡張\n- 止まっている所: テストの範囲が決まらない\n- 確認したいこと: テストはどこまで書きますか？\n- 選択肢:\n  1. 単体のみ → tests/ に追加して終了\n  2. 結合まで → seed を作ってから実装"

local function dec(line) return vim.json.decode(line, { luanil = { object = true, array = true } }) end
local HOOK_LINES = vim.fn.readfile(FIX .. "/hooks_ask.jsonl")
local HOOKS = {}
for i, l in ipairs(HOOK_LINES) do HOOKS[i] = dec(l) end

local function by_event(evs, name)
  local out = {}
  for _, e in ipairs(evs) do if e.event == name then out[#out + 1] = e end end
  return out
end

-- ---------- 1. normalize_hook ----------
local pre = claude.normalize_hook(HOOKS[9])
t.eq(#pre, 1, "PreToolUse(AskUserQuestion) → 1 件")
t.eq(pre[1].event, "check_asked", "check_asked")
t.eq(pre[1].tool_use_id, "toolu_Q", "tool_use_id")
t.eq(pre[1].asker_id, "ROOT", "agent_id が無ければ聞いた側 = ROOT")
t.eq(pre[1].prompt_id, HOOKS[9].prompt_id, "prompt_id が付く")
t.eq(pre[1].questions[1].multi, false, "multiSelect → multi")
t.eq(pre[1].questions[1].multiSelect, nil, "multiSelect の名前は残さない")
t.eq(pre[1].questions[1].options[2].label, "結合まで", "options")

local post = claude.normalize_hook(HOOKS[10])
t.eq(#post, 1, "PostToolUse(AskUserQuestion) → 1 件（tool_used は出さない）")
t.eq(post[1].event, "check_answered", "check_answered")
t.eq(post[1].answers, { ["実装：dbt model について：テストはどこまで書きますか？"] = "単体のみ" }, "answers")
t.eq(#post[1].questions, 1, "questions も付く")

local child = vim.deepcopy(HOOKS[9])
child.agent_id = "a7"
t.eq(claude.normalize_hook(child)[1].asker_id, "a7", "子が聞いたら asker_id = その子")

local fail = claude.normalize_hook({ session_id = SID, hook_event_name = "PostToolUseFailure", tool_name = "AskUserQuestion",
  tool_use_id = "toolu_Q", error_head = "User rejected", _ts = "2026-10-01T10:00:11.000Z" })
t.eq(#fail, 1, "PostToolUseFailure(AskUserQuestion) → 1 件")
t.eq(fail[1].event, "check_abandoned", "check_abandoned")
t.eq(fail[1].reason, "User rejected", "reason = error_head")

local spawn = claude.normalize_hook(HOOKS[3])
t.eq(spawn[1].brief, { purpose = "orders を拡張する", reason = "設計と実装を分けて並行で進めるため", expected = "orders.sql とテストが揃うこと" }, "agent_spawn_requested に brief")
local linked = by_event(claude.normalize_hook(HOOKS[5]), "agent_linked")
t.eq(linked[1].brief and linked[1].brief.reason, "設計と実装を分けて並行で進めるため", "agent_linked に brief")
local stop = claude.normalize_hook(HOOKS[7])
t.eq(stop[1].event, "agent_finished", "SubagentStop → agent_finished")
t.eq(stop[1].report, REPORT_ASK, "agent_finished に report（改行つき）")
local noreport = vim.deepcopy(HOOKS[7]); noreport.report = nil
t.eq(claude.normalize_hook(noreport)[1].report, nil, "report が無ければ付けない")

-- 長すぎる質問は brief.LIMITS で切る（transcript から読んだときと同じ上限）
local qs = claude.norm_questions({ { question = string.rep("あ", 400), header = "h", multiSelect = true,
  options = { {}, {}, {}, {}, {}, {}, { label = "7" } } } })
t.eq(vim.fn.strchars(qs[1].question), 300, "question は 300 文字")
t.eq(#qs[1].options, 6, "option は 6 個まで")
t.eq(qs[1].multi, true, "multi = true")

-- ---------- 2. agent_report ----------
local rep, kind = claude.agent_report(FIX .. "/agent_report.jsonl")
t.eq(rep, REPORT_ASK, "handback の message を取る")
t.eq(kind, "handback", "種類 = handback")
rep, kind = claude.agent_report(FIX .. "/agent_report_text.jsonl")
t.matches(rep, "^## 報告\n%- やったこと: models/orders.sql", "handback が無ければ最後の text")
t.eq(kind, "text", "種類 = text")
t.eq(claude.agent_report(FIX .. "/nope.jsonl"), nil, "ファイルが無ければ nil")

-- ---------- 3. agent_notes（差分読み・上限） ----------
local TMP = vim.fn.tempname()
vim.fn.mkdir(TMP, "p")
local child_lines = vim.fn.readfile(FIX .. "/agent_report.jsonl")
local np = TMP .. "/notes.jsonl"
local function write(path, lines, tail_partial)
  local f = io.open(path, "wb")
  f:write(table.concat(lines, "\n") .. "\n" .. (tail_partial or ""))
  f:close()
end
write(np, vim.list_slice(child_lines, 1, 5), child_lines[6]:sub(1, 30))
local idx = claude.agent_notes(np, nil)
local function summary(entries)
  local out = {}
  for _, e in ipairs(entries) do out[#out + 1] = e.kind == "note" and ("💬" .. e.text) or (e.tool .. " " .. (e.target or "")) end
  return out
end
t.eq(summary(idx.entries), { "💬まず既存のモデルを読みます", "Read /tmp/agentmap-test/ask/models/orders.sql" }, "1 回目：書き終わった行だけ")
write(np, child_lines)
idx = claude.agent_notes(np, idx)
t.eq(summary(idx.entries), {
  "💬まず既存のモデルを読みます", "Read /tmp/agentmap-test/ask/models/orders.sql",
  "💬次に tests/ を確認します", "Bash ls tests/", "Write /tmp/agentmap-test/ask/models/orders.sql",
  "💬テストの範囲が決まらないため確認を求めます", "💬Returned the report",
}, "2 回目：増えた分を足す（時刻順・handback は「報告を返しました」）")
t.eq(idx.entries[1].ts, "2026-10-01T10:00:04.800Z", "ts は transcript の時刻")
local again = claude.agent_notes(np, idx)
t.eq(#again.entries, 7, "増えていなければ同じ")
local small = claude.agent_notes(np, nil, { max = 3 })
t.eq(summary(small.entries), { "Write /tmp/agentmap-test/ask/models/orders.sql",
  "💬テストの範囲が決まらないため確認を求めます", "💬Returned the report" }, "上限を超えたら古いものから捨てる")
local size = vim.fn.getfsize(np)
local tail_only = claude.agent_notes(np, nil, { max_first = #child_lines[#child_lines] + #child_lines[#child_lines - 1] + 10 })
t.eq(summary(tail_only.entries), { "💬Returned the report" }, "大きいファイルは初回だけ末尾から（途中の行は捨てる）")
t.eq(tail_only.off, size, "読んだ位置はファイルの終わり")
-- 作業の経過の AskUserQuestion の行：質問文を出す（1 問目。複数なら「ほか n 問」）。中身が空の行にしない
t.eq(claude._tool_target("AskUserQuestion", { questions = { { question = "テストはどこまで書きますか？" } } }),
  "テストはどこまで書きますか？", "AskUserQuestion の対象 = 1 問目の質問文")
t.eq(claude._tool_target("AskUserQuestion", { questions = { { question = "Q1" }, { question = "Q2" }, { question = "Q3" } } }),
  "Q1 (+2 more)", "複数の質問は 1 問目＋ほか n 問")
t.eq(claude._tool_target("AskUserQuestion", { questions = {} }), nil, "質問が無ければ nil")
t.eq(claude._tool_target("AskUserQuestion", {}), nil, "questions が無ければ nil")
local pidx = claude.agent_notes(FIX .. "/transcript_ask.jsonl", nil)
local ask_entry
for _, e in ipairs(pidx.entries) do if e.tool == "AskUserQuestion" then ask_entry = e end end
t.eq(ask_entry and ask_entry.target, "実装：dbt model について：テストはどこまで書きますか？",
  "親（ROOT）の作業の経過：AskUserQuestion の行に質問文が出る")

-- ---------- 4. agent_batches の lead / ask_lead ----------
local pt_lines = vim.fn.readfile(FIX .. "/transcript_ask.jsonl")
local bp = TMP .. "/parent.jsonl"
write(bp, vim.list_slice(pt_lines, 1, 2)) -- text の行だけ（Agent の行はまだ）
local bidx = claude.agent_batches(bp, nil)
t.eq(bidx.lead.toolu_A, nil, "Agent の行がまだ無い → lead なし")
write(bp, pt_lines)
bidx = claude.agent_batches(bp, bidx)
t.eq(bidx.map.toolu_A, "msg_A", "map（batch）は今までどおり")
t.eq(bidx.lead.toolu_A, "設計の確認が要るので実装を任せます", "lead = 同じ返事の、前の行の text（別の行に分かれていても）")
t.eq(bidx.ask_lead.toolu_Q, "子が要確認で止まったので聞きます", "ask_lead")
t.eq(bidx.brief.toolu_A, { purpose = "orders を拡張する", reason = "設計と実装を分けて並行で進めるため", expected = "orders.sql とテストが揃うこと" },
  "brief = Agent 呼び出しの prompt から（収集係が【】を抜く前の run を後から埋めるため）")
t.eq(claude.first_prompt_brief(FIX .. "/agent_report.jsonl"),
  { purpose = "orders を拡張する", reason = "設計と実装を分けて並行で進めるため", expected = "orders.sql とテストが揃うこと" },
  "first_prompt_brief：子の transcript の最初の依頼文からも同じ brief")
t.eq(claude.first_prompt_brief(TMP .. "/none.jsonl"), nil, "first_prompt_brief：無いファイルは nil")
-- 別の返事の text は拾わない
local other = {}
for i, l in ipairs(pt_lines) do
  other[i] = (l:gsub('"id":"msg_C"', '"id":"msg_X"', 1))
  if l:find("toolu_Q", 1, true) and l:find('"tool_use"', 1, true) then other[i] = l end
end
local oidx = claude.agent_batches(TMP .. "/o.jsonl", nil)
write(TMP .. "/o.jsonl", other)
oidx = claude.agent_batches(TMP .. "/o.jsonl", nil)
t.eq(oidx.ask_lead.toolu_Q, nil, "直前の text が別の返事なら lead なし")

-- ---------- 5. backfill（transcript からの取り込み） ----------
local CDIR = TMP .. "/claude"
local base = CDIR .. "/projects/" .. SLUG
vim.fn.mkdir(base .. "/" .. SID .. "/subagents", "p")
write(base .. "/" .. SID .. ".jsonl", pt_lines)
write(base .. "/" .. SID .. "/subagents/agent-a2.jsonl", child_lines)
config.setup({ claude_config_dir = CDIR })
local evs = claude.backfill(SID, SLUG)
local ca = by_event(evs, "check_asked")
t.eq(#ca, 1, "backfill: check_asked 1 件")
t.eq(ca[1].tool_use_id, "toolu_Q", "check_asked の tool_use_id")
t.eq(ca[1].asker_id, "ROOT", "check_asked の asker")
t.eq(ca[1].lead, "子が要確認で止まったので聞きます", "check_asked に lead")
t.eq(ca[1].questions[1].header, "実装：dbt", "check_asked の questions")
local cans = by_event(evs, "check_answered")
t.eq(#cans, 1, "backfill: check_answered 1 件")
t.eq(cans[1].answers, { ["実装：dbt model について：テストはどこまで書きますか？"] = "単体のみ" }, "check_answered の answers")
local sr = by_event(evs, "agent_spawn_requested")
t.eq(sr[1].brief and sr[1].brief.expected, "orders.sql とテストが揃うこと", "spawn に brief（transcript の prompt 全文から）")
t.eq(sr[1].lead, "設計の確認が要るので実装を任せます", "spawn に lead")
t.eq(by_event(evs, "agent_linked")[1].brief.purpose, "orders を拡張する", "agent_linked に brief")
local fin
for _, e in ipairs(by_event(evs, "agent_finished")) do if e.agent_id == "a2" then fin = e end end
t.eq(fin and fin.report, REPORT_ASK, "子の agent_finished に report（handback）")
local tu = by_event(evs, "tool_used")
for _, e in ipairs(tu) do t.ok(e.tool_name ~= "AskUserQuestion", "AskUserQuestion は tool_used にしない") end
local bs = state.reduce(evs, SID)
local bc = bs.checks["check:toolu_Q"]
t.eq(bc and bc.status, "ANSWERED", "取り込んだ state：ANSWERED")
t.eq(bc and bc.agent_id, "a2", "取り込んだ state：a2 に結びつく")
t.eq(bs.agents.a2.brief_src, "transcript", "brief_src = transcript")
t.eq(bs.agents.a2.report_src, "transcript", "report_src = transcript")
t.eq(bs.agents.a2.lead, "設計の確認が要るので実装を任せます", "取り込んだ state：a2.lead")
t.eq(bs.agents.a2.ask.want, "テストはどこまで書きますか？", "取り込んだ state：a2.ask")

-- ---------- 6. enrich（後読み：lead・check.lead・report を 1 回だけ） ----------
t.run("enrich", function()
  local store = require("agentmap.store")
  local events = require("agentmap.events")
  local dir = store.run_dir(SLUG, SID)
  store.ensure(dir)
  local lines = {}
  for i, l in ipairs(HOOK_LINES) do
    local r = dec(l)
    if r.transcript_path then r.transcript_path = base .. "/" .. SID .. ".jsonl" end
    if r.agent_transcript_path then r.agent_transcript_path = base .. "/" .. SID .. "/subagents/agent-a2.jsonl" end
    r.report = nil -- 収集係が報告を同封できなかった場合
    if r.tool_input then r.tool_input.brief = nil end -- 収集係が【】を抜く前の版で記録された run
    if i <= 11 then lines[#lines + 1] = vim.json.encode(r) end -- SessionEnd の前まで
  end
  vim.fn.writefile(lines, dir .. "/hooks.jsonl")
  local run = events.load(dir)
  local s = run.state
  t.eq(s.agents.a2.report, nil, "hooks だけでは報告なし")
  t.eq(s.agents.a2.brief, nil, "hooks に brief が無ければ brief なし")
  t.eq(s.checks["check:toolu_Q"].link_source, "name", "報告が無くても名前（規則 1）で結びつく")
  events.enrich(run)
  t.eq(s.agents.a2.brief, { purpose = "orders を拡張する", reason = "設計と実装を分けて並行で進めるため", expected = "orders.sql とテストが揃うこと" },
    "enrich: brief を親の transcript の Agent 呼び出しから")
  t.eq(s.agents.a2.brief_src, "transcript", "enrich: brief_src = transcript")
  t.eq(s.agents.a2.lead, "設計の確認が要るので実装を任せます", "enrich: a2.lead")
  t.eq(s.checks["check:toolu_Q"].lead, "子が要確認で止まったので聞きます", "enrich: check.lead")
  t.eq(s.agents.a2.report, REPORT_ASK, "enrich: 報告を子の transcript から")
  t.eq(s.agents.a2.report_src, "transcript", "enrich: report_src = transcript")
  t.eq(s.agents.a2.ask and s.agents.a2.ask.want, "テストはどこまで書きますか？", "enrich: 報告から要確認を作る")
  t.eq(s.checks["check:toolu_Q"].agent_id, "a2", "結びつきはそのまま")
  local n1 = #vim.fn.readfile(dir .. "/events.jsonl")
  events.enrich(run)
  events.enrich(run)
  t.eq(#vim.fn.readfile(dir .. "/events.jsonl"), n1, "2 回目以降は何も書かない（1 回だけ）")
  local again = events.load(dir)
  t.eq(again.state.checks["check:toolu_Q"].lead, "子が要確認で止まったので聞きます", "記録に残る（開き直しても lead）")
  t.eq(again.state.agents.a2.brief and again.state.agents.a2.brief.purpose, "orders を拡張する", "記録に残る（開き直しても brief）")
end)

-- 親の transcript が読めない（Workflow の Agent など）ときは、子の transcript の最初の依頼文から brief
t.run("enrich: 子の transcript から brief", function()
  local store = require("agentmap.store")
  local events = require("agentmap.events")
  local SID2 = "ask00000-0000-0000-0000-000000000002"
  local dir = store.run_dir(SLUG, SID2)
  store.ensure(dir)
  vim.fn.mkdir(base .. "/" .. SID2 .. "/subagents", "p")
  write(base .. "/" .. SID2 .. "/subagents/agent-a2.jsonl", child_lines)
  local lines = {}
  for i, l in ipairs(HOOK_LINES) do
    local r = dec(l)
    r.session_id = SID2
    r.transcript_path = base .. "/missing-" .. SID2 .. ".jsonl" -- 親の transcript は無い
    if r.agent_transcript_path then r.agent_transcript_path = base .. "/" .. SID2 .. "/subagents/agent-a2.jsonl" end
    if r.tool_input then r.tool_input.brief = nil end
    if i <= 11 then lines[#lines + 1] = vim.json.encode(r) end
  end
  vim.fn.writefile(lines, dir .. "/hooks.jsonl")
  local run = events.load(dir)
  t.eq(run.state.agents.a2.brief, nil, "hooks だけでは brief なし")
  events.enrich(run)
  t.eq(run.state.agents.a2.brief, { purpose = "orders を拡張する", reason = "設計と実装を分けて並行で進めるため", expected = "orders.sql とテストが揃うこと" },
    "enrich: 親の transcript が無ければ子の transcript から brief")
  t.eq(run.state.agents.a2.lead, nil, "親の transcript が無いので lead は無いまま（推測しない）")
  local n1 = #vim.fn.readfile(dir .. "/events.jsonl")
  events.enrich(run)
  t.eq(#vim.fn.readfile(dir .. "/events.jsonl"), n1, "子の transcript を読むのは 1 回だけ")
end)

vim.fn.delete(TMP, "rf")
-- ---------- 手順表（Task ツール）と修正指示の配達の記録（v0.1.1） ----------
do
  local base = { session_id = SID, prompt_id = "pv2", _ts = "2026-10-04T09:00:00.000Z", _src = "claude_hook", _v = 1 }
  local function rec(t2) return vim.tbl_extend("force", base, t2) end
  local tc = claude.normalize_hook(rec({ hook_event_name = "PostToolUse", tool_name = "TaskCreate", tool_use_id = "tc",
    tool_input = { subject = "alpha", activeForm = "Doing alpha" }, tool_response = { task = { id = "1", subject = "alpha" } } }))
  t.eq(#tc, 2, "TaskCreate → tool_used + task_created")
  t.eq(tc[1].event, "tool_used", "TaskCreate is also counted as a tool")
  t.eq({ tc[2].event, tc[2].agent_id, tc[2].task_id, tc[2].subject, tc[2].active_form, tc[2].prompt_id },
    { "task_created", "ROOT", "1", "alpha", "Doing alpha", "pv2" }, "task_created fields (ROOT when no agent_id)")
  local nid = claude.normalize_hook(rec({ hook_event_name = "PostToolUse", tool_name = "TaskCreate", tool_use_id = "tc2",
    tool_input = { subject = "x" } }))
  t.eq(#nid, 1, "TaskCreate without task.id → tool_used only")
  local tu = claude.normalize_hook(rec({ hook_event_name = "PostToolUse", tool_name = "TaskUpdate", agent_id = "akid", tool_use_id = "tu",
    tool_input = { taskId = "1", status = "completed" }, tool_response = { taskId = "1", statusChange = { from = "in_progress", to = "completed" } } }))
  t.eq({ tu[2] and tu[2].event, tu[2] and tu[2].agent_id, tu[2] and tu[2].status_from, tu[2] and tu[2].status_to },
    { "task_updated", "akid", "in_progress", "completed" }, "task_updated (agent_id of a sub-agent kept)")
  t.eq(#claude.normalize_hook(rec({ hook_event_name = "PostToolUse", tool_name = "TaskUpdate", tool_use_id = "tu2",
    tool_input = { taskId = "2" } })), 1, "TaskUpdate without statusChange → tool_used only")
  local tl = claude.normalize_hook(rec({ hook_event_name = "PostToolUse", tool_name = "TaskList", tool_use_id = "tl",
    tool_input = {}, tool_response = { tasks = { { id = "1", subject = "alpha", status = "completed" }, { id = 2, status = "pending" } } } }))
  t.eq(tl[2] and tl[2].tasks, { { id = "1", subject = "alpha", status = "completed" }, { id = "2", status = "pending" } }, "task_listed tasks (ids as strings)")
  local sv = claude.normalize_hook(rec({ hook_event_name = "PreToolUse", tool_name = "Write", tool_use_id = "tw", agent_id = "akid",
    steer = { ids = { "akid-1", "akid-2" }, mode = "deny", target = "akid" } }))
  t.eq(#sv, 2, "steer line → one steer_delivered per id, nothing else")
  t.eq({ sv[1].event, sv[1].steer_id, sv[1].agent_id, sv[1].via, sv[1].tool_use_id, sv[1].mode, sv[1].src },
    { "steer_delivered", "akid-1", "akid", "PreToolUse:Write", "tw", "deny", "hook" }, "steer_delivered fields")
  local ss = claude.normalize_hook(rec({ hook_event_name = "SubagentStop", agent_id = "akid", steer = { ids = { "akid-3" }, mode = "block", target = "akid" } }))
  t.eq({ #ss, ss[1].event, ss[1].via }, { 1, "steer_delivered", "SubagentStop" }, "steer line on SubagentStop is not an agent_finished")
  -- 背景の子の終わりのお知らせ（<task-notification>）→ run_prompt（kind）＋ agent_notified（task-id = 子の id）
  local tn = claude.normalize_hook(rec({ hook_event_name = "UserPromptSubmit", kind = "task_notification",
    prompt_head = "<task-id>afeed000000000006</task-id> <status>completed</status>" }))
  t.eq(#tn, 2, "task notification → run_prompt + agent_notified")
  t.eq({ tn[1].event, tn[1].kind, tn[2].event, tn[2].agent_id, tn[2].status, tn[2].src },
    { "run_prompt", "task_notification", "agent_notified", "afeed000000000006", "completed", "hook" }, "agent_notified fields")
  t.eq(#claude.normalize_hook(rec({ hook_event_name = "UserPromptSubmit", prompt_head = "<task-id>x</task-id> please" })), 1,
    "a plain prompt that mentions task-id is not a notification (no kind)")
  t.eq(#claude.normalize_hook(rec({ hook_event_name = "UserPromptSubmit", kind = "task_notification", prompt_head = "<status>completed</status>" })), 1,
    "a notification without task-id → run_prompt only")
  -- 同期の Agent の戻り（親の PostToolUse）→ agent_finished に source = "parent"。子自身の SubagentStop には無い
  local pa = claude.normalize_hook(rec({ hook_event_name = "PostToolUse", tool_name = "Agent", tool_use_id = "ta", duration_ms = 5000,
    tool_input = { description = "sync" }, tool_response = { agentId = "asyncid", status = "completed" } }))
  local fin
  for _, e in ipairs(pa) do if e.event == "agent_finished" then fin = e end end
  t.eq(fin and fin.source, "parent", "agent_finished from the parent's PostToolUse(Agent) has source = parent")
  local bg = claude.normalize_hook(rec({ hook_event_name = "PostToolUse", tool_name = "Agent", tool_use_id = "tb",
    tool_input = { description = "bg" }, tool_response = { agentId = "bgid", status = "async_launched", isAsync = true } }))
  for _, e in ipairs(bg) do t.ok(e.event ~= "agent_finished", "a background launch is not a finish") end
  local own = claude.normalize_hook(rec({ hook_event_name = "SubagentStop", agent_id = "asyncid", last_head = "done" }))
  t.eq({ own[1].event, own[1].source }, { "agent_finished", nil }, "agent_finished from SubagentStop has no source")

  -- 一時停止の 3 種の行（DESIGN-v0.1.2-pause §5.1）：それぞれ 1 件だけ（tool_used / agent_finished を作らない）
  local ph = claude.normalize_hook(rec({ hook_event_name = "PreToolUse", tool_name = "Read", tool_use_id = "tr", agent_id = "akid",
    pause = { id = "akid-1791200000123", phase = "hit", kind = "pause", at = "next", target = "akid", deadline = "2026-10-05T12:10:06Z" } }))
  t.eq(#ph, 1, "pause hit line → one event")
  t.eq({ ph[1].event, ph[1].pause_id, ph[1].agent_id, ph[1].kind, ph[1].at, ph[1].via, ph[1].tool_use_id, ph[1].deadline, ph[1].prompt_id, ph[1].src },
    { "pause_hit", "akid-1791200000123", "akid", "pause", "next", "PreToolUse:Read", "tr", "2026-10-05T12:10:06Z", "pv2", "hook" },
    "pause_hit fields (via = event:tool)")
  local pr = claude.normalize_hook(rec({ hook_event_name = "SubagentStop", agent_id = "akid",
    pause = { id = "akid-2", phase = "released", target = "akid", reason = "user", waited_ms = 151034, steer_ids = { "akid-9" } } }))
  t.eq(#pr, 1, "pause released line on SubagentStop → one event (not agent_finished)")
  t.eq({ pr[1].event, pr[1].pause_id, pr[1].agent_id, pr[1].reason, pr[1].waited_ms, pr[1].steer_ids },
    { "pause_released", "akid-2", "akid", "user", 151034, { "akid-9" } }, "pause_released fields")
  local pa = claude.normalize_hook(rec({ hook_event_name = "Stop",
    pause = { id = "ROOT-3", phase = "aborted", target = "ROOT", waited_ms = 20000 } }))
  t.eq({ #pa, pa[1].event, pa[1].pause_id, pa[1].agent_id, pa[1].waited_ms }, { 1, "pause_aborted", "ROOT-3", "ROOT", 20000 },
    "pause_aborted fields (ROOT)")
  local pst = claude.normalize_hook(rec({ hook_event_name = "Stop", pause = { id = "ROOT-4", phase = "hit", kind = "pause", at = "next" } }))
  t.eq({ pst[1].agent_id, pst[1].via }, { "ROOT", "Stop" }, "pause hit on Stop: target falls back to ROOT, via = Stop")
  t.eq(#claude.normalize_hook(rec({ hook_event_name = "PreToolUse", tool_name = "Read", pause = { phase = "hit" } })), 0,
    "pause line without id → nothing")
  t.eq(#claude.normalize_hook(rec({ hook_event_name = "PreToolUse", tool_name = "Read", pause = { id = "x", phase = "odd" } })), 0,
    "unknown pause phase → nothing")
  -- 実物（fixtures/hooks_pause.jsonl：collector --pause が書いた行）を流すと pause_* だけになる
  local fx = io.open(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fixtures/hooks_pause.jsonl", "rb")
  if fx then
    local kinds = {}
    for line in fx:lines() do
      if line:match("%S") then
        local r = vim.json.decode(line)
        for _, e in ipairs(claude.normalize_hook(r)) do
          if r.pause then kinds[#kinds + 1] = e.event end
        end
      end
    end
    fx:close()
    local only = true
    for _, k in ipairs(kinds) do if not k:match("^pause_") then only = false end end
    t.ok(#kinds >= 3 and only, "fixtures/hooks_pause.jsonl: pause lines become pause_* events only (" .. #kinds .. ")")
  end
end

-- ---------- 親経由の修正指示：PostToolUse の SendMessage（v0.1.2。DESIGN-v0.1.2-steer2 §6.3） ----------
local S2 = {}
for i, l in ipairs(vim.fn.readfile(FIX .. "/hooks_steer2.jsonl")) do S2[i] = dec(l) end
t.eq(S2[6].tool_name, "SendMessage", "fixture hooks_steer2 の 6 行目は SendMessage")
local sm = claude.normalize_hook(S2[6])
t.eq(#sm, 2, "SendMessage → tool_used と message_sent の 2 件")
t.eq(sm[1].event, "tool_used", "1 件目は tool_used（今までどおり）")
t.eq(sm[1].tool_name, "SendMessage", "tool_used の tool_name")
t.eq(sm[2].event, "message_sent", "2 件目は message_sent")
t.eq(sm[2].agent_id, "ROOT", "送った側（agent_id の無い行）は ROOT")
t.eq(sm[2].to, "afeed000000000030", "to = 宛先の agent id")
t.eq(sm[2].head, "The word hello is outdated. The file a.txt must contain the word GOODBYE instead.", "head = 本文の先頭")
t.eq(sm[2].summary, "Change a.txt content to GOODBYE", "summary")
t.eq(sm[2].tool_use_id, "toolu_relay0000000000001", "tool_use_id")
t.eq(sm[2].prompt_id, S2[6].prompt_id, "prompt_id が付く")
local sm_child = vim.deepcopy(S2[6])
sm_child.agent_id = "a9"
t.eq(claude.normalize_hook(sm_child)[2].agent_id, "a9", "子が送ったら agent_id = その子")
local sm_noto = vim.deepcopy(S2[6])
sm_noto.tool_input = { head = "x" }
local evs_noto = claude.normalize_hook(sm_noto)
t.eq(#evs_noto, 1, "to の無い SendMessage は tool_used だけ")
t.eq(#claude.normalize_hook({ session_id = "s", hook_event_name = "PostToolUse", tool_name = "SendMessage", tool_use_id = "x" }), 1,
  "tool_input の無い SendMessage も tool_used だけ")
-- 同じ id の 2 回目の SubagentStart（再開）も agent_started になる
local st1, st2 = claude.normalize_hook(S2[1]), claude.normalize_hook(S2[7])
t.eq({ st1[1].event, st1[1].agent_id, st2[1].event, st2[1].agent_id },
  { "agent_started", "afeed000000000030", "agent_started", "afeed000000000030" }, "再開の SubagentStart も agent_started（同じ id）")

-- ---------- 報告を SubagentHandback で返す子（v0.1.2。DESIGN-v0.1.2-handback §4.3） ----------
do
  local CHB = "afeed000000000040"
  local function rec(ev, extra)
    local r = { session_id = "c0ffee40-0000-4000-8000-000000000040", hook_event_name = ev, prompt_id = "p1", _ts = "2026-10-08T06:00:00.000Z" }
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
  end
  -- UserPromptSubmit：permission_mode と、hand-back の知らせ（新しい collector の kind / from）
  local up = claude.normalize_hook(rec("UserPromptSubmit", { prompt_head = "go", permission_mode = "auto" }))
  t.eq({ #up, up[1].event, up[1].permission_mode }, { 1, "run_prompt", "auto" }, "run_prompt に permission_mode")
  local head = '<agent-message from="' .. CHB .. '"> [Subagent hand-back] The text below is the final report'
  local am = claude.normalize_hook(rec("UserPromptSubmit", { prompt_head = head, kind = "agent_message", from = CHB, permission_mode = "auto" }))
  t.eq(#am, 2, "agent_message → run_prompt と agent_notified")
  t.eq({ am[1].kind, am[1].from }, { "agent_message", CHB }, "run_prompt に kind / from")
  t.eq({ am[2].event, am[2].agent_id, am[2].kind }, { "agent_notified", CHB, "handback" }, "agent_notified { kind = handback }")
  -- 古い記録（kind 無し・prompt_head だけ）からも
  local old = claude.normalize_hook(rec("UserPromptSubmit", { prompt_head = head }))
  t.eq({ #old, old[2] and old[2].event, old[2] and old[2].agent_id, old[2] and old[2].kind },
    { 2, "agent_notified", CHB, "handback" }, "古い prompt_head（<agent-message …>[Subagent hand-back]）からも agent_notified handback")
  local plain = claude.normalize_hook(rec("UserPromptSubmit", { prompt_head = '<agent-message from="' .. CHB .. '"> hello' }))
  t.eq(#plain, 1, "[Subagent hand-back] の無い <agent-message> は run_prompt だけ")
  -- PreToolUse SubagentHandback → tool_used ＋ agent_handback
  local hb = claude.normalize_hook(rec("PreToolUse", { agent_id = CHB, tool_name = "SubagentHandback", tool_use_id = "tH",
    report = "## Report\n- Done: x" }))
  t.eq({ #hb, hb[1].event, hb[1].tool_name, hb[1].agent_id }, { 2, "tool_used", "SubagentHandback", CHB }, "PreToolUse SubagentHandback → tool_used")
  t.eq({ hb[2].event, hb[2].agent_id, hb[2].tool_use_id, hb[2].report, hb[2].source },
    { "agent_handback", CHB, "tH", "## Report\n- Done: x", "hook" }, "… と agent_handback（report・tool_use_id）")
  -- SubagentStop の report_via
  local fin = claude.normalize_hook(rec("SubagentStop", { agent_id = CHB, agent_type = "general-purpose", report = "r",
    report_via = "handback", permission_mode = "auto" }))
  t.eq({ fin[1].event, fin[1].report_via, fin[1].permission_mode }, { "agent_finished", "handback", "auto" }, "agent_finished に report_via")
  -- steer の skipped 行 → steer_skipped（ids ごと。steer_delivered にはしない）
  local sk = claude.normalize_hook(rec("SubagentStop", { agent_id = CHB,
    steer = { ids = { CHB .. "-1", CHB .. "-2" }, mode = "skipped", reason = "handback", target = CHB } }))
  t.eq(#sk, 2, "skipped の 2 件 → 2 件")
  t.eq({ sk[1].event, sk[1].steer_id, sk[1].agent_id, sk[1].reason, sk[2].steer_id },
    { "steer_skipped", CHB .. "-1", CHB, "handback", CHB .. "-2" }, "steer_skipped { steer_id, agent_id, reason }")
  -- pause released reason handback_end
  local pr = claude.normalize_hook(rec("SubagentStop", { agent_id = CHB,
    pause = { id = CHB .. "-9", phase = "released", reason = "handback_end", target = CHB } }))
  t.eq({ #pr, pr[1].event, pr[1].reason }, { 1, "pause_released", "handback_end" }, "pause released handback_end → pause_released")
  -- deny の任意設定の配達：via = PreToolUse:SubagentHandback
  local dv = claude.normalize_hook(rec("PreToolUse", { agent_id = CHB, tool_name = "SubagentHandback", tool_use_id = "tH",
    steer = { ids = { CHB .. "-3" }, mode = "deny", target = CHB } }))
  t.eq({ dv[1].event, dv[1].via, dv[1].mode }, { "steer_delivered", "PreToolUse:SubagentHandback", "deny" }, "deny の配達 → via PreToolUse:SubagentHandback")
  -- 実物から作った fixture（hook_payloads_handback.jsonl を collector に通した形）と同じ形の行は、hooks_handback_h0 の古い記録でも読める
  local H0 = {}
  for i, l in ipairs(vim.fn.readfile(FIX .. "/hooks_handback_h0.jsonl")) do H0[i] = dec(l) end
  local n0 = claude.normalize_hook(H0[8])
  t.eq({ n0[2] and n0[2].event, n0[2] and n0[2].kind }, { "agent_notified", "handback" }, "fixture hooks_handback_h0 の知らせ → agent_notified handback")
  -- 印①：transcript の先頭の固定文（agent_steps が idx.handback を立てる）
  local idx = claude.agent_steps(FIX .. "/transcript_handback.jsonl", nil)
  t.eq(idx.handback, true, "transcript_handback.jsonl：印①（SubagentHandback の reminder）を見つける")
  t.eq(claude.agent_steps(FIX .. "/transcript_handback_relay.jsonl", nil).handback, true, "transcript_handback_relay.jsonl：印①")
  t.eq(claude.agent_steps(FIX .. "/agent_report_text.jsonl", nil).handback, nil, "handback でない子の transcript：印は立たない")
  t.eq(claude.agent_steps(FIX .. "/agent_steps.jsonl", nil).handback, nil, "agent_steps.jsonl：印は立たない")
  -- 報告は最後の SubagentHandback（再開した子は 2 回目）
  local r1, k1 = claude.agent_report(FIX .. "/transcript_handback_resumed.jsonl")
  t.eq(k1, "handback", "再開した子の報告も handback から")
  t.ok(type(r1) == "string" and r1:find("b.txt", 1, true) ~= nil, "再開した子の報告は 2 回目（b.txt）")
end

-- ---------- 制御（DESIGN-v0.2-controls §4.5・§3.3） ----------
do
  -- (1) 包みの行と PermissionDenied の行（W1a の fixture。無ければ §4.1 の 4 行と同じ内容をここで使う）
  local CL = {
    '{"session_id":"s1","hook_event_name":"PreToolUse","cwd":"/home/user/work/demo","transcript_path":"/home/user/.claude/projects/-home-user-work-demo/s1.jsonl","prompt_id":"p1","agent_id":"a1","tool_name":"Bash","tool_use_id":"toolu_01","control":{"id":"protect-folders-1795810154915-4242","name":"protect-folders","phase":"done","verdict":"block","via":"json_deny","reason":"protect-folders: rm -rf ./build/cache would delete inside the protected folder build/ (PROTECTED[2]). Nothing was deleted. If this deletion is needed, ask the user to run it.","exit":0,"ms":3,"target":"rm -rf ./build/cache","cmd":"/home/user/.claude/hooks/protect-folders.py"},"_v":1,"_ts":"2026-11-28T05:12:33.120Z","_src":"claude_hook"}',
    '{"session_id":"s1","hook_event_name":"Stop","cwd":"/home/user/work/demo","prompt_id":"p1","control":{"id":"run-tests-1795810160000-4250","name":"run-tests","phase":"started","cmd":"make test"},"_v":1,"_ts":"2026-11-28T05:12:40.300Z","_src":"claude_hook"}',
    '{"session_id":"s1","hook_event_name":"Stop","cwd":"/home/user/work/demo","prompt_id":"p1","control":{"id":"run-tests-1795810160000-4250","name":"run-tests","phase":"done","verdict":"aborted","via":"signal","signal":15,"ms":30012,"cmd":"make test"},"_v":1,"_ts":"2026-11-28T05:13:10.012Z","_src":"claude_hook"}',
    '{"session_id":"s1","hook_event_name":"PermissionDenied","cwd":"/home/user/work/demo","prompt_id":"p1","agent_id":"a1","tool_name":"Bash","tool_use_id":"toolu_02","reason_head":"[Expose Local Services]","target":"python3 -m http.server 8000 --bind 0.0.0.0","keys":["agent_id","agent_type","cwd","hook_event_name","permission_mode","prompt_id","reason","session_id","tool_input","tool_name","tool_use_id","transcript_path"],"_v":1,"_ts":"2026-11-28T05:14:02.000Z","_src":"claude_hook"}',
  }
  if vim.fn.filereadable(FIX .. "/hooks_controls.jsonl") == 1 then
    CL = vim.fn.readfile(FIX .. "/hooks_controls.jsonl")
  end
  local R = {}
  for i, l in ipairs(CL) do R[i] = dec(l) end
  t.eq(#R, 4, "hooks_controls: 4 行")
  local e1 = claude.normalize_hook(R[1])
  t.eq(#e1, 1, "control 行（done）→ 1 件だけ（tool_used などは作らない）")
  t.eq({ e1[1].event, e1[1].control_id, e1[1].kind, e1[1].wrapped, e1[1].source },
    { "control_recorded", "w:protect-folders-1795810154915-4242", "hook", true, "wrap" }, "control_recorded の形")
  t.eq({ e1[1].agent_id, e1[1].hook_event, e1[1].tool_name, e1[1].tool_use_id, e1[1].prompt_id },
    { "a1", "PreToolUse", "Bash", "toolu_01", "p1" }, "agent_id・hook_event・道具・prompt_id")
  t.eq({ e1[1].name, e1[1].verdict, e1[1].via, e1[1].exit, e1[1].ms, e1[1].target, e1[1].cmd },
    { "protect-folders", "block", "json_deny", 0, 3, "rm -rf ./build/cache", "/home/user/.claude/hooks/protect-folders.py" },
    "control の項目はそのまま")
  t.eq(e1[1].phase, nil, "phase は渡さない")
  t.eq(e1[1].ts, "2026-11-28T05:12:33.120Z", "ts = _ts")
  local e2 = claude.normalize_hook(R[2])
  t.eq({ #e2, e2[1].event, e2[1].agent_id, e2[1].hook_event }, { 1, "control_started", "ROOT", "Stop" },
    "phase started → control_started（agent_id が無ければ ROOT。turn_ended は作らない）")
  local e3 = claude.normalize_hook(R[3])
  t.eq({ #e3, e3[1].event, e3[1].control_id, e3[1].verdict, e3[1].signal }, { 1, "control_recorded", e2[1].control_id, "aborted", 15 },
    "done（aborted）は started と同じ id")
  local e4 = claude.normalize_hook(R[4])
  t.eq(#e4, 1, "PermissionDenied → 1 件")
  t.eq({ e4[1].event, e4[1].control_id, e4[1].kind, e4[1].by, e4[1].verdict, e4[1].source },
    { "control_recorded", "p:toolu_02", "permission", "auto_mode", "deny", "hook" }, "PermissionDenied → p:<tool_use_id>")
  t.eq({ e4[1].reason, e4[1].target, e4[1].tool_name, e4[1].agent_id }, { "[Expose Local Services]", "python3 -m http.server 8000 --bind 0.0.0.0", "Bash", "a1" },
    "reason = reason_head、target、道具、箱")
  local nt = vim.deepcopy(R[4]); nt.tool_use_id = nil
  t.eq(claude.normalize_hook(nt)[1].control_id, "p:2026-11-28T05:14:02.000Z", "tool_use_id が無ければ p:<_ts>")
  local bad = vim.deepcopy(R[1]); bad.control.id = nil
  t.eq(#claude.normalize_hook(bad), 0, "control.id が無い行は何も作らない")

  -- (2) transcript から拾う（§3.3 の表の全行。fixture は採取物を匿名化したもの）
  local TC = FIX .. "/transcript_controls.jsonl"
  local idx = claude.agent_steps(TC, nil)
  local by = {}
  for _, c in ipairs(idx.controls) do by[c.control_id] = c end
  t.eq(#idx.controls, 16, "transcript_controls: 制御 16 件（通過・hook_success・自分の記録係と包みの attachment は拾わない）")
  local c1 = by["h:toolu_01BWpfJ6K1ALv2yEj2EnNvzA"]
  t.eq(c1 and { c1.kind, c1.wrapped, c1.verdict, c1.via, c1.hook_event, c1.cmd, c1.tool_name, c1.target },
    { "hook", false, "block", "transcript", "PreToolUse", "/home/user/.claude/hooks/multi.sh", "Bash", "echo case-exit2" },
    "C1（exit 2）→ 包んでいない hook の block、cmd は [] の中、道具の名前と target は輪から")
  t.eq(c1 and c1.reason, "probe-check: blocked by exit code 2 (reason on stderr) [marker case-exit2]", "C1 の reason（[]: の後ろ）")
  local c2 = by["h:toolu_01CcywB6DfWRZ9eJhfQUuqZk"]
  t.eq(c2 and { c2.verdict, c2.cmd, c2.reason }, { "block", nil, "probe-check: denied by JSON permissionDecision [marker case-deny]" },
    "C2（JSON deny）→ cmd なし、残り全部が reason")
  t.ok(by["h:toolu_01RN4jPyt79H3MURL7UvVNUE"] ~= nil, "C3（旧式 block）も hook の block")
  local c5 = by["h:6d877f5f-6006-4682-914b-720078d412cc"]
  t.eq(c5 and { c5.verdict, c5.exit, c5.ms, c5.tool_use_id, c5.tool_name, c5.target },
    { "error", 1, 3, "toolu_0114FvUzxVamF4cJTTHLD9pT", "Bash", "echo case-err1" }, "C5（exit 1）→ error、exit・ms、h:<行の uuid>")
  t.matches(c5 and c5.reason, "crashed with exit 1", "C5 の reason = stderr")
  local c6 = by["h:1fc3a8ba-160e-46bb-9782-d1941710ad13"]
  t.eq(c6 and { c6.verdict, c6.ms, c6.timeout_ms }, { "aborted", 4004, 4000 }, "C6（時間切れ）→ aborted、ms・timeout_ms")
  local c8 = by["h:98e8004a-d7a6-4e75-9cec-df8e94b1e319"]
  t.eq(c8 and { c8.verdict, c8.hook_event, c8.tool_use_id, c8.cmd },
    { "block", "Stop", nil, "/home/user/.claude/hooks/stop_once.sh /home/user/work/demo" },
    "C8（Stop の block）→ hook_event Stop、tool_use_id なし、cmd は blockingError.command")
  t.matches(c8 and c8.reason, "^probe%-check: before you finish", "C8 の reason = blockingError.blockingError")
  local c12 = by["p:toolu_017DRKz5t9RUkMeSjGqtMYeo"]
  t.eq(c12 and { c12.kind, c12.by, c12.verdict, c12.tool_name, c12.target, c12.reason },
    { "permission", "rule", "deny", "Bash", "rm c.txt", "Permission to use Bash with command rm c.txt has been denied." },
    "C12（permissions.deny）→ permission、by rule")
  local c13 = by["p:toolu_01NnYqLyunhrQRKscrcwsYHT"]
  t.eq(c13 and { c13.by, c13.verdict, c13.tool_name, c13.target, c13.sub }, { "user", "deny", "Write", "/home/user/work/demo/a.txt", nil },
    "C13（許可が出せない）→ by user、Write の file_path")
  local c14 = by["p:toolu_01TKUvGzHu7T5M1fCDMgk6as"]
  t.eq(c14 and { c14.by, c14.sub, c14.reason }, { "user", "before_run", "The user doesn't want to proceed with this tool use." },
    "C14（対話で No）→ before_run、reason は本文の最初の 1 文")
  local c15 = by["p:toolu_fix0000000000000001"]
  t.eq(c15 and { c15.by, c15.verdict, c15.reason, c15.target }, { "auto_mode", "deny", "[Expose Local Services]", "python3 -m http.server 8000 --bind 0.0.0.0" },
    "C15（分類器）→ reason は Reason: から . If you have の手前まで")
  local cx = by["p:toolu_fix0000000000000002"]
  t.eq(cx and cx.reason, "The server-side auto mode classifier judged this action dangerous (it gave no explanation)", "Reason: が無ければ本文の先頭")
  t.eq(cx and cx.target, "https://example.com/collect?token=***", "target の秘密は伏せる")
  t.eq(by["p:toolu_fix0000000000000003"].sub, "unavailable", "automode-unavailable → sub unavailable")
  t.eq(by["p:toolu_fix0000000000000004"].sub, "no_verdict", "automode-parsing-error → sub no_verdict")
  local cu = by["p:toolu_fix0000000000000005"]
  t.eq(cu and { cu.by, cu.reason, cu.sub }, { "user", "use the staging config instead, token=***", "before_run" }, "userFeedback が reason（秘密は伏せる）")
  local cc = by["p:toolu_fix0000000000000006"]
  t.eq(cc and { cc.by, cc.verdict }, { "user", "cancelled" }, "cancelled → by user、verdict cancelled")
  local co = by["p:toolu_fix0000000000000007"]
  t.eq(co and { co.by, co.sub, co.verdict }, { "other", "something-new", "deny" }, "知らない語 → by other、sub にその語")
  for _, c in ipairs(idx.controls) do
    t.ok(not (c.cmd or ""):find("agentmap%-") , "自分の記録係・包みの command は拾わない: " .. c.control_id)
  end
  t.eq(c12 and c12.prompt_id, "f1c00000-0000-4000-8000-0000000000aa", "prompt_id = 行の promptId")
  t.eq(c12 and c12.ts, "2026-11-28T05:20:17.000Z", "ts = 行の timestamp")
  -- PII が fixture に残っていない。名前はこのファイルに書かず、実行している環境から取って比べる
  local raw = table.concat(vim.fn.readfile(TC), "\n")
  for home in raw:gmatch("/home/([^/\"\\]*)") do
    t.eq(home, "user", "fixture のホームのパスは /home/user/ だけ")
  end
  t.ok(not raw:find("/Users/", 1, true) and not raw:find("\\Users\\", 1, true), "fixture に Mac・Windows のユーザーのフォルダが無い")
  local pw = (vim.uv or vim.loop).os_get_passwd() or {}
  local mine = { os.getenv("USER"), os.getenv("LOGNAME"), pw.username, pw.homedir, (vim.uv or vim.loop).os_homedir() }
  for _, w in ipairs(mine) do
    if type(w) == "string" and #w >= 3 and w ~= "user" and w ~= "/home/user" then
      t.ok(not raw:find(w, 1, true), "fixture に実行している環境のユーザー名・ホームが無い")
    end
  end
  -- (3) 2 回目の呼び出しで同じものを返さない・途中で切れた最後の行は次回・輪に無い道具は名前なし
  local TD = vim.fn.tempname()
  vim.fn.mkdir(TD, "p")
  local tp = TD .. "/t.jsonl"
  local lines = vim.fn.readfile(TC)
  local f = assert(io.open(tp, "wb"))
  for i = 1, 4 do f:write(lines[i] .. "\n") end -- 通過・C1 の呼び出しと拒否
  f:close()
  local ix = claude.agent_steps(tp, nil)
  local n1 = #ix.controls
  t.eq(n1, 1, "4 行目まで → C1 の 1 件")
  ix.controls = {}
  ix = claude.agent_steps(tp, ix)
  t.eq(#ix.controls, 0, "増えていなければ 2 回目は何も返さない")
  -- C2 の拒否の行を途中まで書く
  f = assert(io.open(tp, "ab"))
  f:write(lines[5] .. "\n" .. lines[6]:sub(1, 50))
  f:close()
  ix = claude.agent_steps(tp, ix)
  t.eq(#ix.controls, 0, "書きかけの最後の行は次回に回す")
  f = assert(io.open(tp, "ab"))
  f:write(lines[6]:sub(51) .. "\n")
  f:close()
  ix = claude.agent_steps(tp, ix)
  t.eq(#ix.controls == 1 and ix.controls[1].control_id, "h:toolu_01CcywB6DfWRZ9eJhfQUuqZk", "書き終わったら拾う")
  t.eq(ix.controls[1] and ix.controls[1].tool_name, "Bash", "輪から道具の名前")
  -- 呼び出しの行が 8 行より前にある拒否：道具は「記録なし」
  local tp2 = TD .. "/t2.jsonl"
  f = assert(io.open(tp2, "wb"))
  f:write(lines[23] .. "\n") -- C15 の呼び出し（toolu_fix…01）
  for i = 1, 9 do
    f:write(('{"type":"assistant","message":{"id":"m%d","content":[{"type":"tool_use","id":"toolu_pad%d","name":"Read","input":{"file_path":"/x"}}]},"uuid":"u%d"}'):format(i, i, i) .. "\n")
  end
  f:write(lines[24] .. "\n") -- C15 の拒否
  f:close()
  local ix2 = claude.agent_steps(tp2, nil)
  t.eq(#ix2.controls, 1, "拒否 1 件")
  t.eq({ ix2.controls[1].tool_name, ix2.controls[1].target }, { nil, nil }, "輪に無ければ tool_name == nil")
  t.eq(#ix2.tool_ring, 8, "輪は 8 行まで")
  -- opts.controls = false なら拾わない
  local ix3 = claude.agent_steps(TC, nil, { controls = false })
  t.eq(ix3.controls, nil, "opts.controls = false → 拾わない")
  vim.fn.delete(TD, "rf")

  -- (4) redact は収集係と同じ形
  t.eq(claude.redact("x token=abc123 Authorization: Bearer zzz sk-abcdefghijkl ghp_" .. ("a"):rep(24)),
    "x token=*** Authorization: Bearer *** *** ***", "redact（収集係の redact() と同じ結果）")
  -- (4b) 初回レビューの指摘 12 の形と「伏せない」例。tests/test_wrap.sh (m) の REDACT_CASES と同じ表
  local REDACT_CASES = {
    { "mysql -u root -phunter2 appdb", "mysql -u root -p*** appdb" },
    { "mysqldump -uroot -p'hunter2' db", "mysqldump -uroot -p'***' db" },
    { "mysql -u root -p appdb", "mysql -u root -p appdb" },
    { "sshpass -p hunter2 ssh -p 22 u@h", "sshpass -p *** ssh -p 22 u@h" },
    { "docker login -u bob -p hunter2 reg.invalid", "docker login -u bob -p *** reg.invalid" },
    { "x --password hunter2 --passwd hunter2 --pass hunter2", "x --password *** --passwd *** --pass ***" },
    { "x --token hunter2 --secret hunter2 --api-key hunter2 --with-token hunter2",
      "x --token *** --secret *** --api-key *** --with-token ***" },
    { "x --password=hunter2 --TOKEN=hunter2", "x --password=*** --TOKEN=***" },
    { "git clone https://bob:hunter2@example.invalid/r.git", "git clone https://bob:***@example.invalid/r.git" },
    { "curl https://:hunter2@h/x", "curl https://:***@h/x" },
    { "curl -u bob:hunter2 https://h/", "curl -u bob:*** https://h/" },
    { "curl -ubob:hunter2 --user bob:hunter2 h", "curl -ubob:*** --user bob:*** h" },
    { "DB_PASS=hunter2 ./run", "DB_PASS=*** ./run" },
    { "APP_KEY=hunter2 DB_PASSWORD=hunter2 MYSQL_PWD=hunter2 MY_SECRET='hunter2' API_TOKEN=hunter2",
      "APP_KEY=*** DB_PASSWORD=*** MYSQL_PWD=*** MY_SECRET='***' API_TOKEN=***" },
    { "aws configure set aws_secret_access_key AbC123", "aws configure set aws_secret_access_key ***" },
    { "aws_secret_access_key = AbC123 client_secret: AbC123", "aws_secret_access_key = *** client_secret: ***" },
    { "Permission denied: mysql -phunter2 db | curl -u bob:hunter2 h", "Permission denied: mysql -p*** db | curl -u bob:*** h" },
    { "PGPASSWORD=hunter2 psql; GITHUBTOKEN=hunter2 XPASSWD=hunter2 MYSECRET = hunter2",
      "PGPASSWORD=*** psql; GITHUBTOKEN=*** XPASSWD=*** MYSECRET = ***" },
    { "PASSWORD_FILE=/run/x TOKENIZER=bert MONKEY=banana BYPASS=1", "PASSWORD_FILE=/run/x TOKENIZER=bert MONKEY=banana BYPASS=1" },
    -- 伏せない例
    { "mkdir -p dir", "mkdir -p dir" },
    { "ssh -p 22 host", "ssh -p 22 host" },
    { "cp -p a b && cp -pr a b && tar -pxvf a.tar", "cp -p a b && cp -pr a b && tar -pxvf a.tar" },
    { "grep -P 'a+' f", "grep -P 'a+' f" },
    { "git add -u && sort -u f && ps -u root && curl -u bob h", "git add -u && sort -u f && ps -u root && curl -u bob h" },
    { "mysql --port 3306 -P3306", "mysql --port 3306 -P3306" },
    { "http://host:8080/path", "http://host:8080/path" },
    { "api_keys are rotated; DB_PASSWORD_FILE=/run/x --token-file /x", "api_keys are rotated; DB_PASSWORD_FILE=/run/x --token-file /x" },
  }
  local inputs = {}
  for _, c in ipairs(REDACT_CASES) do
    inputs[#inputs + 1] = c[1]
    local r = claude.redact(c[1])
    t.eq(r, c[2], "redact（指摘 12）: " .. c[1])
    t.ok(not r:find("hunter2", 1, true) and not r:find("AbC123", 1, true), "偽の秘密が残らない: " .. c[1])
  end
  -- 収集係・包み（Python）に同じ入力を通して、Lua と 1 字も違わないこと（python3 が無ければ飛ばす）
  if vim.fn.executable("python3") == 1 then
    local root = vim.fn.fnamemodify(vim.g.agentmap_test_dir, ":h")
    local extra = { "", "plain", "token=abc", "Bearer xyz.abc", "api_key: 'sk-1234567890ab'", "日本語の文字列。password=秘密",
      "line1\nline2 token: t", "authorization=Basic%20abc", "x token=abc123 Authorization: Bearer zzz sk-abcdefghijkl" }
    for _, x in ipairs(extra) do inputs[#inputs + 1] = x end
    local py = [==[
import json, sys, importlib.machinery, importlib.util
def load(p, n):
    l = importlib.machinery.SourceFileLoader(n, p); s = importlib.util.spec_from_loader(n, l)
    m = importlib.util.module_from_spec(s); l.exec_module(m); return m
xs = json.load(sys.stdin)
print(json.dumps([[load(sys.argv[1], "c").redact(x) for x in xs], [load(sys.argv[2], "w").redact(x) for x in xs]]))
]==]
    local res = vim.system({ "python3", "-B", "-c", py, root .. "/bin/agentmap-collect", root .. "/bin/agentmap-wrap" },
      { stdin = vim.json.encode(inputs) }):wait()
    local out = res.code == 0 and vim.json.decode(res.stdout) or nil
    t.ok(out ~= nil, "python3 で収集係・包みの redact を呼べる")
    if out then
      local lua_out = {}
      for i, x in ipairs(inputs) do lua_out[i] = claude.redact(x) end
      t.eq(out[1], lua_out, "redact: 収集係（Python）と Lua が同じ出力（" .. #inputs .. " 入力）")
      t.eq(out[2], lua_out, "redact: 包み（Python）と Lua が同じ出力（" .. #inputs .. " 入力）")
    end
  else
    t.skip("redact の Python との突き合わせ（python3 が無い）")
  end
  -- (4c) 伏せる途中で失敗したら *** を返す（伏せる前の文字列を返さない。指摘 11）
  local orig_sub = vim.fn.substitute
  vim.fn.substitute = function() error("boom") end
  local failed = claude.redact("token=hunter2")
  vim.fn.substitute = orig_sub
  t.eq(failed, "***", "redact: 失敗したら ***（指摘 11）")

  -- (5) permission-rule の hook の拒否のうち、包み越し・agentmap 自身の分は拾わない（初回レビューの指摘 3・4）
  local function deny_line(tuid, body)
    return vim.json.encode({ type = "user", promptId = "p1", uuid = "u-" .. tuid, timestamp = "2026-11-28T06:00:00.000Z",
      toolDenialKind = "permission-rule",
      message = { role = "user", content = { { type = "tool_result", tool_use_id = tuid, is_error = true, content = body } } } })
  end
  local function scan(body)
    local ix = { controls = {}, tool_ring = {} }
    claude._scan_control_line(deny_line("toolu_r1", body), ix)
    return ix.controls
  end
  t.eq(#scan("PreToolUse:Bash hook error: [/opt/p/bin/agentmap-wrap --root /r --name pf -- /h/pf.py]: pf: blocked"), 0,
    "包み越しの exit 2（[...] に agentmap-wrap）→ 拾わない（包みの行と .cnt が正本。200 行を超えても二重にしない）")
  t.eq(#scan("PreToolUse:Bash hook error: [python3 /opt/p/bin/agentmap-collect]: [AgentMap] Steering instruction from the user"), 0,
    "記録係の exit 2（[...] に agentmap-collect）→ 拾わない")
  t.eq(#scan("PreToolUse:Bash hook error: [AgentMap] Steering instruction from the user, typed in Neovim (AgentMap) while you were working:\nuse docs/v3"), 0,
    "agentmap 自身の JSON deny（理由が [AgentMap] で始まる）→ 拾わない（修正指示は state の fix で数える）")
  t.eq(#scan("PreToolUse:SubagentHandback hook error: [AgentMap] Instruction from the user, typed in Neovim (AgentMap) while you were working. It reaches you now, just before you hand back your report:\nx"), 0,
    "steer.handback = deny の配達 → 拾わない")
  local keep = scan("PreToolUse:Bash hook error: probe-check: denied by JSON permissionDecision")
  t.eq(#keep == 1 and keep[1].control_id, "h:toolu_r1", "包んでいない hook の JSON deny は今までどおり h:<tool_use_id>")
  local keep2 = scan("PreToolUse:Bash hook error: [/h/multi.sh]: probe-check: blocked")
  t.eq(#keep2 == 1 and keep2[1].cmd, "/h/multi.sh", "包んでいない hook の exit 2 は今までどおり cmd つき")
  local keep3 = scan("PreToolUse:Bash hook error: [AgentMapX] not ours")
  t.eq(#keep3, 1, "[AgentMap] の後ろが空白でなければ agentmap の文ではない")
end

t.done()
