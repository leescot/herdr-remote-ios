import SwiftUI

@main
struct HerdrRemoteApp: App {
    // 控制器附加要求 C：`SSHTransport.connect()` 失敗時會自行 shutdown 內部的
    // `EventLoopGroup`，所以同一個實例不能原地重試。這裡改成在 `.task` 裡先
    // 過 Face ID、從 Keychain 取私鑰、再建立一個全新的 `SSHTransport` 實例並
    // 呼叫一次 `connect()`——沒有任何重試迴圈：Face ID 失敗、host key 不符、
    // 或連線本身失敗，全部落到 `setupError` 畫面（使用者可以按「重新匯入
    // 金鑰」；其餘情況唯一能做的是把 app 整個關掉重開，見
    // task-12-report.md「G. Face ID 失敗或使用者取消」一節——這是刻意如實
    // 回報的落差，不是這個 task 要補的功能）。
    //
    // Task 14：`KeychainError.notFound` 不再落到 `setupError`——那是首次
    // 啟動的正常流程，不是錯誤，改成顯示 `KeyImportView`。
    @State private var transport: SSHTransport?
    @State private var setupError: String?
    @State private var needsKeyImport = false

    /// Q1（審查回合，Critical）：`RootView` 背景超過 5 分鐘後會呼叫
    /// `reconnectAfterBackground()`（見下方），成功時把 `transport` 換成一個
    /// 全新建立的實例。SwiftUI 的 `RootView` 本身（含它 `@StateObject` 持有
    /// 的 `SnapshotPoller`，見 `RootView.init`）不會因為 `transport` 這個
    /// `let` 屬性換了新值就重建——`@StateObject` 只在**view 本身的身分**
    /// 改變時才重新初始化。用 `.id(rootID)` 強制在每次成功重建 transport 後
    /// 把整棵 `RootView` 當成全新身分重新建立，SnapshotPoller 因此一定綁著
    /// 當下這個活著的 transport，不會停在一個指向舊（已 shutdown）
    /// `EventLoopGroup` 的 runner 上。這個副作用同時也讓 `RootView` 的
    /// `selected` 歸零，直接落回列表——跟背景逾時本來就該退回列表的行為一致。
    @State private var rootID = UUID()

    /// R66：使用者正在「換金鑰」的流程中（相對於首次啟動的匯入）。
    /// 只有這個情況才給 `KeyImportView` 取消按鈕 —— 首次啟動時取消沒有
    /// 合法的下一頁可去。
    @State private var keyChangeInProgress = false

    var body: some Scene {
        WindowGroup {
            Group {
                // 哪一頁優先是有陷阱的（`transport` 壓過 `needsKeyImport`），
                // 所以判斷抽成純函式讓它測得到 —— 見 `RootScreen`。
                switch RootScreen.decide(hasTransport: transport != nil,
                                         needsKeyImport: needsKeyImport,
                                         setupError: setupError) {
                case .session:
                    RootView(transport: transport!,
                             onReconnect: reconnectAfterBackground,
                             onChangeKey: { Task { await beginKeyChange() } })
                        .id(rootID)
                case .keyImport:
                    KeyImportView(onImported: {
                        Task {
                            // Q4：使用者可能是因為换了一把新金鑰才走進匯入畫面
                            // （例如舊金鑰被撤銷、`setupError` 的「重新匯入
                            // 金鑰」這條路），`AppConfiguration.credentials()`
                            // 快取裡若還留著舊金鑰的憑證就不能再信——清掉，
                            // 讓下面的 `connect()` 一定重新過一次 Face ID、
                            // 重新從 Keychain 讀剛存進去的新內容。
                            keyChangeInProgress = false
                            await AppConfiguration.invalidateCredentialsCache()
                            await connect()
                        }
                    }, onCancel: keyChangeInProgress ? {
                        // R66：使用者反悔了。**不動 Keychain、不清憑證快取** ——
                        // 舊金鑰原封不動，只要重新連上就好。
                        //
                        // 兩條進來的路徑共用這個出口：從設定頁來的會回到列表，
                        // 從「連線失敗 → 重新匯入金鑰」來的會再失敗一次、回到
                        // 錯誤頁。後者看起來像繞了一圈，但那正是誠實的結果 ——
                        // 使用者沒有換鑰，所以連線當然還是不會通。
                        keyChangeInProgress = false
                        needsKeyImport = false
                        Task { await connect() }
                    } : nil)
                case .setupError(let setupError):
                    ContentUnavailableView {
                        Label("無法連線", systemImage: "lock.slash")
                    } description: {
                        Text(setupError)
                    } actions: {
                        // Q1：`setupError` 畫面現在不只是首次啟動失敗會出現，
                        // 背景逾時後自動重連失敗（例如當下網路真的不通）也會
                        // 落到這裡——加一顆「重試連線」，不強迫使用者一定要
                        // 走「重新匯入金鑰」這條較重的路才能再試一次。
                        Button("重試連線") {
                            Task { await connect() }
                        }
                        // host key 變更、金鑰被撤銷時，使用者需要這條路才能
                        // 脫困——不然只能整個關掉 app 重開，重開後又會撞回
                        // 同一個錯誤。
                        Button("重新匯入金鑰") {
                            // `case .setupError(let setupError)` 在這個分支裡把
                            // `setupError` 綁成區域的不可變常數，所以這裡
                            // 一定要用 `self.` 才能指到 @State 的那個。
                            self.setupError = nil
                            // R66 補漏：這條路徑也要給取消。使用者可能只是想
                            // 看看選項，而 Keychain 裡通常已經有一把（連線失敗
                            // 不一定是金鑰的錯，也可能是主機沒開機）。沒有取消
                            // 的話他只剩「貼一把新的」或「殺掉 app」兩條路，
                            // 跟設定頁進來的流程不對稱。
                            keyChangeInProgress = true
                            needsKeyImport = true
                        }
                    }
                case .connecting:
                    ProgressView("驗證中…")
                }
            }
            .task {
                guard transport == nil, setupError == nil, !needsKeyImport else { return }
                await connect()
            }
            // R49：整個 app 強制深色。這支 app 永遠在看一個黑底終端，
            // chrome 跟著系統跑淺色會在終端旁邊出現一大塊白，很刺眼。
            //
            // **這一行管不到終端本身。** SwiftTerm 的配色（defaultForeground、
            // ANSI 盤、nativeForegroundColor）完全不讀 SwiftUI 的 colorScheme，
            // 終端正文的亮度是在 TerminalSession.init 設的（R48）。
            // 兩者是平行的三條線之一，不要指望這行順便解決字太暗的問題。
            .preferredColorScheme(.dark)
        }
    }

    /// 嘗試一次完整的「(快取或)Face ID → 讀 Keychain → 連線」流程，結果寫回
    /// 三個 `@State`。從 `.task`（app 啟動）、`KeyImportView` 存入金鑰成功後
    /// （`onImported`）、`setupError` 畫面的「重試連線」三個地方呼叫，讓
    /// 匯入成功後不需要使用者手動重啟 app 就能直接進入正常流程。
    private func connect() async {
        do {
            let credentials = try await AppConfiguration.credentials()
            let t = SSHTransport(credentials: credentials, validateHostKey: AppConfiguration.validateHostKey)
            try await t.connect()
            transport = t
            setupError = nil
            needsKeyImport = false
        } catch KeychainError.notFound {
            needsKeyImport = true
            setupError = nil
        } catch {
            setupError = Self.describe(error)
            needsKeyImport = false
        }
    }

    /// Q1（審查回合，Critical）：`RootView` 背景超過 `backgroundGrace`（5
    /// 分鐘）後呼叫這個閉包——`transport.disconnect()` 已經把舊連線放掉，
    /// 但（在這個修正之前）沒有任何地方會重新 `connect()`，回前景後
    /// `SnapshotPoller` 會永遠撞 `TransportError.notConnected`，使用者只能
    /// 強制關閉 app。
    ///
    /// 修法：舊 transport 先斷線（R27：它的 `connect()` 若失敗過就已經自砸
    /// `EventLoopGroup`，不能重用；就算沒失敗過，背景期間的連線在真實裝置上
    /// 也大概率已經死了，見 Q3），再建一個全新的 `SSHTransport` 實例並
    /// `connect()`。成功時透過 `rootID` 逼 `RootView`／`SnapshotPoller`
    /// 整棵重建（理由見 `rootID` 的宣告註解）；失敗時畫面落回 `setupError`
    /// （帶「重試連線」／「重新匯入金鑰」兩條復原路徑），而不是停留在一個
    /// 指著死連線的 `RootView`。
    ///
    /// 呼叫 `connect()` 之前必須先把 `transport` 設成 nil：`connect()` 只在
    /// 成功時才賦值，失敗時完全不碰這個 `@State`——若不先清掉，`Group.body`
    /// 的 `if let transport` 分支會繼續比對到那個舊的（已斷線）實例，
    /// `connect()` 設好的 `setupError`／`needsKeyImport` 就永遠沒有機會被
    /// 畫面看到。這段期間畫面會短暫顯示「驗證中…」，是刻意可接受的過渡。
    /// R66：使用者從設定頁要求換 SSH 金鑰。
    ///
    /// **必須先把 `transport` 放掉**，不是只設 `needsKeyImport` —— `RootScreen`
    /// 的優先順序是 `transport` 壓過 `needsKeyImport`，不放掉的話畫面根本不會
    /// 切到匯入頁，使用者會覺得那顆按鈕壞了。這個陷阱有測試守著
    /// （`RootScreenTests.testKeyImportIsHiddenWhileTransportExists`）。
    ///
    /// 舊金鑰**不在這裡刪**：只有新的存檔成功（`KeyImportModel.save`）才會取代它。
    /// 使用者中途反悔的話，`onCancel` 會把畫面帶回去重新連線，什麼都沒變。
    private func beginKeyChange() async {
        let old = transport
        keyChangeInProgress = true
        needsKeyImport = true
        transport = nil
        await old?.disconnect()
    }

    private func reconnectAfterBackground() async {
        let old = transport
        transport = nil
        await connect()
        if transport != nil {
            rootID = UUID()
        }
        await old?.disconnect()
    }

    /// 控制器補充要求 C：host key、金鑰內容等機密絕不能出現在畫面上的錯誤
    /// 訊息裡。`TransportError.hostKeyRejected(presented:)` 這個既有 case
    /// （Task 7）本身帶著 host key 字串，所以這裡特別攔截它，換成一句不含
    /// 任何 host key 內容的通用警告；其他錯誤仍用 `String(describing:)`，
    /// 它們（`notFound`／`.encrypted`／逾時／認證失敗等）都不含金鑰或
    /// host key 的實際位元組。
    /// R61：改用跟列表共用的 `ConnectionErrorPresentation` —— 原本這裡只攔
    /// host key、其餘一律 `String(describing:)`，那正是使用者在列表上看到
    /// 光禿 `notFound` 的同一個毛病（只是這裡是啟動失敗畫面）。
    /// 共用之後兩個畫面的訊息一致，而且新增的錯誤分類兩邊同時受惠。
    private static func describe(_ error: Error) -> String {
        ConnectionErrorPresentation.present(error).message
    }
}
