import Foundation

/// 記錄哪些 workspace 被使用者摺疊起來。
///
/// **只存被摺疊的那些，不存展開的**（R59）。這個方向的選擇有三個實際好處：
/// - 預設展開這件事不需要任何資料 —— 空集合就是「全部展開」
/// - 新建的 workspace 自動是展開的，不必在建立時寫入任何東西
/// - 使用者通常只摺疊少數幾個，集合小
///
/// 反過來存「展開的」會讓每個新 workspace 都得先寫一筆，而且漏寫就變成摺疊，
/// 是個安靜的錯誤。
///
/// 必須持久化：使用者摺疊起來就是不想再看到它，app 重開之後跳回展開等於沒做。
///
/// 這是 **UI 偏好，不是 snapshot 的一部分** —— 刻意不塞進 `SnapshotPoller`
/// 或 `WorkspaceGroup`。那兩個是遠端狀態的鏡像，混進本地偏好之後，
/// 「這個值是誰決定的」就說不清楚了。
struct WorkspaceCollapseStore {
    private let defaults: UserDefaults
    private static let key = "collapsedWorkspaces"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var collapsed: Set<String> {
        Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    func isCollapsed(_ workspaceID: String) -> Bool {
        collapsed.contains(workspaceID)
    }

    func setCollapsed(_ collapsedNow: Bool, for workspaceID: String) {
        var current = collapsed
        if collapsedNow {
            current.insert(workspaceID)
        } else {
            current.remove(workspaceID)
        }
        defaults.set(Array(current).sorted(), forKey: Self.key)
    }

    /// 把已經不存在的 workspace 從記錄裡清掉。
    ///
    /// 跟 `ScrollDebtStore` 對消失的 pane 銷帳同一招：workspace 會被刪除，
    /// 沒有這一步的話它的 id 會永遠留在 `UserDefaults` 裡累積。
    /// **不要改用 TTL** —— 摺疊狀態沒有「過期」的概念，使用者摺起來的東西
    /// 一年後打開 app 也該還是摺著的；會消失的只有「workspace 本身不見了」
    /// 這一種情況，而那個用得到的判斷依據就在每次 snapshot 裡。
    func prune(existing workspaceIDs: Set<String>) {
        let kept = collapsed.intersection(workspaceIDs)
        guard kept != collapsed else { return }
        defaults.set(Array(kept).sorted(), forKey: Self.key)
    }
}
