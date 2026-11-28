# 制御：包み・判定・記録

Claude Code の検査 hook を自分で書いていて、それが何をしたかを AgentMap に出したい人向けの説明です。
全体の説明は README.ja.md の「制御：何に・なぜ止められたか」にあります。
[English](controls.md)

## 包みの約束

`bin/agentmap-wrap` は、あなたの hook の前に置く小さな Python のスクリプトです（3.7 以上、標準ライブラリだけ）。自分では何も決めません：

1. あなたの hook には、Claude Code が送ったのと同じバイト列を渡します。JSON でなくても渡します。
2. あなたの hook の stdout と stderr を、そのまま返します。記録より先に書き出します。
   結果は hook が終わった時点で取ります。直に登録した hook を Claude Code が扱うときと同じです。hook が裏にプロセスを残し、それが出力の口を持ったままでも、
   包みは 0.2 秒だけ読み続けてから、hook が書いた分を返します。裏のプロセスがその後に書いたものは渡さず、プロセスは止めずに残します。
3. 終了コードはあなたの hook のものです。hook が信号 N で終わったときは 128 + N です。
4. Claude Code が包みを止めたとき（`timeout`）は、同じ信号を hook と、hook が同じプロセスグループで起こしたもの全部（パイプの両側など）に回し、
   `aborted` と記録します。hook が 2 秒たっても終わらなければ SIGKILL を送ります。hook が終わった後、グループにまだ残っているものにはすぐ SIGKILL を送るので、
   SIGTERM を無視するプロセスが、止められた検査の後に残ることはありません。グループから抜けた裏のプロセス（`setsid …`）は止めません。
   それが hook の出力の口を持ったままでも、包みは hook が終わってから 0.5 秒で読むのをやめて終わります。
5. 記録は最後に行い、その中の失敗は外に出しません（書ければ `<保存先>/collector.log` に書きます）。記録に失敗しても結果は変わりません。
6. hook を起動できないときは stderr にそう書き、シェルと同じ終了コードで終わります。127（見つからない）か 126（実行できない）です。
7. 思わぬ失敗のときも、hook の結果を返します。hook がもう動いていれば終わるのを待ちます。まだ起動していなければ一度だけ hook を直に動かし、それも駄目なら 1 で終わります。hook が 0 や 2 で終わっていないのに 0 や 2 を返すことはありません。
8. ほかのものを待たず、ロックを取らず、ネットワークを使わず、自分の時間切れも足しません。
9. stdout・stderr に自分の文を足しません（6・7 と、`--` が無いときの文だけは例外）。
10. 環境変数と作業フォルダは、そのまま hook に渡ります。`LANG` が無いか `C` のとき、Python は起動時に自分の環境へ `LC_CTYPE=C.UTF-8` を足します（PEP 538）。
    Linux では、包みが hook を起動する前にこれを取り除きます。`/proc` の無いシステム（macOS）だけは例外で、Python が足した `LC_CTYPE` が hook に見えます。

## 登録の形

`:AgentMapWrap [名前] {command}` は、hook の `"command"` と置き換える command を出します：

```sh
H='<あなたの command>'; W='<プラグイン>/bin/agentmap-wrap'; if [ -r "$W" ] && command -v python3 >/dev/null 2>&1; then exec python3 "$W" --root '<保存先>' --name '<名前>' -- "$H"; else exec sh -c "$H"; fi
```

あなたの command は `H` に 1 回だけ書きます。包みのファイルか Python が無いとき（プラグインや Python を消したとき）は、`else` の側が `sh -c` で hook を直に動かすので、
検査が黙って消えることはありません。Claude Code は hook の command を `/bin/sh -c` で動かすので、bash だけの書き方は使っていません。
`matcher`・`timeout`・`async` は今のままにしてください。

スクリプトの場所を確かめてください。command が無いスクリプトを動かすと（`python3 ~/.claude/hooks/missing.py`）、包みの有無に関係なく、hook は毎回失敗します。
このとき python3 は終了コード 2 で終わり、Claude Code は終了コード 2 を「止める」と読むので、当てはまる道具が全部止まります。
`:checkhealth agentmap` は、ファイルが無いと分かる場合（絶対パスと、`~`・`$HOME`・`$CLAUDE_PROJECT_DIR` で始まる場所）に警告を出します。

`--name` は画面に出る検査の名前です（`[A-Za-z0-9._-]` の 40 字まで）。同じ名前の hook が 2 つあると、数は合算されます。
`--root` は AgentMap の記録の置き場で、今の設定と違えば `:checkhealth agentmap` が知らせます。

`:AgentMapInstallHooks` が触るのは AgentMap 自身の記録係（`agentmap-collect`）だけです。包んだ hook を変えたり消したりはしません。

## 答えの読み方

包みが記録するのは、あなたの hook が答えた内容です。道具が最後に動くかどうかは Claude Code が決めます。
あなたの hook が通した呼び出しを、別の hook や権限の決まりが止めることもあります。表の上から順に当てはめます：

| hook の答え | 判定 | 印 |
|---|---|---|
| 信号で止められた（時間切れ） | `aborted` | `?` |
| 起動できなかった | `error` | `?` |
| 終了コード 2 | `block`（理由は stderr） | `✗` |
| 0 でも 2 でもない終了コード | `error`（理由は stderr） | `?` |
| 終了コード 0、JSON の `continue: false` | `block`（理由は `stopReason`） | `✗` |
| 終了コード 0、`hookSpecificOutput.permissionDecision: "deny"` | `block`（理由は `permissionDecisionReason`） | `✗` |
| 終了コード 0、`permissionDecision: "ask"` | `ask` | `?` |
| 終了コード 0、`decision: "block"` | `block`（理由は `reason`） | `✗` |
| 終了コード 0、`hookSpecificOutput.decision.behavior: "deny"`（PermissionRequest） | `block`（理由は `decision.message`） | `✗` |
| 終了コード 0、`decision.behavior: "allow"`（PermissionRequest） | `pass` | `✓` |
| 終了コード 0、`permissionDecision: "allow"` か `decision: "approve"` | `pass` | `✓` |
| 終了コード 0、`permissionDecision` がそれ以外の語 | `unknown` | `?` |
| 終了コード 0、それ以外の JSON、または JSON でない | `pass` | `✓` |

`additionalContext` と `systemMessage` は注として残します（200 字）。`updatedInput` を返したときは、そのことだけを残します（新しい入力の中身は残しません）。

## その結果どうなったか（「結果」の行）

| 制御 | 出る文 |
|---|---|
| `PreToolUse` の hook が止めた、または権限で拒否された | Claude Code は道具を動かしませんでした。理由は道具のエラーとしてエージェントに届きました。 |
| hook が通した | この hook は通しました。 |
| hook が失敗した（`error`） | hook が失敗しました。Claude Code はこの検査なしで先へ進みました。 |
| hook が時間切れ（`aborted`） | hook が時間内に答えませんでした。Claude Code はこの検査なしで先へ進みました。 |
| `Stop`・`SubagentStop` の hook が止めた | エージェントは終われませんでした。理由を受け取って続きをしました。 |
| `PostToolUse` の hook が止めた | 道具は既に動いていました。理由がエージェントに届きました。 |
| `UserPromptSubmit` の hook が止めた | 入力はモデルに送られませんでした。 |
| hook が `ask` と答えた | Claude Code が本人に確認を出しました。結果は次の権限の行に出ます。 |
| 権限の `cancelled` | 呼び出しは取り消されました。 |
| あなたの関門・一時停止：待っている／通した | 本人を待っています。／先へ進みました。 |
| あなたの修正指示（関門の「直す」を含む）を終わり際に渡した | エージェントはまだ終われませんでした。終わり際に指示を受け取り、続きをしました。 |
| あなたの修正指示を道具の直前に渡した（`steer.mode = "deny"` / `"context"`） | 指示は、道具を使う直前にエージェントへ届きました。 |
| あなたの修正指示を親経由で渡した | 指示はメインのエージェントに渡しました。そこからこのエージェントへ伝える形です。 |
| あなたの修正指示を端末に打ち込んだ | 指示はエージェントの端末に打ち込みました。 |
| あなたの修正指示、届け方が記録に無い | 指示はエージェントに届きました。 |
| あなたの修正指示に従わなかった | 指示は渡りましたが、エージェントは従わずに終わりました。 |

あなた自身の関門・一時停止・修正指示は一覧に並びますが、`✓` `✗` `?` には数えません。箱の縁・見出し・知らせ・書き出しの件数のどこにも入りません。
一覧では一時停止と修正指示の印をつけた別の組になるので、赤い `✗` が出たら、検査か権限が止めたものです。

これらの文は、Claude Code 2.1.332 を実際に動かして確かめた挙動から決めています。モデルの発言からは決めていません。

## 終了コード 2 と JSON

どちらも道具を止めます。終了コード 2 のとき、モデルには `PreToolUse:Bash hook error: [<登録した command>]: <stderr>` が届き、
包んだあとは登録した command が包みの 1 行全体になります。JSON で答えた場合（理由つきの `permissionDecision: "deny"`）は、
包みの有無に関係なく `PreToolUse:Bash hook error: <理由>` が届きます。JSON で答える方をおすすめします。

## 記録

run ごとに `<保存先>/projects/<プロジェクト>/runs/<セッション>/` に置きます：

- `controls/<エージェント>~<名前>~<指示>.cnt`：包んだ hook が 1 回動くたびに 8 バイト。先頭の 1 字（`p` 通過、`b` 跳ね返し、`a` 確認、`e` 失敗、`t` 時間切れ、`u` 不明。
  行も書いた回は大文字）と、かかった時間（ms、6 桁の 0 埋め）です。例 `p000003`。数はこのファイルから数えます。道具 3000 回で検査 1 つなら 24 KB です。
- `hooks.jsonl`：`control` を持つ 1 行。書くのは、通過でないとき・最初の 1 回・hook が注を残したとき・1 秒以上かかったときだけです。
  1 秒たってもまだ動いている hook は、図に `…` を出すための `started` の行も書きます。通過は回数と時間だけを残し、行も書くのは最初の 1 回と 1 秒以上かかった回だけです。エージェント・検査・指示の組ごとに 200 行まで。中身は、名前・判定・答え方・理由（300 字）・終了コード・時間・
  hook が見たもの（120 字）・あなたの command の後ろ 120 字です。文字列は全部、記録係と同じ伏せ字を通します。伏せ字は形で見分けるので取りこぼしがあり得ます（README の「何を保存し、何を保存しないか」）。秘密はコマンドの引数に書かないでください。
- `hooks.jsonl` には、auto モードの拒否 1 件ごとに `PermissionDenied` の hook からも 1 行入ります。
- `events.jsonl`：会話の記録から読んだ拒否と、包んでいない hook の結果（`control_seen`。run ごとに 500 件まで）。

hook が受け取った入力の全体（道具の入力の全部）と、hook の出力の全体は残しません。

## 理由の書き方

理由は、跳ね返されたエージェントが読む文で、あなたが図で読む文でもあります。1〜3 文で、次の 5 つを書くと役に立ちます：

1. どの検査が言っているか（名前で始める）
2. 何を見たか（コマンドや、最後の発言の何字か）
3. どの決まりに当たったか（一覧の何番目か、何が無かったか）
4. 何が起きたか（「何も消していない」「まだ終わっていない」）
5. 次にどうすればよいか

出所と事実だけを書きます。モデルを言いくるめる文や脅す文は書きません。`protect-folders.py` の例：

```
protect-folders: `rm -rf secrets/old` would delete inside the protected folder `secrets`
(PROTECTED[2] in /home/you/.claude/hooks/protect-folders.py). Nothing was deleted. If this
deletion is really needed, ask the user to run it themselves.
```

理由を書かない hook は「（理由が書かれていません）」と出ます。

## 包んでいない hook

AgentMap は `settings.json`（あなたのものとプロジェクトのもの）を読んで一覧に出し、止めた・落ちた・時間切れになったことを Claude Code の会話の記録から読みます。
何回通したか、どれだけ時間がかかったかは分かりません。黙って通した回について、Claude Code は何も書かないからです。画面にもそう書きます。

## 限界

- Python は動くのに包みのファイル自体が壊れていると、Claude Code は hook の失敗として扱い、検査なしで進みます。
  シェルからは、あなたの hook の中の失敗と見分けがつきません。`:checkhealth agentmap` は決まった入力で包みを 1 回動かして、これを見つけます。
- 記録は、同じ OS ユーザーで動くプロセスなら誰でも書けます（エージェントの Bash も）。記録を偽ると印は変わりますが、検査そのものは変わりません。
  検査は Claude Code が動かすあなたの本物の hook だからです。
- 会話の記録は 1 つのエージェントにつき 20 MB まで読みます。Claude Code が消した会話の記録は読めません。
- `protect-folders.py` は書き始めのための見本で、守りの全部ではありません。読むのはコマンドの文字だけです。行ごとに見て、`( )`・`{ }`・`!`・`sudo`・`env`・`nice`・`xargs`
  などの後ろも見ますが、変数に入れたコマンド（`c=rm; $c -rf .git`）、`sh -c '…'` や `eval`、別のスクリプトやプログラム（Python、make）の中の削除、`find -exec rm`、
  移動や `>` での上書き、親のフォルダごと消す操作（`rm -rf ~`）、Write での上書きは止まりません。確実に守りたいときは、ファイルの権限やサンドボックスを使ってください。
