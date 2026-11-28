-- 制御の一覧・run 全体・1 件の画面の試験（DESIGN-v0.2-controls §6.3・§11.1 W2）
--   views/controls.lua の lines_box / lines_run / lines_item（純粋な関数）を、s.controls・s.control_counts を
--   直に書いた state で叩く。数えるのは state.lua の問い合わせ（W1b）。
--   実行: nvim --headless --clean -u tests/minimal_init.lua -l tests/test_control_views.lua
local t = require("t")
local here = vim.g.agentmap_test_dir
local cv = require("agentmap.views.controls")
local graph = require("agentmap.graph")
local stm = require("agentmap.state")
require("agentmap.i18n").setup("en")
require("agentmap.config").setup({})

local NOW = 1790600000
local function iso(sec) return os.date("!%Y-%m-%dT%H:%M:%S.000Z", sec) end
local function text(res) return table.concat(res.lines, "\n") end
local function has(res, s, msg) t.ok(text(res):find(s, 1, true) ~= nil, (msg or "") .. "：「" .. s .. "」がある\n" .. text(res)) end
local function hasnt(res, s, msg) t.ok(text(res):find(s, 1, true) == nil, (msg or "") .. "：「" .. s .. "」が無い") end
local function row_of(res, s)
  for i, l in ipairs(res.lines) do if l:find(s, 1, true) then return i, l end end
end

if type(stm.control_summary) ~= "function" or type(stm.controls_of) ~= "function" then
  t.ok(false, "state.control_summary / controls_of が無い（W1b の実装が要る）")
  t.done()
end

local function clean()
  local x = dofile(here .. "/fixtures/state_small.lua")
  x.pauses, x.pause_order, x.steers, x.steer_order = {}, {}, {}, {}
  for _, a in pairs(x.agents) do a.pauses, a.pause, a.steers = nil, nil, nil end
  x.controls, x.control_order, x.control_counts, x.control_gone, x.ctl_rev = {}, {}, {}, {}, 0
  return x
end
local function add_count(x, agent, name, f)
  local e = { agent_id = agent, name = name, prompt_id = "none", p = 0, b = 0, a = 0, e = 0, t = 0, u = 0, lines = 1, ms_sum = 0, ms_max = 0 }
  for k, v in pairs(f) do e[k] = v end
  e.n = e.p + e.b + e.a + e.e + e.t + e.u
  x.control_counts[agent .. "\0" .. name .. "\0none"] = e
  x.ctl_rev = x.ctl_rev + 1
end
local n_item = 0
local function add_item(x, c)
  n_item = n_item + 1
  c.ts = c.ts or iso(NOW - 600 + n_item * 10)
  c.agent_id = c.agent_id or "a1"
  x.controls[c.id] = c
  x.control_order[#x.control_order + 1] = c.id
  x.ctl_rev = x.ctl_rev + 1
  return c
end

-- 全部の種類を a1 に
local s = clean()
add_count(s, "a1", "protect-folders", { p = 12, b = 2, ms_sum = 36, ms_max = 5 })
add_count(s, "a1", "run-tests", { p = 4, t = 1, ms_sum = 4 * 1000 + 30012, ms_max = 30012 })
local I = {}
I.block = add_item(s, { id = "w:pf-1", kind = "hook", wrapped = true, name = "protect-folders", hook_event = "PreToolUse",
  tool_name = "Bash", tool_use_id = "toolu_01", target = "rm -rf ./build/cache", verdict = "block", via = "json_deny",
  reason = "protect-folders: rm -rf ./build/cache would delete inside the protected folder build/ (PROTECTED[2]). Nothing was deleted.",
  exit = 0, ms = 3, cmd = "/home/user/.claude/hooks/protect-folders.py", sources = { wrap = true } })
I.exit2 = add_item(s, { id = "w:pf-2", kind = "hook", wrapped = true, name = "protect-folders", hook_event = "PreToolUse",
  tool_name = "Bash", target = "rm -rf secrets", verdict = "block", via = "exit2", exit = 2, ms = 2, sources = { wrap = true } })
I.error = add_item(s, { id = "w:pf-3", kind = "hook", wrapped = true, name = "protect-folders", hook_event = "PreToolUse",
  tool_name = "Bash", target = "ls", verdict = "error", via = "exit", exit = 1, reason = "Traceback: bad json", ms = 4, sources = { wrap = true } })
I.aborted = add_item(s, { id = "w:rt-1", kind = "hook", wrapped = true, name = "run-tests", hook_event = "Stop",
  verdict = "aborted", via = "signal", signal = 15, ms = 30012, cmd = "make test", sources = { wrap = true } })
I.ask = add_item(s, { id = "w:ask-1", kind = "hook", wrapped = true, name = "ask-me", hook_event = "PreToolUse", tool_name = "Write",
  target = "/home/user/work/demo/a.txt", verdict = "ask", via = "json_ask", reason = "ask-me: please confirm", sources = { wrap = true } })
I.pass = add_item(s, { id = "w:pf-0", kind = "hook", wrapped = true, name = "protect-folders", hook_event = "PreToolUse",
  tool_name = "Bash", target = "ls -la", verdict = "pass", via = "exit0", exit = 0, ms = 3, note = "protect-folders: checked 1 command",
  sources = { wrap = true } })
I.plain = add_item(s, { id = "h:toolu_09", kind = "hook", wrapped = false, hook_event = "PreToolUse", tool_name = "Edit",
  tool_use_id = "toolu_09", target = "/home/user/work/demo/x.lua", verdict = "block", via = "transcript",
  cmd = "/home/user/bin/fmt-check.sh", reason = "fmt-check: not formatted", sources = { transcript = true } })
I.noreason = add_item(s, { id = "h:toolu_10", kind = "hook", wrapped = false, hook_event = "PreToolUse", tool_name = "Bash",
  verdict = "block", via = "transcript", cmd = "/home/user/bin/silent.sh", sources = { transcript = true } })
I.auto = add_item(s, { id = "p:toolu_02", kind = "permission", by = "auto_mode", verdict = "deny", reason = "[Expose Local Services]",
  tool_name = "Bash", tool_use_id = "toolu_02", target = "python3 -m http.server 8000 --bind 0.0.0.0", sources = { hook = true, transcript = true } })
I.user = add_item(s, { id = "p:toolu_03", kind = "permission", by = "user", sub = "before_run", verdict = "deny",
  reason = "not now", tool_name = "Write", target = "/home/user/work/demo/b.txt", sources = { transcript = true } })
I.rule = add_item(s, { id = "p:toolu_04", kind = "permission", by = "rule", verdict = "deny",
  reason = "Permission to use Bash with command rm c.txt has been denied.", tool_name = "Bash", target = "rm c.txt", sources = { transcript = true } })
I.other = add_item(s, { id = "p:toolu_05", kind = "permission", by = "other", sub = "weird-kind", verdict = "deny", sources = { transcript = true } })
I.cancel = add_item(s, { id = "p:toolu_06", kind = "permission", by = "user", verdict = "cancelled", tool_name = "Bash", sources = { transcript = true } })

-- ------------------------------------------------------------
-- 1. 箱の一覧（c）
-- ------------------------------------------------------------
local B = cv.lines_box(s, "a1", { width = 140, now = NOW })
t.matches(B.lines[1], "^Controls of %[1%] \"調査：既存設定の確認\"%s+filter: all %(f%)   Enter: details   BS: back$", "見出しの行")
local sum = stm.control_summary(s, "a1")
t.eq(B.lines[2], ("✓ %d passed · ✗ %d bounced · ? %d no verdict · … 0 running"):format(sum.pass, sum.block, sum.unknown), "集計の行")
t.eq({ sum.pass, sum.block, sum.unknown }, { 16, 2 + 2 + 4, 1 + 1 },
  "数：包み越しの hook は .cnt だけ（p16・b2・t1）、それ以外は明細（包んでいない block 2・deny 4・cancelled 1）")
has(B, "By control", "制御ごと")
local _, rpf = row_of(B, "  hook protect-folders")
t.ok(rpf and rpf:find("✓ 12  ✗  2  ?  0   avg 3 ms", 1, true) ~= nil, "包み越し：✓ ✗ ? と平均の時間（実際: " .. tostring(rpf) .. "）")
t.ok(rpf and rpf:find("last ?: Traceback: bad json", 1, true) ~= nil, "最後の通過以外（error）の理由")
local _, rauto = row_of(B, "  permission (auto mode)")
t.ok(rauto and rauto:find("✗  1", 1, true) and not rauto:find("✓", 1, true) and rauto:find("last ✗: [Expose Local Services]", 1, true),
  "権限は数のある組だけ（実際: " .. tostring(rauto) .. "）")
local _, rrt = row_of(B, "  hook run-tests")
t.ok(rrt and rrt:find("avg 6.8 s", 1, true) and rrt:find("last ?: timed out after 30.0 s", 1, true), "時間切れ：平均の秒と last ?（実際: " .. tostring(rrt) .. "）")
has(B, "permission (you, or not granted)", "本人")
has(B, "permission (rule)", "決まり")
has(B, "permission (other)", "その他")
has(B, "hook fmt-check.sh (not wrapped)", "包んでいない hook は command のファイル名と (not wrapped)")
has(B, "hook silent.sh (not wrapped)", "包んでいない hook 2")
for _, l in ipairs(B.lines) do t.ok(not l:find("%s$"), "行末に空白が無い: [" .. l .. "]") end
has(B, "Events (newest first)", "出来事")
-- 出来事は新しい順。行は 1 件ずつ links に
local ev_rows = {}
for row, l in pairs(B.links) do if l.kind == "control" then ev_rows[#ev_rows + 1] = row end end
table.sort(ev_rows)
t.eq(#ev_rows, 13, "出来事の行 13（明細の全部）")
t.eq(B.links[ev_rows[1]].id, "p:toolu_06", "一番上は一番新しいもの")
t.eq(B.links[ev_rows[#ev_rows]].id, "w:pf-1", "一番下は一番古いもの")
local _, ev_auto = row_of(B, "✗ permission (auto mode)")
t.matches(ev_auto, "^  %d%d:%d%d:%d%d ✗ permission %(auto mode%)%s+Bash   python3 %-m http%.server 8000", "出来事の 1 行：時刻 印 制御 道具 見たもの")
local _, ev_rt = row_of(B, "? hook run-tests")
t.ok(ev_rt and ev_rt:find("Stop", 1, true) and ev_rt:find("timed out after 30.0 s", 1, true), "見たものが無いときは理由（実際: " .. tostring(ev_rt) .. "）")
-- 通過は数だけ（明細にある 1 件は出す）
has(B, "(15 passes are counted but not listed one by one)", "通過の数")
-- 色
local hls = {}
for _, m in ipairs(B.marks) do hls[m[4]] = true end
t.ok(hls.AgentMapCtlPass and hls.AgentMapCtlBlock and hls.AgentMapCtlUnknown, "印の色")

-- 絞り込み
local Bb = cv.lines_box(s, "a1", { width = 140, now = NOW, filter = "block" })
t.matches(Bb.lines[1], "filter: bounced %(f%)", "絞り込み：bounced")
for row, l in pairs(Bb.links) do
  if l.kind == "control" then t.matches(Bb.lines[row], "^  %d%d:%d%d:%d%d ✗ ", "bounced の一覧は ✗ だけ") end
end
hasnt(Bb, "passes are counted", "絞り込み中は通過の数の行なし")
local Bu = cv.lines_box(s, "a1", { width = 140, now = NOW, filter = "unknown" })
local nu = 0
for row, l in pairs(Bu.links) do
  if l.kind == "control" then
    nu = nu + 1
    t.matches(Bu.lines[row], "^  %d%d:%d%d:%d%d %? ", "no verdict の一覧は ? だけ")
  end
end
t.eq(nu, 4, "判定なし 4 件（error・aborted・ask・cancelled）")
t.eq({ cv.next_filter("all"), cv.next_filter("block"), cv.next_filter("unknown"), cv.next_filter("own"), cv.next_filter(nil) },
  { "block", "unknown", "own", "all", "all" }, "f の順：all → bounced → no verdict → 本人の操作 → all")

-- 捨てた分・止めた分・読み込み中
local sd = vim.deepcopy(s)
sd.controls_dropped, sd.controls_truncated = 7, true
local Bd = cv.lines_box(sd, "a1", { width = 140, now = NOW })
has(Bd, "(7 older events were dropped; the counts above include them)", "捨てた分")
has(Bd, "(reading from the transcript stopped at 500 events for this run)", "止めた分")
local un = stm.controls_unscanned and stm.controls_unscanned(s) or 0
if un > 0 then
  has(B, ("(reading older transcripts: %d agents left)"):format(un), "読み込み中")
  -- transcript を読まない設定では scan_controls が何もしないので出さない
  require("agentmap.config").setup({ controls = { transcript = false } })
  hasnt(cv.lines_box(s, "a1", { width = 140, now = NOW }), "reading older transcripts", "transcript = false なら読み込み中の行なし")
  require("agentmap.config").setup({})
else
  t.skip("終わっていて未読の箱が fixture に無い")
end
-- 流れの写し：写しの ROOT は流れの状態で DONE、run 全体の ROOT は RUNNING。残りの数は run 全体で数える
--   （ui.scan_controls は run 全体を読み、run の ROOT は終わるまで読まない。写しで数えると 1 のまま消えない）
do
  local sf = clean()
  sf.agents.ROOT.status, sf.agents.ROOT.ctl_scanned = "RUNNING", nil
  for id, a in pairs(sf.agents) do
    if id ~= "ROOT" then a.ctl_scanned, a.prompt_id = true, nil end
  end
  sf.flows = { { id = "pX", n = 1, status = "DONE", started_at = iso(NOW - 60), ended_at = iso(NOW - 10) } }
  local fv = stm.flow_view(sf, "pX")
  t.eq(fv.agents.ROOT.status, "DONE", "写しの ROOT は流れの状態（DONE）")
  t.eq(stm.controls_unscanned(sf), 0, "run 全体：読む残りは 0")
  t.eq(stm.controls_unscanned(fv), 0, "流れの写しでも run 全体で数える（0）")
  hasnt(cv.lines_box(fv, "a1", { width = 140, now = NOW }), "reading older transcripts", "流れの写しで ROOT が DONE でも読み込み中の行は出ない")
  sf.agents.a1.ctl_scanned = nil
  if stm.ctl_needs_scan(sf.agents.a1) then
    t.eq(stm.controls_unscanned(stm.flow_view(sf, "pX")), 1, "未読の子が 1 つなら写しでも 1")
  end
end

-- 包んでいない hook で command が分からない：名前を「?」にしない（判定なしの印 ? と紛れるため）
t.eq(cv.label({ kind = "hook", wrapped = false }), "hook (command not recorded) (not wrapped)", "command も合図も無い → (command not recorded)")
t.eq(cv.short_name({ kind = "hook", wrapped = false }), "(command not recorded)", "short_name も同じ")
t.eq(cv.label({ kind = "hook", wrapped = false, hook_event = "Stop" }), "hook Stop (not wrapped)", "合図の名前があればそれ")
do
  local sx = clean()
  sx.controls["h:x1"] = { id = "h:x1", kind = "hook", wrapped = false, agent_id = "a1", hook_event = "PreToolUse",
    verdict = "error", ts = iso(NOW - 5) }
  sx.control_order[#sx.control_order + 1] = "h:x1"
  sx.ctl_rev = sx.ctl_rev + 1
  local lab
  for _, r in ipairs(graph.control_summary(sx, "a1").rows or {}) do
    if r.kind == "hook" and r.wrapped == false then lab = cv.label(r) end
  end
  t.eq(lab, "hook PreToolUse (not wrapped)", "集計の行も ? にならない（合図の名前で出る）")
  hasnt(cv.lines_box(sx, "a1", { width = 140, now = NOW }), "hook ? (not wrapped)", "一覧に「hook ?」が出ない")
end

-- 制御の無い箱
local B0 = cv.lines_box(clean(), "a2", { width = 100, now = NOW })
has(B0, "✓ 0 passed · ✗ 0 bounced · ? 0 no verdict · … 0 running", "0 件の箱")
has(B0, "(nothing recorded)", "0 件の文")

-- ------------------------------------------------------------
-- 2. 1 件（Enter）
-- ------------------------------------------------------------
local function item(c) return cv.lines_item(s, c, { width = 140, now = NOW }) end
local Ib = item(I.block)
t.eq(Ib.lines[1], "Control  ✗ bounced   BS: back   q: close", "1 件の見出し")
t.matches(text(Ib), "When        %d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d   %(took 3 ms%)", "いつ（かかった時間）")
has(Ib, "Agent       [1] \"調査：既存設定の確認\"   at PreToolUse", "箱と合図")
has(Ib, "Control     hook \"protect-folders\" (wrapped)", "制御")
has(Ib, "            /home/user/.claude/hooks/protect-folders.py", "command は次の行")
has(Ib, "Looked at   Bash   rm -rf ./build/cache", "見たもの")
has(Ib, "Verdict     block  — answered with JSON permissionDecision \"deny\"", "判定と答え方")
has(Ib, "Why         protect-folders: rm -rf ./build/cache would delete", "理由")
has(Ib, "Effect      Claude Code did not run the tool. The agent received the reason as the tool's error.", "結果")
has(Ib, "Source      wrapper record (hooks.jsonl)", "出どころ")
has(Ib, "Note        This is what this hook answered.", "但し書き")
hasnt(Ib, "exit code 2", "exit 2 でなければ C9 の行なし")
t.eq(Ib.links[row_of(Ib, "Agent       ")], { kind = "agent", id = "a1" }, "箱の行は詳細へのリンク")
has(item(I.exit2), "Verdict     block  — exited with code 2", "exit2")
has(item(I.exit2), "With exit code 2, the text the model receives also names the registered command in [brackets].", "exit2 の但し書き（C9）")
has(item(I.exit2), "Why         (the hook gave no reason)", "理由なし")
local Ie = item(I.error)
has(Ie, "Control  ? no verdict", "error は ?")
has(Ie, "Verdict     error  — exited with code 1", "error の答え方")
has(Ie, "Effect      The hook failed. Claude Code went on WITHOUT this check.", "error の結果")
local Ia = item(I.aborted)
has(Ia, "Verdict     aborted  — timed out or was killed (signal 15)", "aborted の答え方")
has(Ia, "Why         timed out after 30.0 s — Claude Code went on without this check", "時間切れの理由")
has(Ia, "Effect      The hook did not answer in time. Claude Code went on WITHOUT this check.", "aborted の結果")
has(Ia, "            make test", "command")
hasnt(Ia, "Looked at", "道具でない合図（Stop）には見たものの行なし")
has(item(I.ask), "Effect      Claude Code asked you to confirm.", "ask の結果")
local Ip = item(I.pass)
has(Ip, "Control  ✓ passed", "通過")
has(Ip, "Effect      This hook let the call through.", "通過の結果")
has(Ip, "Note        protect-folders: checked 1 command", "hook の note")
hasnt(Ip, "Why ", "通過で理由なしなら理由の行なし")
local Inw = item(I.plain)
has(Inw, "Control     hook (not wrapped)", "包んでいない hook")
has(Inw, "            /home/user/bin/fmt-check.sh", "その command")
has(Inw, "Verdict     block  — seen in Claude Code's transcript", "transcript で見た")
has(Inw, "Source      Claude Code's transcript", "出どころ transcript")
local Iau = item(I.auto)
has(Iau, "Control     permission (auto mode)", "権限：auto mode")
has(Iau, "Verdict     deny  — auto mode", "判定")
has(Iau, "Source      PermissionDenied hook + Claude Code's transcript", "出どころは 2 つ")
hasnt(Iau, "Note        This is what", "権限には hook の但し書きなし")
has(item(I.user), "Verdict     deny  — you, or not granted, before it ran", "本人・動かす前")
has(item(I.rule), "Control     permission (rule)", "決まり")
has(item(I.other), "Verdict     deny  — other, weird-kind", "知らない種類はその語")
has(item(I.other), "Looked at   (tool not recorded)", "道具の記録なし")
has(item(I.cancel), "Effect      The call was cancelled.", "取り消し")
local Il = cv.lines_item(s, { id = "w:live", kind = "hook", wrapped = true, name = "slow", hook_event = "PreToolUse", agent_id = "a1",
  live = true, started_at = iso(os.time() - 3), tool_name = "Bash" }, { width = 140 })
has(Il, "Control  … running", "実行中")
has(Il, "Effect      The hook is still running.", "実行中の結果")
has(cv.lines_item(s, nil, { width = 100 }), "This control is no longer in the records.", "見つからない")

-- Effect の表（§6.3）の全行
local E = {
  { { kind = "hook", hook_event = "PreToolUse", verdict = "block" }, "controls.effect_not_run" },
  { { kind = "permission", verdict = "deny" }, "controls.effect_not_run" },
  { { kind = "hook", hook_event = "PreToolUse", verdict = "pass" }, "controls.effect_let_through" },
  { { kind = "hook", hook_event = "Stop", verdict = "error" }, "controls.effect_unchecked_error" },
  { { kind = "hook", hook_event = "PreToolUse", verdict = "aborted" }, "controls.effect_unchecked_timeout" },
  { { kind = "hook", hook_event = "Stop", verdict = "block" }, "controls.effect_kept_working" },
  { { kind = "hook", hook_event = "SubagentStop", verdict = "block" }, "controls.effect_kept_working" },
  -- 本人の修正指示は届け方ごとの文（分からなければ届け方に触れない文）。終わり際の hook の block とは別の鍵
  { { kind = "agentmap", verdict = "fix" }, "controls.effect_steer" },
  { { kind = "agentmap", name = "steer", verdict = "fix", delivery = "end" }, "controls.effect_steer_end" },
  { { kind = "agentmap", name = "steer", verdict = "fix", delivery = "tool" }, "controls.effect_steer_tool" },
  { { kind = "agentmap", name = "steer", verdict = "fix", delivery = "relay" }, "controls.effect_steer_relay" },
  { { kind = "agentmap", name = "steer", verdict = "fix", delivery = "terminal" }, "controls.effect_steer_terminal" },
  { { kind = "agentmap", name = "gate", verdict = "fix", delivery = "end" }, "controls.effect_steer_end" },
  { { kind = "hook", hook_event = "PostToolUse", verdict = "block" }, "controls.effect_told_after" },
  { { kind = "hook", hook_event = "UserPromptSubmit", verdict = "block" }, "controls.effect_prompt_blocked" },
  { { kind = "hook", hook_event = "PreToolUse", verdict = "ask" }, "controls.effect_asked" },
  { { kind = "permission", verdict = "cancelled" }, "controls.effect_cancelled" },
  { { kind = "agentmap", verdict = "held" }, "controls.effect_waiting" },
  { { kind = "agentmap", verdict = "pass" }, "controls.effect_went_on" },
  { { kind = "agentmap", verdict = "not_held" }, "controls.effect_not_held" },
}
for _, e in ipairs(E) do
  t.eq(cv.effect_key(s, e[1], NOW), e[2], "Effect: " .. vim.inspect(e[1], { newline = "", indent = "" }))
end
-- agentmap の 1 件（state が s.pauses / s.steers から作る分）
local Iag = cv.lines_item(s, { id = "a:pause:x", kind = "agentmap", name = "gate", agent_id = "a1", verdict = "pass",
  reason = "user", ms = 20000, ts = iso(NOW - 100) }, { width = 120, now = NOW })
has(Iag, "Control     agentmap \"gate\"", "agentmap の制御")
has(Iag, "Effect      It went on.", "関門を通った")
has(Iag, "Source      AgentMap's own records", "agentmap の出どころ")
local sp = dofile(here .. "/fixtures/state_small.lua") -- ROOT に再開済みの一時停止 1 件
local Bp = cv.lines_box(sp, "ROOT", { width = 120, now = NOW })
has(Bp, "Your gates, pauses and instructions (not counted in ✓ ✗ ?)", "一時停止は本人の操作の組に出る")
has(Bp, graph.pause_mark() .. " pause: resumed", "一時停止の行は一時停止の印と、何をしたか")
t.eq(Bp.lines[2], "✓ 0 passed · ✗ 0 bounced · ? 0 no verdict · … 0 running", "本人の操作は集計の行に数えない")
for row, l in pairs(Bp.links) do
  if l.kind == "control" and l.id:find("^a:pause:") then
    local c = stm.control_by_id(sp, l.id)
    t.ok(c ~= nil, "a:pause: の id で 1 件を引ける")
    has(cv.lines_item(sp, c, { width = 120, now = NOW }), "Effect      It went on.", "再開した一時停止は went on")
    local _ = row
  end
end

-- ------------------------------------------------------------
-- 3. run 全体（C）
-- ------------------------------------------------------------
add_count(s, "ROOT", "protect-folders", { p = 3, b = 1 })
add_count(s, "a2", "finish-needs-report", { b = 2 })
local FOREIGN = {
  { event = "PreToolUse", matcher = "Bash", command = "H='/home/user/.claude/hooks/protect-folders.py'; …agentmap-wrap…", wrapped = true,
    name = "protect-folders", real = "/home/user/.claude/hooks/protect-folders.py", type = "command" },
  { event = "Stop", matcher = nil, command = "…agentmap-wrap… make test", wrapped = true, name = "run-tests", real = "make test", type = "command" },
  { event = "PostToolUse", matcher = "Write|Edit", command = "~/bin/fmt.sh", wrapped = false, real = "~/bin/fmt.sh", type = "command" },
}
local hooks = require("agentmap.hooks")
local saved_fh = hooks.foreign_hooks
hooks.foreign_hooks = function() return FOREIGN end
local R = cv.lines_run(s, { width = 140, now = NOW })
hooks.foreign_hooks = saved_fh
local tot = stm.control_totals(s)
t.matches(R.lines[1], "^Controls in this run%s+Enter: details   BS: back$", "run の見出し")
t.eq(R.lines[2], ("✓ %d passed · ✗ %d bounced · ? %d no verdict"):format(tot.pass, tot.block, tot.unknown), "run の集計")
has(R, "Where agents were bounced", "跳ね返された箱")
local w1, wl1 = row_of(R, "  [1] 調査")
local w2 = row_of(R, "  [2] 実装")
local wr = row_of(R, "  ROOT ")
t.ok(w1 and w2 and wr and w1 < w2 and w2 < wr, "✗＋? の多い順（[1] 13 > [2] 2 > ROOT 1）")
t.ok(wl1 and wl1:find("protect-folders 2", 1, true) and wl1:find("auto mode 1", 1, true), "箱の行に何に跳ね返されたか（実際: " .. tostring(wl1) .. "）")
t.eq(R.links[w2], { kind = "agent", id = "a2" }, "箱の行は Enter でその箱の一覧")
local _, rtot = row_of(R, "  hook protect-folders")
t.ok(rtot and rtot:find("✓ 15  ✗  3", 1, true), "run の制御ごと（ROOT と a1 の合計。実際: " .. tostring(rtot) .. "）")
has(R, "Hooks in your Claude Code settings (as of now)", "設定の hook")
local s1 = row_of(R, "  PreToolUse  Bash           protect-folders        wrapped")
local s2 = row_of(R, "  Stop        *              run-tests              wrapped")
local s3 = row_of(R, "  PostToolUse Write|Edit     ~/bin/fmt.sh           not wrapped")
t.ok(s1 and s2 and s3, "設定の hook 3 行\n" .. text(R))
has(R, "Not wrapped: when such a hook blocks, fails or times out it is shown here", "包んでいない hook の但し書き")
local R0 = cv.lines_run(clean(), { width = 100, now = NOW, foreign = {} })
has(R0, "(no agent was bounced)", "0 件の run")
has(R0, "(no hooks other than AgentMap's own)", "設定に他の hook なし")
hasnt(R0, "Not wrapped:", "包んでいない hook が無ければ但し書きなし")

-- ------------------------------------------------------------
-- 4. バッファへ（open_*）
-- ------------------------------------------------------------
local buf = vim.api.nvim_create_buf(false, true)
local run = { state = s }
cv.open_box(run, "a1", buf, { width = 140, now = NOW })
local bl = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
t.eq(bl[1], B.lines[1], "open_box が書く")
t.eq(cv.filters[buf], "all", "既定の絞り込み")
cv.open_box(run, "a1", buf, { width = 140, now = NOW, filter = "unknown" })
cv.open_box(run, "a1", buf, { width = 140, now = NOW })
t.eq(cv.filters[buf], "unknown", "絞り込みはバッファごとに覚える")
local row = row_of(cv.lines_box(s, "a1", { width = 140, now = NOW, filter = "unknown" }), "? hook run-tests")
t.eq(cv.link_at(buf, row), { kind = "control", id = "w:rt-1" }, "link_at：出来事の行 → 1 件の id")
cv.open_item(run, "w:pf-1", buf, { width = 140, now = NOW })
t.eq(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], "Control  ✗ bounced   BS: back   q: close", "open_item が書く")
cv.open_run(run, buf, { width = 140, now = NOW, foreign = {} })
t.matches(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], "^Controls in this run", "open_run が書く")

-- ------------------------------------------------------------
-- 5. 日本語・印の字
-- ------------------------------------------------------------
require("agentmap.i18n").setup("ja")
local Bj = cv.lines_box(s, "a1", { width = 140, now = NOW })
t.matches(Bj.lines[1], "^%[1%] \"調査：既存設定の確認\" の制御", "ja の見出し")
has(Bj, "制御ごと", "ja：制御ごと")
has(cv.lines_item(s, I.auto, { width = 140, now = NOW }), "permission (auto モード)", "ja：auto モード")
require("agentmap.i18n").setup("en")
require("agentmap.config").setup({ controls = { marks = { pass = "o", block = "x" } } })
local Bm = cv.lines_box(s, "a1", { width = 140, now = NOW })
t.matches(Bm.lines[2], "^o %d+ passed · x %d+ bounced", "印の字を替えると一覧も替わる")
require("agentmap.config").setup({})
t.ok(graph.control_mark_chars().pass == "✓", "既定に戻る")

-- C の画面の 1 秒ごとの描き直しで settings.json を読み直さない（初回レビューの指摘 15）
do
  local hooks = require("agentmap.hooks")
  local saved = hooks.foreign_hooks
  local calls = 0
  hooks.foreign_hooks = function() calls = calls + 1 return {} end
  local proj = vim.fn.tempname()
  vim.fn.mkdir(proj .. "/.claude", "p")
  local sp = proj .. "/.claude/settings.json"
  vim.fn.writefile({ "{}" }, sp)
  local uv = vim.uv or vim.loop
  uv.fs_utime(sp, NOW - 100, NOW - 100)
  if cv.foreign_reset then cv.foreign_reset() end
  local x = clean()
  for _ = 1, 3 do cv.lines_run(x, { width = 100, now = NOW, cwd = proj }) end
  t.eq(calls, 1, "3 回描いても settings.json を読むのは 1 回")
  uv.fs_utime(sp, NOW - 50, NOW - 50)
  cv.lines_run(x, { width = 100, now = NOW, cwd = proj })
  t.eq(calls, 2, "更新日時が変わったら読み直す")
  cv.lines_run(x, { width = 100, now = NOW, cwd = proj })
  t.eq(calls, 2, "変わらなければ読まない")
  if cv.foreign_reset then cv.foreign_reset() end
  cv.lines_run(x, { width = 100, now = NOW, cwd = proj })
  t.eq(calls, 3, "画面を開き直したら（foreign_reset）読み直す")
  local other = vim.fn.tempname()
  cv.lines_run(x, { width = 100, now = NOW, cwd = other })
  t.eq(calls, 4, "別のフォルダなら読み直す")
  hooks.foreign_hooks = saved
  vim.fn.delete(proj, "rf")
end

t.done()
