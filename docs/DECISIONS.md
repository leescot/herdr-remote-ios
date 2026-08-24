# Herdr iOS Remote — 決策紀錄

這份文件記錄實作過程中所有偏離原始計畫、或需要判斷取捨的決定。
每一條都包含**理由**與**萬一判斷錯誤的代價**。

之所以保留這些，是因為程式碼裡有不少地方「看起來多餘、刪掉就會壞」——
例如 `detach()` 的訊息順序、DECCKM 的方向鍵切換、換行轉空格、
`OpenSSHKey.Reader` 用 `data.startIndex` 而非 `0`。
這裡說明它們為什麼存在。

標註「使用者裁決」的是專案擁有者做的決定，其餘由 controller 判斷。

---

Ruling R1: T8 建 `RootView(runner: any CommandRunner)`，T9 改為
`RootView(transport: SSHTransport)`。維持計畫原樣不合併 —— T8 的重點是列表可獨立
測試（只需 CommandRunner），T9 才需要具體 transport 開 control channel。
成本若錯：T8 的簽章多改一次，約 5 行。

---

Ruling R2: T8 的 `AppConfiguration.credentials` 先回傳空私鑰字串，T12 才接 Keychain。
維持計畫原樣 —— T8 完成時 app 尚無法真正連線，但列表層的單元測試不依賴真實連線。
成本若錯：T8 結束時 app 無法手動試跑，須等 T12。已於 T8 dispatch 中言明。

---

Ruling R3: T3 的 `testAgentCarriesGeometryFromLayoutRect` 斷言**每個** agent 都有
geometry。實測 snapshot 中所有 pane 都出現在某個 layout 的 rect 裡，故成立。
若錄到的 fixture 不成立，改為「至少一個 agent 有 geometry」並在 report 中說明。
成本若錯：測試強度下降，但 T9 已對 geometry 為 nil 的情況有 failure 分支。

---

Ruling R4: T9 的 `attach()` 呼叫 `terminalView.layoutIfNeeded()` 後讀
`terminal.cols/rows`。SwiftTerm 是否能在無 window 的單元測試環境算出格數未經驗證。
裁決：實作時若 `cols <= 0 || rows <= 0`，回退為 `PaneGeometry(cols: 60, rows: 24)`
並在 report 中記錄實際觀察到的值。
成本若錯：手機端網格退回寫死值，功能不受影響，僅失去「讓 PTY 配合手機」的最佳化。

---

Ruling R5: T11 加入 `canScroll` 後，T9 的 `scroll()` 內既有守衛 `maxScrollback > 0`
與之語意重複。裁決：T11 實作時把 `scroll()` 的守衛改用 `canScroll`，單一來源。
成本若錯：僅為重複邏輯，無行為差異。

---

Ruling R6: 我原先指示 implementer「先不 commit，等 grok 審完再 commit」，這與 SDD 的
review-package 流程衝突（該腳本 diff 的是 commit 範圍，未提交的工作區無法產生審查包）。
裁決：改回計畫原樣 —— implementer 自行 commit，兩輪審查（task reviewer + grok）在
commit 之後進行，findings 以後續 commit 修正。使用者的要求是「code 要與 grok 一起審查」，
審查發生在 commit 之後、task 標記完成之前，且分支未 push，實質保障相同。
本次 Task 1 由 controller 補 commit（純 bookkeeping，未改動任何程式碼）。
成本若錯：無 —— 分支未 push，任何 commit 都可改寫。

---

Ruling R7: 新增 .gitattributes 把 HerdrRemoteTests/Fixtures/* 標為 -diff。
理由：frames.ndjson 為 203KB 單行 JSON，若進入 git diff 會讓每一輪審查包爆量，
淹沒真正要看的程式碼。這些 fixture 是整份重新錄製、不手改的資料，逐行 diff 無意義。
此檔不在計畫中，屬服務審查流程的基礎建設。
成本若錯：fixture 內容變更時 diff 只顯示「Binary files differ」，需用驗證腳本檢視。

---

Ruling R8: F1/F2/F4 共同指向「這個腳本跑在使用者的實際工作機上，異常路徑會留下
殘留的 control 連線與半捲畫面」。使用者每次要重錄 fixture 都會再跑一次，不是一次性腳本。
裁決：F1-F4 全部進 fix loop 修正。F5/F6 記為 deferred minor。
成本若錯：多花一輪修正，換取腳本可安全重跑。

---

Ruling R9: F5 揭露 Task 4 的計畫測試有弱斷言 ——
`bytes.starts(with: ESC[2J) || bytes.contains(0x1b)` 的後半段幾乎恆真，等於沒測。
實測首幀以 ESC[?2026h（synchronized output）開頭，ESC[2J 在後面。
裁決：Task 4 dispatch 時指示把該斷言改為「bytes 中確實出現 ESC[2J 子序列」。
成本若錯：無 —— 這是把假通過的測試改成真的測試。

---

Ruling R10: grok 的 N3（例外路徑會覆寫 frames.ndjson）是**誤判**，予以駁回。
我親自檢視 tools/record-fixtures.py L83-127：try/finally 沒有 except，例外會在 finally
執行後繼續向外傳播，而 `out = "".join(output_buffer)` 與 `write_text` 位於 try/finally
**之外**（L125-127），例外路徑不會執行到。fixtures 不會被殘缺內容蓋掉。
成本若錯：若我讀錯縮排，失敗的錄製會蓋掉好的 fixture —— 但 fixture 可用腳本重錄，且
git 已保存 005a838 版本，可還原。

---

Ruling R11: N1（readline 阻塞致丟失末行）與 N2（output_buffer 競態）降級為 Minor，
不採 grok 的 Important 評級。理由：finally 先做 stdin.close + wait(5)/kill，child 結束後
stdout 即 EOF，readline 立刻返回空字串，thread 隨即退出；join(timeout=2) 失敗的視窗極窄。
SDD 複審者亦評為 Minor。裁決：兩者與 SDD 提的 proc.kill() 未防護，一併在本輪順手修掉
（同一個 finally 區塊內，不額外增加輪次），但不作為阻擋條件。
成本若錯：極窄競態未修，可能在極端情況下錄到殘缺檔 —— 但驗證腳本會擋下來。

---

Ruling R12: N7 屬 Critical 且必須修 —— 一個無法失敗的測試比沒有測試更糟，它會讓
之後任何人（含未來的我）誤以為中斷恢復路徑受保護。且它會覆寫 fixtures，使用者跑一次
就會動到已驗證的資料。
N4/N5 的修正本身經 grok 與 controller 雙方讀碼確認正確（L95→L96 順序、L121 條件清零），
不因測試造假而失效。
成本若錯：無 —— 修好測試只會增加信心。

---

Ruling R13（使用者裁決，非 controller）：B1 → 執行 xcodebuild -downloadPlatform iOS。
已完成，showdestinations 現列出 iOS Simulator 18.4/26.2/26.5，環境解除阻塞。

---

Ruling R14（使用者裁決，非 controller）：B2 → 放棄 Citadel，改用 apple/swift-nio-ssh 0.15.0。
計畫已更新：project.yml packages 換成 SwiftNIOSSH/NIOSSH、Tech Stack 行已改。
Task 7 的 SSHTransport 實作需整段改寫（原 Step 6 Citadel 版作廢，Step 6-B 升為主線），
grok 正在查證 nio-ssh 0.15.0 的真實 API 簽章。
副效果：可拿掉 BigInt、ColorizeSwift 等 Citadel 的傳遞相依。

---

Ruling R15: Metal Toolchain 下載放行（implementer 已自行啟動）。SwiftTerm 的 iOS
renderer 依賴 Metal，`xcrun metal` 缺失會讓建置失敗 —— 屬必要建置相依而非選配。
與使用者已核准的 iOS platform 下載同類，且體積小得多，不另行詢問。
成本若錯：多裝一個 Xcode 元件，可移除。

---

Ruling R16: implementer 回報兩個計畫缺陷，皆採納並已修正計畫：
(a) project.yml 的 app target 缺 GENERATE_INFOPLIST_FILE: YES，導致無法建置成 .app bundle。
    implementer 主動補上，是正確判斷（缺了根本跑不起來，非範圍蔓延）。
(b) XcodeGen 2.46.0 對整資料夾 sources 會自動把 .json/.ndjson 歸進 Resources phase，
    因此 Step 5 的紅燈不會自然出現。implementer 暫時改設定逼出真紅燈、確認訊息後再收斂
    回 brief 原文 —— 做法誠實且保留了 TDD 的驗證價值。
兩點已寫進計畫，避免後續 task 重踩。
成本若錯：無，兩者皆為事實修正。

---

Ruling R17: controller 自審發現 Task 3 的計畫程式碼有必然失敗的缺陷 ——
同時使用 .convertFromSnakeCase 與宣告 snake_case 原始值的 CodingKeys。該策略會先把
JSON 鍵 pane_id 轉成 paneId 才比對 CodingKey.stringValue，而我們宣告的是 "pane_id"、
屬性名又是 paneID（大寫 ID），兩者皆匹配不到。已改為全部顯式 CodingKeys 並在
Global Constraints 加上禁用該策略的規則（commit 1ad342d 之後的 docs commit）。
成本若錯：無 —— 若原寫法其實可行，顯式 CodingKeys 也一樣正確，只是多寫幾行。

---

Ruling R18: 缺 agent_status key 維持 throw 語意（不改成 optional）。
理由：SnapshotPoller（Task 8）在 parse 失敗時保留前次列表並顯示錯誤，優雅降級應發生
在該層；解析器對缺少必要欄位整批失敗是清楚的協定契約。已加測試與註解釘住此行為。
成本若錯：Herdr 若未來讓 agent_status 變成選填，列表會整個停止更新 —— 但 poller
會顯示錯誤，不會靜默失敗。

---

Ruling R19: H5（AgentEntry.geometry 為 optional，Task 9 用 ?? 80x24 回退）
判定為 **Task 9 的計畫缺陷**而非 Task 3 的實作問題。已修正計畫（commit bb50cf2）：
TerminalSession.init 改收必填的 geometry 參數，移除該 fallback。
成本若錯：無 —— TerminalScreenLoader 本就有 guard，沒有 geometry 不連線。

---

Ruling R20: implementer 主動把 terminal.closed 的 reason 也改成必填（會 throw），
我往回收。原則：**承載性欄位缺席即 throw，純診斷欄位缺席即用預設值**。
terminal.frame 的 seq/bytes/width/height 少了就無法渲染 → throw 正確；
terminal.closed 的 reason 只是診斷字串，有沒有都要關閉通道，而 terminal.closed
是**正常結束路徑** —— 讓正常結束因缺診斷欄位變成錯誤，代價大於失去該字串。
且 Task 9 靠 reason 判斷 attach 衝突，缺席應為「不是衝突」而非拋錯。
已加註解釘住此原則。fix round 2 (47443a1)，測試 28 個。
成本若錯：terminal.closed 的 schema 若真的變了，我們只會失去診斷字串而非收到錯誤。

---

Ruling R21（使用者需求變更）：不做無限重連。改為短暫重試 3 次（1/2/4 秒）後退回列表，
背景超過 5 分鐘主動放掉連線。依使用者指定的 Moshi 行為。
**實測發現此決定的副作用**：斷線後 viewport_rows 由 server 自動還原（24→31），
但 offset_from_bottom 不會，且因 agent 持續輸出而持續往上漂（12 → 228 於 2.5 秒內）。
因此新增 ScrollDebtStore 持久化捲動債務，由列表畫面的 poll 事後補救。
Task 13 已整段改寫、spec §9 已更新（commit d9c02c3）。實驗動到的 w1:p1 已捲回 0。

---

Ruling R22: 補上 TerminalKey.shiftTab（CBT，ESC [ Z）與 .ctrlD（0x04）。
兩位審查者都指出八個按鍵漏了 agent TUI 常用操作 —— Claude Code 用 Shift+Tab 循環
權限模式，使用者是重度使用者，手機上沒這個鍵就切不了模式。兩者皆不受 DECCKM 影響。
計畫與 spec 已同步（docs commit）。
成本若錯：多兩個用不到的按鍵，佔一點鍵盤列空間。

---

Ruling R23: Task 7 範圍過大（13 步，含 OpenSSH 金鑰解析器、通道協定、
nio-ssh 傳輸實作、真實連線驗證），不拆計畫編號但**分兩波派工**：
第一波 Step 1-5（NIOPosix 依賴 + OpenSSHKey 解析器，純值運算可離線測試），
審查後再派第二波 Step 6-13（通道協定 + SSHTransport + 真實連線驗證）。
理由：兩者測試週期與風險輪廓不同，值得各自一道審查閘門。
成本若錯：多一輪審查往返。

---

Ruling R24（流程改進，採納審查者的批評）：controller 在 dispatch prompt 裡口頭附加的
要求（例如「四種惡意輸入」）沒有寫回 brief 檔案，導致報告寫「brief 說」但 brief 查不到，
日後無法追溯這些要求的出處。
裁決：從 Task 8 起，dispatch 中新增的要求一律以「## Controller 補充要求」區塊
附加到該 task 的 brief 檔案，再派工。已存在的 Task 1-7 不追溯補寫。
成本若錯：多一個寫檔步驟。

---

Ruling R25（使用者裁決）：認證方式。使用者先選 Tailscale SSH，
但 controller 實測 `tailscale set --ssh` 得到
"The Tailscale SSH server does not run in sandboxed Tailscale GUI builds."
—— 使用者裝的是 Mac App Store 沙盒 GUI 版，RunSSH 維持 false，設定未被改動。
重新詢問後使用者改選「建專用金鑰」。
已執行：產生 ~/.ssh/herdr_ios（ed25519、無 passphrase、600），
公鑰加入新建的 ~/.ssh/authorized_keys（600），
實測 `ssh -i ... 'herdr api snapshot'` 回傳 JSON。
撤銷方式：刪 authorized_keys 內註解為 herdr-ios-app 的那一行。

---

Ruling R26：預設連線目標改用 Tailscale MagicDNS 名稱
`herdr-host.example.ts.net`（實測解析正常、金鑰認證可通），不再硬寫 IP。
節點重新加入 tailnet 導致 IP 變動時不受影響；代價是需 iPhone 啟用 Tailscale DNS。
spec 已記錄「Tailscale 兩件事」對照表與未來改用非沙盒 tailscaled 的擴充路徑
（認證改送 none，KeychainStore 與 Face ID 可整組移除）。

---

Ruling R27（約束，須帶進 Task 9 與 Task 13）：`connect()` 失敗時會關掉自己的
EventLoopGroup，因此**每次重試都必須建立新的 SSHTransport 實例**，不能重用。
已寫進計畫的 ReconnectPolicy 註解與 spec §9。
成本若錯：重試會對已關閉的 group 操作而失敗，症狀明顯，不會靜默。

---

Ruling R28（流程修正，使用者指正）：Task 8 與 Task 9 漏派 grok 審查 ——
Task 7 第二波之後 controller 只跑了 SDD task reviewer。使用者明確要求
「每個 task 都要 grok 相互審查」（本 session 開頭即指定的流程要求）。
已補派：Task 8+9 合併審查（diff 9ffbba8..07c7020），角度設定為 grok 獨有的
「協定使用正確性 + 使用者實際操作情境 + Mac 殘留路徑」，與 SDD reviewer 的
spec 合規角度互補。此後每個 task 恢復雙軌審查，不再遺漏。

---

Ruling R29: K1 分兩層修 —— Task 9 立即修 detach 的 best-effort（超量一個 margin，
margin = 手機 viewport rows，實測適度超量會 clamp），但 **drift 可以超過 margin**
（2.5 秒漂 216 行），所以權威修復靠 Task 13 的 ScrollDebtStore（用 snapshot 的真實
offset 結算）。連帶修正計畫 Task 13：**detach 時不清除 debt**，一律由 poller 驗證
offset==0 後才清 —— 原計畫「正常離開時清除記錄」在 drift 下是錯的。
成本若錯：debt 多留一輪 poll，多開一條短命通道確認，無害。

---

Ruling R30: K3 歸 Task 13，並補進其範圍：TerminalScreen 接 scenePhase，
進背景**立即** detach（還原+release），不是只停 poller。

---

Ruling R31: F1 需要處理，但不是用 bracketed paste（那需要確認 agent TUI 支援，
猜錯會顯示亂碼，代價不對稱 —— implementer 的風險判斷正確）。
裁決：`submit()` 把內嵌換行**轉成空格**再加 CR 送出。理由：
(a) 使用者在 PromptField 打多行，意圖是「一段話」而非「多個指令」；
(b) 轉空格後語意完整保留，agent 收到的是一則完整 prompt；
(c) 零風險 —— 不依賴任何終端能力。
代價：刻意要送多行的使用者（例如貼一段程式碼）會失去換行。
以本 app 的定位（回覆 agent 的提問）判斷這個取捨正確。
成本若錯：使用者反映需要真多行時，再評估 bracketed paste。

---

Ruling R35（park）：Q6 的修法與拖曳手勢有競態 —— pollMaxScrollback 每 5 秒無條件
覆寫 scrollOffset，不檢查使用者是否正在拖曳。輪詢往返若跨越幾次手勢，回來的舊值
會蓋掉較新的本地估計，造成捲軸位置短暫回跳。架構上 isDragging 只在 TerminalScreen
的 @State，RootView/TerminalSession 看不到。
裁決：park，依 SDD「no second fix wave」不再發第二波。只影響觀感、不影響資料正確性，
且修它要把拖曳狀態上提到 TerminalSession，是結構改動而非一行修補。列入交付清單。
成本若錯：拖曳時偶爾看到捲軸跳一下。

---

Ruling R36（park）：Q4 的 CredentialsCache 無負向驗證測試。複審指出它是純資料結構
（存/取/清除 + 時間比較）與 LAContext 無關，改成 internal 就能直接測。
裁決：park，屬下一輪的事。
成本若錯：快取過期邊界寫錯會讓 Face ID 過早或過晚重彈，症狀明顯不會靜默。

---

## 2026-08-24 工具列與終端可讀性改版（R37–R52）

以下裁決來自使用者與兩個 agent（w1:p1 claude、w1:p2 grok）之間八輪的設計討論。
共同前提：**學 moshi 的工具列外觀，不學它的輸入模型。** 我們不是通用終端 ——
中文走原生 TextField（spec §7）、按鍵走 `InputEncoder.key`（DECCKM）、危險操作要有
保護，這三條不能為了長得像而拆掉。

---

Ruling R37（使用者裁決）：方向鍵**常駐**在工具列左側，不做 tap-to-toggle 浮層。
背景：初版設計提議把方向鍵收進一個點擊展開的 overlay（moshi 的做法）。
使用者裁決。原話：「我自己使用很常用『方向鍵下』這個功能，特別是當我捲動
上方的文字視窗看之前的內容」—— 是一邊看畫面一邊連按方向鍵，**不是**把 `↓`
拿來當 scroll-to-bottom。
裁決：浮層每次都要先點開，跟「連按」直接衝突。方向鍵常駐。
這條同時推翻了「方向鍵是低頻選單操作」這個隱含前提 —— 它是高頻連打的鍵。
注意：方向鍵送的是 DECCKM 序列給 agent TUI（`InputEncoder.key`），
**不是 `terminal.scroll`**。看 scrollback 用的是拖曳手勢，兩條路不可合併，
合併會讓 R1 的選單導覽壞掉。

---

Ruling R38（使用者裁決左手方向盤，排法由 agents 提案）：方向鍵排成**倒 T**（`↑` 在上排中、`←↓→` 在下排），不是十字、
也不是「上排 `←↑→`、下排 `↓`」。
理由：(a) 使用者要的是「左手方向盤、右手按鍵」的手把分工，倒 T 的 `↓`
正好落在左拇指的休息點，而 `↓` 是最高頻鍵；(b) 真十字要三行，跟使用者
指定的「兩行高度」衝突；(c) 倒 T 就是實體鍵盤方向鍵簇的排列，肌肉記憶現成。
已知風險：`↓` 夾在 `←` 與 `→` 中間，螢幕沒有實體鍵帽間隙，連點時手指
水平漂移會誤觸。**用間距解，不改形狀**：方向區內部 spacing 8pt（右格 4pt）。
真機若仍誤觸，只加寬 `↓`，不改排列。
倒 T 的左上與右上兩格是**負空間，必須保持空**（見本條下段）。

---

Ruling R39：工具列是**兩顆獨立膠囊**（左倒 T、右 2×3），中間 8–10pt 空隙，
不在同一條膠囊裡畫分隔線、也不套第三層 `.bar` 大底。
理由：左右是兩種東西（空間簇 vs 指令格）。moshi 用單一膠囊是因為它那八顆同類。
一條裡加細線會像表格；只靠間距則右格左下角離 `→` 太近。
讓終端黑底從兩顆膠囊的縫裡透出來，接近 moshi 浮在終端上的感覺。

**相鄰安全規則（違反會直接造成誤觸事故）**：
1. `→`（倒 T 右下）的右鄰**不得是破壞性鍵**。右格左下必須是無害項（片語 Menu）。
2. **（已被 R41 取代，僅在中斷鍵回到第一層時才適用）** `↵` 與中斷不得同欄
   —— 瞄準確認鍵左偏就中斷，比瞄準鍵盤鍵左偏更糟：後者發生在「我要看畫面」，
   前者發生在「我要同意選單」。本版第一層已無中斷鍵，**不要為此在 2×3 裡
   空出一欄**。
3. `⌨` 釘在右下角（使用者指定），所以它的左鄰也不得是破壞性鍵。

最終版面：

```
      [↑]         │  Esc    Tab    ↵
 [←]  [↓]  [→]    │  片語    ⋯     ⌨
```

---

Ruling R40：四個方向鍵做 **key-repeat**（按住連送），其餘鍵一律不做。
節奏寫死不做設定：按下立刻送一鍵 + 一次 `.light` haptic，**400ms 後每 100ms
連送一次（10Hz）**，手指離開立刻停。
**repeat 期間不再震動** —— F3 當初要修的就是連按嗡嗤聲，若每發都震會比原本更糟。
分類抽成純函式 `KeyBarCatalog.allowsRepeat`，可脫離手勢系統單獨測。
負向：有人把 repeat 接到整條 bar，測試要紅。
注意 `KeyBar.requiresConfirmation` 與 `DangerousKeyButton` 已於 R42 退場，
**不要照舊實作**；長按確認的對稱物現在是 `MoreKeys.needsConfirmation`。

「按住」在這條 bar 上只有這一種語意（`^D` 的長按保護已於 R42 退場）。

---

Ruling R41（使用者提案「更多」選單，agents 補上 `Esc`／`^C` 的分工論證）：
`^C` 從第一層降到「更多」選單。
使用者原話：「不然 ^C 那一格，改放『其它』，和片語功能類似，有 ^C ^D ⇧Tab 等
讓我選，這樣第二層選單，比較不會誤觸」。
agents 原本反對，論證是「`^C` 是緊急煞車，必須一 tap 可達」。
**該論證套用在本 app 的主情境（操作 agent 回合）上前提不成立** —— 各 agent 的
中斷提示同時存在 `esc:cancel` / `esc to interrupt` 與 `ctrl+c:cancel`，
而 `Esc` 就在第一層最左、最好按。這是 agents 接受該提案的理由，不是提案來源。
裁決的分工：
- **中斷 agent 回合** → `Esc`，第一層一 tap
- **shell SIGINT**（`npm test`、編譯等前景指令）、**TUI 已死不吃 Esc**
  （卡在子行程、pager、vim）、**readline 取消當行** → 選單裡的 `^C`
不是「`^C` 變得不重要」，是**不值得為它在第一層放一顆會誤觸的鍵**。
這一刀順帶消掉了 `⌨` 左鄰是 `^C` 的殘留風險（見 R39 規則 3）。

---

Ruling R42（使用者裁決「`^D` 放進選單」；`confirmationDialog`、不長按、
`.destructive` 是 agents 追加的條件，不得因為前半是使用者指定就把後半拿掉）：
`^D`（EOF `0x04`）只能從「更多」選單進入，且**選了之後要再跳一次
`confirmationDialog` 才真的送**。`DangerousKeyButton` 與 `requiresConfirmation`
退場，改為純函式 `MoreKeys.needsConfirmation(.ctrlD) == true`。
理由：原本「獨立 `^D` 鍵必須是送 `0x04` 的唯一入口」這條規則，情境是 **Ctrl 字母盤**
（Ctrl 亮著、打錯一個字母就送 EOF，而 C 和 D 在 QWERTY 上相鄰）。
有明確標籤、可標 `.destructive`、可加說明文字的選單列不是那件事。
選單列上**不要長按** —— iOS 選單沒有這種慣例，也測不到。
負向：更多選單裡點 `^D` 若跳過 dialog 直接送，測試要紅。

**「更多」選單的順序與即時性**（安全在上、破壞在下，iOS 慣例）：
1. `送出 Shift+Tab` —— 選了**立刻** `press(.shiftTab)`，不確認
2. `送出中斷（^C）` —— 選了**立刻** `press(.ctrlC)`，不確認（`Esc` 失敗後的
   硬中斷再多一層對話就太慢了）
3. `送出 EOF（^D）` —— 紅字，**要 dialog 確認後**才 `press(.ctrlD)`

**本版選單只有這三項**（見 R51）。

若日後做 Ctrl 字母盤：**`Ctrl+D` 仍不准當字母項**，EOF 只走這條有標籤的列。
這條規則是改寫，不是作廢。

---

Ruling R43（使用者裁決；**同日稍後被 R57 推翻，保留原文與理由**）：
**不做 `⌫`（Backspace）**，`TerminalKey` 不加 `.backspace`。
背景：使用者問「按 ↑ 叫回舊指令後要怎麼改」。查證後現況是**改不了** ——
沒有 Backspace、沒有 `^U`/`^W`/`^A`/`^E`，而且 `submit()` 是 `text + "\r"`
原子送出，無法「插入一段字、先看一眼、再決定執行」。
一度決定加 `⌫`，但使用者判斷「既然不能在 shell 行內插字，刪字沒意義」，砍掉。
裁決：不加。**沒有 UI 入口的 enum case 是死碼**，Encoder 也不要預留 `0x7f`。
知識保存（見 R52）：若日後做「插入但不執行」，`⌫` 再跟插入一起加。
現況對使用者的誠實說明：
- 刪掉末尾再執行 → **做不到**
- 整條不要、重打 → 選單 `^C`，再到 PromptField 用注音重送
- 在行中間插入或改字 → **做不到**，需要拆開 `submit()` 的插入與送出語意

---

Ruling R44：`⇧Tab` 不放在主格，移入「更多」選單。
背景：`⇧Tab` 是 Claude Code 循環權限模式用的（R22：手機上沒它就切不了模式）。
使用者列鍵組時沒有提到它，回頭確認（「沒有 ⇧Tab 就切不了 Claude Code 權限模式，
是有意砍還是漏了？」）後明確回覆「⇧Tab 不用」—— 指的是**主格**。
其後使用者自己在「更多」選單的提案裡把 `⇧Tab` 列了進去（「有 ^C ^D ⇧Tab 等讓我選」），
所以它在選單裡有入口**是使用者列的，不是 agents 擅自加回**。
裁決：主格拿掉、選單保留；`TerminalKey.shiftTab` 與 CBT 編碼**不刪**（不是死碼）。
R22 的「手機上沒有這個鍵就切不了模式」就**主格**而言已被本條取代，序列知識見 R52。

---

Ruling R45（**哪些指令**與「`^D` 改為片語 `/exit`」是使用者裁決；
**填草稿不直送、不自動 focus、整行取代、不依 agent 切清單**是 agents 的設計，
使用者已批准）：片語清單**固定為一組 Claude Code 斜線指令**，選了**只填進
PromptField 草稿、不送 PTY**。
清單與順序（安全在上、破壞在下，iOS 慣例）：
`/usage`、`/status`、`/model`、`/resume`、`/herdr`、`/kimi-webbridge`，
然後紅字 `/compact`、`/clear`、`/exit`。
（後三個安全項是使用者稍後追加的，其中 `/herdr` 與 `/kimi-webbridge` 不是
Claude Code 內建指令而是他自己的 skill —— **清單的挑選標準是使用頻率，
不是「內建與否」**。）
（使用者原話寫成 `/usuage`，當筆誤處理，編碼用 `/usage`。）
理由：清單裡三個不可逆 —— `/exit` 結束 session > `/clear` 清上下文 >
`/compact` 壓縮對話。若點了直接送，手指在選單上偏一格 session 就沒了，
比原本的 `^D` 長按更糟。填草稿 → 使用者看見 → 按 ▶ 才送，本身就是確認，
**不必再彈 alert**（選單 + 對話框 + ▶ 三步太重）。
細節：選了**不自動 focus**（鍵盤不要突然跳出來擋終端）；輸入框已有草稿時
**整行取代**（斜線指令本來就該是整行），不要做成「空才填、有字就拒絕」——
那會讓人以為片語壞了。

`/exit` 取代原本的 `^D` 鍵是使用者的決定，且**不刪** —— 它與選單裡的 `^D` 並存：
一個走 agent 自己的收尾流程（填草稿再 ▶），一個走 PTY EOF（選單確認後立刻送）。
**但 `/exit` 不是 `^D` 的替代品全集**：它只對有該斜線指令的 agent 有效
（codex／grok pane 多半當未知指令，shell pane 更不會 —— shell 的結束是
`exit` 或 EOF），而且 agent 卡在子行程、vim、或已不讀 stdin 時送不進去。
硬卡住時的逃生順序是：`Esc` → 選單 `^C` → 選單 `^D` → 返回列表 `detach()`。

依 agent 切換片語清單：**這版不做**（YAGNI，且會變成要維護的對照表）。
snapshot 有 agent 欄位，日後要做隨時可加。

---

Ruling R46：`KeyBar` 的項目分**三類**，`onKey` 的型別不變髒。

```
.key(TerminalKey)   → session.press
.dismissKeyboard    → focused = false
.phrase / .moreKeys → 開 Menu
```

背景：「KeyBar = 只送 PTY 按鍵」這個模型早就被 `⌨` 打破（它改的是 focus）。
硬把 `.dismissKeyboard`、`.phrase` 塞進 `TerminalKey` 會讓 `InputEncoder`
出現編碼不出來的 case。
連帶要求：`PromptField` 的 **focus 與 draft 都要上提到 `TerminalScreen`**
（`@State private var text` 變成 binding），否則右格的片語寫不進輸入框、
`⌨` 也控制不了 focus。

第一層 icon 必須**不同語族**，讓人在打開之前就知道哪一族是草稿、哪一族是按鍵：
片語 `text.quote`、更多 `ellipsis.circle`（iOS overflow 慣例）。
程式裡叫 `MoreKeys`，不要叫 `Other`；VoiceOver「更多按鍵」。
兩個 Menu 都要有 section 標題（片語「填入指令」、更多「送出按鍵」），
且**列的文案帶動詞**：「填入 /clear」vs「送出中斷（^C）」。
這三層（icon 語族 + section 標題 + 動詞前綴）一起處理「兩顆相鄰的 Menu
語意相反、一個可逆一個不可逆」這個真實風險。

---

Ruling R47（使用者裁決「字要變大」；**15pt 是 agents 的建議值**，是 14 與 16
之間的折衷，使用者沒有指定數字 —— 真機看過若 42 欄讓 TUI 排版爛掉，改 14 只是
改一行常數，不必當成定案）：終端字級**固定 15pt**（`UIFont.monospacedSystemFont(ofSize: 15,
weight: .regular)`），在 `TerminalSession.init` 建 `TerminalView` 時一次設好，
**先於 `attach()` 的量測**。不提供執行期 A+/A−。
背景：使用者比對 moshi 後指出字太小。現況沒設字型，吃 SwiftTerm 預設 12pt
（`iOSTerminalView.swift:71`），手機上量到 53 欄。
**關鍵耦合**：字級決定欄數，欄數會回頭改變**開發機上那個 pane 的實際寬度**
（`attach()` 量測 → 送 resize → detach 時 `SizeRestorePolicy.onDetach` 還原）。
15pt 在最窄機（390pt 內容寬）約 42 欄、16 Pro Max 約 46–50 欄。
40 欄是軟地板：再窄，Claude Code／Codex 的權限框、路徑、diff 會開始爛。
不做 A+/A− 的理由：(a) 一人一機的 app，選一個讀得過的值比做控制項準；
(b) 沒地方放（右格已滿）；(c) 連線期間改字級 = 當下改 Mac pane 寬度，
誤觸代價比改 chrome 高；(d) `toggleSize` 已是看 Mac 原寬的逃生口。
在 `init` 設而非之後改，是為了避免「12pt 送一次 resize、改字級再送第二次」。
真機驗證看 header 的 cols×rows，不要在模擬器上憑感覺拍板。若 42 欄讓
Codex 權限框爛掉，降 14pt 只是改一行常數。

---

Ruling R48：終端正文前景色設為 **`#E5E5E5`**（`nativeForegroundColor`），
背景維持黑。**第一刀只動未上色正文，不動 ANSI 16 色盤、不改字重。**
根因（有數字）：SwiftTerm 的 `Color.defaultForeground` 是
`Color(red: 35389, green: 35389, blue: 35389)`，35389/65535 = **0.54**，
約 `#8A8A8A` —— 54% 灰畫在黑底上，WCAG 對比約 **6:1**。
（先前一度寫成 4:1，那是用灰階百分比粗估的錯誤數字；6:1 其實已過 AA，
問題是 OLED 黑底上的**觀感**仍偏暗，不是硬性不合規。結論不變。）這是「字看不清楚」的
真正主因，**跟字級是兩個獨立的修正點**，只放大字不會變亮。
選 `#E5E5E5` 而非純白：`#FFFFFF` on 黑是 21:1，OLED 上暗室會刺、長時間看
agent log 會暈。`#E5E5E5` 正是 SwiftTerm `Color.xtermColors[7]` 的 ANSI 白，
對比約 16–17:1，遠高於 WCAG AA，看起來是終端白而不是手電筒。
**不要呼叫 `configureNativeColors()`** —— 那會吃系統 label color，
跟 R49 的 `preferredColorScheme` 耦合，也比較可能落到真白。
不動 ANSI 盤的理由：SwiftTerm 預設是 `Color.terminalAppColors`（Terminal.app），
不是 VGA 那種暗藍，黑底上已經可用；整盤 16 色現在調沒有對照基準，
容易把使用者已在用的語意色（blocked 紅、working 黃）帶偏。
等 R47+R48 上真機後若仍明顯偏暗，再針對 palette 做第二刀。
不改字重的理由：moshi 看起來「重」很大一部分是它換了 JetBrains Mono + 近白。
若真機看完仍嫌薄，改 `.medium` 是一行，但**不該跟 15pt 綁同一個 commit**——
否則回饋「還是不對」時分不出是 size、灰階還是字重。

---

Ruling R49：深色模式用根視圖一行 `.preferredColorScheme(.dark)`，不建 token 系統。
**必須理解它管不到終端**：`.preferredColorScheme` 只改 SwiftUI chrome
（`.bar`、List、`PromptField` 的 `secondarySystemBackground`）。
SwiftTerm 的 `defaultForeground` / ANSI / `nativeForegroundColor`
完全不讀 SwiftUI 的 colorScheme。做完這條，終端正文仍然是 `#8A8A8A`。
三條平行、互不替代：R49 管 chrome、R47 管字級與遠端欄數、R48 管終端對比。

---

Ruling R50：**不做 herdr 自己的快捷鍵**（`ctrl+b` prefix 那一整層）。
herdr 是 tmux 式 prefix 模式（預設 `ctrl+b`）：`prefix+c` 新 tab、
`prefix+n/p` 換 tab、`prefix+1..9` 切 tab、`prefix+h/j/k/l` 移焦點、
`prefix+v` / `prefix+minus` 分割、`prefix+z` 放大、`prefix+q` detach…
裁決：這一層**手機上按不到，而且不是我們的缺陷**。app 是把 bytes 寫進
**某個 pane 的 PTY**，而 prefix 鍵是 Mac 上那個 herdr client TUI 攔截的，
不同 process。就算 bar 做得出 `ctrl+b`，送過去也只會進到 pane 裡的 agent。
手機換 pane 靠 app 自己的列表，這本來就是設計前提。
記在這裡是為了防止日後有人「順手補上 herdr 快捷鍵」。

---

Ruling R51：**不做黏著 Ctrl 修飾鍵**；日後若要送任意 `ctrl+字母`，
正確形狀是 **Ctrl 前綴 + 字母盤**（一次性選單），不是攔截下一個字元。
背景：各 agent 各有一組 `ctrl+字母`（Claude Code `^O`、Codex `^T`、
grok `^X`、通用 `^E`/`^R`/`^L`），bar 不可能一 agent 一顆鍵。
但 moshi 那種黏著修飾鍵在**我們的架構裡比在 moshi 更行不通**：
moshi 把鍵盤接到終端，Ctrl 黏著後攔的是按鍵事件；我們的鍵盤接在
PromptField 上（為了注音）。若 Ctrl 亮起、下一個字母從 PromptField 來：
(a) 注音鍵盤上沒有乾淨的「字母 O」，要先切 ABC 再切回來；
(b) 「下一個字」是組字中的注音、送出的整串、還是 `shouldChange` 的第一個
ASCII？三種都會踩到 IME；(c) 草稿裡若已有字，行為更難解釋。
正確形狀：點 Ctrl → 開 A–Z → 點字母送 `ascii & 0x1f` → 盤關掉，
不經過 PromptField、不切鍵盤、不跟注音打架。編碼抽純函式
`controlCode(for:) -> UInt8?`。**這版不做** —— 「更多」選單本版只有 `⇧Tab` / `^C` / `^D` 三項，
**不要把上面舉例的 `^O` / `^T` / `^X` 一併做進去**。日後長在同一個選單裡即可，
不必再動版面。`Ctrl+D` 永遠不准當字母項（見 R42）。

---

Ruling R52（知識保存）：以下協定事實是實測驗證過的，**入口改變或整顆不做時
仍不得遺失**。
- **CBT `ESC [ Z`**：Claude Code 的 Shift+Tab（循環權限模式）。實測驗證過。
  使用者 2026-08-24 決定主格不放，改入「更多」選單（R44）。
- **EOF `0x04`**：`^D`。曾用 `requiresConfirmation` + `DangerousKeyButton`
  長按保護；改為「更多」選單 + `confirmationDialog`（R42）。
- **DEL `0x7f`**：Backspace。macOS PTY 預設 erase = `^?`，readline／zsh
  與多數現代 TUI 的 `kbs` 都是 DEL，**不是 `0x08`**；也不要送
  `ESC [ 3 ~`（那是 Delete-forward，刪游標右側，是另一顆鍵）。
  本版整顆不做（R43），日後跟「插入但不執行」一起加。
- **DECCKM**：方向鍵在 application cursor key mode 下必須送 SS3（`ESC O A`）
  而非 CSI（`ESC [ A`），否則 agent TUI 選單不會動。這條未變，見 `InputEncoder`。
- **CBT 與 EOF 不受 DECCKM 影響**：只有四個方向鍵吃 introducer。改
  `InputEncoder.sequence(for:)` 的 switch 時不要「順手」把 `.shiftTab` / `.ctrlD`
  併進方向鍵那一組 —— 併了會送出帶 introducer 的亂碼。現行實作是對的。

---

Ruling R53：`TerminalSession.submit()` 維持 **文字 + `\r` 原子送出**，
不拆成「插入」與「執行」兩個動作。
背景：R43 討論「叫回舊指令後怎麼改」時，曾考慮讓送出鍵長按 = 只插入不執行。
裁決：不拆。送出是回覆 agent 的**主路徑**，每天按幾十次；為了偶爾要改 PTY
歷史行而讓它變慢、變模糊，代價不對稱。
**特別不要做成「長按送出鍵 = 只插入」** —— 這條 bar 上已經有一種「按住」
（方向鍵連發，R40），送出鍵再加第二種按住語意，使用者無法從外觀讀出
「這一下到底會不會執行」。
日後若真要做插入：在 `PromptField` 並排一顆**明確的**插入鍵（icon 與送出區隔，
例如 `plus.circle` vs `arrow.up.circle.fill`），送 `InputEncoder.text(normalized)`
不加 `\r`、不收鍵盤（還在改），VoiceOver 講清楚「插入到終端，不執行」。
不要做成長按、不要放進 `KeyBar`。
成本若錯：有人「順手」讓 ▶ 只插入，回 agent 這條主路徑會靜默壞掉 ——
使用者按了送出卻沒反應，而且看不出為什麼。

---

Ruling R54：工具列按鍵的**視覺形狀就是 hit 區域**：高 40pt、寬 ≥44pt，
去掉 `.bordered` 改 `.plain` + 自己畫圓角塊。
**禁止「視覺 40pt、再用 `.contentShape` 往外擴到 44pt」** —— 列間距只有 6pt，
上下各外擴 2pt 之後兩列的 hit 區域只剩 2pt 縫，幾乎貼在一起，正是誤觸溫床。
而且 SwiftUI 裡透明外框預設不吃點擊，一定要 `.contentShape(Rectangle())` 才穩，
漏寫就是真機偶發點不到、測試還看不見。
數字：方向區內部 spacing 8pt、右格 4pt、外 padding 水平 8／垂直 6。
HIG 的 44pt 是**寬**（拇指橫向）的下限；高 40pt 在 iOS 底列很常見。
去掉 `.bordered` 是單列排得下的前提 —— 它的內建 inset 正是原本十顆鍵需要
532pt 的主因。
成本若錯：為了「符合 HIG」去外擴 hit 區，反而讓相鄰鍵的誤觸率上升。

---

Ruling R55：兩個選單的觸覺回饋。
- 填入片語、送出 `⇧Tab`、送出 `^C` → `.light`
- **EOF 確認之後 → `.warning`**（`UINotificationFeedbackGenerator`）
`.warning` 那一下是「我真的送了一個不可逆的鍵」的回饋，看起來像 polish，
拿掉就少一道確認感。方向鍵的 haptic 規則見 R40（按下震一次、repeat 不震）。

---

Ruling R56：本輪的測試範圍。**測佈線與政策，不測像素。**
要測：
- 主格目錄（四方向 + `Esc`/`Tab`/`↵` + 片語/更多/收鍵盤）；**主格沒有
  `^C`/`^D`/`⇧Tab` 的獨立入口**
- `allowsRepeat` 只有四個方向
- `MoreKeys.needsConfirmation` 只有 `.ctrlD`
- 「更多」選單的內容與順序；`MoreKeys.needsConfirmation` 只有 `.ctrlD`
- 片語清單字串（`/usage` 不是 `/usuage`）、破壞性三個排最後、
  套用後**只改 draft、channel 沒有訊息**、非空草稿被整行取代
- 收鍵盤：focus 變 false 且**不觸發** `onSubmit`
- `terminalView.font.pointSize == 15`、前景色為 `#E5E5E5`（讀 public API）
- 既有的 DECCKM / CBT / EOF 編碼、`submit()` 換行轉空格、detach 守衛當回歸

**XCTest 測不到、只能靠真機驗的**（實作時已確認，不要為了「有測試」硬寫）：
- **`Menu` → `confirmationDialog` 的接線**。一般 XCTest 打不開 SwiftUI `Menu`，
  所以「有人把 `pendingConfirmation = item` 改成直接 `onKey(.ctrlD)`」
  **不會有任何測試變紅**。政策層（`needsConfirmation`）鎖得住，接線層鎖不住。
  `moreKeysMenu` 上留了警告註解，真機驗收必須實際走一次
  「更多 → EOF → 出現對話框 → 取消不送 / 確認才送」。
  （已知坑：Menu 關閉的同一幀 present 對話框可能不出來。若真機沒跳框，
  把 `pendingConfirmation = item` 包成 `Task { @MainActor in … }` 等 Menu 收掉再設。）
- **`TerminalScreen.onPhrase` 沒有碰 session**。那是一行 closure，靠 review 看，
  不要為它再抽一層純函式包裝 `Phrases.apply`。

寫這一段的理由跟 `TerminalScreenGestureHostingTests` 開頭那段 M2 記錄一樣：
**寧可寫明「這條沒測到」，也不要留一個看起來有測、實際上永遠綠的斷言。**

**不要測**：膠囊圓角與間距、SF Symbol 名稱、倒 T 的第幾列第幾欄、
`.preferredColorScheme`、repeat 的 400ms/100ms 計時、haptic、
15pt 在某個寬度下是幾欄（環境相依）、以及在 UIKit 樹上找 SwiftUI overlay
是否存在（那種斷言會假綠）。**本輪不開 XCUITest。**

---

Ruling R57（使用者裁決，推翻 R43）：**做 `⌫`（Backspace）**，送 DEL（`0x7f`），
放在左膠囊的**左上角**，可按住連刪。

使用者原話：「我還需要 delete 文字的功能（claude 按 tab 會出現快速文字，
我現在沒辦法消除），按鈕就放在方向鍵的右上角有個空位」，其後改口
「改放在左上角空位」。

**為什麼推翻 R43 不算反覆**：R43 砍掉 `⌫` 的前提是使用者當時的判斷 ——
「既然不能在 shell 行內插字，刪字沒意義」。Tab 補全這個情境不同：
**文字是 agent TUI 自己塞進去的**，不需要我們能插字，但需要能刪。
沒有這顆鍵，按下 Tab 之後就進入一個出不去的狀態 —— 那是死路，不是不便。
前提變了，結論跟著變。

**位置的已知風險（沒有消除，只有緩解）**：
`⌫` 的右鄰是 `↑`、下方是 `←`，兩個都是會連按的方向鍵，而**刪字的破壞是
靜默的** —— 不像 `^C` 會看到中斷，刪掉一個字元可能過幾秒才發現。
先前否決這一格用的正是這個理由。使用者指定了位置，所以改用距離緩解：

- `⌫` 那一格後面的間距從 8pt 加大到 **18pt**（`KeyBar.spacingAfter`）。
  這是**唯一**擋在「連按方向鍵手指漂移」與「靜默刪字」之間的東西，
  不要為了版面整齊調回 8pt。
- 圖示 `delete.left`，**刻意不用紅色** —— 紅留給 EOF。`⌫` 只刪一個字元，
  跟結束 session 不是同一個量級；同一種警示色用在兩處會讓紅色貶值。

**左上角與右上角的風險其實對稱** —— 我原本以為右上角只有一個鄰居（`↑`），
那是錯的：右上角的鄰居是 `↑` 與 `→`，左上角是 `↑` 與 `←`，兩邊都緊鄰 `↑`，
第二個鄰居都是低頻方向鍵。所以放哪一角沒有明顯較安全的一邊，
**不必為了風險把使用者指定的位置對調**。

**倒 T 只剩右上角一個負空間，那一格不准再填。** 兩個角都填掉，左手看到的
就是一塊 3×2 鍵盤而不是方向盤，倒 T 的可讀性完全消失（見 R38）。

**可以連按**（`allowsRepeat` 含 `.backspace`）：刪長參數時連刪是剛需，
而且沒有 repeat 使用者會**狂點**，狂點反而更容易漂移到隔壁的 `↑`／`←`。
代價是誤觸的後果從「刪一個字」變成「刪一串」—— 這個取捨是刻意的。

**編碼是 DEL `0x7f`，不是 BS `0x08`，也不是 `ESC [ 3 ~`**（Delete-forward，
刪游標右邊，是另一顆鍵）。理由見 R52。跟 CBT／EOF 一樣**不受 DECCKM 影響**，
只有四個方向鍵吃 introducer。
若真機上某個 agent TUI 對 `0x7f` 沒反應，再對那個 pane 試 `0x08` ——
那是實測修正，不是規格預設，編碼測試鎖 `0x7f`。**不要預先雙送**。
（Claude Code 的 prompt 不是 readline 而是它自己的 TUI buffer，Tab 補全是
往那條 buffer 插字；它吃的是終端進來的鍵，而 macOS PTY 的 Backspace 就是
DEL，所以預期 `0x7f` 有效 —— 但這條路徑沒有實際對過原始碼，真機驗收第一項
就是驗它。）

**連帶修掉的一個陷阱**：左膠囊的圖示／標籤查詢函式原本有 `default:` 分支
（回傳 `questionmark`），那表示日後有人在左膠囊放新鍵時**編譯不會擋、
真機才會看到問號**。改成 exhaustive switch，列滿所有 `TerminalKey`。
同理 `directionRows`／`directionKeys` 改名為 `leftRows`／`leftKeys` ——
它們現在裝著非方向鍵，舊名字會讓人以為那一格也該畫箭頭。

R43 的其餘結論**仍然有效**：不做 `^U`／`^W`／`^A`／`^E`（`⌫` 按住連刪
已經涵蓋「清掉整行」的需求，多一顆就多一個誤觸點），也不拆 `submit()`
的插入與送出（R53）。所以「在行中間插入或改字」這件事**這版仍然做不到**。

---

Ruling R58：`submit()` 的文字與 Enter **必須分兩則訊息送**，中間隔
`submitEnterDelay`（目前 80ms）。**不要為了少一次往返把它們合併回去。**

症狀（使用者真機實測，Claude Code pane）：按下送出之後，文字確實落在輸入行，
但**游標跳到下一行、還要再按一次 Enter 才會送出**。片語與手打的 prompt 都一樣。

根因：原本是 `InputEncoder.text(normalized + "\r")` 一則送完，文字與 CR 在
同一次寫入抵達。agent TUI 會把「短時間內一大塊字元」判定成**貼上**，
尾端那個 CR 於是變成貼上內容的一部分（插入換行），而不是一次按鍵（送出）。

佐證：herdr 自己的 CLI 也這樣處理 —— `herdr agent prompt` 的說明明確寫著它
「送出文字後隔一小段延遲才送編碼過的 Enter」，並且會參考該 pane 的
bracketed-paste 狀態。若單純串接有效，它不需要這樣做。

**這也修正了 R31 的一個誤推廣**：R31 當初實測「一則 `terminal.input` 內含
`\n` 等同送出多次 Enter」，那是在 **shell pane** 上做的。Shell 不開
bracketed paste，行為與 agent TUI 不同。舊實測的結論不能直接套到 TUI 上。
R31 把多行折成空格的處置**維持不變**（那是另一個問題），但它的理由陳述
不該再被當成「所有 pane 都如此」的通則。

`submitEnterDelay = 80ms` 是**經驗值，不是從規格推導出來的**。真機若仍需要
再按一次 Enter，**先調大這個數字**再考慮換做法。

下一步（若延遲版本在某些 TUI 上仍不夠）：用 bracketed paste 標記把文字包起來
（`ESC[200~` … `ESC[201~`），Enter 仍另外送。`terminal.bracketedPasteMode`
是 SwiftTerm 現成的公開狀態（`Terminal.swift:478`），跟我們已經在讀的
`applicationCursor`（DECCKM）同一個機制 —— 所以是**偵測不是猜**，
R31 當初拒絕 bracketed paste 的理由（「猜錯會顯示亂碼」）在這個前提下不成立。
那條路順帶能解除 R31 把多行折成空格的限制，讓多行 prompt 真的送多行。

**新增的守衛**：`submit()` 中間現在有一個 `await`，使用者可能在延遲期間就
返回列表。睡醒之後必須**重新檢查 `detached`**，否則會對已經 release 的 pane
補送一顆 Enter —— 那顆 Enter 會落到下一個接手的人身上，或在 agent 那邊
變成一次莫名其妙的空送出。這是 async 邊界之後要重驗守衛的標準情況。

---

Ruling R59（使用者裁決）：workspace section 可摺疊，**只把「被摺疊的」存起來**，
預設展開，狀態存在 `UserDefaults`（`WorkspaceCollapseStore`）。

使用者原話：「spaces 工作區的清單有點長，能否改為可縮合/展開的模式
（預設展開，若有點縮合，要記住設定）」。

**只存被摺疊的、不存展開的**，這個方向有三個實際好處：
- 「預設展開」不需要任何資料 —— 空集合就是全部展開
- 新建的 workspace 自動展開，不必在建立時寫入任何東西
- 使用者通常只摺疊少數幾個，集合小

反過來存「展開的那些」會讓每個新 workspace 都得先寫一筆，**漏寫就變成摺疊**，
是個安靜的錯誤。

**銷帳而不是 TTL**：workspace 會被刪除，它的 id 若留在 `UserDefaults` 裡會
永遠累積。每次收到新 snapshot 就把不存在的 id 清掉（跟 `ScrollDebtStore`
對消失的 pane 銷帳同一招）。不要用 TTL —— 摺疊狀態沒有「過期」的概念，
使用者摺起來的東西一年後打開也該還是摺著的。
**但空 snapshot 不可以 prune**：剛連上還沒收到資料時 groups 是空的，
那時 prune 會把整份設定清光。這條寫成測試
（`testPruneWithEmptySetWipesEverything`）與呼叫端的 `guard !ids.isEmpty`。

**版面不換 listStyle**：`Section(isExpanded:)` 是為 sidebar／inspector 準備的，
在 iPhone 上換成 `.sidebar` 會讓整份列表變樣；`DisclosureGroup` 塞進
`.insetGrouped` 會多一層 chevron 跟現有 section 標題打架。改用自訂 header
（一顆 `.plain` 按鈕 + 旋轉的 chevron），外觀幾乎不變。

**摺疊是不畫內容，不是把 group 拿掉** —— header 必須永遠在，否則使用者摺起來
之後就再也找不到它了。摺疊時在 header 右側顯示 agent 數量，那是內容被藏起來
之後唯一還看得到的線索。

**這是 UI 偏好，不是 snapshot 的一部分**：刻意不塞進 `SnapshotPoller` 或
`WorkspaceGroup`。那兩個是遠端狀態的鏡像，混進本地偏好之後「這個值是誰決定的」
就說不清楚了。

---

Ruling R60（使用者裁決）：卡片顯示 agent 別名（`AgentInfo.name`）。

**資料早就在我們手上**：`herdr api schema` 顯示 `SessionSnapshot.agents` 的
元素型別是 `AgentInfo`，而 `AgentInfo` 有 `name`（`["string", "null"]`）——
就是 `herdr agent start <name>` 與 `herdr agent rename` 設的別名。
`SnapshotParser` 只是沒讀這個欄位。

**第一行維持 `terminal_title_stripped`，別名只進第二行**（`別名 · kind · status`）。
對調的話，正在跑的中文任務會被「這是哪一格」擠掉 —— 而前者才是使用者掃列表時
真正在找的東西。

**`name` 是 optional**：缺 key、`null`、整串空白都當成沒有別名
（`herdr agent rename` 允許清空，清空後畫面不該出現前面缺一塊的空洞）。
這跟 `agent_status` 的契約**不同** —— 那個缺了就該讓整份解析失敗，別名不是。

**刻意不讀 `PaneInfo.label`**：那是 `rename_pane` 設的 pane 標籤，
跟 agent 別名是兩個不同的東西。一起顯示會讓卡片出現兩個「名字」，沒人分得清。

第二行的文案抽成 `SnapshotParser.subtitle(for:)` 純函式 —— 寫在 view 裡的
一行字串分支最容易在改版時被靜默改壞。fixture 只給一筆加 `name`、其餘維持沒有，
兩條路都要有真實資料覆蓋。

---

Ruling R61（使用者回報的事故）：連線死掉時**畫面上必須有復原路徑**，
而且錯誤訊息不准是光禿的英文 enum case 名。

事故：使用者放置一段時間後，列表頂端出現一條橘色警告，內容只有 **`notFound`**。

根因：那是 **`ChannelPipelineError.notFound`**（NIOCore，「ChannelHandler was
not found」）。連線閒置死掉之後 pipeline 上的 handler 被拆掉，`SnapshotPoller`
每 3 秒拿著它去 `run()` 就得到這個錯誤，而 `refreshOnce()` 的 catch 是
`lastError = String(describing: error)`，直接把 enum case 名畫到畫面上。

兩個缺陷，第二個比較嚴重：
1. 訊息對使用者沒有任何意義
2. **沒有任何復原路徑** —— `SnapshotPoller` 的 runner 是 `RootView` 建構時
   傳進去的 `SSHTransport`，死了之後列表畫面無法重建它。唯一會重建的路徑是
   背景超過 5 分鐘回前景，所以使用者只能把 app 殺掉重開。

### 復原路徑：按鈕 +（有條件的）下拉，**不做自動重連**

- **按鈕**：錯誤區塊在 `canReconnect` 時附一顆「重新連線」，走既有的
  `reconnectAfterBackground`（那是唯一能換掉死 runner 的路 —— 列表自己拿不到
  `AppConfiguration.credentials()`）。`RootView` 的 `onBackgroundTimeout`
  因此改名為 `onReconnect`：現在有自動與手動兩個觸發點。
- **下拉**：只有在**確定**連線已死時才升級成重建，否則維持 `refreshOnce()`。
- **不做「連續失敗 N 次自動重連」**：憑證快取 5 分鐘過期，自動重連會在使用者
  只是盯著列表、什麼都沒按的時候彈出 Face ID —— 那比 `notFound` 更惱人。
  也跟 R21「不做無限重連」打架。

### `canReconnect` 與 `isTransportDead` 是**兩個**旗標，不要合併

- `canReconnect`：要不要給按鈕。未知錯誤 = **是**（使用者可能就是想重連）
- `isTransportDead`：我們**確定**連線死了。未知錯誤 = **否**

差別在下拉：那是使用者的「刷新」手勢，把它升級成重建 transport 會跳 Face ID。
為了一個我們根本不確定原因的錯誤（例如 snapshot 解析失敗）就彈生物辨識，
是不能接受的。按鈕是明確的意圖，那時彈才合理。

### 錯誤分類：兩層，刻意不追求窮舉

NIO / NIOSSH 的錯誤型別很多，任何對照表都會漏。已知的幾類給完整中文；
**其餘保留原文但一定補一句可行動的中文**在前面。光禿的 enum case 名
不准單獨出現在畫面上 —— 這條有負向測試（塞一個沒見過的 error，結果必須
以中文開頭且不得等於原文）。

**用型別判斷，不要用字串比對**：`KeychainError.notFound` 與
`ChannelPipelineError.notFound` 的 `String(describing:)` **都是 `"notFound"`**，
但處置完全相反（一個要重新匯入金鑰，一個要重連）。這條也有測試，
而且測試本身先斷言「這兩個字串確實相同」當作前提。

`HerdrRemoteApp.describe` 改用同一個函式 —— 啟動失敗畫面原本也是只攔 host key、
其餘 `String(describing:)`，是同一個毛病的另一個發生地。

### 還沒處理：連線為什麼會閒置死掉

前景列表每 3 秒 poll，理論上不該閒置。比較可能是進終端畫面／短暫背景時
列表 poller 停了，SSH 被 NAT／Tailscale 收掉，而回前景時還不到 5 分鐘、
`reconnectAfterBackground` 沒觸發。keepalive（TCP keepalive 或定期無效 snapshot）
是另一個題目，要先量 herdr／sshd 的 idle timeout 才不會瞎猜。
**這一輪只給自救路徑**，keepalive 列為 follow-up。

---

Ruling R62（使用者裁決；**修正 R60 的一個誤解**）：卡片第二行是
**`[別名 ·] kind · paneID · status`**。

R60 我把「認出這是哪一格」實作成只顯示**別名**（`AgentInfo.name`）。
使用者看了真機截圖後指出那不是他要的：

> 「我目前手機上看到的沒有 pane 的 `w1:p1` 這個名稱，我需要的是這個」

他更早講過動機：「這樣我比較好指定各 session 相互對話」。**定址用的 handle 是
pane ID**（`herdr agent prompt w1:p8 …`），不是別名 —— 別名只有取過名的
agent 才有，大部分 pane 是 `null`。

**R60 沒有被推翻**：別名可以顯示、缺了不該讓 parse 失敗，那些結論仍然成立。
錯的只是「把定址需求實作成別名」這一步。保留 R60 原文、另開這一條，
是為了讓後人看得懂第二行為什麼曾經只有別名（跟 R43 → R57 同一招）。

**順序是使用者指定的**：agent 資訊（別名、kind）→ pane ID → 狀態。

```
ios-claude · claude · w1:p1 · working     ← 有別名
codex · w1:p8 · idle                      ← 沒別名
```

- **別名與 kind 都保留**，不為了省字砍掉 kind。別名不一定看得出種類 ——
  `demo-project` 這種名字看不出是 claude、codex 還是 grok。
- **狀態放最後**：它每幾秒就變，放前面會讓眼睛每次掃列表都先讀到會動的東西。
- `paneID` 是這一行裡**唯一保證出現**的識別碼。

**討論中被否決的一個提案**：grok 建議 pane ID 放最前面，理由是
「`lineLimit(1)` 截斷會切掉尾巴，handle 要在最前才保得住」。
**那個前提不成立** —— `SessionListView.row` 的副標題**沒有設 `lineLimit`**，
太長會換行不會截斷。記在這裡是因為：**若日後有人替副標題加上 `lineLimit(1)`，
這個否決的理由就會反轉**，那時 pane ID 應該移到最前面。

---

Ruling R63（釐清，不是新功能）：**pane ID 在不同的 herdr server 之間各自獨立。**

這一輪踩到的實際混淆：我在**這台 MacBook Air** 的 herdr 上執行
`herdr agent rename w1:p1 ios-claude`，然後預期使用者手機上會看到別名 ——
不會。app 連的是**開發機**（`herdr-host.example.ts.net`），那是另一個
herdr server，`w1:p1` 在兩邊指的是完全不同的 pane。

所以：
- 手機上看到的 pane ID 與別名，全部來自**開發機**那份 snapshot
- 在 Air 上改任何 herdr 狀態，對手機畫面沒有任何影響
- 要讓手機上某張卡片顯示別名，`herdr agent rename` 必須在**開發機**上執行

這條記下來是因為兩台都跑著 herdr、pane ID 格式又完全一樣，很容易看著同一組
字串以為是同一個東西。

---

Ruling R64（使用者裁決，真機驗收後）：`^D` **整個移除**；
`/exit`／`/clear`／`/compact` 從片語選單搬到「更多」選單，
**排在最上方、紅字、選了直接送出**。

真機驗收結果：R57（`⌫`，`0x7f`）與 R58（送出分兩則）**都通過** ——
Tab 補全的文字刪得掉、送出不必再按第二次 Enter。**`^D` 沒有作用**。

使用者原話：「^D 目前沒作用，可取消；我想把 `/exit` `/clear` `/compact`
直接放在 ^C shift+tab 的清單內，但放上最上方用紅字，選擇完直接送出，
目前的操作手法不會誤觸」。

### `^D` 移除，連帶 `TerminalKey.ctrlD` 一起刪

沒有 UI 入口的 enum case 是死碼（E1 的 (c) 方案）。`TerminalKey.ctrlD`、
`InputEncoder` 的 `0x04` 分支、對應測試一併刪除；EOF 的序列知識留在 R52。
`MoreKeys.needsConfirmation` 與 `KeyBar` 的 `confirmationDialog` 整套退場 ——
現在這個選單裡沒有任何需要額外確認的項目。

**「沒有作用」的原因未查明**，兩種可能的知識價值不同：
- (a) `confirmationDialog` 根本沒跳出來 → 那是 SwiftUI「Menu 關閉同一幀
  present」的已知坑，代表 R42 的手段實測失敗
- (b) 對話框有跳、確認後 `0x04` 送出去但 agent TUI 不吃 → 那是選錯鍵，
  跟 dialog 無關

產品上已經移除，所以不影響使用者；記在這裡是因為日後若要再做 EOF 或任何
「Menu → 對話框」的流程，這兩個分支要先分清楚。

### 這推翻了 R45 的一半與 iOS 慣例

**R45 對剩下的片語仍然有效**（填草稿、按 ▶ 才送）—— 被推翻的只是
「這三個不可逆的指令也走填草稿」。搬走之後片語清單只剩安全的六個，
`Phrases.Item.isDestructive` 因此變成永遠 `false`，一併移除（沒有 `true`
的分支就是死碼）。

**破壞性項目排在最上面**違反 iOS 慣例（通常排最後），也違反先前 R42／R45
的推理。使用者的論證是「要先點開選單才選得到，二層選單本身就是保護，
目前的操作手法不會誤觸」。

**代價（刻意接受，不是沒想到）**：
- 這三項從「填草稿可反悔」變成「選了立刻生效」，`/clear` 選錯一次
  agent 的上下文就沒了
- 它們就在手指展開選單後**最先碰到**的位置
- 唯一剩下的保護是「要先點開選單」，加上紅字與送出後的 `.warning` 觸覺

agents 對「放最上方」的保留意見是：紅字與位置本來就是為了防**選錯列**，
而不只是防誤觸。使用者是每天在用這個東西的人，位置照他說的做。
有一條測試專門鎖住這個順序（`testDestructiveCommandsAreAtTheTopNotTheBottom`），
註解寫明「日後某個『順手照 iOS 慣例修正』的改動會翻掉它 —— 那不是修正，
是推翻使用者的決定」。

### `MoreKeys.Item` 現在混兩種動作

```swift
enum Action { case key(TerminalKey); case command(String) }
```

`.command` 走 `TerminalSession.submit()`（文字與 Enter 分兩則，R58），
不是硬塞進 `TerminalKey` —— 那個 enum 的契約是「能被 `InputEncoder` 編成
位元組」，一行 `/clear` 不屬於按鍵。指令字串**不得自帶換行**（有測試），
理由同 R53／R58：CR 一律由 `submit()` 分開加。

---

Ruling R65：修掉 `SnapshotPollerTests.testStopPreventsFurtherPolls` 的間歇性失敗。

長期紅了又綠的那一條（在 MacBook Air 上單獨跑 5 次全過、整套跑就紅），
根因在 `docs/testing-on-another-mac-issues.md` 已經分析過，這次順手修掉：

- `sleep(60ms)` 剛好是 `interval(20ms)` 的**整數倍**，第 4 次 tick 正好落在
  觀測點上
- `FakeCommandRunner.run` 是 **nonisolated async**，從 MainActor 呼叫它會跳離
  MainActor，於是「迴圈已通過 `isCancelled` 檢查、正要記錄這一次呼叫」與
  「測試讀取 count」之間打開了一個窗口

**不是 `stop()` 壞了**：產品契約是「`stop()` 之後不再**排**新的 poll」，
不是「已在飛行中的呼叫會被瞬間抹掉」——`SnapshotPoller.stop()` 的註解本來
就寫明取消不保證立刻中斷。

修法：`stop()` 之後**先睡 20ms 讓 in-flight 落地再取基準**，然後斷言
「基準之後不再增加」。**不要**把 60ms 改成 50ms —— 那只是把邊界推遠，
race 還在。修完連跑三次全套皆綠。

---

Ruling R66（使用者裁決）：加一個設定頁，讓使用者能**換 SSH 金鑰**、
**忘掉 host key**，並看到這個 repo 的資訊。

起因：使用者問「是不是應該加個設定頁，讓使用者可以換 SSH key」。查證後確認
這是真缺口 —— `needsKeyImport = true` 只在「首次啟動（Keychain 沒金鑰）」與
「連線失敗畫面的按鈕」兩處被設定，**連線正常時完全沒有換金鑰的路徑**。
要換得先把連線弄壞，或刪掉整個 app 重裝（那會連釘選的 host key 一起失去）。

### 兩個實作陷阱（都不會有編譯錯誤）

**1. `transport` 壓過 `needsKeyImport`。** 根層級原本是
`if let transport { … } else if needsKeyImport { … }`，所以在連線正常時把
`needsKeyImport` 設成 `true`，**畫面不會切到匯入頁** —— 使用者會覺得那顆按鈕
壞了。換金鑰必須**先把 `transport` 放掉**。

這個優先順序因此抽成純函式 `RootScreen.decide`，並有測試守著
（`testKeyImportIsHiddenWhileTransportExists`）。負向驗證做過：把前兩個分支
對調，那條測試立刻變紅。

**2. `KeyImportView` 原本沒有取消路徑**（它是為首次啟動設計的，只有「儲存」）。
從設定頁進去之後反悔會卡在匯入頁，而連線已經斷了。

改成 optional `onCancel`：首次啟動傳 `nil`（不顯示取消 —— 那時沒有合法的
下一頁可去），設定頁進來傳非 `nil`（取消 → 重新連線）。**同一個 view 兼顧
兩種情境**，不拆兩個 —— 拆了會把「貼上、校驗、寫 Keychain」那條路複製一次。

**取消絕不刪掉 Keychain 裡的舊金鑰、也不清憑證快取。** 只有「儲存」成功才會
動它們。反悔的人應該原封不動回到原狀。

### 「忘掉 host key」放進設定頁，但要對話框講清楚後果

在這之前唯一的出口是「刪掉整個 app 重裝」，那更粗暴、還會連私鑰一起弄丟
（README 原本就是這樣寫的，而且那句話其實不準：同 bundle id 重裝之後
Keychain 項目常常還在。R66 之後 README 已改成指向設定頁）。

`HostKeyStore.clear(host:)` 是**唯一**能讓 TOFU 重來的入口，刻意做成顯式 API。
`decide()` 在 mismatch 時仍然**絕不覆寫** —— 那條規則沒有放寬，只是多了一顆
使用者必須明確按下的按鈕。

對話框寫的是**後果**而不是「確定嗎」：下次連線會無條件信任當時回應的那台
主機；若當下有人在中間，等於主動接受；**不會**刪掉 SSH 私鑰。按之前也顯示
目前釘選的指紋（縮寫），讓使用者知道自己在丟什麼。

### 連線資訊唯讀，不做可編輯

設定頁顯示 host / username / herdr 路徑，用途是除錯「我現在連到哪一台」。
**刻意不做成可編輯** —— 那三個是建置期由 `Config/Local.xcconfig` 決定的，
做成可編輯只會讓人以為改了就生效，實際上寫不回 xcconfig。

這三個值不是機密（本來就在裝置的 Info.plist 裡），但**截圖會洩漏你 tailnet
上的哪一台機器**。README 的安全性一節有提醒拿去開 issue 前先遮。
**絕不顯示私鑰，也不顯示完整的 host key**，指紋縮寫可以。

### repo 資訊

版本與 build 從 `Bundle` 讀，**不寫死** —— 寫死一定會跟 Info.plist 脫節。
GitHub 連結是 Swift 常數，**不放 xcconfig**：xcconfig 把 `//` 當成註解起頭，
`https://` 會被截掉。它也不是每個人不同的祕密，fork 的人改那一行就好。

**不放 DECISIONS.md 的連結**（使用者裁決）—— 那是給改程式碼的人看的，
不是 app 使用者會在設定頁裡想點的東西。要看的人已經在 GitHub 上了。

### 明確不做

多主機清單、可編輯的連線設定、把 DECISIONS.md 打進 app bundle 做內建瀏覽、
以及設定頁裡指向 DECISIONS.md 的連結。
