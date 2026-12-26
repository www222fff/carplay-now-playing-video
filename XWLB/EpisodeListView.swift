import SwiftUI

struct EpisodeListView: View {
    @EnvironmentObject private var player: PlayerModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showPlayer = false

    var body: some View {
        NavigationStack {
            List {
                liveRow
                Picker("栏目", selection: $player.column) {
                    ForEach(Column.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                if let error = player.listError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).foregroundStyle(.red)
                        Button("重试") { Task { await player.loadList() } }
                            .buttonStyle(.borderedProminent)
                    }
                }
                ForEach(player.episodes) { episode in
                    Button {
                        player.play(episode)
                        showPlayer = true
                    } label: {
                        row(episode)
                    }
                    .foregroundStyle(.primary)
                }
            }
            .listStyle(.plain)
            .overlay {
                if player.episodes.isEmpty && player.isLoadingList { ProgressView("正在加载节目…") }
            }
            .refreshable { await player.loadList() }
            .navigationTitle(player.column.name)
            // 切换栏目、切回 App 都刷新；加载期间先显示缓存的列表
            .onChange(of: player.column) { Task { await player.loadList() } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await player.loadList() } }
            }
            .toolbar {
                if player.current != nil {
                    Button("正在播放") { showPlayer = true }
                }
            }
            .navigationDestination(isPresented: $showPlayer) { PlayerView() }
        }
        .task {
            await player.loadList()
            #if DEBUG
            await debugAutoplay()
            #endif
        }
    }

    // 固定在列表顶部，节目列表加载失败时也能点
    private var liveRow: some View {
        Button {
            player.play(.live)
            showPlayer = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "dot.radiowaves.left.and.right").font(.title2).foregroundStyle(.red)
                Text("央视 13 直播（仅声音）").font(.headline)
                Spacer()
                if player.isLive { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint) }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }

    private func row(_ episode: Episode) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: episode.imageURL) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.gray.opacity(0.2)
            }
            .frame(width: 112, height: 63)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(episode.label).font(.headline)
                Text("时长 \(episode.length ?? "未知")").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if episode == player.current { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint) }
        }
        .contentShape(Rectangle())
    }

    #if DEBUG
    // -autoplayLatest：播放最新一条并模拟点击“我已停车”。走同一个 confirmParked()，行驶中同样会被拒绝。
    // -autoConfirmRepeat：之后每秒在未显示画面时再点一次（验证停稳判断）。-blackScreen：确认后进入黑屏模式。
    // -autoplayColumn zhaowen|zhibojian：配合 -autoplayLatest 换一档。-autoplayLive：播放直播（也会试点一次“我已停车”，应被拒绝）。
    // -pauseAfter N：直播 N 秒后暂停 20 秒再继续。-switchToVOD N：直播 N 秒后切到新闻联播最新一条，8 秒后点“我已停车”。
    private func debugAutoplay() async {
        let arguments = ProcessInfo.processInfo.arguments
        let defaults = UserDefaults.standard
        if arguments.contains("-autoplayLive") {
            player.play(.live)
            showPlayer = true
            try? await Task.sleep(for: .seconds(4))
            player.confirmParked()
            let pauseAfter = defaults.integer(forKey: "pauseAfter")
            if pauseAfter > 0 {
                try? await Task.sleep(for: .seconds(pauseAfter))
                player.pause()
                try? await Task.sleep(for: .seconds(20))
                player.resume()
            }
            let switchAfter = defaults.integer(forKey: "switchToVOD")
            if switchAfter > 0 {
                try? await Task.sleep(for: .seconds(switchAfter))
                if let latest = player.episodes.first {
                    player.play(latest)
                    try? await Task.sleep(for: .seconds(8))
                    player.confirmParked()
                }
            }
            return
        }
        guard arguments.contains("-autoplayLatest") else { return }
        if let name = defaults.string(forKey: "autoplayColumn"),
           let column = Column.allCases.first(where: { "\($0)" == name }) {
            player.column = column
            await player.loadList()
        }
        guard let latest = player.episodes.first else { return }
        player.play(latest)
        showPlayer = true
        try? await Task.sleep(for: .seconds(4))
        player.confirmParked()
        if arguments.contains("-blackScreen") {
            try? await Task.sleep(for: .seconds(5))
            player.enterBlackScreen()
        }
        while arguments.contains("-autoConfirmRepeat"), !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            if !player.gate.allowsVideo { player.confirmParked() }
        }
    }
    #endif
}
