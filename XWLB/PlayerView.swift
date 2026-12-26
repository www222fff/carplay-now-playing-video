import SwiftUI

struct PlayerView: View {
    @EnvironmentObject private var player: PlayerModel
    @State private var scrubbing: Double?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                picture
                Text(player.current?.label ?? "").font(.headline)
                if let error = player.playError {
                    Text(error).foregroundStyle(.red).multilineTextAlignment(.center)
                    Button("重试") { player.retry() }.buttonStyle(.borderedProminent)
                }
                // 直播只有声音：不放停车确认、进度、跳转、缩放和帧率
                if player.isLive {
                    Text("直播 · 仅声音").font(.subheadline)
                    if player.reconnecting {
                        Text("网络不稳，正在重新连接…").font(.footnote).foregroundStyle(.orange)
                    }
                    playButton
                    blackScreenButton
                } else {
                    safety
                    progress
                    controls
                    options
                    Text("推送 \(player.sentFPS) fps · iOS 取走 \(player.takenFPS) fps\(NowPlayingPush.isAvailable ? "" : " · 快速推送不可用")")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("播放")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { player.exitBlackScreen(reason: "left player") }
    }

    private var picture: some View {
        Group {
            if let image = player.preview {
                Image(uiImage: image).resizable().aspectRatio(1, contentMode: .fit)
            } else {
                Color.black.aspectRatio(1, contentMode: .fit)
            }
        }
        .frame(maxWidth: 300)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay { if player.isLoading { ProgressView().controlSize(.large).tint(.white) } }
    }

    private var safety: some View {
        let moving = player.gate.isMoving(now: player.now)
        let canConfirm = player.gate.canConfirm(now: player.now)
        return VStack(spacing: 8) {
            if player.gate.allowsVideo {
                Text(player.videoStalled ? "暂时取不到视频帧，声音继续" : "正在显示画面（检测到行驶会自动停止）")
                    .font(.subheadline)
            } else {
                Text(moving ? "检测到车辆行驶，仅播放声音"
                     : canConfirm ? "当前仅播放声音" : "刚检测到行驶，正在确认是否停稳")
                    .font(.subheadline)
                Button(canConfirm ? "我已停车，显示画面" : "停稳 5 秒后可显示画面") { player.confirmParked() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!canConfirm)
            }
            if !player.gate.hasFreshSpeed(now: player.now) {
                Text(player.locationAuthorized
                     ? "⚠️ 暂时没有速度数据，无法自动检测行驶。仅在停车时观看。"
                     : "⚠️ 未授权定位，无法自动检测行驶。仅在停车时观看。")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var progress: some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(get: { scrubbing ?? min(player.elapsed, max(player.duration, 1)) }, set: { scrubbing = $0 }),
                in: 0...max(player.duration, 1)
            ) { editing in
                if !editing, let target = scrubbing {
                    player.seek(to: target)
                    scrubbing = nil
                }
            }
            HStack {
                Text(clock(scrubbing ?? player.elapsed))
                Spacer()
                Text(clock(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 44) {
            Button { player.skip(-15) } label: { Image(systemName: "gobackward.15") }
                .accessibilityLabel("后退 15 秒")
            playButton
            Button { player.skip(15) } label: { Image(systemName: "goforward.15") }
                .accessibilityLabel("前进 15 秒")
        }
        .font(.title)
    }

    private var playButton: some View {
        Button { player.togglePlay() } label: {
            Image(systemName: player.wantsPlay ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 56))
        }
        .accessibilityLabel(player.wantsPlay ? "暂停" : "播放")
    }

    private var blackScreenButton: some View {
        Button {
            player.enterBlackScreen()
        } label: {
            Label("黑屏模式", systemImage: "moon.fill")
        }
        .buttonStyle(.bordered)
        .disabled(player.current == nil || player.playError != nil)
    }

    private var options: some View {
        VStack(spacing: 10) {
            HStack {
                Text("完整").font(.subheadline)
                Slider(value: $player.zoom, in: 0...1)
                    .accessibilityLabel("画面缩放")
                    .accessibilityIdentifier("zoom")
                Text("铺满").font(.subheadline)
            }
            HStack {
                Text("帧率").font(.subheadline)
                Picker("帧率", selection: $player.fps) {
                    ForEach(PlayerModel.fpsChoices, id: \.self) {
                        Text($0 == PlayerModel.originalFPS ? "原始(25)" : "\($0)").tag($0)
                    }
                }
                .pickerStyle(.segmented)
            }
            blackScreenButton
        }
    }

    private func clock(_ seconds: Double) -> String {
        let total = seconds.isFinite ? Int(max(0, seconds)) : 0
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
