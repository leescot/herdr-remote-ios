# HerdrRemote

[English](README.md) ｜ [**繁體中文**](README.zh-TW.md)

在 iPhone 上遠端操作跑在 Mac 上的 coding agent。

[herdr](https://herdr.dev) 把終端組織成 workspace / tab / pane，並辨識 pane 裡的
coding agent（Claude Code、Codex、grok…）。這個 app 透過 SSH 連到那台 Mac，
讓你在手機上看 agent 的即時畫面、回覆它的提問、切換權限模式。

主要用途是**離開座位時**回覆正在等你的 agent —— 不是在手機上寫程式。

在手機上可以：

- 一覽所有 workspace 裡的 agent 與它們的狀態（blocked／working／done／idle），
  有 agent 開始等你回應時震動提醒
- 進到任何一個 pane 看它的即時畫面，往回捲讀之前的對話
- 用注音打中文回覆，或從片語選單填入常用的斜線指令
- 送方向鍵、`Esc`、`Tab`、`Enter`、`^C`、`Shift+Tab` 給正在跑的 agent TUI

**這不是通用的 SSH 終端** —— 沒有 shell，不能跑任意指令，只能操作已經在
herdr 裡的 agent。要一台手機上的 SSH client 的話，Blink 或 Termius 是對的工具。

> **個人實驗性質的 MVP。** 為自己方便而做，功能陽春，沒做過安全稽核。
> 你要把一把能登入自己 Mac 的 SSH 私鑰放進去，建議先看
> [安全性](#安全性)那節再決定。

---

## 需要什麼

| | |
|---|---|
| 一台 Mac（遠端） | 跑著 `herdr` **0.8 以上**（protocol 19）與 sshd |
| 網路 | 手機能連到那台 Mac 的 22 埠。**不一定要 Tailscale**，見下方 |
| SSH 金鑰 | 一把 ed25519 金鑰 |
| 一台 Mac（建置用）+ Xcode 16 以上 | **沒有預編好的版本可以下載** |
| XcodeGen | `brew install xcodegen` —— `.xcodeproj` 是產生物，不進版控 |
| iPhone | iOS 18.0 以上 |

建置用的 Mac 可以就是遠端那台。

### 網路：需要 Tailscale 嗎？

**不需要。** app 做的是標準 SSH —— 它連的是 `HERDR_HOST` 這個**字串**，
不管那是 Tailscale 的 MagicDNS 名稱、區域網路 IP、`.local` 名稱還是公開網域，
程式碼完全一樣。SSH 金鑰跟 Tailscale 也毫無關係。

真正需要的只有兩件事：**手機連得到那台 Mac 的 22 埠**，以及**公鑰在
`authorized_keys` 裡**。

| 做法 | 評價 |
|---|---|
| **同一個 Wi-Fi** | ✅ 可以，不用裝任何東西。`HERDR_HOST` 填 Mac 的區域 IP 或 `你的-mac.local`。<br>**限制**：出門就連不上；DHCP 可能換 IP，`.local` 在某些網路上會被擋 |
| **[Tailscale](https://tailscale.com) 或其他 WireGuard 類方案** | ✅ 推薦，理由見下 |
| **路由器 port forwarding ＋ 公開 IP／DDNS** | ⚠️ 可行，但**等於把 sshd 開到整個網際網路上**，會立刻開始收到暴力破解嘗試 |

**為什麼推薦 Tailscale**，三個具體理由：

1. **不必開任何對外的埠。** 你的 sshd 只在那個私有網路裡可見 ——
   對公開網際網路來說，那台 Mac 的 22 埠根本不存在。這跟 port forwarding
   是本質差別，不是程度差別。
2. **位址是穩定的名字，不是會變的 IP。** MagicDNS 名稱
   （`your-mac.tailnet-name.ts.net`）跟著裝置走，不管它換到哪個網路、
   拿到什麼 IP 都一樣 —— 而 `HERDR_HOST` 是**建置時寫死**的，
   位址一變你就得重新建置。
3. **在哪裡都一樣。** 家裡、公司、手機網路、別人的 Wi-Fi，不用改任何設定，
   也不用先連 VPN 再連 SSH。

換句話說，推薦它不是因為 app 需要它，而是因為另外兩個選項各有一個很難接受的
代價：Wi-Fi 那個出門就廢，port forwarding 那個是把 sshd 交給全世界。

**簡單的判斷**：只在家裡／辦公室用 → 同一個 Wi-Fi 就夠。
想在外面用 → 選 VPN 類方案。

### 開發環境：Xcode

需要 **Xcode 16 以上**（專案用 Swift 6.0，deployment target iOS 18.0）。
從 Mac App Store 或 [developer.apple.com/download](https://developer.apple.com/download/all/)
安裝。裝完之後還有**三個容易漏掉的步驟**：

```bash
# 1) 讓命令列工具指向 Xcode 而不是 Command Line Tools
sudo xcode-select -s /Applications/Xcode.app

# 2) Xcode 16 起，模擬器 runtime 是分開下載的
xcodebuild -downloadPlatform iOS

# 3) 【Xcode 26 起】Metal Toolchain 也被拆成分開下載的可選元件
#    （約 688 MB，不需要 sudo）。SwiftTerm 有 .metal shader，
#    沒裝的話模擬器與真機建置都編不過。Xcode 16/17 內建，可跳過
xcodebuild -downloadComponent MetalToolchain
```

第 3 步特別容易踩到，因為失敗的樣子會誤導人：輸出是 `** TEST FAILED **`
但**找不到任何測試數字** —— 一個測試都還沒跑，在建置階段就掛了。

Xcode 加上模擬器 runtime，磁碟大約要留 **40 GB** 以上。

### Apple 開發者帳號：免費的就夠

這個 app **不需要付費會員資格** —— 它沒有用到任何需要付費才能開通的
capability（推播、App Groups、CloudKit、Sign in with Apple 那些都沒用到），
只用 Face ID 與預設的 Keychain 存取。

|  | 免費 Apple ID | 付費會員（US$99／年） |
|---|---|---|
| 跑模擬器 | ✅ **連登入都不用** | ✅ |
| 裝到自己的 iPhone | ✅ | ✅ |
| **憑證效期** | **7 天**，過期後 app 打不開，要重新從 Xcode 安裝 | 約 1 年 |
| **同時安裝的自簽 app 數** | **最多 3 個** | 100 台裝置／每種裝置類型／每年 |
| TestFlight／給別人裝 | ❌ | ✅ |

「7 天」是從**建置**那一刻算的，不是從安裝算的；過期的症狀是點開 app 立刻閃退，
沒有任何錯誤訊息。app 的資料（Keychain 裡的私鑰、記住的 host key、摺疊狀態）
**不會**因為重簽而消失，所以不用重新匯入金鑰。

**真正的門檻不是帳號，是你必須有一台 Mac 來建置。**

---

## 安裝

### 1. 遠端那台 Mac

```bash
brew install herdr
herdr status                      # server: running

# 系統設定 → 一般 → 共享 → 遠端登入，打開
sudo systemsetup -getremotelogin  # Remote Login: On

which herdr                       # 記下這個絕對路徑，等一下要填
```

同時記下**手機要用什麼位址連到這台**（見上面的[網路](#網路需要-tailscale-嗎)）：
同一個 Wi-Fi 就用區域 IP 或 `.local`，有 Tailscale 就用 MagicDNS 名稱。

### 2. SSH 金鑰

在**建置用的那台 Mac** 上產生，公鑰送到遠端：

```bash
ssh-keygen -t ed25519 -f ~/.ssh/herdr_ios -N '' -C 'herdr ios app'
ssh-copy-id -i ~/.ssh/herdr_ios.pub <使用者>@<主機>
chmod 600 ~/.ssh/herdr_ios
```

**用專用金鑰，不要用你平常的 `id_ed25519`** —— 手機掉了就只撤銷這一把。

`-N ''` 代表**沒有 passphrase**。這是必要的（app 解不開加密的金鑰），
代價是建置機磁碟上那份是明文：權限設 600、不要同步到雲端硬碟。

> **這把金鑰現在能在你的 Mac 上開任意 shell。** 第 4 步 clone 完之後，
> repo 裡有一個腳本可以把它限制成「只能操作 herdr」——
> 見[限制這把金鑰在遠端能做什麼](#建議限制這把金鑰在遠端能做什麼)。
> **先做完第 3 步的預檢再去加固**（加固之後預檢的指令形式要跟著改，
> 那一節有寫）。

### 3. 預檢：先確認整條鏈路通了

**這一步不要跳過。** 它在你動任何 Xcode 之前，就把「網路 → SSH → 金鑰 →
herdr 路徑」四件事一次驗完。app 做的第一件事跟這行指令完全一樣：

```bash
ssh -i ~/.ssh/herdr_ios <使用者>@<主機> '<herdr 的絕對路徑> api snapshot' | head -c 200
```

看到 `{"id":"cli:api:snapshot","result":{"snapshot":{...` 就成功了。

（app 實際送出去的形式是把每個參數各自用單引號包起來 ——
`'/opt/homebrew/bin/herdr' 'api' 'snapshot'`。**對一般的 sshd 來說兩者等價**，
所以這裡用比較好打的那個。但**做完加固之後就不等價了** ——
加固腳本只放行帶引號的形式，那一節有給對應的複驗指令。）

| 失敗訊息 | 意思 |
|---|---|
| `Permission denied (publickey)` | 公鑰沒進 `authorized_keys`，回第 2 步 |
| `command not found` | herdr 路徑錯了。**必須用絕對路徑** —— SSH 的非互動式 shell 不載入 `.zshrc`，`PATH` 裡沒有 Homebrew 的目錄 |
| 連線逾時 | 手機／這台 Mac 連不到那個位址。同一個 Wi-Fi 的話確認兩台真的在同一個網段；Tailscale 的話兩邊都跑 `tailscale status` |
| `Connection refused` | 遠端沒開「遠端登入」 |

### 4. 建置

```bash
brew install xcodegen
git clone https://github.com/leescot/herdr-remote-ios
cd herdr-remote-ios

cp Config/Local.example.xcconfig Config/Local.xcconfig
$EDITOR Config/Local.xcconfig     # 填入第 1、2 步得到的值

xcodegen generate
```

`Config/Local.xcconfig` 被 `.gitignore` 擋掉，不會進版控。沒填的欄位會用
`Config/Base.xcconfig` 的預設值。

| 設定 | 說明 |
|---|---|
| `HERDR_HOST` | 跑著 herdr 的那台 Mac |
| `HERDR_USERNAME` | 那台 Mac 上的帳號 |
| `HERDR_BINARY_PATH` | 第 1 步 `which herdr` 的輸出，**絕對路徑** |
| `DEVELOPMENT_TEAM` | Apple 簽章團隊 ID。只跑模擬器可留空 |
| `BUNDLE_ID_PREFIX` | **一定要改。** bundle id 在整個 Apple 生態系必須唯一 |

> `xcodegen generate` 在每次 `git pull` 之後、每次改 `project.yml` 或
> `Config/*.xcconfig` 之後都要重跑。`.xcodeproj` 是產生物，不進版控。

### 5. 跑測試

```bash
xcrun simctl list devices available | grep iPhone   # 挑一台你有的

xcodebuild test -scheme HerdrRemote \
  -destination 'platform=iOS Simulator,name=<上一行列出的其中一台>' \
  -skipPackagePluginValidation
```

**預期：`0 failures`，而且 `skipped` 正好是 2。**

那 2 個 skip 是需要真實主機的整合測試（`SSHTransportIntegrationTests`），
它們在沒有設定環境變數時會自己 `XCTSkip`。（真的去設了 `HERDR_INTEGRATION_*`
把它們跑起來的話，skip 會是 0，那也正常。）

**skip 數大於 2 代表簽章沒設好** —— `KeychainStoreTests` 因為缺 entitlement
被整組跳過，安全層等於沒測。這是這個專案唯一一個「測試通過但其實沒測到」
的情況，所以判準是 skip 數而不是總數（總數會隨著新增測試而變）。

> ### ⚠️ 不要加 `CODE_SIGNING_ALLOWED=NO`
>
> 建置會變快，而且在簽章還沒設好時它剛好能讓建置通過 —— 所以很容易手滑加上去。
> 加了之後 `KeychainStoreTests` 會因為沒有 entitlement 而**全部靜默 skip**，
> 但輸出仍然是 `** TEST SUCCEEDED **`。
> 這是整個專案唯一一個「省時間的旗標會讓測試說謊」的地方。

### 6. 裝到 iPhone

先不插手機，確認簽章沒問題：

```bash
xcodebuild build -scheme HerdrRemote \
  -destination 'generic/platform=iOS' -skipPackagePluginValidation
```

`** BUILD SUCCEEDED **` 之後：

1. 手機接上線 → Xcode 裝置選單選你的 iPhone → `⌘R`
2. 手機：**設定 → 一般 → VPN 與裝置管理 → 信任開發者憑證**（首次必做）
3. 確認手機連得到第 1 步記下的那個位址（Tailscale 的話手機也要登入同一個 tailnet）

### 7. 首次啟動：匯入私鑰

app 會要你貼上**私鑰**（第 2 步產生的 `~/.ssh/herdr_ios`，不是 `.pub`）。
存進 Keychain 之後，每次連線用 Face ID 解鎖。

最乾淨的路徑是 Universal Clipboard（Mac 與 iPhone 同一個 Apple ID、
藍牙與 Wi-Fi 都開）：

```bash
cat ~/.ssh/herdr_ios | pbcopy
```

然後在手機的匯入畫面貼上。

**不要用 email、聊天軟體或雲端筆記搬私鑰。**

貼進 app 之後，**把剪貼簿清掉**（在 Mac 上複製任意一段無關文字即可）——
Universal Clipboard 會同步到你所有同 Apple ID 的裝置，私鑰留在上面沒有必要。

貼上後確認頭尾完整：

```
-----BEGIN OPENSSH PRIVATE KEY-----
...
-----END OPENSSH PRIVATE KEY-----
```

私鑰是 base64，被自動修正動到會變成無效金鑰，而症狀只是「認證失敗」，極難察覺。
匯入畫面已經關掉自動修正與自動大寫、並把鍵盤限制成 ASCII，但貼完順手比對頭尾
不吃虧。

---

## 疑難排解

| 症狀 | 原因 | 處理 |
|---|---|---|
| `cannot execute tool 'metal' due to missing Metal Toolchain` | Xcode 26 把 Metal Toolchain 拆成可選元件，而 SwiftTerm 有 `.metal` shader | `xcodebuild -downloadComponent MetalToolchain`（688 MB，不需要 sudo） |
| `** TEST FAILED **` 但找不到任何測試數字 | 建置階段就失敗了，一個測試都沒跑到 | 往上找 `error:`，多半是上一列 |
| `xcodebuild requires Xcode, but active developer directory is a command line tools instance` | `xcode-select` 指向 CLT | `sudo xcode-select -s /Applications/Xcode.app`，或每條指令前加 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` |
| `No signing certificate "iOS Development" found` | 憑證私鑰在鑰匙圈裡，不跟著 git 走 | Xcode → Settings → Accounts → Manage Certificates → `+` → Apple Development |
| 測試 skip 數 > 2 | 簽章沒設好，Keychain 測試被整組跳過 | 見上一列；檢查有沒有誤加 `CODE_SIGNING_ALLOWED=NO` |
| 模擬器 destination 找不到 | Xcode 版本不同，沒有那台機型 | `xcrun simctl list devices available` |
| app 顯示「與開發機的連線已中斷」 | SSH 連線閒置後被收掉 | 點錯誤訊息下方的「重新連線」，或下拉重整 |
| 認證失敗但金鑰看起來正常 | 貼上時被自動修正改壞 | 重貼，比對頭尾 |
| 連線被拒，訊息提到 host key 已變更 | 那台 Mac 重灌過或 sshd 換了金鑰（**也可能真的有人在中間**） | 先在 Mac 上確認 `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` 的指紋沒有異常，再到**設定 → 忘掉這台主機的 host key** |
| app 點開立刻閃退、沒有任何錯誤訊息 | **免費 Apple ID 的憑證 7 天過期**（從建置那刻算起） | 接上線、開 Xcode 按 `⌘R` 重裝。Keychain 裡的金鑰不會消失，不用重新匯入 |
| 裝不上去，Xcode 說 device 已滿 | 免費帳號同時最多 3 個自簽 app | 從手機刪掉其他自簽的 app |
| 在 Xcode UI 設的 Team 隔天不見了 | `xcodegen generate` 會整個覆蓋 `.xcodeproj` | 設定寫在 `Config/Local.xcconfig` |

驗證簽章憑證的 team ID（**括號裡不是 team ID，`OU` 才是**）：

```bash
security find-identity -v -p codesigning
security find-certificate -c "Apple Development: <你的名字> (XXXXXXXXXX)" -p \
  | openssl x509 -noout -subject          # 看 OU=
```

---

## 程式碼結構

```
HerdrRemote/
  App/          進入點、連線建立、根導覽、連線設定（讀 Info.plist）
  Protocol/     herdr 的線上格式：NDJSON 分幀、按鍵編碼、snapshot 解析
  Transport/    SSH（swift-nio-ssh）、control channel、輪詢、錯誤呈現
  Security/     Keychain、Face ID 閘門、OpenSSH 金鑰解析、host key TOFU
  Session/      agent 列表、狀態呈現、workspace 摺疊
  Terminal/     終端畫面、按鍵工具列、輸入框、捲動手勢
```

幾個進入點：

- 想知道**按鍵工具列上有什麼、為什麼**：`Terminal/KeyBarCatalog.swift`
  （純資料 + 政策函式，佈局在 `KeyBar.swift`）
- 想知道**送出去的位元組長什麼樣**：`Protocol/InputEncoder.swift`
- 想知道**連線怎麼建立與重連**：`App/HerdrRemoteApp.swift` + `Transport/SSHTransport.swift`

**改動前先看 [`docs/DECISIONS.md`](docs/DECISIONS.md)。** 那裡有完整的決策紀錄
與理由，包含幾處「看起來多餘、刪掉會靜默壞掉」的程式碼為什麼在那裡 ——
例如為什麼送出時文字與 Enter 要分兩則訊息送、為什麼終端前景色要手動設成
`#E5E5E5`、為什麼方向鍵排成倒 T。

---

## 安全性

**傳輸本身已經是加密的** —— 底層就是 SSH（`swift-nio-ssh`），端對端加密，
而且沒有任何自製密碼學。不需要、也不建議再包一層。

真正值得注意的是「金鑰怎麼存」與「金鑰能做什麼」。

### 現況

| 項目 | 狀況 |
|---|---|
| Keychain | `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` —— 不進 iCloud 鑰匙圈、不進裝置備份，鎖屏時讀不到 |
| 日誌 | 整個 app 沒有任何 `print` / `NSLog` / `os_log`，金鑰不可能被記進 log |
| 錯誤訊息 | 不含金鑰或 host key 內容（有測試鎖住） |
| host key | TOFU 釘選，不符時**絕不覆寫**已存的指紋 |
| app switcher 縮圖 | 在 `.inactive` 就遮罩（等到 `.background` 才反應，系統已經拍完快照了） |

### 已知弱點

- **Face ID 只是 app 層的閘門，不是 Keychain 強制的。** Keychain 項目沒有設
  `SecAccessControl`，所以 `SecItemCopyMatching` 不需要生物辨識就讀得到私鑰。
  手機鎖著時安全（`WhenUnlocked` 保護），但**能在 app context 執行程式碼的
  攻擊者（例如越獄裝置）可以繞過 Face ID**。
- **私鑰以明文 `String` 在記憶體裡最多留 5 分鐘**（`CredentialsCache`，
  刻意的取捨：不這樣做的話網路抖一下會連彈三次 Face ID）。連線建立之後
  `SSHTransport` 還會另外持有一份，直到那條連線結束。
- **host key 指紋存在 `UserDefaults`。** 指紋本身不是機密。**改掉**它不會讓
  app 去信任中間人 —— 那會走 mismatch 分支、直接拒絕連線。真正的攻擊面是
  **刪掉**它（下次連線會被當成第一次，TOFU 就信了），以及**第一次連線**
  本身（TOFU 的固有性質：首次沒有可比對的基準）。

  設定頁的「忘掉這台主機的 host key」做的就是「刪掉」這件事，所以它有一個
  講明後果的確認對話框。**只在你確定那台 Mac 真的重灌過、或 sshd 換過金鑰
  時才按它。**

### 建議：限制這把金鑰在遠端能做什麼

**這是投報率最高的一項，而且不用改 app。**

這個 app 只做兩件事（`herdr api snapshot`、`herdr terminal session control`），
不要 PTY、不要 port forwarding。所以可以在 Mac 上把這把金鑰限制成「只能操作
herdr」—— 即使手機掉了、金鑰整把外洩，攻擊者也**開不了 shell**。

repo 裡的 [`tools/herdr-only-shell.sh`](tools/herdr-only-shell.sh) 就是這個用途：

```bash
# 在跑著 herdr 的那台 Mac 上
install -m 755 tools/herdr-only-shell.sh ~/.ssh/herdr-only-shell.sh
$EDITOR ~/.ssh/herdr-only-shell.sh      # 把 HERDR 改成 `which herdr` 的輸出
```

然後在 `~/.ssh/authorized_keys` 裡，**只對這一把金鑰**加上限制（同一行的開頭）：

```
restrict,command="/Users/你的帳號/.ssh/herdr-only-shell.sh" ssh-ed25519 AAAA... herdr ios app
```

`restrict` 關掉 port forwarding、agent forwarding、PTY 與 X11 —— 這個 app
一樣都不需要。`command=` 讓這把金鑰**不管送什麼過來，都只會執行那個包裝腳本**。

**裝完一定要複驗。** 加固之後第 3 步那個比較好打的形式會被腳本擋掉（它只放行
app 真正會送的、每個參數各自帶引號的形式），所以要改用這一條：

```bash
ssh -i ~/.ssh/herdr_ios <使用者>@<主機> \
  "'<herdr 的絕對路徑>' 'api' 'snapshot'" | head -c 200
```

- **看到 JSON** → 加固生效，而且沒有把 app 會用到的指令一起擋掉
- **`herdr-only-shell: 拒絕執行 …`** → 腳本裡的 `HERDR` 跟你填在
  `Config/Local.xcconfig` 的 `HERDR_BINARY_PATH` 不一致，兩邊必須完全相同
- **完全沒有輸出** → `command=` 的路徑打錯，或腳本沒有執行權限（`chmod 755`）

順帶一提，這條複驗**就是** app 啟動後做的第一件事，所以它通了 app 就會通。

腳本有三道檢查：字元白名單（排除 `;` `|` `&` `$` 反引號 換行 等所有能串接指令的
字元）、必須是對 herdr 執行檔本身的呼叫、且只放行那兩個子指令。實測擋得住
分號串接、反引號、`$()`、管線、`&&`、換行注入、換掉執行檔，以及 herdr 自己的
危險子指令（`server stop`、`pane close`）。

**它擋不住的**：

- **herdr 那兩個子指令本身能做的事。** 拿到金鑰的人仍然可以讀你所有 pane 的
  畫面內容、送任意按鍵給正在跑的 agent、對任何 pane `--takeover`。
- **`terminal session control` 後面的參數沒有逐一驗證** —— 第三道檢查只比對
  前綴。攻擊者可以帶任意合法字元的 flag 進去。這是 herdr CLI 的表面，
  不是 shell 逃逸；但若 herdr 日後新增了危險的 flag，這道防線不會擋。

這道防線把「完整的 shell 存取」降級成「herdr 存取」，**不是把風險歸零**。

### 另外兩件值得做的

1. **用專用金鑰**，不要用你平常的 `id_ed25519`。手機掉了就只撤銷這一把。
2. **手機開啟自動鎖定與 Face ID**。上面所有 Keychain 的保護都建立在
   「裝置鎖著」這個前提上。

---

## 已知限制

### 刻意的設計取捨

這幾條不是還沒做，是想清楚之後決定不做的：

- **終端唯讀、不接鍵盤**，輸入走原生 `TextField` 與一條按鍵工具列。這是為了
  繞開 SwiftTerm 的中文輸入法缺陷（[#170](https://github.com/migueldeicaza/SwiftTerm/issues/170)、
  [#561](https://github.com/migueldeicaza/SwiftTerm/issues/561)）—— 注音在原生
  `TextField` 上完全正常，在終端裡不正常。**這是整個 app 的前提**
- **只連一台建置時指定的主機**，不是 app 內可切換的清單
- **host key 用 TOFU 釘選**，不符一律拒絕。連線當下不會問你要不要接受新指紋
  —— 那個時機點你沒有能力判斷是主機換了金鑰還是有人在中間。主機真的重灌過
  的話，到**設定 → 忘掉這台主機的 host key**

### 還沒做的

- **不能在遠端的輸入行中間插字。** 可以刪（`⌫`）、可以整行重打，
  但沒有「插入但不執行」的路徑
- **多行 prompt 的換行會被轉成單一空格。** 一則 `terminal.input` 內含 `\n`
  會被遠端當成多次 Enter，把一段話拆成好幾個指令
- **不能新增 pane 或啟動新的 agent**，只能操作已經存在的
- 手機進入某個 pane 時會把遠端 pane 的尺寸改成手機的（離開時還原），
  所以你在 Mac 上會看到那個 pane 暫時變窄
- 背景超過 5 分鐘會放掉連線、回到列表

---

## 授權

MIT，見 [LICENSE](LICENSE)。

相依套件：[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)（MIT）、
[swift-nio-ssh](https://github.com/apple/swift-nio-ssh)（Apache-2.0）、
[swift-nio](https://github.com/apple/swift-nio)（Apache-2.0）。
