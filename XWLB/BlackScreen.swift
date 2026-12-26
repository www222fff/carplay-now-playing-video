import SwiftUI

/// 记住进入黑屏前的亮度；重复进入不会把“最低亮度”当成原值
struct BrightnessDimmer {
    private(set) var saved: CGFloat?

    mutating func dim(current: CGFloat) -> CGFloat {
        if saved == nil { saved = current }
        return 0
    }

    /// 返回需要还原的亮度；没有调暗过则返回 nil
    mutating func restore() -> CGFloat? {
        defer { saved = nil }
        return saved
    }
}

struct BlackScreenView: View {
    @EnvironmentObject private var player: PlayerModel
    @State private var showHint = true

    var body: some View {
        ZStack {
            Color.black
            Text("点一下恢复")
                .foregroundStyle(.white.opacity(0.7))
                .opacity(showHint ? 1 : 0)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { player.exitBlackScreen(reason: "tap") }
        .accessibilityElement()
        .accessibilityIdentifier("blackScreen")
        .accessibilityLabel("点一下恢复")
        .accessibilityAddTraits(.isButton)
        .task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation(.easeOut(duration: 0.8)) { showHint = false }
        }
    }
}
