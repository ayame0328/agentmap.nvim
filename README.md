# agentmap.nvim

See what your Claude Code agents are doing, as a live map inside Neovim.

![agentmap.nvim: agents run; one is paused from the map and resumed with an instruction that reaches it when it tries to finish, then it is held at the gate; it stops to ask and the human check turns from purple to green](demo/agentmap.gif)

*The demo replays made-up records (`demo/`); no real session is shown. It was recorded with 0.1,
so its map flows left to right (`direction = "right"` since 0.2.0).*

Claude Code can start sub-agents, and those can start their own. agentmap.nvim draws that
work as a map from `START` through stages to `END`: who started whom, what is running, what
has finished, and where a person is needed. It updates while Claude Code works and keeps
every run, so you can open old ones later.

[日本語の説明は README.ja.md](README.ja.md)

## What it shows

- **The map.** Parent, children and grandchildren as boxes, from `START` at the top through the stages
  down to `END`. Agents started together share a stage and sit side by side, wrapping onto more rows
  when the window is narrow. `V` turns the map to flow left to right. Each box shows its status in text *and* color:
  `[PENDING]` grey, `[RUNNING]` yellow, `[WAITING]` purple, `[REVIEW]` blue, `[DONE]` green,
  `[REWORK]` / `[FAILED]` red. One map per prompt you typed.
- **Why, how and what came back.** The detail view of an agent shows why the parent delegated
  the task, the agent's progress (its short notes and the tools it used, in time order),
  the files it changed, and its final report.
- **HUMAN CHECK.** When Claude asks you a question (AskUserQuestion), a purple `[WAITING]` box
  appears in the map, linked to the agent that caused it. It turns green with your answer.
- **Review and rework.** Mark an agent's work as `PASS`, `RETRY` or `ESCALATE` with a reason.
  Reviews are kept as history, and a rerun is shown as a new attempt of the same agent.
- **Export.** Save the map of a prompt as Markdown, HTML or PDF (with a Mermaid diagram and a
  text tree), for a report or a pull request.
- **Progress per box.** Finished steps ÷ all steps is shown as fact; between two steps the number
  is an estimate marked `~` (from your own past runs). A light flows along the line into each
  running agent, and back to the parent for a moment when the agent reports.
  See [Progress and the light](#progress-and-the-light).
- **Steering.** Press `s` on a running agent and write what to change: a sub-agent gets it the
  moment it tries to finish (its end is held once and it continues), or, if you choose, right away
  through the main agent (it passes the text on with SendMessage); the main agent gets it typed
  into its terminal.
  See [Steering a running agent](#steering-a-running-agent).
- **Pausing.** Pause a running agent from the map (`x`): it stops at its next tool call or when it
  finishes, waits for you (10 minutes at most), and takes an instruction when you resume it.
  Optional gate (`X`): every sub-agent waits at its end for your pass or fix. The box turns orange
  (`[PAUSED]` / `[GATE]`). See [Pausing an agent and the gate](#pausing-an-agent-and-the-gate).
- **What stopped an agent, and why.** The bottom edge of each agent box counts the checks it went
  through: `✓` passed, `✗` bounced, `?` no verdict (the check failed or timed out, so Claude Code went
  on without it). Only automatic verdicts are counted: your own check hooks and permission denials
  (auto mode, your "No", `permissions.deny`). `c` shows what stopped the agent and the reason it was
  given, and lists your own gates, pauses and instructions in a group of their own. See
  [Controls](#controls-what-stopped-an-agent-and-why).

### How is it different from other tools?

Other agent monitors for Claude Code (for example
[claude-code-hooks-multi-agent-observability](https://github.com/disler/claude-code-hooks-multi-agent-observability)
and [agents-observe](https://github.com/simple10/agents-observe)) show events in a web page
served by a local server. agentmap.nvim runs **inside Neovim**: no server, no browser, no
extra port. The map opens in a tab next to your code, `t` opens an agent's transcript and
`d` its git diff. Records are plain JSON Lines files on your disk.

## How it works

```
Claude Code ── hooks ──▶ bin/agentmap-collect ──▶ <root>/projects/<project>/runs/<session>/hooks.jsonl
 (unchanged)              (Python 3, stdlib only)                     │
                                                                      ▼
                                              Neovim: :AgentMap reads and watches the file
```

- Claude Code calls a small recorder through its [hooks](https://docs.anthropic.com/en/docs/claude-code/hooks).
  The recorder appends one short line per event and exits. It never fails and never changes what
  Claude Code does, with exceptions you start yourself: a [steering instruction](#steering-a-running-agent)
  you wrote holds an agent's end once (`SubagentStop` / `Stop`) and hands it the text, and a
  [pause](#pausing-an-agent-and-the-gate) you place holds the agent inside the hook until you
  resume it (10 minutes at most).
- Most hooks run asynchronously, so Claude Code does not wait for them. `Stop`, `SubagentStop`
  and `SessionEnd` run synchronously (a few milliseconds; asynchronous ones were lost when Claude
  Code exited, and the stop hooks also deliver steering). One more synchronous `PreToolUse` hook
  is there for pausing: it is a one-line shell check for a flag file and returns in about 2 ms when
  nothing is paused. It does not deliver steering unless you set `steer.mode = "deny"` or `"context"`.
- Neovim reads the records. Neovim does not have to be open while Claude Code runs; you can
  look at a run afterwards.

## Requirements

| | Version |
|---|---|
| Neovim | 0.10 or newer |
| Python | 3 (standard library only); the check wrapper `bin/agentmap-wrap` needs 3.7 or later. `python3`, `python` or `py -3` is used, in that order |
| Claude Code | verified with 2.1.283 – 2.1.332 (see [Compatibility](#compatibility)) |
| OS | Linux, macOS, WSL. Windows-native Neovim is **experimental** |

Optional: `git` (for the diff view), [oil.nvim](https://github.com/stevearc/oil.nvim)
(the `w` key opens the agent's folder in it), a Chromium-based browser for PDF export.
Lists use `vim.ui.select`, so snacks.nvim, telescope, fzf-lua or mini.pick are used if you have
one of them set up for it. No plugin is required.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "ayame0328/agentmap.nvim",
  lazy = false,                   -- load at startup (see below)
  opts = {},                      -- lang = "ja" for Japanese
  keys = {
    { "<leader>aa", "<Cmd>AgentMap<CR>",       desc = "AgentMap: open map" },
    { "<leader>ar", "<Cmd>AgentMapRuns<CR>",   desc = "AgentMap: past runs" },
    { "<leader>ae", "<Cmd>AgentMapExport<CR>", desc = "AgentMap: export" },
  },
}
```

`setup()` is optional; the commands work without it. Keep `lazy = false`: with `keys` alone,
lazy.nvim loads the plugin only when one of those keys is pressed, and until then
`:AgentMapInstallHooks` and `:checkhealth agentmap` do not exist. Loading it costs nothing
noticeable (one small file).

Then, once:

1. Run `:AgentMapInstallHooks`. It shows the change to Claude Code's `settings.json` as a diff
   and asks before writing. Your other settings and hooks are kept, the original file is
   saved as `settings.json.bak-<timestamp>`, and running it again changes nothing.
   Run it again after updating the plugin if `:checkhealth agentmap` says the hooks are outdated.
2. Run `:checkhealth agentmap`. It checks Neovim, Python, the recorder, the Claude Code folder,
   the hooks, the record folder and the optional tools.
3. Start a new Claude Code session. Recording starts with that session.
4. Add the [writing convention](#writing-convention) to your `CLAUDE.md` (recommended).

Sessions from before the hooks were installed can be imported from Claude Code's transcripts
with `:AgentMapRuns` or `:AgentMapImport`.

### Upgrading

From 0.1.2 to 0.2.0: the map flows top to bottom by default. To get the left-to-right map back, set
`direction = "right"`; to let the window width decide, set `direction = "auto"`. `V` switches on the
map. Exports follow the setting: the Mermaid diagram starts with `flowchart TD` unless `direction`
is `"right"` or `"auto"`. Whether the map fits is now measured on the map's window. With
`open = "tab"`, 0.1.2 used the width of the whole screen, so a map sharing its tab with a terminal was
laid out as if it had the full width.

Nothing stops working if you do nothing. Run `:AgentMapInstallHooks` once to
also record auto mode denials as they happen (`PermissionDenied`); until then they are read from the
transcript. Runs recorded with 0.1.2 open as before: a box gets marks on its bottom edge only when
Claude Code's transcript shows a permission denial or a hook that blocked, failed or timed out. The
pauses, gate decisions and instructions you sent in those runs add no mark; `c` lists them under
"Your gates, pauses and instructions".

From 0.1.1 to 0.1.2: run `:AgentMapInstallHooks` again. The delivery hooks get `--pause` and a
630 s timeout, steering now arrives when an agent tries to finish (the old registration hands it
over at the next tool call as a tool error, which current models may ignore), and `SendMessage`
is recorded (to confirm a relay through the main agent). Until then pausing is refused and `s` on a
sub-agent says to run `:AgentMapInstallHooks` first; recording, steering the main agent in its
terminal and relays keep working. The 0.1.2 registration also adds a `PreToolUse` hook for
`SubagentHandback` (sub-agents in Claude Code's auto mode); if you installed an earlier 0.1.2
build, run `:AgentMapInstallHooks` once more.

After upgrading from 0.1.0, run `:AgentMapInstallHooks` again. Version 0.1.1 records
TaskCreate / TaskUpdate / TaskList (the main agent's step list), adds the synchronous
`PreToolUse` guard that delivers steering, and makes `SubagentStop` synchronous.
`:checkhealth agentmap` says "outdated" until you do. Run it again as well when you change
`steer.mode`, because it is written into the hook command.

### Try it without Claude Code

```sh
cd ~/.local/share/nvim/lazy/agentmap.nvim      # or wherever the plugin is
python3 demo/replay.py --root /tmp/agentmap-demo --claude-dir /tmp/agentmap-demo-claude &
sleep 1; AGENTMAP_DIR=/tmp/agentmap-demo nvim -c AgentMap
```

The script plays the session from the demo above (about 35 seconds of made-up events; a pause
holds it as it would hold Claude Code, so `x` and `X` can be tried on it with current hooks)
through the real recorder. The `sleep 1` gives it time to write the first record; without it
`:AgentMap` can run before anything exists and say "No recorded runs" (then just run `:AgentMap` again).

## Usage

### Commands

| Command | What it does |
|---|---|
| `:AgentMap [session_id [prompt_id]]` | Open the map of the latest prompt (follows new runs) |
| `:AgentMapRuns` | Pick a past run |
| `:AgentMapAgent {n\|id}` | Details of an agent |
| `:AgentMapRefresh` | Reload |
| `:AgentMapExport [markdown\|html\|pdf] [path]` | Export the prompt shown in the map |
| `:AgentMapReview {n\|id} {PASS\|RETRY\|ESCALATE\|SUBMIT} [reason]` | Record a review |
| `:AgentMapInstallHooks [settings.json]` | Register the recording hooks in Claude Code |
| `:AgentMapImport [session_id]` | Import a run from a transcript |
| `:AgentMapSteer {n\|id} [relay] [text]` | Send a steering instruction to an agent (no text: opens the editor; `relay`: through the main agent right away) |
| `:AgentMapPause {n\|id} [next\|stop]` | Pause an agent at its next tool call or when it finishes (`next`, default), or only when it finishes (`stop`) |
| `:AgentMapResume {n\|id}` | Resume a paused agent (a box waiting at the gate: let it pass) |
| `:AgentMapGate [on\|off]` | Gate of the run on screen on / off (no argument: toggle) |
| `:AgentMapControls [n\|id\|run]` | Controls of an agent (no argument: the box under the cursor) or of the whole run |
| `:AgentMapWrap [name] {command}` | Print a check hook's command wrapped so its results are recorded; also put it in the `+` register (writes no file) |
| `:AgentMapPrune[!] [days]` | Delete runs older than `days` (default `retention.days`); shows the count and size and always asks first |
| `:AgentMapColors` | Show every color role, its highlight group and its current color (`q` / `Esc` closes) |

### Keys in the map

All keys are local to the map buffer; nothing global is mapped unless you ask for it
(`keymaps = { global = true }` adds `<leader>aa`, `<leader>ar`, `<leader>ae`).

| Key | Action |
|---|---|
| `1`–`9` | Details of agent number n |
| `Enter` | Details of the box under the cursor (a HUMAN CHECK box shows the question) |
| `n` / `p` | Next / previous box |
| `+` / `-` | Expand / collapse children |
| `z` / `BS` | Show only this agent and below / go back up |
| `t` | Transcript of the agent |
| `d` | git diff of the agent |
| `w` | Go to the agent's working folder |
| `a` | Review (submit / PASS / RETRY / ESCALATE / rerun / name) |
| `s` | Steer: write an instruction to this agent (a sub-agent: when it finishes, or now through the main agent; see [Steering](#steering-a-running-agent)) |
| `x` | Pause this agent / resume it (a box waiting at the gate: Pass / Fix menu; see [Pausing](#pausing-an-agent-and-the-gate)) |
| `X` | Gate on / off for this run: every sub-agent waits at its end for pass / fix |
| `c` | Controls of this agent: what let it through, bounced it or held it, and why (a gate or HUMAN CHECK box: its agent) |
| `C` | Controls of the whole run |
| `e` | Export |
| `r` | Reload |
| `R` | Past runs |
| `v` | Switch between map and list |
| `V` | Switch the flow: top to bottom ↔ left to right |
| `?` | Key list |
| `q` | Close |

In the detail, transcript and diff views: `BS` goes back, `q` closes, `Enter` opens the
agent / parent / HUMAN CHECK on the line, and `t` / `d` / `w` / `a` / `s` / `x` / `c` work as in the map.
In a controls list, `Enter` opens one control, `f` cycles the filter (all / bounced / no verdict /
your gates, pauses and instructions), `BS` goes back and `q` closes.

### Direction of the map

The map flows top to bottom by default. A parent sits above its children, and children started
together sit side by side in the order they started. When they do not fit across the window, they
wrap onto the next row, and a line down the left side joins the rows. A 40-column window holds one
box per row, 60 to 80 columns hold two, and about 90 columns hold three. Boxes have the same size
and content in both directions (`box_w = 23` fits three per row in an 80-column window).

`V` switches the map between top to bottom and left to right, and `v` switches between the map and
the list (tree). On a top-to-bottom map the legend line in the header starts with `V flow (down)`,
so a narrow window still shows it. The `direction` option sets how the map opens:

- `"down"` (default): top to bottom.
- `"right"`: left to right, as in 0.1.2.
- `"auto"`: left to right when that fits the window, otherwise top to bottom.

With `mode = "auto"`, a map that does not fit the window opens as the list. Top to bottom, that
happens only in a window narrower than one box or with deeply nested agents. After `V` the map stays
a map even when it does not fit. The direction you pick with `V` stays until you quit Neovim, even if
you close the map or open another run. To go back to your `direction` setting (`"auto"`, say),
restart Neovim.

The width that counts is the width of the map's own window. If a terminal or another window shares
the tab with the map, the map is laid out for the space it has, and it is laid out again as soon as
you move a window border. When the tab holds only the map and the detail window, the two widths are
added together, so opening the detail does not rearrange the map. With other windows in the tab,
opening the detail never squeezes the map's window below one column of boxes, and closing the detail
puts the map's window back at the width it had before (or at the width you dragged it to while the
detail was open).

Three children in a 40-column window:

```text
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
         └────────────┘
```

### Progress and the light

Each box shows how far the agent is, next to its elapsed time:

```
[RUNNING] ~62.4% 12:34      estimate: "~" in front
[REVIEW] 66.6% 12:34        fact only (2 of 3 steps finished)
[DONE] 100.0% 15:02
```

- **What is fact.** The number of finished steps divided by all steps of the agent's step list.
  The main agent keeps its list with TaskCreate / TaskUpdate (recorded by the hooks). Sub-agents
  cannot use those tools (Claude Code 2.1.288), so they write `## Steps` and `Step N done` lines
  as text; see the [writing convention](#writing-convention). The detail view lists the steps.
- **What is estimated (`~`).** Only the step that is running: elapsed time ÷ the typical time of
  similar past agents, taken from your own records (the median per agent type and model; a step's
  share of it while there are no per-step records). A parent's running step is filled in with the
  average of its running children. The value is rounded down and stays below 100 until the agent
  finishes, so it never looks further along than it is. It can go down when the agent rewrites
  its step list.
- **Boxes without a step list** are estimated from elapsed time only (elapsed ÷ typical time,
  at most 95.0%), also marked `~`. Set `progress.no_steps = "none"` to show no number for them.
- **A parent without a step list** (the main agent before it creates tasks, a Workflow box) shows
  the plain average of its children: finished children count as 100, children that have not
  started yet (`PENDING`) count as 0, so the number does not run ahead while more are still to come.
- **Typical times** come from your finished agents (`:checkhealth agentmap` shows how many). With
  no history the default is 10 minutes per agent (`progress.default_ms`). They improve as records
  accumulate; per-step times are used once v0.1.1 has recorded enough steps.
- **Every second.** While something runs, the map is redrawn once a second (only changed lines).
  With a long typical time the last digit moves only every few seconds. Nothing runs while the
  map is hidden or in another tab page. Exports show the value at the time of export.
- **The light.** In the map (box) view, a dot of light runs along the line into every
  `[RUNNING]` agent, from parent to child. When the agent finishes, the same line flows back from
  child to parent for 3 seconds (`animation.back_ms`). The line into a HUMAN CHECK that waits for
  your answer flows in purple. Only colors move; the text is never rewritten, and the timer stops
  when nothing is lit. The list (tree) view has no light. On terminals with fewer than 16 colors
  the head of the light is drawn bold and reversed.
- `progress = false` hides the numbers in the boxes (details and exports still show them);
  `animation = false` turns the light off completely.
- For checking the estimate later, one line per running box every 30 seconds and one when it
  finishes go to `<root>/progress_log.jsonl` (`progress.log = false` turns this off);
  `:checkhealth agentmap` reports the median error.

### Language

English is the default. For Japanese: `opts = { lang = "ja" }`, or `vim.g.agentmap_lang = "ja"`
before the plugin loads.

### Colors

The map uses your colorscheme's diagnostic colors by default. To change them, name a role:

```lua
require("agentmap").setup({
  theme = "neon",                          -- "default" | "neon" (bright colors for dark backgrounds)
  colors = {
    running = "#ffd000",                   -- "#rrggbb"
    blocked = "Red",                       -- or a color name
    edge = { fg = "#5c6370", italic = true },  -- or a table for nvim_set_hl
  },
})
```

| Role | Highlight group |
|---|---|
| `pending` `running` `review` `done` `failed` `waiting` `paused` | `AgentMapPending` `AgentMapRunning` `AgentMapReview` `AgentMapDone` `AgentMapFailed` (and `AgentMapRework`) `AgentMapWaiting` `AgentMapPaused` |
| `pass` `blocked` `unknown` | `AgentMapCtlPass` `AgentMapCtlBlock` `AgentMapCtlUnknown` (the `✓` `✗` `?` marks) |
| `edge` `header` | `AgentMapEdge` `AgentMapHeader` |
| `light` | `AgentMapFlow1`–`3` (the light along the lines; its shades are made from the one color) |

- The `done` color is also used for the light that flows back when an agent finishes, and the
  `waiting` color for the light into a HUMAN CHECK that waits for you.
- A string keeps the role's current style (bold and so on) and changes only the color; a table
  replaces the whole definition.
- What wins, strongest first: `colors` > `theme = "neon"` > groups you or your colorscheme define
  yourself > the defaults.
- `theme = "neon"` applies only while `background` is `dark`; with a light background the defaults
  stay. `colors` apply on any background.
- With `theme = "default"` and no `colors`, nothing changes.
- Unknown roles, unreadable colors and unknown theme names are reported once and ignored.
- `:AgentMapColors` shows every role, its group, its current color and a sample in a floating
  window (`q` or `Esc` closes it).

## Configuration

All options with their defaults:

```lua
require("agentmap").setup({
  lang = "en",                 -- "en" | "ja"; falls back to vim.g.agentmap_lang when not given
  root = nil,                  -- record folder; nil → $AGENTMAP_DIR → stdpath("data") .. "/agentflow"
  claude_config_dir = nil,     -- Claude Code's folder; nil → $CLAUDE_CONFIG_DIR → ~/.claude
  python = nil,                -- nil → first of "python3", "python", "py -3"; or a string / list
  open = "tab",                -- where the map opens: "tab" | "vsplit" | "current"
  aux_width = 0.45,            -- width of the side view (share of the screen)
  box_w = 26,                  -- inner width of a box (23 fits three per row in an 80-column window, top to bottom)
  col_gap = 7,                 -- space between boxes
  mode = "auto",               -- "box" | "tree" | "auto" (tree when the map does not fit)
  direction = "down",          -- "down" | "right" | "auto" (auto: left to right when it fits, else top to bottom)
  poll_ms = 1500,              -- how often files are checked for changes
  debounce_ms = 200,           -- wait before redrawing after a change
  switch_delay_ms = 15000,     -- after a prompt finishes, wait this long before following the next one
  detail = { progress_max = 40, note_chars = 120, report_chars = 4000, lead_chars = 400,
    controls_max = 8 },        -- controls_max: non-pass controls listed in the detail view
  transcript = { max_chars = 2000, max_bytes = 5e6, notes_first_bytes = 1e6, notes_max = 400 },
  review = {
    provider = "auto",         -- "auto" | "manual" | name of a registered provider
    rubric = nil,              -- path to your RUBRIC.md; nil → the bundled rubric/RUBRIC.md
  },
  keymaps = { global = false },     -- true adds <leader>aa / <leader>ar / <leader>ae
  hooks = { settings_path = nil },  -- nil → <claude_config_dir>/settings.json
  export = {
    html_command = nil,        -- argv; Markdown on stdin, title as last argument, HTML on stdout
    pdf_command = nil,         -- argv with %{html} %{out} %{title}; nil → PDF export is off
  },
  brief = { markers = nil },   -- reserved (custom markers are planned, see Roadmap)
  progress = {                 -- false = { enabled = false }
    enabled = true,            -- show % in the boxes (false hides it there; details and exports keep it)
    tick_ms = 1000,            -- redraw interval while something runs (% and elapsed time move)
    default_ms = 600000,       -- typical time of one agent while there is no history (10 min)
    min_samples = 3,           -- finished agents needed before a type+model median is used
    no_steps = "time",         -- boxes without a step list: "time" = estimate from elapsed time (max 95.0) | "none"
    log = true,                -- write <root>/progress_log.jsonl to check the estimate later
  },
  animation = {                -- false = { enabled = false }
    enabled = true,
    frame_ms = 100,            -- one frame
    period = 6,                -- cells between two dots of light
    tail = 2,                  -- cells of tail behind the head
    back_ms = 3000,            -- how long the light flows back after an agent finishes
    max_paths = 40,            -- at most this many lit lines at once
  },
  steer = {                    -- false = { enabled = false }
    enabled = true,            -- false: no delivery hook is registered; s says it is off
    mode = "stop",             -- "stop": deliver when the agent tries to finish (SubagentStop / Stop holds its end once)
                               -- "deny" / "context": also at its next tool call (stop the call / add context);
                               -- current models may ignore text that arrives as a tool result
    relay = "menu",            -- "menu": s offers "relay now through the main agent" when its terminal is here
                               -- "always": offer it first | "never": do not offer it
    root_via = "terminal",     -- main agent: "terminal" | "hook" (at the end of its turn)
    no_terminal = "stop",      -- no Claude terminal found: "stop" (main agent: at the end of its turn)
                               -- | "clipboard" | "none"; "hook" is read as "stop"
    submit_delay_ms = 300,     -- Enter is sent this many ms after the text (0: one write; long
                               -- lines then stay unsent in Claude Code's input box, see below)
    input = "window",          -- "window" (floating editor) | "line" (vim.ui.input)
    text_max = 4000,           -- characters
    handback = "relay",        -- sub-agents that report through SubagentHandback (auto mode):
                               -- "relay": through the main agent when its terminal is here, else placed with
                               -- an honest notice | "deny": else just before the hand-back, as a tool result
                               -- (may be ignored; run :AgentMapInstallHooks after changing it)
    handback_reroute = true,   -- relay an instruction skipped at such an agent's end (it starts again)
  },
  pause = {                    -- false = { enabled = false }
    enabled = true,            -- false: no pause in the hook command; x / X say it is off
    auto_resume_s = 600,       -- a pause left alone resumes by itself after this many seconds (5–86400)
    gate = false,              -- gate of a run you start watching (X turns it over per run)
    release_on_exit = false,   -- true: closing Neovim resumes every pause of the run on screen
    notify = true,             -- notices: paused, waiting at the gate, resumed by itself
  },
  controls = {                 -- false = { enabled = false }
    enabled = true,            -- false: no marks, sections or lists, and transcripts are not read for them
                               -- (the wrapper and the PermissionDenied hook still record)
    transcript = true,         -- read permission denials and unwrapped hooks' results from Claude Code's transcript
    marks = { pass = "✓", block = "✗", unknown = "?", live = "…" },  -- 1–2 cells each, e.g. "o" "x" "?" "."
    notify = "bounce",         -- "bounce" | "all" (also no verdict) | false
    keep = 500,                -- control details kept per run (50–5000); the counts are never dropped
  },
  retention = {
    days = nil,                -- a number: once a day, remove runs older than this (nil: never automatically)
    keep_runs = 20,            -- always keep this many newest runs per project
  },
  theme = "default",           -- "default" | "neon"; see Colors
  colors = {},                 -- role → "#rrggbb", a color name or an nvim_set_hl table; see Colors
})
```

`steer.mode` is written into the hook command: run `:AgentMapInstallHooks` again after changing it
(`:checkhealth agentmap` warns when it differs, and `s` refuses the hook route until then).
`steer.at_stop` is ignored since 0.1.2 (delivery at the end is always on). `steer.handback` is
written into the hook command too.
`pause.auto_resume_s` is written into the hook command and timeout: run `:AgentMapInstallHooks`
after changing it.

The default record folder is named `agentflow` (not `agentmap`) on purpose: it keeps records
from the earlier private version readable. `$AGENTFLOW_DIR` is still read as an old name for
`$AGENTMAP_DIR`.

## Writing convention

agentmap.nvim shows *why* an agent was started and *what it reported* only when Claude writes
them in a fixed form. It does not guess: anything not written this way is shown as `(not written)`.
Paste this into your `CLAUDE.md`:

```markdown
## Delegating to agents (read by agentmap.nvim)

agentmap.nvim reads the headings and item names below mechanically and shows them in Neovim.
Items that are missing are shown as "(not written)"; nothing is guessed.

**Parent (the one that starts an Agent): the first three lines of the prompt**, in this order:

[Goal] what this is for (one line)
[Why delegate] why it is delegated instead of done directly (one line)
[Done when] what has to come back for the task to be finished (one line)

**Child (the started agent): the final report.** When returning with SubagentHandback,
write it inside the message in this form:

## Report
- Done: what was done
- Approach: how it was approached
- Why: why that approach
- Open issues: "none" if there are none

If you received a steering instruction from the user while working, say in Approach or Why
which instruction it was and what you changed because of it.

**Child: when a human decision is needed.** A sub-agent cannot ask the user directly.
Stop, and instead of the report write this and finish:

## Needs confirmation
- Working on: what was being done
- Blocked at: where it cannot continue
- Question: the question, in one sentence
- Options:
  1. Name -> what happens after choosing it
  2. Name -> what happens after choosing it

**Parent: asking the user (AskUserQuestion) because of a child's Needs confirmation**

- question: "<description given to the child>: <the child's Question>"
- header: the start of the description (up to 12 characters)
- each option's label is the child's option name, unchanged; end its description with
  "-> if chosen: <what happens next>"
- when asking on your own initiative, use the same form without the "<description>:" part
- after the answer, continue accordingly; when restarting the child, say in [Goal] that "<answer>" was chosen

**Child: step list (read as progress).** Before starting work, write `## Steps` followed by a
numbered list (3–8 steps) in your first reply. After finishing a step, write a line `Step N done`.
The main agent keeps its own list with TaskCreate / TaskUpdate (sub-agents cannot use those tools
in Claude Code 2.1.288). agentmap.nvim counts finished steps as fact and marks everything between
two steps as an estimate (`~`).
```

The exact parsing rules are in [docs/writing-convention.md](docs/writing-convention.md).
English and Japanese markers (`【目的】`, `## 報告`, … see
[docs/writing-convention.ja.md](docs/writing-convention.ja.md)) are both always accepted.

## Human checks

A HUMAN CHECK box appears when Claude calls AskUserQuestion. It is linked to the sub-agent whose
description appears in the question (the convention above writes it there), otherwise to the
agent that asked. The box is purple `[WAITING]` until you answer in the terminal, then green
`[DONE]` with your answer, or grey `[UNANSWERED]` if the turn ended without an answer.
`Enter` on the box shows the question, each option with what happens next, and the child's
`Needs confirmation` report.

## Steering a running agent

Press `s` on a box (or run `:AgentMapSteer {n|id} [relay] [text]`) and write what the agent should
change. A small window opens; `<C-s>`, `:w` or `Enter` in normal mode sends, `q` cancels. How it
is delivered depends on the box:

| Box | Route | When it arrives |
|---|---|---|
| A running sub-agent that **reports with plain text** (child, grandchild, reviewer) | **At its end.** The text waits in the run's folder. When the agent tries to finish, its `SubagentStop` hook holds the end once and hands it the text; the agent applies it, continues and finishes again. | When it tries to finish |
| The same, a direct sub-agent of the main agent, with the main agent's terminal in this Neovim | Menu item 2, **relay now through the main agent**: the text is typed into the main agent's terminal as `[AgentMap] Tell sub-agent [3] "<name>" (agent id <id>) this, with SendMessage: <text>`, and the main agent passes it on with `SendMessage`. Not offered while the main agent is paused (a pause placed or reached): the line would wait in its terminal until it resumes, and the map never resumes a main agent you stopped (`s` says so). Use the route at its end, or resume the main agent first (`x` on ROOT). | Now (the main agent's next step, then the sub-agent's next tool call) |
| A running sub-agent that **reports through `SubagentHandback`** (Claude Code's auto mode; see [below](#sub-agents-that-report-through-subagenthandback)) | Its end cannot be held: Claude Code discards the block. With the main agent's terminal in this Neovim, item 1 is **relay now through the main agent** (as above). Without it (no terminal, a grandchild, or the main agent paused), the text is placed and the notice says it cannot reach the agent at its end; if the agent hands back before the terminal is here, it expires (`steer.handback = "deny"` hands it over just before the hand-back instead, as a tool result). | At its next tool call, or it starts again after finishing |
| A sub-agent paused before a tool call (`[PAUSED]`) | The pause is lifted and the agent continues; the text arrives at its end, as above. A hand-back sub-agent: resumed and relayed. | When it tries to finish |
| A sub-agent waiting at its end (`[GATE]`, or paused when it finished) | The hook that holds it hands the text over on the spot. A hand-back sub-agent waits just before it hands back; Fix lets the report go, relays the text, and the agent starts again. | Now |
| The main agent (ROOT) | **Terminal.** The text is typed into the `:terminal` running `claude` in this Neovim, as `[AgentMap] <text>` followed by Enter. Claude Code reads text typed while it works at its next step; if it is idle, the text starts a new turn. Paused before a tool call: the pause is lifted first. | Its next step |
| The main agent, no Claude terminal here | Its `Stop` hook holds the end of its turn once and hands it the text (`steer.no_terminal = "stop"`). | The end of its turn |
| A finished agent (`DONE` / `REWORK` / `FAILED`) | **Redo request** to the main agent's terminal: `[AgentMap] Please redo agent [3] "<name>" (id …, finished 10:31): <text>. Use the same delegation; report what changed.` Nothing is marked as rework automatically; the main agent decides. | — |

When an instruction reaches a sub-agent at its end, its parent is told as well, once, by the same
route as any instruction for that parent (the main agent: its terminal, else the end of its turn;
a sub-agent parent: its end): `[AgentMap] The user sent this instruction directly to your
sub-agent [2] "<name>": <text>. If it also affects other sub-agents or your plan, update them.`
Nothing is sent when the parent has already finished, and nothing for a relay (the parent passed
it on itself). The sub-agent is asked to mention the instruction in its report.

What to know:

- **What the agent sees.** At its end, Claude Code puts the text into the conversation as
  `Stop hook feedback:` followed by `[AgentMap] Instruction from the user, typed in Neovim (AgentMap)
  while you were working. It reaches you now, just before you finish: <text> Apply it now, continue
  your task, then finish again.` (a sub-agent is also asked to mention it in its final report).
  This is a user-side line, not a tool result. In tests with Claude Code 2.1.291, Haiku and
  Sonnet sub-agents followed it 17 times out of 17, and the main agent 9 out of 9.
- **It arrives just before the agent finishes, not at once.** Until then the agent keeps working
  on the old plan. In tests a sub-agent with six more tool calls got the text 14–17 s after it was
  written, which was simply the rest of its work. A long task means a long wait; agentmap.nvim
  cannot shorten it. When the map can estimate the remaining time from your past runs, the notice
  says so. If that is too late, relay it through the main agent, or pause the agent first (`x`).
- **Relay through the main agent** is immediate but weaker. The main agent (Sonnet 5 of 5, Haiku 2
  of 2) called `SendMessage` 5–8 s after the line was typed, with the text unchanged, and
  Claude Code printed `Message queued for delivery to <id> at its next tool round.` The sub-agent
  gets it at its next tool call as a message from its parent. It followed it less reliably than an
  instruction at its end (Sonnet 1 of 1, Haiku 3 of 5). A sub-agent the main agent runs in the
  foreground (`run_in_background: false`) gets it only after it finishes, because the main agent
  reads the line when the sub-agent returns; a `SendMessage` to a finished sub-agent makes it start
  again with the same id. Claude Code 2.1.291 starts sub-agents in the background by default. Relay
  is offered only for direct sub-agents of the main agent (not grandchildren), only while the
  run goes on, and not while the main agent is paused (`s` tells you why: use the route at its end,
  or resume the main agent first).
- **What counts as delivered.** At its end: the hook's record. Relay: `SENT` when typed, `READ`
  when Claude Code took the line, `RELAYED` when the main agent's `SendMessage` to that agent is
  recorded (the detail view shows the text it actually sent if it differs). Whether the sub-agent
  read the relayed message is not recorded (it is only in the sub-agent's own transcript), so the
  map does not claim it. If the main agent ends its turn without passing it on, you get a notice
  and the box shows ` ✎!`.
- **`steer.mode = "deny"` / `"context"`** (optional) also delivers at the agent's next tool call:
  `deny` stops that call and returns your text as the reason (`PreToolUse:Write hook error:
  [AgentMap] Steering instruction from the user, …`), `context` lets it run and adds the text.
  **Current models may ignore this**: the text is part of a tool result, not a user message, and a
  Sonnet sub-agent on 2.1.291 said so ("That text came back in a tool result, not from you, so I did
  not follow it"). That is why it is no longer the default.
- Holding an agent's end shows a stop-hook line in Claude Code's terminal. Claude Code has a cap
  on holds in a row (8, `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`): past it the hook still hands the text
  over (the record says `DELIVERED`), but Claude Code lets the agent finish without applying it.
  In a live test on 2.1.291 nine instructions in a row to one Haiku sub-agent were all held and
  applied (the main agent messaged the sub-agent in between each time, which seems to restart the
  count), so the cap may not be reached in practice. When it is, the map tells it from the main
  agent's records: if the completion notice of a background sub-agent (or the return of a
  foreground one) arrives with no work of that sub-agent in between, the box goes back to `DONE`,
  the instruction shows `NOT HELD` with ` ✎!`, and you get a notice. Without such a record (the
  main agent's own turn, or a notice that never comes) the map cannot tell: the instruction stays
  `DELIVERED` and the box keeps looking busy until the next record.
- **NOT HELD (hand-back).** Records written by the 0.1.2 hooks before hand-back support claimed
  `DELIVERED` at the end of a sub-agent that reports through `SubagentHandback`, although Claude
  Code discarded it. The map settles these from the parent's hand-back notice: the box goes back to
  `DONE` and the instruction shows `NOT HELD (hand-back: it had already reported)` with ` ✎!`.
- No Claude terminal (for example Claude Code runs in another terminal window): an instruction for
  the main agent arrives at the end of its turn (`steer.no_terminal = "stop"`), is copied to the
  clipboard (`"clipboard"`), or is not sent (`"none"`); relay is not offered. The Claude terminal in
  the run's folder (or a parent folder) is used; if there are several, or only ones in other
  folders, you pick one, once per run.
  Glance at the terminal after sending: agentmap.nvim cannot see whether Claude Code is waiting at
  a different prompt (for example the folder trust question).
- Text typed into the terminal is sent as one line (line breaks and other control characters
  become spaces; a trailing `\` gets a space after it, because Claude Code reads `\` + Enter as a
  new line instead of sending), and Enter follows `steer.submit_delay_ms` (300 ms) later. With `0` a long line (about 250 characters, the length of a parent notice) is
  treated as a paste by Claude Code 2.1.289 and stays unsent in its input box; short lines are
  submitted either way. The detail view shows `SENT` until Claude Code reads the line, then
  `DELIVERED (read by Claude Code)`, so you can tell the two apart.
- Two cases where nothing is sent and a message tells you why: the registered hooks are outdated
  or use another `steer.mode` (`:checkhealth agentmap` says so; `s` on a sub-agent asks you to run
  `:AgentMapInstallHooks` first, because the 0.1.1 registration hands the text over at the next
  tool call, which current models may ignore, and leaves nothing for the agent's end; the terminal
  routes, relay included, are not affected), and the run has ended (its session is closed; `s` on
  the main agent or on a finished agent would type into the Claude of another conversation in the
  same folder, so give new instructions in Claude Code itself).
- The box shows ` ✎1` (purple) while an instruction waits (a relay: until the main agent passes it
  on), ` ✎` (green) for a minute after it was delivered, and ` ✎!` (red) if the agent finished
  before it could be delivered, the main agent did not pass it on, or the agent was not held
  (`NOT HELD`, above; you also get a notice). The
  detail view lists every instruction with its full text (`Enter` on a line opens it); `s` →
  "Cancel pending" withdraws one that has not been delivered yet (a relay cannot be withdrawn once
  typed). Exports have a "Steering instructions" section.
- Files: undelivered text is in `<root>/projects/<project>/runs/<session>/steer/<agent>-<ms>.json`
  (mode 0600) and `<root>/steer.pending` is a flag file kept for `steer.mode = "deny"` and
  `:checkhealth`. Delivered ones are renamed to `*.delivered.json`. A relay writes no file; the line
  typed into the terminal is kept in `events.jsonl`. Any process running as your user can write
  these files (an agent's Bash included), so read the delivered text in the detail view if
  something looks odd.

### Sub-agents that report through SubagentHandback

In Claude Code's **auto** permission mode (`permissions.defaultMode = "auto"`; on 2.1.294 it is the
default even without that setting and even with `--setting-sources project`; a main model that does
not support auto mode turns it off, seen with Haiku 4.5 on 2.1.292, while Haiku 5.5 keeps it on),
sub-agents other than forks end by calling the `SubagentHandback` tool, which hands their report to
the parent. With `--permission-mode default` they report with plain text and the route at their end
works as before. The author works this way every day.

- **Why the end cannot be held.** The `SubagentHandback` result ends the agent's turn
  (`toolEndsTurn`), and Claude Code then discards any `Stop` / `SubagentStop` / `PostToolUse` block
  without calling the model again (its debug log says `[end-turn] Stop hook block discarded (turn
  ended by tool result, no model re-invoke)`). This is Claude Code's design, not something
  agentmap.nvim can work around, so for such a sub-agent an instruction at its end never arrives.
  The recorder no longer claims delivery there: it leaves the instruction undelivered and records
  `skipped (handback)`.
- **How to tell.** `:checkhealth agentmap` shows the permission mode of the run on screen; the
  detail view says "reports through SubagentHandback"; in `hooks.jsonl` the sub-agent's stop has
  `report_via: "handback"` and the main agent receives `<agent-message from="<id>">[Subagent
  hand-back]` instead of a `<task-notification>`. Before a sub-agent shows any of these, a run in
  auto mode is treated as one whose sub-agents (forks excepted) hand back.
- **Relay to a hand-back sub-agent.** Relay through the main agent works for them, and is what `s`
  offers first. A running one gets the text at its next tool call (followed: Haiku 2 of 2, Sonnet
  1 of 1 on 2.1.294); one that has already handed back is started again by `SendMessage` under the
  same id, applies the text and reports again (Haiku 3 of 3, Sonnet 1 of 1). So the parent's screen
  shows **two reports** from that sub-agent, the first one written before your instruction. The
  main agent may reword the text when it passes it on (the detail view shows what it sent). An
  instruction that was placed and then skipped at the agent's end is relayed automatically when
  the main agent's terminal is here (`steer.handback_reroute = true`): the original shows
  `CANCELLED (rerouted …)` and the relay takes its place; otherwise you get a notice that it could
  not be delivered.
- **`steer.handback = "deny"`** (optional; run `:AgentMapInstallHooks` after changing it): when
  relay is not possible, the text is handed over just before the agent hands back, as the reason of
  a denied `SubagentHandback` call. It is a tool result, not a user message: on 2.1.294 Sonnet
  followed it 2 of 2 times, Haiku 0 of 2 (it called `SubagentHandback` again with the same report).
  That is why it is not the default.
- **Pausing and the gate** hold such a sub-agent at `PreToolUse:SubagentHandback`, just before it
  hands back (the hook can wait there); its report is readable from the map. See below.

## Pausing an agent and the gate

Press `x` on a running box (or run `:AgentMapPause {n|id}`) to pause that agent. Nothing is
cancelled: the agent stops at its next tool call, or when it tries to finish, whichever comes
first, and waits there. Press `x` again to resume it. `:AgentMapPause {n|id} stop` pauses it only
when it finishes. The main agent (ROOT) can be paused too.

How it works: the synchronous hooks (`PreToolUse`, `SubagentStop`, `Stop`) look for a pause file. When they find one, the hook **waits inside Claude Code** (it checks the
file every 100 ms) instead of returning. Removing the file (`x`) lets the hook return.

- **What stops, what does not.** Only that agent. Other sub-agents keep working; a parent that
  needs the paused child's result waits for it as it would for a slow tool. Claude Code shows
  nothing for a paused sub-agent; for a paused main agent its spinner says
  `running PreToolUse hooks…`. The map is where you see it: the box turns orange,
  `[PAUSED]` (or `[GATE]`), and the light on its line stops. While a pause is placed but the
  agent has not reached it yet, the box shows ` ⏸` (`||` in terminals that draw it wide).
- **What the agent sees.** Resumed without an instruction: nothing. The held tool call simply
  runs (or the agent finishes), as if the tool had been slow. `s` on a box paused before a tool
  call resumes it on the spot; the agent continues and the instruction arrives when it tries to
  finish (the old plan goes on until then; `x` pauses it again). For the main agent the pause is
  lifted and the text is typed into its terminal. "Fix" at the gate (or `s` on a box paused at its
  end) gives the text right away, because the hook is already at its end, with one more line,
  `(You were paused by the user for 2 min 31 s before this instruction.)`.
- **10 minutes at most.** A pause left alone resumes by itself after `pause.auto_resume_s`
  (600 s). The hook keeps this deadline itself, by the wall clock, so it holds when Neovim is
  closed or the computer sleeps. You get a notice when it happens.
- **Why the hook timeout is 630 s.** Claude Code stops a hook after its `timeout` (600 s when none
  is set, in 2.1.289) and then runs the tool anyway, silently. A pause that outlives the timeout
  would look paused while the agent goes on, so `:AgentMapInstallHooks` registers the delivery
  hooks with `auto_resume_s + 30` seconds. The recording hooks keep 10 s.
- **The gate.** `X` turns the gate of the run on screen on (or `:AgentMapGate on`; `pause.gate`
  is the value for runs you start watching). While it is on, every running sub-agent (children,
  grandchildren and Workflow agents; not the main agent) waits when it tries to finish. Its report
  is already recorded, so `Enter` on the `[GATE]` box shows it. `x` on that box gives:
  **Pass** (let it finish; the parent gets the report), **Fix** (write an instruction; the agent
  continues, and waits again at its next end while the gate is on; Claude Code allows 8 stops in a
  row, so 8 fixes) and **Keep waiting** (show the report). Left alone, it passes after 10 minutes.
  `X` again turns the gate off and lets every waiting agent pass. The gate is kept in the run's
  folder, so it stays on when you reopen the map.
- **A sub-agent that reports through `SubagentHandback`** stops just before it hands back (the gate,
  `:AgentMapPause {n|id} stop`, or `x` when the hand-back is its next tool call), not after: its
  report is readable from the map (`Enter` on the box). **Pass** lets the report go. **Fix** lets
  it go too and relays your text through the main agent; the agent starts again under the same id
  after reporting (a hold cannot hand the text over in time: Claude Code would discard it after the
  hand-back). Without the main agent's terminal here (or for a grandchild), Fix says so: the text is
  only placed and cannot reach the agent at its end. With `steer.handback = "deny"`, Fix hands the
  text over on the spot as a tool result instead (it may be ignored).
- **Esc in Claude Code** interrupts only the main agent's turn; sub-agents (and a hook holding
  one) keep going. A pause on the main agent stays placed: it stops again at its next tool call
  (within the same 10 minutes).
- **Closing Neovim** changes nothing by default: paused agents resume by themselves at their
  deadline, and you can reopen the map to resume them earlier. With `pause.release_on_exit = true`
  closing Neovim resumes every pause of the run on screen. When Claude Code itself exits, the
  waiting hook is ended and the pause is recorded as ended; the session-end record also removes
  that run's pause files (and the flag when no pause is left anywhere), so a pause that never
  stopped its agent does not outlive the session.
- **Hooks.** Pausing needs the hooks registered by 0.1.2: run `:AgentMapInstallHooks` after
  upgrading. With the old registration `x` and `X` say so and do nothing, and so does `s` on a
  sub-agent; recording and the terminal routes keep working.
- **Cost.** With nothing paused, a tool call costs the same 1–2 ms shell check as before. While
  any pause file exists (always, while a gate is on), each tool call starts the recorder
  (about 15–20 ms). When the last pause resumes by itself, the hook removes the flag too, so a
  closed Neovim does not leave every session slower. A waiting hook checks one file every 100 ms
  (under 1% of a CPU).
- **Files.** `<root>/projects/<project>/runs/<session>/pause/<agent>.json` is the pause (mode 0600,
  no text), `<agent>.hit.json` is written by the hook when the agent stopped (time, deadline, tool
  name), `GATE` marks a run whose gate is on, and `<root>/pause.pending` is the flag the shell check
  looks at. Like the steering files, any process running as your user can write them.

## Controls: what stopped an agent, and why

A box that runs slowly can be thinking, or it can be hitting the same wall again and again. The
bottom edge of each agent box tells you which:

```
┌──────────────────────────┐
│ fix tests              [3]│
│ sonnet · general-purpose  │
│ task: make the tests pass │
│ [RUNNING] 41.0%  2:13     │
└ ✓12 ✗3 ?1 ───────────────┘
```

| Mark | Meaning |
|---|---|
| `✓` (green) | passed: a check let the action through |
| `✗` (red) | bounced: a check or a permission (a rule, auto mode, your "No" in the dialog) stopped the action, or a check did not let the agent finish yet |
| `?` (yellow) | no verdict: the check failed, timed out or asked you. **When a check fails or times out, Claude Code goes on without it** |
| `…` | a wrapped check is still running (1 s or more) |

The marks count only what a check hook or a permission decided on its own. Your own gates, pauses
and instructions are not counted, so a red `✗` always means a check or a permission stopped
something. They are listed when you press `c`, in a group of their own with the pause and steering
marks (never `✓` `✗` `?`, never red or green). A box that has only those keeps a plain edge.

The marks differ in shape, so color is not needed to read them. The box keeps its size and place.
Nothing is drawn when a box has no controls, and the run's total is shown in the header. While a run
has a mark, the legend under the header adds `controls: ✓ passed  ✗ bounced  ? no verdict`, set
apart from the key list (`│ ? keys`) so the two `?` are not confused.
`controls.marks` changes the characters (for fonts without them).

**Where the controls come from**

1. **Your check hooks, wrapped.** A hook you put in front of the wrapper `bin/agentmap-wrap` is
   counted on every run: passes, bounces, failures, timeouts and its time.
2. **Permissions.** Auto mode's classifier, your "No" in the permission dialog, a
   `permissions.deny` rule. They are read from Claude Code's transcript (`toolDenialKind`), and auto
   mode denials also from the `PermissionDenied` hook as they happen.
3. **Your own actions, listed apart.** The gate, pauses and steering instructions (`gate`, `pause`,
   `steer`) are taken from AgentMap's existing records. They are listed with the controls but never
   counted on the box edge, in the header, in notices or in the export's counts.

Hooks you have not wrapped still show up when they block, fail or time out (read from the
transcript). How often they passed and how long they took is not known, and the views say so.

**Reading them.** `c` on a box lists its controls: one line per check with `✓` `✗` `?` and the
average time, then the events, newest first, then your own gates, pauses and instructions (what you
did and, for an instruction, its text). `f` cycles the filter, `Enter` opens one control:
when, which agent, which check, what it looked at (`Bash  rm -rf ./build/cache`), the verdict and
how the hook gave it, the reason, and what happened next ("Claude Code did not run the tool. The
agent received the reason as the tool's error."). `C` shows the whole run: where agents were
bounced, each check's counts, how many gates, pauses and instructions you used per agent, and the
hooks in your Claude Code settings, wrapped or not. The detail view has a `■ Controls` section and
exports have a `## Controls` section; in both, your own actions come after the checks, apart from them.

When a box is bounced, you get a notice (`controls.notify`): at most one every 5 seconds, and
bounces in between are added to the next one as `(+n more)`. Bounces already recorded when you
open the map are not announced, and your own gates, pauses and instructions never are. `"all"` also
announces `?`; `false` turns notices off.

**Wrapping a check hook.** AgentMap never edits your hooks. Run, for example,

```vim
:AgentMapWrap protect-folders python3 ~/.claude/hooks/protect-folders.py
```

It prints the wrapped command and the hook entry, and puts the command in the `+` register. In
`settings.json`, replace the hook's `"command"` with it; keep `matcher`, `timeout` and `async` as
they are. The first word is the check's name unless it is a program on your `PATH`; without a name,
the file name of the command is used. Before:

```json
{
  "type": "command",
  "command": "python3 ~/.claude/hooks/protect-folders.py",
  "timeout": 10
}
```

After (your paths differ):

```json
{
  "type": "command",
  "command": "H='python3 ~/.claude/hooks/protect-folders.py'; W=/home/you/.local/share/nvim/lazy/agentmap.nvim/bin/agentmap-wrap; if [ -r \"$W\" ] && command -v python3 >/dev/null 2>&1; then exec python3 \"$W\" --root /home/you/.local/share/nvim/agentflow --name protect-folders -- \"$H\"; else exec sh -c \"$H\"; fi",
  "timeout": 10
}
```

- **The wrapper decides nothing.** It gives the hook the same input, returns its output and exit
  code byte for byte, and only then writes the record. If writing the record fails, the result is
  the same. If the plugin or Python is gone, the command runs your hook directly, so the check
  does not disappear.
- **Cost.** A few tens of milliseconds per call, mostly Python's start-up (in our measurements
  the wrapped hook took about 20 to 25 ms longer than the same hook run directly).
- **Exit code 2.** A hook that answers with exit code 2 works the same, but the text the model
  receives names the registered command in brackets, which is now the whole wrapped command. Hooks
  that answer with JSON (`permissionDecision: "deny"`) are not affected; the examples do that.
- **Script path.** If the command runs a script that is not there
  (`python3 ~/.claude/hooks/missing.py`), the hook fails on every call, wrapped or not. python3
  exits with 2 then, which Claude Code reads as a block, so every matching tool is stopped.
  `:checkhealth agentmap` warns when it can tell that the file is missing.
- **One hole.** If Python runs but the wrapper file itself is broken, Claude Code treats it as a
  failed hook and goes on without the check. `:checkhealth agentmap` runs the wrapper once to
  catch this, and lists your wrapped and unwrapped hooks.
- `:AgentMapInstallHooks` never touches wrapped hooks. It only manages AgentMap's own recorder.

**Examples** (not registered; copy and register them yourself):
[`examples/hooks/protect-folders.py`](examples/hooks/protect-folders.py) stops a Bash command that
deletes a protected folder or something inside it. It is an example to start from, not a complete
guard: it reads only the command text, so a command kept in a variable, `sh -c '…'`, deletions
inside other scripts or programs, `find -exec rm`, deleting the parent folder (`rm -rf ~`) and
overwrites with Write are not caught. [`examples/hooks/finish-needs-report.py`](examples/hooks/finish-needs-report.py) sends a
sub-agent back once when it tries to finish without a `## Report` section. Both say in their
reason which check spoke, what it looked at, which rule matched, what happened and what to do next.
[docs/controls.md](docs/controls.md) has the details: the wrapper's promises, how each answer is
read, the record format and the limits.

**Limits.** Transcripts are read up to 20 MB per agent; later denials appear only for auto mode
(from the hook). When Claude Code has deleted a transcript, its denials cannot be read. When you
open an old run, the transcripts of finished agents are read one agent every 0.2 s, and the views
say how many are left.

## Review and verdict providers

Press `a` on an agent (or use `:AgentMapReview`) to record `PASS`, `RETRY` or `ESCALATE` with a
reason. The verdict is always yours. Every review is written to the run's records and to
`<root>/review_log.jsonl`, together with the version of the rubric you used.
The bundled [rubric/RUBRIC.md](rubric/RUBRIC.md) has five questions; point `review.rubric` at your own.

A verdict provider can *propose* a verdict before you choose:

```lua
require("agentmap.review").register("my-judge", {
  -- optional: say whether this provider can run on this machine
  available = function() return vim.fn.executable("my-judge") == 1, "my-judge not found" end,
  -- ctx = { agent, agent_id, state, run, rubric }; call cb({ verdict = "PASS", reason = "..." }) or cb(nil)
  evaluate = function(ctx, cb) cb({ verdict = "PASS", reason = "tests pass" }) end,
})
```

With `review.provider = "auto"` the first available registered provider is used, otherwise you
choose by hand. You still make the final choice; the proposal is logged next to it.

## Export

`:AgentMapExport` (or `e` in the map) writes the prompt shown in the map: an overview, the map as a
Mermaid diagram and as a text tree, every agent with its brief and report, the human checks,
the reviews, the changed files and the tool calls.
The Mermaid diagram flows top to bottom (`flowchart TD`) by default and left to right
(`flowchart LR`) when `direction` is `"right"` or `"auto"`; `V` on the map does not change it.
Files go to `<root>/projects/<project>/runs/<session>/exports/` unless you give a path.

- **Markdown**: always available.
- **HTML**: a single file with inline CSS (light and dark), converted by a small converter bundled
  in Lua. Set `export.html_command` to use another converter (for example pandoc).
- **PDF**: set `export.pdf_command` to a program that prints HTML to PDF. Examples:

```lua
-- Linux
export = { pdf_command = { "google-chrome", "--headless=new", "--disable-gpu",
  "--no-pdf-header-footer", "--print-to-pdf=%{out}", "%{html}" } }
-- macOS
export = { pdf_command = { "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  "--headless=new", "--no-pdf-header-footer", "--print-to-pdf=%{out}", "%{html}" } }
-- Windows (Edge)
export = { pdf_command = { "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
  "--headless=new", "--no-pdf-header-footer", "--print-to-pdf=%{out}", "%{html}" } }
-- WSL, using Chrome on Windows (paths are converted to Windows form automatically)
export = { pdf_command = { "/mnt/c/Program Files/Google/Chrome/Application/chrome.exe",
  "--headless=new", "--disable-gpu", "--no-pdf-header-footer", "--print-to-pdf=%{out}", "%{html}" } }
```

## Privacy: what is stored

Records stay on your disk, in `<root>` (default `stdpath("data")/agentflow`). Nothing is sent anywhere.

Stored, per event:

- session id, prompt id, agent id and type, working folder, event name, time
- the first 200 characters of your prompt and of each Agent prompt, and the three
  convention lines (`[Goal]` `[Why delegate]` `[Done when]`, up to 300 characters each)
- agent description, type and model
- tool name and its target: the file path for Write / Edit, the first line of a Bash command (up to 120 characters)
- AskUserQuestion questions, options and answers (clipped)
- the child's final report (up to 2000 characters) and the first 200 characters of the last message
- the report a sub-agent is about to hand back (`PreToolUse` `SubagentHandback`, up to 2000
  characters, redacted like the final report) and the run's permission mode
- step lists: TaskCreate subjects and `## Steps` items (up to 60 characters each) and their
  status changes; TaskCreate descriptions are not stored
- **steering instructions as you wrote them** (not redacted; up to 4000 characters), in
  `events.jsonl` and `steer/*.delivered.json`; for a relay also the whole line typed into the
  main agent's terminal (`events.jsonl`), and the first 120 characters of each `SendMessage` the
  agents send (`hooks.jsonl`)
- `progress_log.jsonl` (estimates and actual durations, no text) and `stats.json` (median durations)
- pauses: when they were placed, where the agent stopped and when it resumed (`events.jsonl`,
  `hooks.jsonl`). Pause files hold no text; `pause/<agent>.hit.json` holds the tool name and its
  `tool_use_id` while the agent waits
- controls: the check's name, the last 120 characters of its real command, the verdict, the reason
  (300 characters), the tool name, what it looked at (120 characters, as above) and the time it
  took. A pass is 8 bytes in `controls/*.cnt`; a line is written only for the rest, the first pass
  and a pass of 1 second or more, at most 200 per agent, check and prompt
- what you wrote in a permission dialog when you said No (300 characters)

Not stored:

- full prompts, tool output, file contents, Read / Grep / web tool calls
- a check hook's full input or full output
- anything that looks like a secret: `api_key=…`, `token: …`, `password=…`, `Bearer …`,
  `sk-…`, `ghp_…`, `github_pat_…`, `AKIA…`, `xox…-`, `AIza…` are replaced with `***` before writing

Redaction is pattern-based and best-effort: it masks `key=value` pairs, `--password`/`--token` style
options, `user:pass@` in URLs, `-u user:pass`, `mysql -pVALUE` and well-known key shapes, but cannot
catch secrets passed as positional arguments, read from files or stdin, or encoded (e.g. base64).
Avoid putting secrets on the command line.

Everything above that holds text goes through the same secret filter. The detail and transcript
views, and the controls reader, read Claude Code's own transcript files (in `claude_config_dir`);
they are not copied. Exports are written only when you ask.

### Removing old records

`:AgentMapPrune 30` removes runs older than 30 days (by their newest record). It shows how many
runs and how many MB first and always asks, also with `!`. Kept in any case:

- the newest `retention.keep_runs` (20) runs of each project
- the run shown in the map
- a run with a pause file left
- a run that has not ended and was written to in the last 24 hours

Only `<root>/projects/<project>/runs/<session>` folders are removed, and only those with an
AgentMap record in them (`hooks.jsonl` or `events.jsonl`); any other folder there is skipped. To do it automatically, set
`retention = { days = 30 }`: once a day, when the map opens, older runs are removed with one notice
(only when something was removed). Without `retention.days` (the default) nothing is removed
automatically. You can still delete folders under `<root>/projects/` by hand.

## Containers, WSL and Windows

- **Claude Code in a container** (devcontainer, Docker, a sandbox) and Neovim on the host:
  see [docs/containers.md](docs/containers.md). You need one folder both can see.
- **WSL**: works as on Linux when Neovim and Claude Code both run inside WSL.
- **Windows-native Neovim**: **experimental** in v0.1.0. Hook commands are written for bash
  (Claude Code runs hooks through Git Bash on Windows). Please report what does not work.

## Compatibility

Claude Code's hook input carries no version number, so compatibility is checked by recording
real hook payloads (see `tests/fixtures/`).

| Claude Code | Checked | Notes |
|---|---|---|
| 2.1.283 – 2.1.286 | 2026-10-01 | The real hook payloads in `tests/fixtures/` were captured from 2.1.283 |
| 2.1.288 | 2026-10-04 | TaskCreate / TaskUpdate / TaskList payloads; steering (deny wording, `stop_hook_active`, typing into a running `claude`) |
| 2.1.289 | 2026-10-04 | Full run through Neovim: progress, light, steering, parent notice, HUMAN CHECK, export. A long line typed into `claude` needs Enter sent separately (`steer.submit_delay_ms`, now 300) |
| 2.1.291 | 2026-10-06 | Stop / SubagentStop `decision: block` feedback followed (sub-agents 17/17, main agent 9/9); text in a `PreToolUse` deny ignored by Sonnet; the Agent tool runs in the background by default; relay with `SendMessage` (queued to the sub-agent's next tool round); a message to a finished sub-agent starts it again; hidden helper agents send a `SubagentStop` without a start in interactive mode (ignored) |
| 2.1.294 | 2026-10-08 | Auto mode: sub-agents report through `SubagentHandback` (`toolEndsTurn`); `Stop` / `SubagentStop` / `PostToolUse` blocks after it are discarded (`[end-turn] Stop hook block discarded`); a deny just before the hand-back followed by Sonnet 2/2, Haiku 0/2; relay followed by Haiku 2/2 + Sonnet 1/1 (running) and Haiku 3/3 + Sonnet 1/1 (finished: it starts again); the hook can hold at `PreToolUse:SubagentHandback`; payloads carry `permission_mode`; the parent gets `<agent-message>[Subagent hand-back]`; auto mode is the default permission mode even with `--setting-sources project`; a Haiku 5.5 main model stays in auto mode (its sub-agents hand back), while Haiku 4.5 on 2.1.292 turned it off; `--permission-mode default` gives sub-agents that report with plain text (their end is held as before); `-p` with a Sonnet main model is auto |
| 2.1.332 | 2026-11-28 | Controls: a `PreToolUse` hook that blocks (exit 2, or JSON `deny` / `block`) gets no later hook event, so only the hook knows; exit 1 and timeouts let the tool run with no sign to the model; the wrapper is invisible to Claude Code except for the bracketed command in an exit-2 message; check hooks run before permission rules; `toolDenialKind` in the transcript tells `user-rejected`, `automode-blocked`, `permission-rule` and the rest apart, and hook blocks are `permission-rule` with a `PreToolUse:<tool> hook error:` text. The `PermissionDenied` payload is taken from the binary; no real one has been seen yet |
| 2.1.289 | 2026-10-05 | Pausing: a hook without `timeout` is stopped after 600 s; an explicit `timeout` is kept (630 s and 7200 s tested). Past the timeout Claude Code ends the hook (SIGTERM) and runs the tool, showing nothing. Esc does not stop background sub-agents; `/exit` with background work asks (stop tasks / move to background / stay). A hook that waits on the main agent's tool shows `running PreToolUse hooks…` in the spinner; on a sub-agent nothing is shown |

Hooks used: `SessionStart`, `UserPromptSubmit`, `PreToolUse` (Agent, AskUserQuestion,
SubagentHandback; every tool for pausing, synchronous; and SubagentHandback, synchronous, to hold a
hand-back sub-agent just before it reports), `PostToolUse` (Agent, AskUserQuestion, Write, Edit, MultiEdit,
NotebookEdit, Bash, EnterWorktree, ExitWorktree, TaskCreate, TaskUpdate, TaskList, SendMessage),
`PostToolUseFailure` (Agent, AskUserQuestion), `SubagentStart`, `SubagentStop`, `Stop`,
`SessionEnd`, and `PermissionDenied` (optional, asynchronous; it records and answers nothing). Unknown events are ignored, so new hook types do not break it.
`PermissionRequest` is not used, so agentmap.nvim never approves anything. It holds an agent's end
once only to deliver a steering instruction you wrote (`steer.enabled = false` removes that), denies
a tool call only with `steer.mode = "deny"`, and holds a tool call or an agent's end only while you
pause it (`pause.enabled = false` removes that).

Notes for 2.1.288: sub-agents cannot use TaskCreate, so they use the `## Steps` convention.
A denied tool call reaches the model as `PreToolUse:<Tool> hook error: <reason>`. The main agent
may not follow instructions delivered through hooks, depending on the model (with 2.1.291 the
main agent followed text delivered at the end of its turn 9 times out of 9).

The record format is versioned (`_v`). Records written by older versions stay readable.

## Status and roadmap

v0.1.0 is the first public release of a tool I built for my own work; v0.1.1 adds progress,
the light and steering; v0.1.2 adds pausing and the gate, and delivers steering when an agent tries
to finish (or right away through the main agent) because current models may ignore text handed
over as a tool error; for sub-agents that report through `SubagentHandback` (Claude Code's auto
mode), whose end cannot be held, it goes through the main agent. v0.2.0 shows what stopped an agent
and why (controls), removes old records on request, and lets you change the colors. I answer issues a few times a week, without promises.

Planned:

- **Codex** support (the provider layer is ready; only Claude Code is implemented)
- **Custom markers** for the writing convention (`brief.markers`, reserved now)
- Counts of controls across runs (which check bounced how often this month)
- Windows-native Neovim: leave experimental after fixes
- Per-step typical times improve as records accumulate (v0.1.1 starts recording them)

Bug reports are most useful with `:checkhealth agentmap` output and a few lines of `hooks.jsonl`
(check them for anything private first). See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
