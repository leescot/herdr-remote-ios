# Herdr iOS Remote — 設計文件

- 日期：2026-08-23
- 狀態：**歷史文件。** 這是實作前寫的設計規格，保留下來是因為它記錄了
  當初做每個取捨的理由與實測數據。**部分內容已經被後續實作推翻**，
  以 [`DECISIONS.md`](DECISIONS.md) 與 README 為準。
  已知過期處：文中提到「設定頁可改連線目標」這件事沒有實作 —— **連線目標
  仍然是建置期由 `Config/Local.xcconfig` 決定**。app 裡確實有設定頁（R66），
  但它只能換 SSH 金鑰、忘掉 host key、看唯讀的連線資訊，改不了主機；「只給自己用」的定位在公開之後不再準確；
  Apple 開發者帳號實際上免費版即可。

## 1. 目的

打造一個**單人自用**的 iOS app，用來在手機上操作跑在 Mac 上的 Herdr
工作階段：查看各 workspace 的 AI coding agent 狀態、切換到某個 agent、讀它的
畫面、回覆它的提問、往回捲看之前的對話。

不是通用 SSH 終端 app。凡是「用終端跑指令」的需求都不在範圍內。

## 2. 需求

| # | 需求 | 來源 |
|---|---|---|
| R1 | 渲染 agent 的 TUI 畫面（Claude Code / codex / grok 的全螢幕介面） | 使用者用方向鍵選指令 |
| R2 | 送出方向鍵 / Esc / Enter / Ctrl / Tab | 使用者目前在 Moshi 的主要操作 |
| R3 | 打中文 prompt 送給 agent | 使用者日常用法 |
| R4 | 切換不同 workspace（工作目錄）與 agent | 使用者明確要求 |
| R5 | 上下滑看之前的對話記錄（scrollback） | 使用者明確要求 |

### 成功標準

人在外面，拿出手機能在 10 秒內看到「哪個 agent 卡住在等我」，點進去看清楚它問什麼，
用方向鍵選答案或打一段中文回覆，然後關掉 app。Mac 上的畫面在離開後回到原狀。

## 3. 環境事實（已實測）

| 項目 | 事實 |
|---|---|
| Herdr 遠端介面 | **沒有** HTTP / WebSocket。唯一 API 是 unix socket `~/.config/herdr/herdr.sock`，JSON-RPC protocol 19 |
| CLI 本質 | `herdr agent/pane/workspace/...` 都是該 socket 的 wrapper |
| 網路 | Tailscale 已通。Mac = `herdr-host.example.ts.net`；iPhone 已在同一 tailnet |
| MagicDNS | 可用，實測短名與完整 FQDN 都能解析，且金鑰認證可通 |

### 3.2 為什麼用 MagicDNS 名稱而非硬寫 IP

**連線目標在建置時由 `Config/Local.xcconfig` 決定**（原設計寫的「設定頁」
從未實作）。

Tailscale 分兩件事，本專案只用到第一件：

| | 是什麼 | 需要什麼 | 本專案 |
|---|---|---|---|
| 網路層 | 連 `100.x` 位址即通，不論所在網路 | iPhone 裝 Tailscale app，**兩端都不需 CLI** | ✅ 使用中 |
| Tailscale SSH | tailscaled 自己終結 SSH，以 tailnet 身分取代金鑰 | Mac 需執行**非沙盒**的 tailscaled | ❌ 不可用 |

實測 `tailscale set --ssh` 回應：`The Tailscale SSH server does not run in sandboxed
Tailscale GUI builds.` 使用者裝的是 Mac App Store 版（沙盒 GUI），`RunSSH` 維持 `false`。
Homebrew 版的 `tailscaled` 雖已安裝但未執行，切換會動到整個 Tailscale 設定並可能中斷
tailnet，使用者選擇不動。

**未來若改用非沙盒 tailscaled**，可移除金鑰認證改用 tailnet 身分 ——
屆時 `PublicKeyAuthDelegate` 改為提供 `none` 認證方法即可，`KeychainStore` 與
Face ID 閘門可整組移除。這是明確的擴充路徑，不是死路。

MagicDNS 名稱的另一個好處：節點若重新加入 tailnet 導致 IP 變動，名稱不受影響。
代價是需要 iPhone 上啟用 Tailscale 的 DNS —— 若關閉，名稱解析不到，
此時把 `Config/Local.xcconfig` 的 `HERDR_HOST` 改成 IP 重新建置即可。
| Tailscale SSH | 未啟用（`RunSSH: false`）→ app 需自帶 SSH 金鑰 |
| sshd | 已啟用，`<host>:22` 可達，支援 publickey |
| 開發者帳號 | 免費 Apple ID 即可（憑證 7 天效期）；付費會員只是免去每週重簽 |

**結論**：iOS 無法直接呼叫 Herdr API，必須 SSH 進 Mac 執行 `herdr` CLI。

### 3.1 PATH 陷阱

`ssh host 'herdr ...'` 走的是**非 login shell**，PATH 只有 `/bin:/usr/bin:/usr/sbin:/sbin`。
`herdr` 安裝在 `~/.local/bin/`，且機器上沒有 `~/.zshenv`，因此會 `command not found`。

**一律使用絕對路徑 `/opt/homebrew/bin/herdr`**，路徑存在設定中可修改。

## 4. 架構

```
┌─ iOS App ──────────────────────────────┐      ┌─ herdr-host ─────────────┐
│                                        │      │                           │
│  SessionListView    ◄── SnapshotPoller │──┐   │  herdr api snapshot       │
│  （SwiftUI List）        每 3s          │  ├──►│    → JSON 15KB / 7ms      │
│                                        │  │   │                           │
│  TerminalScreen                        │  │   │  herdr terminal session   │
│   ├ TerminalHost    ◄── FrameDecoder   │  └──►│    control <pane_id>      │
│   │  (SwiftTerm)        NDJSON+base64  │      │    ↕ NDJSON stdin/stdout  │
│   ├ KeyBar          ──► InputEncoder   │      │                           │
│   ├ PromptField     ──►  (JSON)        │      │  herdr server             │
│   └ ScrollGesture   ──►                │      │   └ unix socket           │
│                                        │      │                           │
│  SSHTransport (1 conn / 2 channels)    │      │                           │
│  KeychainStore (SSH 私鑰)              │      │                           │
└────────────────────────────────────────┘      └───────────────────────────┘
```

### 4.1 為什麼不需要 SSH PTY

`herdr terminal session control` **不需要 TTY**，它只是吃 stdin、吐 stdout 的
一般 process。因此只需要普通的 SSH exec channel 加雙向串流，不需要 SSH library
的 PTY 支援。這讓 SSH library 選擇的限制大幅放寬。

### 4.2 為什麼 switcher 做成原生 UI

Moshi 的做法是把整個 Herdr TUI 顯示在終端裡，切換介面是疊在畫面上的文字選單，
在手機上難以點選。本專案改為：`herdr api snapshot` 回傳 JSON，直接畫成原生
SwiftUI List，終端畫面永遠只顯示選中的單一 pane。

副效果：不需要處理 split 佈局，工程量反而更小。

## 5. 通訊協定（全部已實測驗證）

### 5.1 列表通道（exec，短命，重複呼叫）

```
每 3s ──► /opt/homebrew/bin/herdr api snapshot
      ◄── JSON（約 15KB，本機耗時約 7ms）
```

回應結構為 `result.snapshot`，頂層鍵：
`agents`、`panes`、`tabs`、`workspaces`、`layouts`、`focused_pane_id`、
`focused_tab_id`、`focused_workspace_id`、`protocol`、`version`。

取用欄位：

```
agents[]:    { pane_id, agent, agent_status, cwd, workspace_id, tab_id,
               terminal_title_stripped }
panes[]:     { pane_id, workspace_id, tab_id, agent, agent_status,
               scroll: { offset_from_bottom, max_offset_from_bottom, viewport_rows } }
workspaces[]:{ workspace_id, label, agent_status, tab_count, pane_count }
layouts[]:   { workspace_id, tab_id, area: {x,y,width,height},
               panes: [ { pane_id, focused, rect: {x,y,width,height} } ],
               splits, zoomed }
```

**pane 的網格尺寸只在 `layouts[].panes[].rect`**，`panes[]` 本身沒有 cols。
取某個 pane 的尺寸：走訪 `layouts[]`，找到 `panes[]` 含該 `pane_id` 的那筆，
讀 `rect.width`（cols）與 `rect.height`（rows）。

`panes[].scroll.viewport_rows` 與 `rect.height` 應相等，但**以 `rect` 為準**，
因為它同時提供 cols。

`agent_status` 對應顏色與排序：

| 狀態 | 顏色 | 排序 | 意義 |
|---|---|---|---|
| `blocked` | 紅 | **最前** | agent 在等使用者回應 → 附加 haptic |
| `working` | 黃 | 次之 | 執行中 |
| `done` | 藍 | 次之 | 背景工作完成但未看過 |
| `idle` | 綠 | 之後 | 待命 |
| `unknown` | 灰 | 最後 | 有 agent 但 Herdr 無法分類 |

Poll 僅在 app 前景執行，進背景即停止。

### 5.2 終端通道（exec，常駐，雙向 NDJSON）

```
連線 ──► /opt/homebrew/bin/herdr terminal session control <pane_id> \
             --cols <C> --rows <R>
```

**`--cols` / `--rows` 在 CLI 上可省略，但本專案視為必填。** 實測省略時本機第一幀
為 `120×40`（未驗證這是硬編碼預設或與呼叫端有關），且會直接改動 Mac 上該 pane 的
viewport。連線前必須先從 snapshot 取得該 pane 的實際尺寸並帶上。

#### 下行：`terminal.frame`

```json
{"type":"terminal.frame","seq":1,"full":true,"encoding":"ansi",
 "bytes":"<base64>","width":149,"height":46}
```

| 欄位 | 語意 |
|---|---|
| `seq` | 從 1 遞增，用於偵測缺幀 |
| `full` | 第一幀為 `true`，`bytes` 含 `\x1b[2J\x1b[1;1H`，是當下完整畫面 |
| | 後續為 `false`，是增量，可依序餵給 VT parser |
| `bytes` | base64 解碼後為 ANSI 位元組 |
| `width` / `height` | 該幀的網格尺寸 |

接上線立刻收到 `full` 幀，**不需等待新輸出即可繪製畫面**。

偵測到 `seq` 不連續時，關閉並重新連線取得新的 `full` 幀 —— 協定中**沒有**
refresh / redraw / snapshot 指令，重連是唯一取得完整畫面的方式。

#### 上行：僅接受四種 type

```json
{"type":"terminal.input","text":"幫我改成 async/await\r"}
{"type":"terminal.input","bytes":"<base64>"}
{"type":"terminal.resize","cols":60,"rows":24}
{"type":"terminal.scroll","direction":"up","lines":10}
{"type":"terminal.release"}
```

- `terminal.input` 的 `text` 與 `bytes` **擇一**，不可同時提供
- `direction` 僅接受 `"up"` 或 `"down"`；`lines` 為必填
- `terminal.release` 乾淨結束連線（rc 0）
- raw bytes 直接寫入 stdin 會被忽略，必須包成 JSON

#### 連線互斥

同一 pane 同時只能有一條 `control` 連線。第二條會立即收到：

```json
{"type":"terminal.closed",
 "reason":"terminal attach failed: terminal <term_id> already has an attached client; retry with --takeover"}
```

`--takeover` 只踢掉前一個 control client，**不會**搶走使用者在 Mac 上 TUI 的焦點。

`observe` 為唯讀模式（`terminal.input` 不會進入 pane），可多條並存，但同樣會改動
viewport 尺寸。本專案不使用 `observe`。

## 6. 共享狀態的處理

Herdr 的 pane 只有一份 PTY，手機端的 resize 與 scroll **會同步影響 Mac 上的畫面**。
這是 Herdr 的本質限制，不是設計缺陷。使用者已知悉並選擇「進入時改、退出時還原」。

### 6.1 尺寸

```
進入 pane：
  1. 從 snapshot.layouts[] 找出含該 pane_id 的 layout，
     讀 panes[].rect → origSize = (rect.width, rect.height)，例如 149×46
  2. 以 --cols 149 --rows 46 連線（不改變 Mac 畫面）
  3. 送 {"type":"terminal.resize","cols":60,"rows":24} 改為手機尺寸

離開 pane：
  4. 送 {"type":"terminal.resize", ...origSize}
  5. 送 {"type":"terminal.release"}
```

**不需要**持久化還原機制。實測 client 被 SIGKILL 後，Herdr server 約 0.75 秒
自行偵測 client 消失並還原 viewport，且立即可重新 control、無殘留鎖。SIGINT 同。

終端 header 常駐顯示目前網格尺寸（例如 `60×24 ⤢`），點擊可即時切回 `origSize`。

### 6.2 捲動（R5）

已實測驗證（對 `w1:p1`，claude，`max_offset_from_bottom` 23945）：

```
送 {"type":"terminal.scroll","direction":"up","lines":15}
  → offset_from_bottom: 0 → 15
  → 收到新的增量 frame（seq 3、4，共約 11KB）
送 {"type":"terminal.scroll","direction":"down","lines":15}
  → offset_from_bottom: 15 → 0
送 {"type":"terminal.release"} → 乾淨結束
```

捲動與尺寸一樣是**共享狀態**：手機端捲動，Mac 上該 pane 也會跟著捲。
離開 pane 前，若 `offset_from_bottom > 0`，先送
`{"type":"terminal.scroll","direction":"down","lines":<offset_from_bottom>}`
捲回底部，再送 `terminal.release`。

#### 重要限制：scrollback 深度取決於 agent 是否使用 alternate screen

實測同一時間各 pane 的 `max_offset_from_bottom`：

| pane 類型 | 實測值 | 結論 |
|---|---|---|
| `claude` | 23945、2625 | 使用 normal screen，**scrollback 充足，R5 完全可用** |
| `codex` | 1002、748、62、1 | 不一定，視 pane 狀態而異 |
| `grok` | 0、0、0、0 | 使用 alternate screen，**完全沒有 scrollback，R5 無效** |
| 純 shell | 1482、1110 | 充足 |

Alternate screen 的內容不會進入 host scrollback，這是終端本身的性質，
無法在 app 端解決（Moshi 也有同樣限制）。

**UI 要求**：讀 `panes[].scroll.max_offset_from_bottom`，若為 `0` 就
**不顯示捲軸、不接受上滑手勢**，而非讓使用者滑了沒反應。

## 7. 輸入設計 —— 繞開 IME 問題

SwiftTerm 有未修復的中文輸入法問題（issue #170 半形裁切、#561 IME overlay），
而 R3 要求打中文 prompt。

**解法：SwiftTerm 只當渲染器，完全不接受鍵盤輸入。**

- `TerminalHost` 不呼叫 `becomeFirstResponder`，不掛鍵盤
- 文字輸入改用原生 SwiftUI `TextField` → 注音輸入行為完全正常
- 送出時把整串文字加 `\r` 包進 `terminal.input`

下表的 `text` 值以 JSON 字串逃脫表示。`\u001b` 即 ESC (0x1B)，`\u0003` 即 Ctrl+C。

| 來源 | `terminal.input` 的 `text` 值 |
|---|---|
| 原生 TextField | `"幫我改成 async/await\r"` |
| 按鍵列 ↑ | `"\u001b[A"` |
| 按鍵列 ↓ | `"\u001b[B"` |
| 按鍵列 → | `"\u001b[C"` |
| 按鍵列 ← | `"\u001b[D"` |
| 按鍵列 Esc | `"\u001b"` |
| 按鍵列 Enter | `"\r"` |
| 按鍵列 Tab | `"\t"` |
| 按鍵列 Ctrl+C | `"\u0003"` |
| 按鍵列 Ctrl+D | `"\u0004"` |
| 按鍵列 Shift+Tab | `"\u001b[Z"`（CBT）—— Claude Code 用它循環權限模式 |

方向鍵送的是 CSI 序列（normal cursor key mode）。若目標 TUI 啟用了 application
cursor key mode（DECCKM，`\u001b[?1h`），方向鍵必須改送 `\u001bOA` / `\u001bOB` /
`\u001bOC` / `\u001bOD`，否則選單不會動。實作時應複用 SwiftTerm `Terminal`
已解析的 DECCKM 狀態來決定送哪一種。**此點必須在實作第一階段用真實 agent TUI 驗證。**

副效果：手機上打長 prompt 本來就該用原生輸入框，體驗優於在終端內輸入。

## 8. 畫面

### 8.1 列表

```
┌─────────────────────────┐
│  Herdr            ⚙     │
│                         │
│ ▼ demo-project         │
│   codex-2   ● blocked   │  ← 紅，置頂，haptic
│   claude    ○ idle      │
│ ▼ another-project  │
│   grok-1    ● done      │
│ ▼ iOS_terminal          │
│   claude    ● working   │
└─────────────────────────┘
```

### 8.2 終端

```
┌────────────────────────────┐
│ ‹ 返回   codex-2   60×24 ⤢ │  原生 header
├────────────────────────────┤
│                          ▲ │  ← 捲軸位置由
│  ▸ Do you want to run:   █ │     offset_from_bottom /
│      rm -rf ./tmp        █ │     max_offset_from_bottom
│                          █ │     計算
│    ❯ 1. Yes              ▼ │
│      2. No                 │  SwiftTerm 渲染區（唯讀）
│                            │  上下滑 → terminal.scroll
├────────────────────────────┤
│  ↑  ↓  ←  →   ⏎  Esc  Ctrl │  原生按鍵列
├────────────────────────────┤
│ [ 輸入 prompt…          ] ▶│  原生 TextField
└────────────────────────────┘
```

## 9. 連線生命週期

| 情境 | 行為 |
|---|---|
| 首次連線 | Face ID → Keychain 取私鑰 → 連 `herdr-host.example.ts.net:22` → host key TOFU 釘住 |
| 切換 pane | 還原舊 pane 尺寸與捲動 → `terminal.release` → 關閉 channel → 開新 channel |
| 進背景 | 停 poll；還原尺寸與捲動；`terminal.release`；SSH connection 保留 30 秒 |
| 回前景 | 30 秒內沿用連線，否則重連 |
| 網路中斷 | 短暫重試（1 / 2 / 4s，共 3 次約 7 秒），畫面覆蓋「重連中」但保留最後畫面 |
| 重試失敗 | **放棄並退回列表**，不無限重連。使用者重新點選即可再進入 |
| 背景超過 5 分鐘 | 主動放掉連線；回前景時停在列表 |
| 重連成功 | 重開 control channel，走 §6.1 流程 |
| 重試的實例 | `SSHTransport.connect()` 失敗會關掉自己的 `EventLoopGroup`，**每次重試須建新實例** |
| `seq` 缺號 | 關閉並重開 channel 取得新的 `full` 幀 |

採「短暫重試後退回列表」而非無限重連，是使用者依 Moshi 的行為指定的：手機上長時間持有一條
背景 SSH 連線既耗電，也讓 Mac 上的 pane 一直維持在手機尺寸。退回列表等於釋放資源，
要用時重新點選即可。

### 9.1 斷線後的捲動殘留（實測）

`w1:p1` 實測：捲上去 12 行 → 縮成 60×24 → 殺掉 client。2.5 秒後 —

| 狀態 | 結果 |
|---|---|
| `viewport_rows` | 24 → **31**，Herdr server 自動還原 ✅ |
| `offset_from_bottom` | 12 → **228**，未還原，且**持續往上漂** ❌ |

捲動位置不會自動還原，而且因為畫面被釘在歷史位置，agent 每輸出一行 `offset` 就再加一。
放著不管會愈漂愈遠，使用者回到 Mac 前會看到一個停在很久以前的畫面。

**因此任何「非正常結束」的路徑都必須有捲動補救機制**：

1. 每次進入 pane 並捲動後，把 `(pane_id, 我方捲動過)` 寫進 `UserDefaults`
2. 正常離開時送 `terminal.scroll` 捲回底部並清除該記錄
3. 非正常結束（斷線、被殺、背景逾時）留下記錄
4. 列表畫面每 3 秒的 `api snapshot` 已含每個 pane 的 `offset_from_bottom`。
   若有記錄在案的 pane 其 `offset_from_bottom > 0`，開一條短命 control channel
   送 `scroll down` 捲回底部後 `release`，然後清除記錄

這與 §6.1 的尺寸還原不同 —— 尺寸有 server 自動兜底，捲動沒有，必須自己收拾。

## 10. 安全

- SSH 私鑰存 Keychain，`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`，不同步 iCloud、不進備份
- 開啟 app 需通過 Face ID（`LAContext`）才能解開金鑰
- Host key 釘在 Keychain；變更時擋下並警告，不自動接受
- 僅支援 ed25519 金鑰，不支援密碼登入

## 11. 技術選型

| 元件 | 選擇 | 授權 | 備註 |
|---|---|---|---|
| UI | SwiftUI | — | 原生，無跨語言橋接 |
| 終端渲染 | SwiftTerm | MIT | main 最後 commit 2026-08-21；商用於 Secure ShellFish / La Terminal；TrueColor、alt screen、CJK 全形對齊（#578）皆具備 |
| SSH | apple/swift-nio-ssh | Apache-2.0 | 0.15.0。支援 `.iOS(.v13)`，不相依 NIOPosix（需另行宣告該產品以取得 `ClientBootstrap`）。**沒有任何 async API**，全庫無 `NIOAsyncChannel`，`EventLoopFuture` 需自行包成 async |
| 金鑰解析 | 自行實作 | — | nio-ssh 只收 `Curve25519.Signing.PrivateKey`，不解析 OpenSSH 容器，故需自寫 `OpenSSHKey`（僅支援未加密 ed25519） |

**為何不用 Citadel**：Citadel 0.12.1 的 `Package.swift` L20 釘住第三方個人 fork
`Wellz26/swift-nio-ssh` 0.3.4..<0.4.0（實際解析到 0.3.6；Apple 官方已 0.15.0）。
本 app 會把使用者的 SSH 私鑰存進 Keychain 並連線到其 Mac，SSH 實作來自不明個人 fork
不可接受。改用官方版另可移除 BigInt、ColorizeSwift 等傳遞相依。

參考專案：`migueldeicaza/SwiftTermApp`（SwiftUI + SSH，2026-04 已封存但可讀）。
Blink Shell 為 GPL-3.0，不採用其程式碼。

**不採用**：Expo / React Native / GhosttyKit（Moshi 的路線）。跨語言橋接與
Expo prebuild 對單人自用專案是過度工程。Moshi 使用的 `GhosttyKit v1.3.1-ios-build`
對應非官方的 `Lakr233/libghostty-spm`；Ghostty 官方僅提供 `ghostty-vt.xcframework`
（純 VT parser，無 UI 層）。

## 12. MVP 範圍界線

| ✅ 做 | ❌ 不做 |
|---|---|
| 單一主機（建置時由 xcconfig 決定） | 多主機管理、連線清單 |
| workspace / agent 列表與狀態 | tab / pane 樹狀結構、split 佈局 |
| 單一 pane 終端渲染 | 同時檢視多個 pane |
| 方向鍵 / Esc / Enter / Tab / Ctrl+C / Ctrl+D / Shift+Tab | 完整鍵盤列、F1–F12、Alt |
| 原生 TextField 送 prompt | 語音輸入、貼上圖片 |
| Scrollback（上下滑看歷史，見 §6.2 限制） | scrollback 文字搜尋 |
| Face ID + Keychain | 多組金鑰、密碼登入 |
| 前景 poll | 推播通知、背景執行 |
| — | Mosh / ET、主題、字型設定、複製貼上、worktree、pane split/resize/move |

**複製貼上已明確評估後排除**：終端唯讀且無選取機制，代表無法把 agent 畫面上的
錯誤訊息、檔案路徑複製出來。使用者確認這不影響其使用情境（在手機上只需讀懂問題、
選答案或打字回覆），因此 MVP 不做，也不做「複製整屏」的簡化版。

`blocked` 狀態的推播通知（agent 卡住時手機響一聲）是明確的第二階段功能。
它需要背景執行或 Mac 端 hook，不在 MVP。Herdr 的 unix socket 有
`events.subscribe`（可推送 `PaneScrollChangedEvent` 等），但**沒有 CLI 包裝**，
要用必須自行在 SSH 上轉接 socket。MVP 一律使用 poll。

## 13. 測試策略

真正需要自動化測試的是協定層，不是 UI。

| 層 | 測法 |
|---|---|
| `FrameDecoder` | 餵錄製的 NDJSON 樣本，含跨 chunk 切斷的半行、`seq` 跳號 → 驗證 frame 邊界、base64 解碼、缺幀偵測 |
| `InputEncoder` | 中文、emoji、ANSI escape、引號 → 驗證 JSON 逃脫正確 |
| `SnapshotParser` | 真實 15KB snapshot 樣本 → 驗證分組、狀態對應、排序 |
| `SizeRestorePolicy` | 進入 / 離開 / 切換 pane 的狀態機 → 驗證每條路徑都送出還原訊息 |
| SSH / SwiftTerm 整合 | 不寫單元測試，手動驗證 |

**前置作業**：在寫任何 Swift 之前，先錄製真實的 NDJSON frame 序列與 snapshot
JSON 放進 `HerdrRemoteTests/Fixtures/`。沒有真實樣本，協定層測試沒有意義。

## 14. 專案結構

```
iOS_terminal/
├── HerdrRemote.xcodeproj
├── HerdrRemote/
│   ├── App/            HerdrRemoteApp.swift, RootView.swift
│   ├── Transport/      SSHTransport, SnapshotPoller, ControlChannel
│   ├── Protocol/       FrameDecoder, InputEncoder, SnapshotParser, Models
│   ├── Terminal/       TerminalScreen, TerminalHost(SwiftTerm), KeyBar,
│   │                   PromptField, ScrollGesture
│   ├── Session/        SessionListView, SizeRestorePolicy
│   └── Security/       KeychainStore, HostKeyStore
├── HerdrRemoteTests/
│   └── Fixtures/       frames.ndjson, snapshot.json
├── pic/                Moshi 參考截圖
└── docs/superpowers/specs/
```

## 15. 已知風險

| 風險 | 影響 | 緩解 |
|---|---|---|
| swift-nio-ssh 無 async API，需自行橋接 EventLoopFuture | 中 | 集中在 `SSHTransport` 與 `ExecChannel` 兩個型別內，上層只看到 `CommandRunner` / `StreamChannel` 協定 |
| 自寫的 OpenSSH 金鑰解析出錯 | 中 | 僅支援未加密 ed25519，加密金鑰以明確錯誤拒絕；測試涵蓋截斷、checkint 不符、錯誤演算法 |
| **Citadel 沒有現成的「長駐雙向 exec」API** | **高** | `executeCommand` 會累積輸出到結束、`withPTY` 又多包一層 PTY，兩者都不合用。實作第一步必須先確認能否取得可串流的 exec channel（`SSHChannel` 層），不行就直接用 swift-nio-ssh 的 `SSHChannelType.session` + `ExecRequest` |
| Citadel 的 `@available(macOS 15.0, *)` 在 iOS 上出問題 | 中 | 改用 swift-nio-ssh；因只需 exec channel，改寫成本可控 |
| 方向鍵在 DECCKM 模式下送錯序列（見 §7） | 中 | 第一階段用真實 agent TUI 驗證 CSI 與 SS3 兩種形式 |
| SwiftTerm 渲染 agent TUI 有相容性問題（Metal 前景色 bug #512） | 中 | 先用真實 frame 樣本在模擬器驗證，再投入其餘工作 |
| 手機端捲動 / resize 影響 Mac 畫面 | 低 | 使用者已知悉並接受；離開時自動還原 |
| 每 3 秒開新 SSH channel 的成本 | 低 | `herdr api snapshot` 本身僅 7ms / 15KB；若成本過高改為單一常駐 channel 跑迴圈 |
