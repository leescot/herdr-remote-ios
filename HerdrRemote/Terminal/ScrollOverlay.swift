import SwiftUI

/// 右緣的捲動位置指示。offset 為距離底部的行數，maximum 為可捲動的總行數。
///
/// 顯示與否**不是**這個 view 的責任——由呼叫端透過 `ScrollOverlayVisibility`
/// 決定（見 ScrollGesture.swift 的討論：C 節的漂移問題、F1 的負向驗證），
/// 這裡只管畫。
struct ScrollOverlay: View {
    let offset: Int
    let maximum: Int

    var body: some View {
        GeometryReader { proxy in
            let ratio = maximum > 0 ? Double(offset) / Double(maximum) : 0
            let thumbHeight = max(28.0, proxy.size.height * 0.12)
            let travel = proxy.size.height - thumbHeight

            Capsule()
                .fill(.secondary.opacity(0.55))
                .frame(width: 3, height: thumbHeight)
                .offset(y: travel * (1 - ratio))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 2)
        }
        .allowsHitTesting(false)
        // 控制器補充要求 D 的實測（TerminalScreenGestureHostingTests）用這個
        // identifier 在真的 UIHostingController 裡找到這顆 view。
        .accessibilityIdentifier("scrollOverlay")
    }
}
