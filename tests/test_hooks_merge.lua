-- Tests for hooks.lua. Fixture strings only: the real settings.json is never read or written.
--   ・並びと書式を崩さずに読み書きできる
--   ・他の hooks や設定は残す／自分の古い登録（改名前の agentflow-collect を含む）は置き換える／何度実行しても同じ
--   ・書き換える前に控え（.bak-日時）を作る
--   ・command は '<python>' '<plugin>/bin/agentmap-collect' --root '<root>'（DESIGN §4.2）
--   ・status() は installed / outdated / partial / missing
--   ・v0.1.1：PostToolUse に TaskCreate|TaskUpdate|TaskList、PreToolUse に修正指示の配達（同期・門番つき）の 2 組目、
--     SubagentStop / Stop は同期で --steer --record（DESIGN-v0.2 §2.2、DESIGN-v0.2-steer §7）
--   ・v0.1.2：配達の 2 種に --pause --max-wait <auto_resume_s> と timeout auto_resume_s + 30（既定 630）。
--     門番は pause.pending も見る。status() は機能語と timeout も見る（DESIGN-v0.1.2-pause §7）
--   ・v0.1.2（steer2）：既定の mode は stop。門番は pause.pending だけ、終わりの command に --at-stop は書かない。
--     mode deny / context は v0.1.1 と同じ語。pause 無効かつ stop なら PreToolUse の配達の組は登録しない。
--     PostToolUse に SendMessage。features() に mode / at_stop / sendmessage。status() は mode も見る
--     （DESIGN-v0.1.2-steer2 §8）
--   ・v0.1.2（handback）：記録係の PreToolUse に SubagentHandback、matcher SubagentHandback の門番
--     （--handback relay|deny）、features().handback、古い登録は outdated（DESIGN-v0.1.2-handback §6）
--   ・v0.2（controls）：PermissionDenied は任意（status() は見ない）、install() で足す。wrap_command() と
--     foreign_hooks()。包み越しの検査 hook は install() で変わらない（DESIGN-v0.2-controls §7）
local t = require("t")
local J = require("agentmap.jsonfmt")
local hooks = require("agentmap.hooks")

local notes = {}
vim.notify = function(msg, lvl) notes[#notes + 1] = { msg = msg, lvl = lvl } end

local function read(p)
  local f = io.open(p, "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end
local function write(p, s)
  local f = assert(io.open(p, "wb"))
  f:write(s)
  f:close()
end
local function baks(dir)
  local n = 0
  for name in vim.fs.dir(dir) do
    if name:find("%.bak%-") then n = n + 1 end
  end
  return n
end

local CMD = "python3 /opt/test/bin/agentmap-collect"
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")

-- 1. 読み書きで書式が変わらない
local sample = [[
{
  "permissions": {
    "defaultMode": "auto",
    "deny": []
  },
  "env": {},
  "z": 1.5,
  "a": -3,
  "s": "日本語 \"引用\" \\ 改行\n タブ\t",
  "n": null,
  "b": false
}
]]
t.eq(J.encode(J.decode(sample)) .. "\n", sample, "書式と並びを保ったまま読み書きできる")
t.eq(J.decode('"\\u00e9\\ud83d\\ude00"'), "é😀", "\\u の読み取り（サロゲート対も）")
t.ok(not pcall(J.decode, '{"a":1,}'), "壊れた JSON はエラー")

-- 本物の settings.json の代わり：改名前（agentflow-collect）の登録が入った設定の例。
-- 他人の hooks・ほかの設定・日本語の値を含む。本物は読まない（どの PC でも同じ結果にするため）
local LEGACY = "python3 /home/user/.config/nvim/bin/agentflow-collect"
local real_like = [[
{
  "permissions": {
    "allow": [
      "Bash(git status:*)"
    ],
    "defaultMode": "auto"
  },
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "python3 /home/user/.config/nvim/bin/agentflow-collect",
            "async": true,
            "timeout": 10
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "echo 他人の hook"
          }
        ]
      },
      {
        "matcher": "Agent|Write|Edit",
        "hooks": [
          {
            "type": "command",
            "command": "python3 /home/user/.config/nvim/bin/agentflow-collect",
            "async": true,
            "timeout": 10
          }
        ]
      }
    ]
  },
  "statusLine": {
    "type": "command",
    "command": "~/.claude/statusline.sh"
  }
}
]]
t.eq(J.encode(J.decode(real_like)) .. "\n", real_like, "設定の例も書式が変わらない")

-- 2. merge（表の上だけ）
local desired = hooks.desired(CMD)
t.eq(#J.keys(desired), 10, "登録するイベントは 10 個（v0.2 で PermissionDenied）")
t.eq(desired.PostToolUse[1].matcher, "Agent|AskUserQuestion|Write|Edit|MultiEdit|NotebookEdit|Bash|EnterWorktree|ExitWorktree|TaskCreate|TaskUpdate|TaskList|SendMessage", "PostToolUse の対象（手順表の 3 つと SendMessage を含む）")
t.eq(hooks._steer_cfg(nil).mode, "stop", "既定の steer.mode は stop（0.1.2）")
t.eq(desired.PreToolUse[1].matcher, "Agent|AskUserQuestion|SubagentHandback", "PreToolUse の 1 組目は Agent・AskUserQuestion・SubagentHandback（記録）")
t.eq(#desired.PreToolUse, 3, "PreToolUse は 3 組（記録・配達・SubagentHandback の門番）")
t.eq(desired.PreToolUse[2].matcher, nil, "配達の組は matcher 無し（全部の道具）")
t.eq(desired.PreToolUse[2].hooks[1].async, false, "配達の組は同期（止めるため）")
t.eq(desired.PreToolUse[1].hooks[1].async, true, "記録の組は async のまま")
local root0 = require("agentmap.config").root()
t.eq(desired.PreToolUse[2].hooks[1].command,
  "[ -e " .. hooks.quote(root0 .. "/pause.pending") .. " ] || exit 0; exec " .. CMD .. " --steer --mode stop --pause --max-wait 600",
  "門番の command（mode stop）は pause.pending だけ見る → exec で collector --steer --mode stop --pause")
t.ok(not desired.PreToolUse[2].hooks[1].command:find("steer.pending", 1, true), "mode stop の門番は steer.pending を見ない")
t.eq(desired.SubagentStop[1].hooks[1].command, CMD .. " --steer --mode stop --pause --max-wait 600 --record",
  "SubagentStop は記録＋終わり際の配達＋一時停止（--at-stop は書かない）")
t.eq(desired.SubagentStop[1].hooks[1].async, false, "SubagentStop は同期")
t.eq(desired.Stop[1].hooks[1].command, CMD .. " --steer --mode stop --pause --max-wait 600 --record", "Stop も記録＋終わり際の配達＋一時停止")
t.eq(desired.SessionEnd[1].hooks[1].command, CMD, "SessionEnd は記録だけ")
t.eq(desired.PreToolUse[2].hooks[1].timeout, 630, "配達の門番の timeout は 630（auto_resume_s + 30）")
t.eq(desired.SubagentStop[1].hooks[1].timeout, 630, "SubagentStop の timeout は 630")
t.eq(desired.PreToolUse[1].hooks[1].timeout, 10, "記録用の timeout は 10 のまま")
t.eq(desired.SessionEnd[1].hooks[1].timeout, 10, "SessionEnd の timeout は 10")
t.eq(#hooks.events(), 12, "events() は 12 件（steer 有効）")
t.eq(#hooks.events({ enabled = false }), 12, "steer 無効でも pause 有効なら配達の組は残る（12 件）")
t.eq(#hooks.events({ enabled = false }, false), 10, "events() は 10 件（steer も pause も無効）")
local function ev_opts(list, name)
  for _, e in ipairs(list) do if e[1] == name then return e[3] or {} end end
  return {}
end
t.eq(ev_opts(hooks.events({ enabled = true, at_stop = false }, false), "SubagentStop").steer, true,
  "at_stop は廃止：false でも steer 有効なら SubagentStop は配達する（常に on）")
t.eq(#hooks.events({ enabled = true, mode = "stop" }, false), 10, "mode stop・pause 無効なら PreToolUse の配達の組は登録しない（10 件）")
t.eq(#hooks.events({ enabled = true, mode = "deny" }, false), 12, "mode deny なら pause 無効でも PreToolUse の配達の組と SubagentHandback の門番は残る（12 件）")
t.eq(#hooks.events({ enabled = true, mode = "context" }, false), 12, "mode context も同じ（12 件）")
t.eq(ev_opts(hooks.events({ enabled = false }, false), "SubagentStop").steer or false, false,
  "steer も pause も無効なら SubagentStop は記録だけ")
t.eq(desired.SessionStart[1].matcher, nil, "SessionStart に matcher は付けない")
t.eq(desired.Stop[1].hooks[1].async, false, "Stop は同期（終了時の取りこぼし防止）")
t.eq(desired.SessionEnd[1].hooks[1].async, false, "SessionEnd は同期")
t.eq(desired.PostToolUse[1].hooks[1].async, true, "ほかは async")
t.eq(desired.Stop[1].hooks[1].timeout, 630, "Stop の timeout 630 秒（一時停止で待つため）")
t.eq(desired.PostToolUse[1].hooks[1].timeout, 10, "記録だけの組は timeout 10 秒")
t.matches(J.encode(desired.Stop[1]), '^{\n  "hooks": %[\n    {\n      "type": "command",\n      "command": ', "項目の並び")

local existing = J.decode([[
{
  "model": "x",
  "hooks": {
    "PostToolUse": [
      { "matcher": "Bash", "hooks": [ { "type": "command", "command": "echo mine" } ] },
      { "matcher": "Agent", "hooks": [ { "type": "command", "command": "python3 /old/agentmap-collect" },
                                       { "type": "command", "command": "echo keep-me" } ] }
    ],
    "Notification": [
      { "hooks": [ { "type": "command", "command": "python3 /old/agentmap-collect" } ] },
      { "hooks": [ { "type": "command", "command": "notify-send hi" } ] }
    ],
    "TaskCreated": [
      { "hooks": [ { "type": "command", "command": "python3 /old/agentmap-collect" } ] }
    ]
  },
  "after": true
}
]])
local before_text = J.encode(existing)
local merged, changed = hooks.merge(existing, desired)
t.ok(changed, "変更あり")
t.eq(J.encode(existing), before_text, "元の表は変えない")
t.eq(J.keys(merged), { "model", "hooks", "after" }, "上の段の並びはそのまま")
local post = merged.hooks.PostToolUse
t.eq(post[1].hooks[1].command, "echo mine", "他人の hooks は残る")
t.eq(#post[2].hooks, 1, "混ざっていた組から自分の古い分だけ抜く")
t.eq(post[2].hooks[1].command, "echo keep-me", "同じ組の他人の分は残る")
t.eq(post[3].hooks[1].command, CMD, "新しい登録は最後に足す")
t.eq(#post, 3, "PostToolUse は 3 組")
t.eq(#merged.hooks.Notification, 1, "対象外のイベントからは自分の分を消す")
t.eq(merged.hooks.Notification[1].hooks[1].command, "notify-send hi", "他人の分は残る")
t.eq(merged.hooks.TaskCreated, nil, "自分の分しか無かった対象外イベントは消す")
local n_ours = 0
for _, ev in ipairs(J.keys(merged.hooks)) do
  for _, g in ipairs(merged.hooks[ev]) do
    for _, h in ipairs(g.hooks) do
      if h.command:find("agentmap-collect", 1, true) then n_ours = n_ours + 1 end
    end
  end
end
t.eq(n_ours, 12, "自分の分はちょうど 12 個")
local again, changed2 = hooks.merge(merged, desired)
t.ok(not changed2, "2 回目の merge は変更なし")
t.eq(J.encode(again), J.encode(merged), "2 回目の結果も同じ")

-- 3. install（一時ファイル）
local path = dir .. "/settings.json"
-- 改名前の登録が入った設定から始める。古い登録は置き換わり、二重にならないこと
write(path, real_like)
local orig = read(path)
local ok, info = hooks.install({ path = path, cmd = CMD, yes = true })
t.ok(ok and info.changed, "1 回目は書き換える")
t.ok(info.backup and read(info.backup) == orig, "控えは元と同じ中身")
t.eq(baks(dir), 1, "控えは 1 つ")
local after = read(path)
local parsed = J.decode(after)
t.eq(hooks.status(path), "installed", "登録済みと判定")
local orig_parsed = J.decode(orig)
for _, k in ipairs(J.keys(orig_parsed)) do
  if k ~= "hooks" then
    t.eq(J.encode(parsed[k]), J.encode(orig_parsed[k]), "他の設定はそのまま: " .. k)
  end
end
t.eq(vim.list_slice(J.keys(parsed), 1, #J.keys(orig_parsed)), J.keys(orig_parsed), "項目の並びもそのまま")
t.matches(after, "\n$", "末尾に改行")
t.matches(info.diff or "", '%+            "command": "python3 /opt/test/bin/agentmap%-collect"', "差分に追加分が出る")
t.matches(info.diff or "", '%-            "command": "python3 /home/user/%.config/nvim/bin/agentflow%-collect"', "差分に古い登録の削除が出る")
t.ok(not after:find("agentflow-collect", 1, true), "改名前の登録は残らない（記録が二重にならない）")
t.eq(select(2, after:gsub("agentmap%-collect", "")), 12, "新しい登録はちょうど 12 個")
t.ok(after:find("echo 他人の hook", 1, true), "他人の hook は残る")

local ok2, info2 = hooks.install({ path = path, cmd = CMD, yes = true })
t.ok(ok2 and not info2.changed, "2 回目は変更なし")
t.eq(read(path), after, "2 回目はファイルも変わらない")
t.eq(baks(dir), 1, "2 回目は控えを増やさない")
t.matches(notes[#notes].msg, "^AgentMap: No change %(hooks already registered%): ", "変更なしと知らせる")

-- dry_run は書き換えない
local path2 = dir .. "/dry.json"
write(path2, orig)
local ok3, info3 = hooks.install({ path = path2, cmd = CMD, dry_run = true })
t.ok(ok3 and info3.changed and info3.diff, "dry_run は差分だけ返す")
t.eq(read(path2), orig, "dry_run はファイルを変えない")

-- 無いファイルは新しく作る（控えは無し）
local path3 = dir .. "/new/settings.json"
vim.fn.mkdir(dir .. "/new", "p")
local ok4, info4 = hooks.install({ path = path3, cmd = CMD, yes = true })
t.ok(ok4 and info4.changed and not info4.backup, "無ければ新しく作る")
t.eq(hooks.status(path3), "installed", "新しいファイルも登録済み")

-- 壊れた JSON は触らない
local path5 = dir .. "/broken.json"
write(path5, "{ broken")
local ok5 = hooks.install({ path = path5, cmd = CMD, yes = true })
t.ok(not ok5, "壊れた JSON なら書き換えない")
t.eq(read(path5), "{ broken", "壊れたファイルはそのまま")

-- 一部だけ登録されている状態
local part = J.decode(orig)
J.set(part, "hooks", J.obj({ { "Stop", J.array({ J.copy(desired.Stop[1]) }) } }))
write(dir .. "/part.json", J.encode(part) .. "\n")
t.eq(hooks.status(dir .. "/part.json"), "partial", "一部だけなら partial")
t.eq(hooks.status(dir .. "/none.json"), "missing", "ファイルが無ければ missing")

-- 試験中は path 無しでは動かない（本物を書き換えない保険）
t.ok(not pcall(hooks.install, { cmd = CMD, yes = true }), "path 無しは試験中エラー")

-- シンボリックリンクなら先を書き換え、リンクは残す
local target = dir .. "/target.json"
write(target, orig)
vim.uv.fs_symlink(target, dir .. "/link.json")
hooks.install({ path = dir .. "/link.json", cmd = CMD, yes = true })
t.ok(vim.uv.fs_lstat(dir .. "/link.json").type == "link", "リンクはリンクのまま")
t.eq(hooks.status(target), "installed", "リンク先が書き換わる")

-- 4. 改名前の印も「自分の分」
t.ok(hooks.is_ours({ command = LEGACY }), "agentflow-collect も自分の分")
t.ok(hooks.is_ours({ command = CMD }), "agentmap-collect は自分の分")
t.ok(not hooks.is_ours({ command = "echo hi" }), "他人の分は違う")
local legacy_only = J.decode(real_like)
local m2 = hooks.merge(legacy_only, desired)
local legacy_left = 0
for _, ev in ipairs(J.keys(m2.hooks)) do
  for _, g in ipairs(m2.hooks[ev]) do
    for _, h in ipairs(g.hooks) do
      if h.command:find("agentflow-collect", 1, true) then legacy_left = legacy_left + 1 end
    end
  end
end
t.eq(legacy_left, 0, "merge で改名前の登録は全部消える")

-- 5. status: outdated（全イベントに自分の分があるが、matcher の組が違う）
local stale = J.decode(J.encode(J.obj({ { "hooks", hooks.desired(LEGACY) } })))
stale.hooks.PreToolUse[1].matcher = "Agent"   -- AskUserQuestion を足す前の登録
write(dir .. "/stale.json", J.encode(stale) .. "\n")
t.eq(hooks.status(dir .. "/stale.json"), "outdated", "matcher が古ければ outdated")
write(dir .. "/legacy_full.json", J.encode(J.obj({ { "hooks", hooks.desired(LEGACY) } })) .. "\n")
t.eq(hooks.status(dir .. "/legacy_full.json"), "installed", "command の中身は比べない（改名前でも組が同じなら installed）")
local extra = J.decode(J.encode(J.obj({ { "hooks", hooks.desired(CMD) } })))
J.set(extra.hooks, "Notification", J.array({ J.copy(desired.Stop[1]) }))
write(dir .. "/extra.json", J.encode(extra) .. "\n")
t.eq(hooks.status(dir .. "/extra.json"), "outdated", "対象外のイベントに自分の分が残っていれば outdated")
local ok6, info6 = hooks.install({ path = dir .. "/stale.json", cmd = CMD, yes = true, quiet = true })
t.ok(ok6 and info6.changed, "outdated から登録し直せる")
t.eq(hooks.status(dir .. "/stale.json"), "installed", "登録し直すと installed")

-- 6. command の形（DESIGN §4.2, S14）
t.eq(hooks.quote("/a/b-c_d.e"), "/a/b-c_d.e", "安全な文字だけなら囲まない")
t.eq(hooks.quote("/a b/c"), "'/a b/c'", "空白があれば単引用符で囲む")
t.eq(hooks.quote("it's"), "'it'\\''s'", "単引用符は '\\'' にする")
t.eq(hooks.quote('a"b'), "'a\"b'", "二重引用符も囲む")
local plugin = hooks.plugin_dir()
t.eq(hooks.collector_path(), plugin .. "/bin/agentmap-collect", "collector はプラグインの bin/ にある")
t.ok(vim.uv.fs_stat(hooks.collector_path()) ~= nil, "collector が実在する: " .. hooks.collector_path())
t.ok(not plugin:find("\\", 1, true), "区切りは / だけ")
local cmd1 = hooks.default_cmd({ python = { "python3" }, root = "/data/agentflow" })
t.eq(cmd1, "python3 " .. hooks.quote(plugin .. "/bin/agentmap-collect") .. " --root /data/agentflow", "--root 付きの command")
local cmd2 = hooks.default_cmd({ python = { "py", "-3" }, root = "C:\\Users\\A B\\agentflow" })
t.eq(cmd2, "py -3 " .. hooks.quote(plugin .. "/bin/agentmap-collect") .. " --root 'C:/Users/A B/agentflow'",
  "py -3 と、空白・\\ を含む root（/ に直して囲む）")
t.eq(hooks.default_cmd({ python = { "python3" }, root = false }), "python3 " .. hooks.quote(plugin .. "/bin/agentmap-collect"),
  "root = false なら --root を付けない")
local cmd3 = hooks.default_cmd({ python = { "python3" } })
t.ok(cmd3:find("--root " .. hooks.quote(require("agentmap.config").root()), 1, true), "root 省略時は config.root()")
local cmd4 = hooks.default_cmd({ python = { "/opt/my python/bin/python3" }, root = "/r" })
t.matches(cmd4, "^'/opt/my python/bin/python3' ", "空白を含む python も囲む")

-- install({ root = ... }) が command に入る（cmd を渡さない、本当の組み立て）
local path7 = dir .. "/root.json"
write(path7, "{}\n")
local ok7 = hooks.install({ path = path7, root = "/tmp/agentmap-test/store", yes = true, quiet = true })
t.ok(ok7, "root 指定で登録できる")
local saved = J.decode(read(path7))
local c7 = saved.hooks.SessionEnd[1].hooks[1].command
t.matches(c7, "agentmap%-collect", "collector の名前が入る")
t.matches(c7, "%-%-root /tmp/agentmap%-test/store$", "--root が入る")
local ok8, info8 = hooks.install({ path = path7, root = "/tmp/agentmap-test/store", yes = true, quiet = true })
t.ok(ok8 and not info8.changed, "同じ root なら 2 回目は変更なし")
local ok9, info9 = hooks.install({ path = path7, root = false, yes = true, quiet = true })
t.ok(ok9 and info9.changed, "root を外すと変更あり")
t.ok(not J.decode(read(path7)).hooks.SessionEnd[1].hooks[1].command:find("--root", 1, true), "root = false なら --root 無し")
t.matches(saved.hooks.PreToolUse[2].hooks[1].command, "^%[ %-e /tmp/agentmap%-test/store/pause%.pending %] ", "門番は --root の保存先の印を見る")

-- 6b. v0.1.0 の登録（PreToolUse 1 組・Task の matcher 無し）は outdated、登録し直すと installed
local v01 = J.decode(J.encode(J.obj({ { "hooks", hooks.desired(CMD, { steer = false }) } })))
v01.hooks.PostToolUse[1].matcher = "Agent|AskUserQuestion|Write|Edit|MultiEdit|NotebookEdit|Bash|EnterWorktree|ExitWorktree"
write(dir .. "/v01.json", J.encode(v01) .. "\n")
t.eq(hooks.status(dir .. "/v01.json"), "outdated", "v0.1.0 の登録は outdated")
local okv, infov = hooks.install({ path = dir .. "/v01.json", cmd = CMD, yes = true, quiet = true })
t.ok(okv and infov.changed, "v0.1.0 の登録から登録し直せる")
t.eq(hooks.status(dir .. "/v01.json"), "installed", "登録し直すと installed")
local v02 = J.decode(read(dir .. "/v01.json"))
t.eq(#v02.hooks.PreToolUse, 3, "PreToolUse に 2 組目と 3 組目が足される")
local okv2, infov2 = hooks.install({ path = dir .. "/v01.json", cmd = CMD, yes = true, quiet = true })
t.ok(okv2 and not infov2.changed, "PreToolUse が 3 組でも 2 回目は変更なし")
-- 片方だけ（配達の組が消えた）→ outdated → 戻す
local half = J.decode(read(dir .. "/v01.json"))
table.remove(half.hooks.PreToolUse, 2)
write(dir .. "/half.json", J.encode(half) .. "\n")
t.eq(hooks.status(dir .. "/half.json"), "outdated", "配達の組が無ければ outdated")
local okh = hooks.install({ path = dir .. "/half.json", cmd = CMD, yes = true, quiet = true })
t.ok(okh and #J.decode(read(dir .. "/half.json")).hooks.PreToolUse == 3, "足りない組を足し直す")
-- 他人の PreToolUse は残る
local others = J.decode(read(dir .. "/v01.json"))
others.hooks.PreToolUse[#others.hooks.PreToolUse + 1] = J.decode('{ "matcher": "Bash", "hooks": [ { "type": "command", "command": "echo guard-of-someone" } ] }')
write(dir .. "/others.json", J.encode(others) .. "\n")
local oko, infoo = hooks.install({ path = dir .. "/others.json", cmd = CMD, yes = true, quiet = true })
t.ok(oko and not infoo.changed, "他人の PreToolUse があっても自分の 3 組が揃っていれば変更なし")
-- steer.enabled = false（と pause.enabled = false）→ 1 組に戻る（outdated ではなく installed）
local config0 = require("agentmap.config")
config0.setup({ steer = false })
t.eq(#hooks.events(), 12, "steer = false でも pause が有効なら events() は 12 件")
config0.setup({ steer = false, pause = false })
t.eq(#hooks.events(), 10, "steer = false・pause = false なら events() は 10 件")
t.eq(hooks.status(dir .. "/v01.json"), "outdated", "steer を切ると、配達の組の残った登録は outdated")
local okf, infof = hooks.install({ path = dir .. "/v01.json", cmd = CMD, yes = true, quiet = true })
t.ok(okf and infof.changed, "steer = false で登録し直せる")
local off = J.decode(read(dir .. "/v01.json"))
t.eq(#off.hooks.PreToolUse, 1, "steer = false なら PreToolUse は 1 組")
t.eq(off.hooks.SubagentStop[1].hooks[1].command, CMD, "steer = false なら SubagentStop は記録だけ")
t.eq(off.hooks.SubagentStop[1].hooks[1].timeout, 10, "記録だけに戻れば timeout も 10")
t.eq(off.hooks.SubagentStop[1].hooks[1].async, true, "steer = false なら SubagentStop は async に戻る")
t.eq(off.hooks.Stop[1].hooks[1].async, false, "steer = false でも Stop は同期（記録の取りこぼし防止）")
t.eq(hooks.status(dir .. "/v01.json"), "installed", "steer = false で登録し直すと installed")
-- mode = context（at_stop = false は 0.1.2 から無視）
config0.setup({ steer = { mode = "context", at_stop = false }, pause = false })
local dctx = hooks.desired(CMD)
t.eq(dctx.PreToolUse[2].hooks[1].command, "[ -e " .. hooks.quote(root0 .. "/steer.pending") .. " ] || exit 0; exec "
  .. CMD .. " --steer --mode context", "mode = context：門番は steer.pending を見て --mode context（v0.1.1 の語）")
t.eq(dctx.SubagentStop[1].hooks[1].command, CMD .. " --steer --mode context --at-stop --record",
  "mode = context：at_stop = false は無視、SubagentStop は --at-stop 付きで配達")
t.eq(#hooks.events(), 12, "mode = context・pause 無効でも PreToolUse の配達（と SubagentHandback の門番 deny）は残る")
config0.setup({ steer = { at_stop = false } })
t.eq(hooks.desired(CMD).SubagentStop[1].hooks[1].command, CMD .. " --steer --mode stop --pause --max-wait 600 --record",
  "at_stop = false を書いても既定の mode stop の command のまま")
config0.setup({ steer = { mode = "stop" }, pause = false })
local dstop = hooks.desired(CMD)
t.eq(#dstop.PreToolUse, 1, "mode stop・pause 無効：PreToolUse は記録の 1 組だけ")
t.eq(dstop.SubagentStop[1].hooks[1].command, CMD .. " --steer --mode stop --record", "mode stop・pause 無効：SubagentStop は --steer --mode stop --record")
t.eq(dstop.SubagentStop[1].hooks[1].timeout, 10, "mode stop・pause 無効：timeout 10")
local gs = hooks.steer_cmd({ record = CMD, root = "/r", mode = "stop", pause = false })
t.eq(gs, "exit 0; exec " .. CMD .. " --steer --mode stop", "steer_cmd（stop・pause 無効）：門番は exit 0 だけ（登録されない）")
config0.setup({})
local g2, s2 = hooks.steer_cmd({ record = CMD, root = "/r x", mode = "deny", at_stop = true, pause = false })
t.eq(g2, "[ -e '/r x/steer.pending' ] || exit 0; exec " .. CMD .. " --steer --mode deny",
  "steer_cmd（pause 無効）: v0.1.1 と同じ門番（空白を含む root は囲む）")
t.eq(s2, CMD .. " --steer --mode deny --at-stop --record", "steer_cmd（pause 無効）: v0.1.1 と同じ終わりの command")
local g3, s3 = hooks.steer_cmd({ record = CMD, root = "/r x", mode = "deny", at_stop = true })
t.eq(g3, "[ -e '/r x/steer.pending' ] || [ -e '/r x/pause.pending' ] || exit 0; exec " .. CMD
  .. " --steer --mode deny --pause --max-wait 600", "steer_cmd: 門番は印を 2 つ見る")
t.eq(s3, CMD .. " --steer --mode deny --at-stop --pause --max-wait 600 --record", "steer_cmd: 終わりの command に --pause")
config0.setup({})

-- 6b2. 一時停止の登録（DESIGN-v0.1.2-pause §7・§10）
-- pause.enabled = false なら command も timeout も v0.1.1 と同じ
local d_off = hooks.desired(CMD, { steer = { mode = "deny" }, pause = false })
t.eq(d_off.PreToolUse[2].hooks[1].command, "[ -e " .. hooks.quote(root0 .. "/steer.pending") .. " ] || exit 0; exec "
  .. CMD .. " --steer --mode deny", "mode deny・pause 無効：門番は v0.1.1 と同じ文字列")
t.eq(d_off.Stop[1].hooks[1].command, CMD .. " --steer --mode deny --at-stop --record", "mode deny・pause 無効：Stop も v0.1.1 と同じ")
t.eq(d_off.Stop[1].hooks[1].timeout, 10, "pause 無効：timeout 10")
local d_deny = hooks.desired(CMD, { steer = { mode = "deny" } })
t.eq(d_deny.PreToolUse[2].hooks[1].command, "[ -e " .. hooks.quote(root0 .. "/steer.pending") .. " ] || [ -e "
  .. hooks.quote(root0 .. "/pause.pending") .. " ] || exit 0; exec " .. CMD .. " --steer --mode deny --pause --max-wait 600",
  "mode deny・pause 有効：門番は印を 2 つ見る（v0.1.2 の作業中の語）")
t.eq(d_deny.SubagentStop[1].hooks[1].command, CMD .. " --steer --mode deny --at-stop --pause --max-wait 600 --record",
  "mode deny・pause 有効：SubagentStop は --at-stop 付き")
-- auto_resume_s = 1200 → timeout 1230、--max-wait 1200
local d12 = hooks.desired(CMD, { pause = { auto_resume_s = 1200 } })
t.eq(d12.PreToolUse[2].hooks[1].timeout, 1230, "auto_resume_s 1200 → 門番の timeout 1230")
t.eq(d12.SubagentStop[1].hooks[1].timeout, 1230, "auto_resume_s 1200 → SubagentStop の timeout 1230")
t.matches(d12.Stop[1].hooks[1].command, " %-%-pause %-%-max%-wait 1200 %-%-record$", "auto_resume_s 1200 → --max-wait 1200")
t.eq(hooks.timeout_for({ "PreToolUse", nil, { sync = true, steer = true } }, { auto_resume_s = 3 }), 35,
  "timeout_for：auto_resume_s は 5 秒より短くしない")
t.eq(hooks.timeout_for({ "SessionEnd", nil, { sync = true } }), 10, "timeout_for：配達でない組は 10")
-- features()
local fpath = dir .. "/v012.json"
write(fpath, J.encode(J.obj({ { "hooks", hooks.desired(CMD) } })) .. "\n")
t.eq(hooks.features(fpath), { steer = true, pause = true, max_wait = 600, guard_timeout = 630, stop_timeout = 630,
  mode = "stop", at_stop = true, sendmessage = true, handback = "relay", permission_denied = true },
  "features()：v0.1.2 の登録は --steer・--pause・--max-wait 600・timeout 630・mode stop・SendMessage・--handback relay")
t.eq(hooks.status(fpath), "installed", "v0.1.2 の登録は installed")
-- v0.1.1 の形（mode deny --at-stop・--pause 無し・timeout 10・SendMessage 無し）→ outdated
local V011_MATCHER = "Agent|AskUserQuestion|Write|Edit|MultiEdit|NotebookEdit|Bash|EnterWorktree|ExitWorktree|TaskCreate|TaskUpdate|TaskList"
local function v011_hooks(cmd)
  local h = J.decode(J.encode(hooks.desired(cmd, { steer = { mode = "deny" }, pause = false })))
  h.PostToolUse[1].matcher = V011_MATCHER
  J.del(h, "PermissionDenied") -- v0.1.1 の登録には無い（v0.2 で足した任意の 1 件）
  return h
end
local v011 = dir .. "/v011.json"
write(v011, J.encode(J.obj({ { "hooks", v011_hooks(CMD) } })) .. "\n")
t.eq(hooks.features(v011), { steer = true, pause = false, guard_timeout = 10, stop_timeout = 10, mode = "deny", at_stop = true,
  sendmessage = false, handback = "deny", permission_denied = false }, "features()：v0.1.1 の登録は mode deny・--at-stop・--pause 無し・timeout 10・SendMessage 無し")
t.eq(hooks.status(v011), "outdated", "v0.1.1 の登録は outdated")
t.eq(hooks.status(v011, { mode = "deny" }, false), "outdated", "pause を切り mode deny でも、SendMessage が無いので outdated")
local v011b = J.decode(read(v011))
v011b.hooks.PostToolUse[1].matcher = V011_MATCHER .. "|SendMessage"
write(dir .. "/v011b.json", J.encode(v011b) .. "\n")
t.eq(hooks.status(dir .. "/v011b.json", { mode = "deny" }, false), "installed", "mode deny・pause 無効の設定なら deny の登録（SendMessage あり）は installed")
t.eq(hooks.status(dir .. "/v011b.json", { mode = "stop" }, { enabled = false }), "outdated",
  "mode stop の設定で deny の登録は outdated（組が同じでも mode が違う。pause 無効なら門番の組も余る）")
-- v0.1.2 の作業中の登録（deny --at-stop --pause、SendMessage 無し）→ outdated、mode は deny
local wip = J.decode(J.encode(J.obj({ { "hooks", hooks.desired(CMD, { steer = { mode = "deny" } }) } })))
wip.hooks.PostToolUse[1].matcher = V011_MATCHER
write(dir .. "/wip.json", J.encode(wip) .. "\n")
t.eq(hooks.features(dir .. "/wip.json").mode, "deny", "features()：v0.1.2 作業中の登録は mode deny")
t.eq(hooks.status(dir .. "/wip.json"), "outdated", "v0.1.2 作業中の登録は outdated")
-- mode だけ違う（matcher は新しい）→ outdated
local only_mode = J.decode(J.encode(J.obj({ { "hooks", hooks.desired(CMD, { steer = { mode = "deny" } }) } })))
write(dir .. "/only_mode.json", J.encode(only_mode) .. "\n")
t.eq(hooks.status(dir .. "/only_mode.json"), "outdated", "mode だけ違っても outdated（steer 有効のとき）")
t.eq(hooks.status(dir .. "/only_mode.json", { mode = "deny" }), "installed", "設定も deny なら installed")
t.eq(hooks.status(dir .. "/only_mode.json", { enabled = false }), "installed", "steer 無効なら mode は比べない")
t.eq(hooks.status(fpath, nil, false), "outdated", "pause を切ると、門番の組が余るので outdated（mode stop）")
t.eq(hooks.status(fpath, { mode = "deny" }, false), "outdated", "mode deny の設定で stop の登録は outdated")
-- --mode の無い登録（古い形）は collector の既定 stop とみなす
local nomode = J.decode(J.encode(J.obj({ { "hooks", hooks.desired(CMD) } })))
nomode.hooks.Stop[1].hooks[1].command = CMD .. " --steer --pause --max-wait 600 --record"
nomode.hooks.SubagentStop[1].hooks[1].command = CMD .. " --steer --pause --max-wait 600 --record"
write(dir .. "/nomode.json", J.encode(nomode) .. "\n")
t.eq(hooks.features(dir .. "/nomode.json").mode, "stop", "features()：--mode の無い終わりの command は stop")
-- --pause はあるが timeout が足りない（auto_resume_s を伸ばしたのに登録し直していない）
t.eq(hooks.status(fpath, nil, { auto_resume_s = 1200 }), "outdated", "auto_resume_s を伸ばすと timeout 不足で outdated")
local short = J.decode(read(fpath))
short.hooks.Stop[1].hooks[1].timeout = 10
write(dir .. "/short.json", J.encode(short) .. "\n")
t.eq(hooks.status(dir .. "/short.json"), "outdated", "Stop の timeout だけ 10 でも outdated")
t.eq(hooks.features(dir .. "/short.json").stop_timeout, 10, "features()：stop_timeout は小さい方")
t.eq(hooks.features(dir .. "/nothing.json"), { steer = false, pause = false, at_stop = false, sendmessage = false, handback = false,
  permission_denied = false }, "features()：ファイルが無ければ全部 false（mode は nil）")
-- 登録し直すと installed、2 回目は変更なし
local okp, infop = hooks.install({ path = v011, cmd = CMD, yes = true, quiet = true })
t.ok(okp and infop.changed, "v0.1.1 の登録から登録し直せる")
t.eq(hooks.status(v011), "installed", "登録し直すと installed")
t.eq(hooks.features(v011).mode, "stop", "登録し直すと mode stop")
t.ok(not read(v011):find("--at-stop", 1, true), "登録し直すと --at-stop は無い")
t.eq(J.decode(read(v011)).hooks.PostToolUse[1].matcher, V011_MATCHER .. "|SendMessage", "登録し直すと PostToolUse に SendMessage")
local okp2, infop2 = hooks.install({ path = v011, cmd = CMD, yes = true, quiet = true })
t.ok(okp2 and not infop2.changed, "2 回目は変更なし")

-- 6c. 門番の command を bash で実際に動かす（印が無ければ Python を起動せず何も出さない・あれば配達）
if vim.fn.executable("bash") == 1 and vim.fn.executable("python3") == 1 then
  local sroot = dir .. "/gstore"
  local guard = hooks.steer_cmd({ record = "python3 " .. hooks.quote(hooks.collector_path()) .. " --root " .. hooks.quote(sroot),
    root = sroot, mode = "deny", pause = { auto_resume_s = 600 } })
  local payload = vim.json.encode({ session_id = "sg", cwd = "/tmp/g", hook_event_name = "PreToolUse",
    tool_name = "Write", tool_use_id = "tg", agent_id = "a1" })
  local r1 = vim.system({ "bash", "-c", guard }, { stdin = payload, text = true }):wait()
  t.eq({ r1.code, r1.stdout, r1.stderr }, { 0, "", "" }, "門番：印が無ければ exit 0・何も出さない")
  t.eq(vim.fn.isdirectory(sroot), 0, "門番：印が無ければ Python は動かない（保存先も作らない）")
  local sdir = sroot .. "/projects/-tmp-g/runs/sg/steer"
  vim.fn.mkdir(sdir, "p")
  write(sroot .. "/steer.pending", "")
  write(sdir .. "/a1-1790000000000.json", vim.json.encode({ id = "a1-1790000000000", agent_id = "a1", text = "use v3" }))
  local r2 = vim.system({ "bash", "-c", guard }, { stdin = payload, text = true }):wait()
  local out = r2.code == 0 and r2.stdout ~= "" and vim.json.decode(r2.stdout) or {}
  local hso = out.hookSpecificOutput or {}
  t.eq(hso.permissionDecision, "deny", "門番：印があれば collector が deny を返す")
  t.matches(hso.permissionDecisionReason or "", "use v3", "門番：本文が理由に入る")
  t.ok(vim.uv.fs_stat(sdir .. "/a1-1790000000000.delivered.json") ~= nil, "門番：配達済みに名前が変わる")
  -- pause.pending だけでも Python が起動し、止まれを待つ（ここでは止まれファイルは無いのですぐ抜ける）
  os.remove(sroot .. "/steer.pending")
  write(sroot .. "/pause.pending", "")
  local pdir = sroot .. "/projects/-tmp-g/runs/sg/pause"
  vim.fn.mkdir(pdir, "p")
  write(pdir .. "/a1.json", vim.json.encode({ id = "a1-1", agent_id = "a1", at = "next", kind = "pause", auto_resume_s = 600 }))
  local job = vim.system({ "bash", "-c", guard }, { stdin = payload, text = true })
  vim.wait(400)
  t.ok(vim.uv.fs_stat(pdir .. "/a1.hit.json") ~= nil, "門番：pause.pending があれば collector が止まれを見つけて待つ（.hit.json）")
  os.remove(pdir .. "/a1.json")
  local r3 = job:wait(3000)
  t.eq({ r3.code, r3.stdout }, { 0, "" }, "門番：止まれを消すと抜ける（何も出さない）")
  t.eq(vim.uv.fs_stat(pdir .. "/a1.hit.json"), nil, "門番：抜けるとき .hit.json を消す")
  os.remove(sroot .. "/pause.pending")
  -- mode stop の門番：steer.pending だけでは Python を起動しない。pause.pending があれば起動するが、道具の直前には配達しない
  local guard_s = hooks.steer_cmd({ record = "python3 " .. hooks.quote(hooks.collector_path()) .. " --root " .. hooks.quote(sroot),
    root = sroot, mode = "stop", pause = { auto_resume_s = 600 } })
  write(sroot .. "/steer.pending", "")
  write(sdir .. "/a1-1790000000001.json", vim.json.encode({ id = "a1-1790000000001", agent_id = "a1", text = "use v4" }))
  local hp = sroot .. "/projects/-tmp-g/runs/sg/hooks.jsonl"
  local n_before = #vim.fn.readfile(hp)
  local r4 = vim.system({ "bash", "-c", guard_s }, { stdin = payload, text = true }):wait()
  t.eq({ r4.code, r4.stdout, r4.stderr }, { 0, "", "" }, "門番（stop）：steer.pending だけなら exit 0・何も出さない")
  t.eq(#vim.fn.readfile(hp), n_before, "門番（stop）：steer.pending だけなら Python は動かない（記録も増えない）")
  write(sroot .. "/pause.pending", "")
  local r5 = vim.system({ "bash", "-c", guard_s }, { stdin = payload, text = true }):wait()
  t.eq({ r5.code, r5.stdout }, { 0, "" }, "門番（stop）：pause.pending があっても道具の直前には配達しない")
  t.ok(vim.uv.fs_stat(sdir .. "/a1-1790000000001.json") ~= nil, "門番（stop）：未配達のファイルはそのまま（終わり際に届く）")
else
  t.skip("bash / python3 が無い")
end

-- 6d. 報告を SubagentHandback で返す子の門番（DESIGN-v0.1.2-handback §6・§9）
do
  local function group_of(d, matcher)
    for _, g in ipairs(d.PreToolUse or {}) do if g.matcher == matcher then return g end end
    return nil
  end
  -- 既定（relay・一時停止あり）：pause.pending だけを見て --handback relay、timeout 630、同期
  local d = hooks.desired(CMD)
  local hb = group_of(d, "SubagentHandback")
  t.ok(hb ~= nil, "PreToolUse に matcher SubagentHandback の組がある")
  t.eq(hb and hb.hooks[1].command, "[ -e " .. hooks.quote(root0 .. "/pause.pending") .. " ] || exit 0; exec " .. CMD
    .. " --steer --mode stop --handback relay --pause --max-wait 600", "relay：pause.pending だけ見て --handback relay --pause")
  t.eq(hb and hb.hooks[1].timeout, 630, "SubagentHandback の門番の timeout は 630")
  t.eq(hb and hb.hooks[1].async, false, "SubagentHandback の門番は同期")
  t.eq(d.PreToolUse[1].matcher, "Agent|AskUserQuestion|SubagentHandback", "記録係の matcher に SubagentHandback")
  -- deny（steer.handback = "deny"）：steer.pending と pause.pending の両方
  local dd = hooks.desired(CMD, { steer = { handback = "deny" } })
  t.eq(group_of(dd, "SubagentHandback").hooks[1].command, "[ -e " .. hooks.quote(root0 .. "/steer.pending") .. " ] || [ -e "
    .. hooks.quote(root0 .. "/pause.pending") .. " ] || exit 0; exec " .. CMD .. " --steer --mode stop --handback deny --pause --max-wait 600",
    "deny：印を 2 つ見て --handback deny")
  t.eq(group_of(dd, "SubagentHandback").hooks[1].timeout, 630, "deny の門番の timeout も 630")
  -- mode deny / context は --handback deny 固定
  local dm = hooks.desired(CMD, { steer = { mode = "context", handback = "relay" } })
  t.matches(group_of(dm, "SubagentHandback").hooks[1].command, " %-%-steer %-%-mode context %-%-handback deny %-%-pause ", "mode context なら --handback deny 固定")
  -- relay・一時停止なし → 登録しない。deny・一時停止なし → 登録（timeout 10、--pause 無し）
  t.eq(group_of(hooks.desired(CMD, { pause = false }), "SubagentHandback"), nil, "relay・pause 無効なら SubagentHandback の門番は登録しない")
  local dn = group_of(hooks.desired(CMD, { steer = { handback = "deny" }, pause = false }), "SubagentHandback")
  t.eq(dn and dn.hooks[1].command, "[ -e " .. hooks.quote(root0 .. "/steer.pending") .. " ] || exit 0; exec " .. CMD
    .. " --steer --mode stop --handback deny", "deny・pause 無効：steer.pending だけ・--pause 無し")
  t.eq(dn and dn.hooks[1].timeout, 10, "deny・pause 無効：timeout 10")
  t.eq(group_of(hooks.desired(CMD, { steer = false, pause = false }), "SubagentHandback"), nil, "steer も pause も無効なら登録しない")
  t.eq(hooks._steer_cfg({ handback = "bogus" }).handback, "relay", "知らない steer.handback は relay")
  t.eq(select(3, hooks.steer_cmd({ record = CMD, root = "/r", mode = "stop", handback = "deny", pause = false })),
    "[ -e /r/steer.pending ] || exit 0; exec " .. CMD .. " --steer --mode stop --handback deny", "steer_cmd の 3 つ目が SubagentHandback の門番")
  -- features().handback と status()
  local p1 = dir .. "/hb_relay.json"
  write(p1, J.encode(J.obj({ { "hooks", d } })) .. "\n")
  t.eq(hooks.features(p1).handback, "relay", "features().handback = relay")
  t.eq(hooks.status(p1), "installed", "既定の登録は installed")
  t.eq(hooks.status(p1, { handback = "deny" }), "outdated", "設定が deny で登録が relay なら outdated")
  local p2 = dir .. "/hb_deny.json"
  write(p2, J.encode(J.obj({ { "hooks", dd } })) .. "\n")
  t.eq(hooks.features(p2).handback, "deny", "features().handback = deny")
  t.eq(hooks.status(p2, { handback = "deny" }), "installed", "deny の設定・deny の登録は installed")
  t.eq(hooks.status(p2), "outdated", "relay の設定で deny の登録は outdated")
  -- この変更の前の 0.1.2 の登録（門番も記録係の SubagentHandback も無い）は outdated → 登録し直すと installed・2 回目は変更なし
  local old = J.decode(J.encode(d))
  for i = #old.PreToolUse, 1, -1 do
    if old.PreToolUse[i].matcher == "SubagentHandback" then table.remove(old.PreToolUse, i) end
  end
  old.PreToolUse[1].matcher = "Agent|AskUserQuestion"
  local p3 = dir .. "/hb_old.json"
  write(p3, J.encode(J.obj({ { "hooks", old } })) .. "\n")
  t.eq(hooks.features(p3).handback, false, "古い 0.1.2 の登録：features().handback = false")
  t.eq(hooks.status(p3), "outdated", "古い 0.1.2 の登録は outdated（:AgentMapInstallHooks を求める）")
  local oki, infoi = hooks.install({ path = p3, cmd = CMD, yes = true, quiet = true })
  t.ok(oki and infoi.changed, "古い 0.1.2 の登録から登録し直せる")
  t.eq(hooks.status(p3), "installed", "登録し直すと installed")
  t.eq(#J.decode(read(p3)).hooks.PreToolUse, 3, "登録し直すと PreToolUse は 3 組")
  local oki2, infoi2 = hooks.install({ path = p3, cmd = CMD, yes = true, quiet = true })
  t.ok(oki2 and not infoi2.changed, "2 回目は変更なし")
  -- matcher 無しの門番だけが SubagentHandback で動いても何もしない（二重に待たない）
  if vim.fn.executable("bash") == 1 and vim.fn.executable("python3") == 1 then
    local sroot = dir .. "/hbstore"
    local rec = "python3 " .. hooks.quote(hooks.collector_path()) .. " --root " .. hooks.quote(sroot)
    local guard, _, hbcmd = hooks.steer_cmd({ record = rec, root = sroot, mode = "stop", pause = { auto_resume_s = 600 } })
    local payload = vim.json.encode({ session_id = "sh", cwd = "/tmp/h", hook_event_name = "PreToolUse",
      tool_name = "SubagentHandback", tool_use_id = "th", agent_id = "a2", tool_input = { message = "## Report" } })
    local pdir = sroot .. "/projects/-tmp-h/runs/sh/pause"
    vim.fn.mkdir(pdir, "p")
    write(sroot .. "/pause.pending", "")
    write(pdir .. "/a2.json", vim.json.encode({ id = "a2-1", agent_id = "a2", at = "stop", kind = "gate", auto_resume_s = 600 }))
    local r1 = vim.system({ "bash", "-c", guard }, { stdin = payload, text = true }):wait(3000)
    t.eq({ r1.code, r1.stdout }, { 0, "" }, "matcher 無しの門番：SubagentHandback ではすぐ抜ける")
    t.eq(vim.uv.fs_stat(pdir .. "/a2.hit.json"), nil, "matcher 無しの門番：止まらない（.hit.json なし）")
    local job = vim.system({ "bash", "-c", hbcmd }, { stdin = payload, text = true })
    vim.wait(2000, function() return vim.uv.fs_stat(pdir .. "/a2.hit.json") ~= nil end, 50)
    t.ok(vim.uv.fs_stat(pdir .. "/a2.hit.json") ~= nil, "SubagentHandback の門番：関門（at = stop）で報告の直前に止まる")
    os.remove(pdir .. "/a2.json")
    local r2 = job:wait(3000)
    t.eq({ r2.code, r2.stdout }, { 0, "" }, "SubagentHandback の門番：止まれを消すと抜ける（relay は何も出さない）")
  else
    t.skip("bash / python3 が無い")
  end
end

-- 7. 既定の settings.json の場所は config.settings_path()
local config = require("agentmap.config")
config.setup({ claude_config_dir = "/home/user/.claude-x" })
t.eq(hooks.default_path(), "/home/user/.claude-x/settings.json", "claude_config_dir の下の settings.json")
config.setup({ claude_config_dir = "/home/user/.claude-x", hooks = { settings_path = "/etc/x/settings.json" } })
t.eq(hooks.default_path(), "/etc/x/settings.json", "hooks.settings_path が優先")
config.setup({})

-- 8. ui.steer_hooks_ok() を本物の hooks.status / features で（差し替えずに）確かめる。
--    既定の設定（mode stop・一時停止あり）で入れた登録で s が断られないこと（一時停止の門番＝PreToolUse の
--    配達用の組があっても「余分」と見ない）。v0.1.1 の登録は断る（Q22）。一時停止を切った登録も届く
do
  local ui = require("agentmap.ui")
  local p8 = dir .. "/s8.json"
  config.setup({ hooks = { settings_path = p8 } })
  write(p8, "{}\n")
  t.ok(hooks.install({ path = p8, root = "/tmp/agentmap-test/store", yes = true, quiet = true }), "既定で登録")
  t.eq(hooks.status(p8), "installed", "既定の登録は installed")
  t.eq(ui.steer_hooks_ok(), true, "既定の登録（一時停止の門番あり）で s の hooks 経路は通る")
  write(p8, J.encode(J.obj({ { "hooks", v011_hooks(CMD) } })) .. "\n")
  t.eq(ui.steer_hooks_ok(), false, "v0.1.1 の登録（--mode deny --at-stop）では hooks 経路を断る（Q22）")
  config.setup({ hooks = { settings_path = p8 }, pause = { enabled = false } })
  write(p8, "{}\n")
  t.ok(hooks.install({ path = p8, root = "/tmp/agentmap-test/store", yes = true, quiet = true }), "一時停止なしで登録")
  t.eq(ui.steer_hooks_ok(), true, "一時停止なしの登録でも通る")
  config.setup({ hooks = { settings_path = p8 } })
  t.eq(ui.steer_hooks_ok(), true, "設定で一時停止を戻しても、登録し直す前の s は通る（届け方は同じ stop）")
  config.setup({})
end

-- 9. v0.2（DESIGN-v0.2-controls §3.2・§7）：PermissionDenied（任意）、包みの command、foreign_hooks()
do
  local config = require("agentmap.config")
  config.setup({})
  local d9 = hooks.desired(CMD)
  local pd = d9.PermissionDenied and d9.PermissionDenied[1]
  t.ok(pd ~= nil and pd.matcher == nil, "desired に PermissionDenied（matcher 無し）")
  t.eq(pd and pd.hooks[1].command, CMD, "PermissionDenied は記録用の command そのまま（答えを返す語を付けない）")
  t.eq(pd and pd.hooks[1].async, true, "PermissionDenied は async")
  t.eq(pd and pd.hooks[1].timeout, 10, "PermissionDenied の timeout は 10")
  local function has_pd(list)
    for _, e in ipairs(list) do if e[1] == "PermissionDenied" then return (e[3] or {}).optional == true end end
    return false
  end
  t.ok(has_pd(hooks.events()) and has_pd(hooks.events({ enabled = false }, false)), "events() は設定によらず PermissionDenied（optional）を返す")

  -- v0.1.2 の登録（PermissionDenied が無い）→ installed のまま・features().permission_denied = false
  local p9 = dir .. "/v012_nopd.json"
  local h012 = J.decode(J.encode(d9))
  J.del(h012, "PermissionDenied")
  write(p9, J.encode(J.obj({ { "hooks", h012 } })) .. "\n")
  t.eq(hooks.status(p9), "installed", "v0.1.2 の登録（PermissionDenied 無し）は installed のまま")
  t.eq(hooks.features(p9).permission_denied, false, "features().permission_denied = false（登録なし）")
  -- 包み越しの他人の検査 hook を足しておく：install() で 1 字も変わらないこと
  local wrapped_cmd = assert(hooks.wrap_command("$HOME/.claude/hooks/protect-folders.py",
    { name = "protect-folders", root = "/tmp/agentmap-test/store", python = { "python3" } }))
  local s9 = J.decode(read(p9))
  local pre = s9.hooks.PreToolUse
  pre[#pre + 1] = J.obj({ { "matcher", "Bash" }, { "hooks", J.array({ J.obj({ { "type", "command" },
    { "command", wrapped_cmd }, { "timeout", 5 } }) }) } })
  write(p9, J.encode(s9) .. "\n")
  t.eq(hooks.is_ours({ command = wrapped_cmd }), false, "包み越しの検査 hook は is_ours ではない")
  t.eq(hooks.status(p9), "installed", "包み越しの検査 hook があっても installed")
  local ok9, info9 = hooks.install({ path = p9, root = "/tmp/agentmap-test/store", yes = true, quiet = true })
  t.ok(ok9 and info9.changed, "install() は PermissionDenied を足す")
  local after9 = J.decode(read(p9))
  t.ok(after9.hooks.PermissionDenied ~= nil, "install() の後 PermissionDenied がある")
  t.eq(hooks.features(p9).permission_denied, true, "features().permission_denied = true")
  t.eq(hooks.status(p9), "installed", "足した後も installed")
  local kept
  for _, g in ipairs(after9.hooks.PreToolUse) do
    if g.matcher == "Bash" then kept = g end
  end
  t.eq(kept and J.encode(kept), J.encode(pre[#pre]), "包み越しの検査 hook は install() で 1 字も変わらない")
  local ok9b, info9b = hooks.install({ path = p9, root = "/tmp/agentmap-test/store", yes = true, quiet = true })
  t.ok(ok9b and not info9b.changed, "2 回目の install() は no change")

  -- wrap_command()
  t.eq(hooks.wrapper_path(), hooks.plugin_dir() .. "/bin/agentmap-wrap", "wrapper_path()")
  t.ok(vim.uv.fs_stat(hooks.wrapper_path()) ~= nil, "bin/agentmap-wrap がある")
  t.eq(wrapped_cmd, "H='$HOME/.claude/hooks/protect-folders.py'; W=" .. hooks.quote(hooks.wrapper_path())
    .. '; if [ -r "$W" ] && command -v python3 >/dev/null 2>&1; then exec python3 "$W" --root /tmp/agentmap-test/store'
    .. ' --name protect-folders -- "$H"; else exec sh -c "$H"; fi', "wrap_command() の形（§7.1）")
  local function sh_n(cmd)
    local r = vim.system({ "sh", "-n", "-c", cmd }):wait()
    return r.code == 0
  end
  t.ok(sh_n(wrapped_cmd), "wrap_command() の出力は sh -n を通る")
  local q = assert(hooks.wrap_command([[echo 'it''s' "$X" | grep -q x]], { root = "/tmp/r o'ot", python = { "py", "-3" } }))
  t.ok(sh_n(q), "単引用符入りの command・root でも sh -n を通る")
  t.matches(q, "command %-v py >/dev/null 2>&1; then exec py %-3 \"%$W\"", "python = { 'py', '-3' }：command -v は最初の語、exec は全部")
  t.matches(q, "%-%-name echo ", "--name 無し → command の最初の語の basename")
  t.eq(hooks._wrap_name(nil, "'/opt/x/protect folders.py' --x"), "protect", "名前：空白で切った最初の語（前後の引用符は外す）の basename")
  t.eq(hooks._wrap_name("bad name!", "/a/b/c.sh"), "c.sh", "形の違う name は basename から作り直す")
  t.eq(select(2, hooks.wrap_command("  ")), "command", "空の command は nil, 'command'")
  t.eq(select(2, hooks.wrap_command("x", { python = {} })), "python", "Python が無ければ nil, 'python'")
  -- 実際に sh で動かす：包み越しと、包みが無いとき（本物を直に動かす）で結果が同じ
  if vim.fn.executable("python3") == 1 then
    local real = [[cat >/dev/null; echo "o'k"; echo err >&2; exit 2]]
    local tmp_root = vim.fn.tempname()
    local function run(cmd)
      local r = vim.system({ "sh", "-c", cmd }, { stdin = '{"session_id":"s9","hook_event_name":"PreToolUse","cwd":"/home/user/work/demo"}' }):wait()
      return { r.code, r.stdout, r.stderr }
    end
    local via = run(assert(hooks.wrap_command(real, { root = tmp_root, name = "t9", python = { "python3" } })))
    local direct = run(assert(hooks.wrap_command(real, { root = tmp_root, name = "t9", python = { "python3" }, wrapper = "/nonexistent/agentmap-wrap" })))
    t.eq(via, { 2, "o'k\n", "err\n" }, "包み越し：終了コード・stdout・stderr がそのまま")
    t.eq(direct, via, "包みが無い → sh -c で本物を直に動かす（結果は同じ）")
    t.ok(vim.uv.fs_stat(tmp_root .. "/projects/-home-user-work-demo/runs/s9/controls/ROOT~t9~none.cnt") ~= nil, "包み越しのときだけ .cnt ができる")
    vim.fn.delete(tmp_root, "rf")
  else
    t.skip("python3 not found: wrap_command run")
  end

  -- foreign_hooks()
  local user = dir .. "/fh_user.json"
  local proj = dir .. "/fh_proj"
  vim.fn.mkdir(proj .. "/.claude", "p")
  write(user, J.encode(J.obj({ { "hooks", J.obj({
    { "PreToolUse", J.array({
      J.obj({ { "matcher", "Bash" }, { "hooks", J.array({
        J.obj({ { "type", "command" }, { "command", wrapped_cmd }, { "timeout", 5 } }),
        J.obj({ { "type", "command" }, { "command", "python3 /opt/test/bin/agentmap-collect --steer" } }),
      }) } }),
    }) },
    { "Stop", J.array({ J.obj({ { "hooks", J.array({
      J.obj({ { "type", "command" }, { "command", "make test" }, { "async", true } }),
      J.obj({ { "type", "prompt" }, { "prompt", "Is the work done?" } }),
    }) } }) }) },
  }) } })) .. "\n")
  write(proj .. "/.claude/settings.json", J.encode(J.obj({ { "hooks", J.obj({
    { "SubagentStop", J.array({ J.obj({ { "hooks", J.array({
      J.obj({ { "type", "command" }, { "command", q } }) }) } }) }) } }) } })) .. "\n")
  write(proj .. "/.claude/settings.local.json", J.encode(J.obj({ { "hooks", J.obj({
    { "PostToolUse", J.array({ J.obj({ { "matcher", "Write" }, { "hooks", J.array({
      J.obj({ { "type", "command" }, { "command", "H=/bin/true; W=/x/agentmap-wrap; exec python3 \"$W\" --name=lint -- \"$H\"" } }) }) } }) }) } }) } })) .. "\n")
  local fh = hooks.foreign_hooks({ path = user, cwd = proj })
  local by = {}
  for _, h in ipairs(fh) do by[(h.name or h.command or h.type)] = h end
  t.eq(#fh, 5, "foreign_hooks()：自分の分（agentmap-collect）を除いて 5 件")
  local pf = by["protect-folders"]
  t.ok(pf and pf.wrapped and pf.event == "PreToolUse" and pf.matcher == "Bash" and pf.timeout == 5 and pf.async == false
    and pf.path == user and pf.type == "command", "包み越し：wrapped・event・matcher・timeout・path")
  t.eq(pf and pf.real, "$HOME/.claude/hooks/protect-folders.py", "real は H='…' の中身")
  local mt = by["make test"]
  t.ok(mt and mt.wrapped == false and mt.async == true and mt.name == nil and mt.real == nil, "包んでいない command")
  local pr = by["prompt"]
  t.ok(pr and pr.type == "prompt" and pr.wrapped == false and pr.command == nil, "type prompt の hook は wrapped = false で出る")
  local ech = by["echo"]
  t.ok(ech and ech.wrapped and ech.event == "SubagentStop" and ech.path == proj .. "/.claude/settings.json",
    "プロジェクトの settings.json も読む（name は --name 無しの basename）")
  t.eq(ech and ech.real, [[echo 'it''s' "$X" | grep -q x]], "real：'\\'' を戻す")
  local lint = by["lint"]
  t.ok(lint and lint.path == proj .. "/.claude/settings.local.json" and lint.real == "/bin/true", "settings.local.json も読む・--name=・H= の素の語")
  t.eq(hooks._wrapped_real("python3 /x/agentmap-wrap --name a -- '/p/q.sh'"), "/p/q.sh", "H= が無ければ ' -- ' の後ろ")
  t.eq(#hooks.foreign_hooks({ path = dir .. "/none.json", cwd = dir .. "/none" }), 0, "設定が無ければ 0 件")
end

vim.fn.delete(dir, "rf")
t.done()
