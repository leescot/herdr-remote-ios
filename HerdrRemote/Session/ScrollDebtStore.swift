import Foundation

/// 記錄「我方捲動過但尚未捲回」的 pane。
///
/// 尺寸有 Herdr server 在 client 消失後自動還原，**捲動沒有** —— 實測捲上去 12 行後
/// 殺掉 client，2.5 秒後 offset_from_bottom 不但沒歸零，還因為 agent 持續輸出
/// 漂到 228。因此非正常結束的路徑必須靠這份記錄事後補救。
///
/// 必須持久化：斷線後 app 可能直接被系統殺掉，記憶體中的狀態會消失。
struct ScrollDebtStore {
    private let defaults: UserDefaults
    private static let key = "scrollDebts"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var debts: Set<String> {
        Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    func record(paneID: String) {
        var current = debts
        current.insert(paneID)
        defaults.set(Array(current).sorted(), forKey: Self.key)
    }

    func clear(paneID: String) {
        var current = debts
        current.remove(paneID)
        defaults.set(Array(current).sorted(), forKey: Self.key)
    }
}
