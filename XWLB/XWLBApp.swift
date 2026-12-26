import SwiftUI

@main
enum Launcher {
    static func main() {
        // 启动后首次播放卡十几秒的规避：SwiftUI 底层（AttributeGraph）的后台预取线程做协议一致性扫描时
        // 占着 ObjC 运行时锁，主线程被堵住。这是未公开的环境变量，只在模拟器上验证过；系统不认它也无害。
        setenv("AG_PREFETCH_LAYOUTS", "0", 1)
        XWLBApp.main()
    }
}

struct XWLBApp: App {
    @StateObject private var player = PlayerModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(player)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var player: PlayerModel

    var body: some View {
        // 黑屏层盖在整个导航之上
        EpisodeListView()
            .overlay { if player.blackScreen { BlackScreenView() } }
            .statusBarHidden(player.blackScreen)
            .persistentSystemOverlays(player.blackScreen ? .hidden : .automatic)
    }
}
