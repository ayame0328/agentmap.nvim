-- テスト用の小さな state（DESIGN §4 の形そのまま。SV 10 の欄を含む）
--   ROOT → [1] 調査（RUNNING。子 [3] は DONE）、[2] 実装（レビューで RETRY → 差し戻し中）
--   進み具合の事実（DESIGN-v0.2 §6 (b) と同じ値）:
--     [1] の手順表（## Steps）3 項目のうち 2 済み、3 つ目は 2026-09-28T12:52:20Z（= 試験の NOW 1790600000 の 60 秒前）に開始
--     ROOT の手順表（TaskCreate）2 項目のうち 1 済み、2 つ目が in_progress
--   修正指示：[2] に配達済み 1 件（ずっと前）と取り消し 1 件。箱の印は出ない（配達から 60 秒超・取り消し）
--   一時停止（DESIGN-v0.1.2-pause §5.2）：ROOT に再開済み 1 件（04:24:00 に止まり 04:24:20 に指示なしで再開 = 20 秒）。
--     PAUSED の例は各試験が s.pauses に直接書く（[1] を止めると、[1] を RUNNING として数える既存の試験の値が変わるため）
--   transcript_path はテスト側で差し替える（fixtures/transcript_small.jsonl）
--   制御（DESIGN-v0.2-controls §4.6。SV 13）：[1] の分を _controls に置く。既定では state に入れない
--     （入れると制御 0 件の図が変わり、既存の描画の試験の期待値が変わるため）。使う試験は
--     `for k, v in pairs(s._controls) do s[k] = v end` で写す。中身：包み越しの protect-folders が
--     通過 12・跳ね返し 2（.cnt の集計）と、その跳ね返しの最後の 1 件の明細、auto モードの分類器の拒否 1 件
--     → control_summary(s, "a1") は ✓12 ✗3 ?0
return {
  v = 1,
  run_id = "c0ffee01-0000-4000-8000-000000000001",
  cwd = "/tmp/agentmap-test/probe/work",
  title = "AgentMap 設計の確認",
  started_at = "2026-09-28T04:23:38.000Z",
  root_transcript = nil,
  order = { "ROOT", "a1", "a2", "g1" },
  next_index = 4,
  spawn_requests = {},
  counts = { agents = 3, done = 1, running = 1, review = 0, rework = 1, failed = 0, pending = 0, unknown_parent = 0,
    steers = 2, steers_pending = 0, pauses = 1, paused = 0, pause_requested = 0 },
  pauses = {
    ["ROOT-1790569400000"] = {
      id = "ROOT-1790569400000", agent_id = "ROOT", kind = "pause", at = "next", status = "RESUMED",
      prompt_id = "c0ffee02-0000-4000-8000-000000000002", n = 1, auto_resume_s = 600,
      requested_at = "2026-09-28T04:23:55.000Z", hit_at = "2026-09-28T04:24:00.000Z", hit_via = "PreToolUse:Agent",
      tool_use_id = "toolu_small0002", deadline = "2026-09-28T04:34:00Z",
      released_at = "2026-09-28T04:24:20.000Z", release_reason = "user", waited_ms = 20000,
    },
  },
  pause_order = { "ROOT-1790569400000" },
  steers = {
    ["a2-1790570000000"] = {
      id = "a2-1790570000000", agent_id = "a2", text = "テストも書くこと", via = "hook", kind = "steer",
      status = "DELIVERED", prompt_id = "c0ffee02-0000-4000-8000-000000000002", n = 1,
      requested_at = "2026-09-28T04:26:40.000Z", delivered_at = "2026-09-28T04:27:00.000Z",
      delivered_via = "PreToolUse:Write", tool_use_id = "toolu_small0001", mode = "deny",
    },
    ["a2-1790570100000"] = {
      id = "a2-1790570100000", agent_id = "a2", text = "やっぱり今のままで", via = "hook", kind = "steer",
      status = "CANCELLED", prompt_id = "c0ffee02-0000-4000-8000-000000000002", n = 2,
      requested_at = "2026-09-28T04:27:30.000Z", ended_at = "2026-09-28T04:27:40.000Z",
    },
  },
  steer_order = { "a2-1790570000000", "a2-1790570100000" },
  _controls = {
    controls = {
      ["w:protect-folders-1790568300000-4242"] = {
        id = "w:protect-folders-1790568300000-4242", kind = "hook", wrapped = true, name = "protect-folders",
        agent_id = "a1", prompt_id = "c0ffee02-0000-4000-8000-000000000002", hook_event = "PreToolUse",
        tool_name = "Bash", tool_use_id = "toolu_small0101", target = "rm -rf ./build/cache",
        cmd = "/home/user/.claude/hooks/protect-folders.py", verdict = "block", via = "json_deny",
        reason = "protect-folders: rm -rf ./build/cache would delete inside the protected folder build/ (PROTECTED[2]). Nothing was deleted. If this deletion is needed, ask the user to run it.",
        exit = 0, ms = 3, ts = "2026-09-28T04:25:00.000Z", sources = { wrap = true },
      },
      ["p:toolu_small0102"] = {
        id = "p:toolu_small0102", kind = "permission", by = "auto_mode", agent_id = "a1",
        prompt_id = "c0ffee02-0000-4000-8000-000000000002", tool_name = "Bash", tool_use_id = "toolu_small0102",
        target = "python3 -m http.server 8000 --bind 0.0.0.0", verdict = "deny", reason = "[Expose Local Services]",
        ts = "2026-09-28T04:26:00.000Z", sources = { hook = true, transcript = true },
      },
    },
    control_order = { "w:protect-folders-1790568300000-4242", "p:toolu_small0102" },
    control_tool = {
      toolu_small0101 = { "w:protect-folders-1790568300000-4242" },
      toolu_small0102 = { "p:toolu_small0102" },
    },
    control_counts = {
      ["a1\0protect-folders\0c0ffee02-0000-4000-8000-000000000002"] = {
        agent_id = "a1", name = "protect-folders", prompt_id = "c0ffee02-0000-4000-8000-000000000002",
        p = 12, b = 2, a = 0, e = 0, t = 0, u = 0, n = 14, lines = 3, ms_sum = 42, ms_max = 5, ms_pass = 36,
      },
    },
    control_gone = {},
    ctl_seen = { ["p:toolu_small0102"] = true },
    ctl_seen_n = 1,
    ctl_rev = 3,
  },
  last_seq = 20,
  agents = {
    ROOT = {
      id = "ROOT", name = "ROOT", agent_type = "main", model = "claude-fable-5-1",
      parent_id = nil, children = { "a1", "a2" }, status = "RUNNING",
      attempts = { { n = 1, started_at = "2026-09-28T04:23:38.000Z" } }, attempt = 1,
      review_count = 0, rework_count = 0, started_at = "2026-09-28T04:23:38.000Z",
      cwd = "/tmp/agentmap-test/probe/work", tools = {}, tool_counts = {}, files = {},
      pauses = { "ROOT-1790569400000" },
      tasks = {
        order = { "1", "2" },
        items = {
          ["1"] = { id = "1", subject = "調査を任せる", active_form = "調査を任せている", status = "completed",
            created_at = "2026-09-28T04:23:39.000Z", started_at = "2026-09-28T04:23:39.000Z", done_at = "2026-09-28T04:25:10.000Z",
            prompts = { ["c0ffee02-0000-4000-8000-000000000002"] = true } },
          ["2"] = { id = "2", subject = "実装を任せる", active_form = "実装を任せている", status = "in_progress",
            created_at = "2026-09-28T04:23:39.000Z", started_at = "2026-09-28T04:25:10.000Z",
            prompts = { ["c0ffee02-0000-4000-8000-000000000002"] = true } },
        },
      },
    },
    a1 = {
      id = "a1", index = 1, name = "調査：既存設定の確認", agent_type = "general-purpose",
      model = "claude-opus-5-5", task = "既存の Neovim 設定を読んで構成をまとめる",
      prompt_head = "init.lua と lua/ 以下を読み、keymap と plugin の一覧を作る",
      parent_id = "ROOT", link_source = "post_tool_use", children = { "g1" }, status = "RUNNING",
      attempts = { { n = 1, started_at = "2026-09-28T04:23:40.000Z" } },
      attempt = 1, review_count = 0, rework_count = 0,
      started_at = "2026-09-28T04:23:40.000Z",
      steps = {
        source = "transcript", listed_at = "2026-09-28T04:23:41.000Z",
        items = {
          { n = 1, text = "init.lua を読む", done_at = "2026-09-28T04:30:00.000Z" },
          { n = 2, text = "keymap の一覧を孫に任せる", done_at = "2026-09-28T12:40:00.000Z" },
          { n = 3, text = "plugin の一覧をまとめる", started_at = "2026-09-28T12:52:20.000Z" },
        },
      },
      cwd = "/tmp/agentmap-test/probe/work",
      tools = { { ts = "2026-09-28T04:23:45.000Z", name = "Agent", target = "孫：keymap 一覧" } },
      tool_counts = { Agent = 1 }, files = {}, last_head = "調査完了。plugin は 12 個。",
    },
    g1 = {
      id = "g1", index = 3, name = "孫：keymap 一覧", agent_type = "Explore",
      model = "claude-haiku-4-5-20251001", task = "keymap を全部書き出す",
      parent_id = "a1", link_source = "post_tool_use", children = {}, status = "DONE",
      attempts = { { n = 1, started_at = "2026-09-28T04:23:46.000Z", finished_at = "2026-09-28T04:24:30.000Z" } },
      attempt = 1, review_count = 0, rework_count = 0,
      started_at = "2026-09-28T04:23:46.000Z", finished_at = "2026-09-28T04:24:30.000Z", elapsed_ms = 44000,
      tools = {}, tool_counts = {}, files = {}, last_head = "GRAND",
    },
    a2 = {
      id = "a2", index = 2, name = "実装：dbt model", agent_type = "general-purpose",
      model = "claude-opus-5-5", task = "dbt model を追加してテストを書く",
      parent_id = "ROOT", link_source = "meta", children = {}, status = "REWORK",
      attempts = {
        { n = 1, started_at = "2026-09-28T04:23:41.000Z", finished_at = "2026-09-28T04:28:00.000Z",
          submitted_at = "2026-09-28T04:28:05.000Z", verdict = "RETRY", decided_by = "user",
          reason = "テストが無い" },
      },
      attempt = 1, review_count = 1, rework_count = 1,
      started_at = "2026-09-28T04:23:41.000Z", finished_at = "2026-09-28T04:28:00.000Z",
      cwd = "/tmp/agentmap-test/wt-a2", worktree = "/tmp/agentmap-test/wt-a2",
      tools = {
        { ts = "2026-09-28T04:25:00.000Z", name = "Write", target = "/tmp/agentmap-test/wt-a2/models/orders.sql" },
        { ts = "2026-09-28T04:26:00.000Z", name = "Bash", target = "dbt run" },
      },
      tool_counts = { Write = 1, Bash = 1 }, files = { "/tmp/agentmap-test/wt-a2/models/orders.sql" },
      steers = { "a2-1790570000000", "a2-1790570100000" },
      last_head = "orders モデルを追加しました。",
    },
  },
}
