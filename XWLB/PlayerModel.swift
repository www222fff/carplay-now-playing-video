// Now Playing approach adapted from Video on CarPlay (MIT) — see THIRD_PARTY_LICENSE
import AVFoundation
import MediaPlayer
import UIKit
import os

@MainActor
final class PlayerModel: ObservableObject {
    /// 片源是 25 fps；选它表示“原始”，不限速
    static let originalFPS = 25
    static let fpsChoices = [12, 15, 20, originalFPS]

    // 节目列表：各栏目分别缓存，column 是正在浏览的那一档
    @Published var column = Column.lianbo
    @Published private var lists: [Column: [Episode]] = [:]
    @Published private var loadingColumns: Set<Column> = []
    @Published private var listErrors: [Column: String] = [:]
    var episodes: [Episode] { lists[column] ?? [] }
    var isLoadingList: Bool { loadingColumns.contains(column) }
    var listError: String? { listErrors[column] }

    // 播放状态
    @Published private(set) var current: Episode?
    @Published private(set) var isLoading = false
    @Published private(set) var playError: String?
    @Published private(set) var wantsPlay = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var reconnecting = false
    var isLive: Bool { current?.isLive == true }

    // 画面
    @Published private(set) var gate = DrivingGate()
    @Published private(set) var preview: UIImage?
    @Published private(set) var videoStalled = false
    @Published private(set) var sentFPS = 0
    @Published private(set) var takenFPS = 0
    @Published private(set) var locationAuthorized = false
    @Published private(set) var now = Date()
    @Published private(set) var blackScreen = false

    @Published var fps: Int = PlayerModel.savedFPS() {
        didSet { UserDefaults.standard.set(fps, forKey: "fps") }
    }
    /// 0 = 完整画面，1 = 铺满方形
    @Published var zoom: Double = PlayerModel.savedZoom() {
        didSet {
            UserDefaults.standard.set(zoom, forKey: "zoom")
            guard zoom != oldValue else { return }
            rerender()
            // 静态封面也跟着缩放
            if current != nil {
                setStill(thumbnail: thumbnail)
                if !gate.allowsVideo || videoStalled { publish() }
            }
        }
    }

    private let player = AVPlayer()
    private let frames = VideoFrames()
    private let speed = SpeedMonitor()
    private let delivered = DeliveredFrames()
    private let logger = Logger(subsystem: "com.danny.xwlbcarplay", category: "player")

    private var timer: DispatchSourceTimer?
    private var still = VideoFrames.still(thumbnail: nil, caption: "")
    private var stillArtwork: MPMediaItemArtwork?
    private var thumbnail: UIImage?
    private var lastFrame: UIImage?
    private var lastFrameAt = Date.distantPast
    private var lastPreview = Date.distantPast
    private var lastSecond = Date()
    private var sentThisSecond = 0
    private var rendering = false
    private var rerenderPending = false
    // 最近一帧原始画面，调整缩放时重画用
    private var lastBuffer: CVPixelBuffer?
    private var pacer = FramePacer()
    private var dimmer = BrightnessDimmer()
    // 每次换节目或撤销画面都加一，丢掉还在路上的旧结果
    private var loadGeneration = 0
    private var frameGeneration = 0
    private var fallbackURLs: [URL] = []
    private var itemStatus: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var resumeAfterInterruption = false
    // 正在播放的节目属于哪一档：标题和上一条/下一条按它算
    private var playingColumn = Column.lianbo

    // 直播重试
    private var retryTask: Task<Void, Never>?
    private var retryCount = 0
    private var failingSince: Date?
    private var lastProgressAt = Date()
    private var lastLiveTime: Double?
    private var retryBackground = UIBackgroundTaskIdentifier.invalid
    #if DEBUG
    private var liveOpens = 0
    #endif

    // 旧版本存的 24（默认）以及其他值都按“原始”处理
    nonisolated static func savedFPS(_ defaults: UserDefaults = .standard) -> Int {
        let value = defaults.integer(forKey: "fps")
        return [12, 15, 20].contains(value) ? value : 25
    }

    // 旧版本的 cropSquare=true 迁移为 1
    nonisolated static func savedZoom(_ defaults: UserDefaults = .standard) -> Double {
        if defaults.object(forKey: "zoom") != nil { return min(1, max(0, defaults.double(forKey: "zoom"))) }
        return defaults.bool(forKey: "cropSquare") ? 1 : 0
    }

    init() {
        player.allowsExternalPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        speed.onSpeed = { [weak self] value, accuracy, time in
            MainActor.assumeIsolated { self?.speedChanged(value, accuracy: accuracy, at: time) }
        }
        speed.onAuthorization = { [weak self] ok in
            MainActor.assumeIsolated { self?.locationAuthorized = ok }
        }
        registerCommands()
        observeSystem()
    }

    // MARK: - 列表

    func loadList() async {
        // 结果只写进发起时那一档，切换栏目后旧请求不会盖掉新选的列表
        let column = column
        guard !loadingColumns.contains(column) else { return }
        loadingColumns.insert(column)
        defer { loadingColumns.remove(column) }
        do {
            let list = try await NewsAPI.fetchList(column)
            lists[column] = list
            listErrors[column] = nil
            logger.notice("list loaded: \(column.name, privacy: .public) \(list.count, privacy: .public) episodes, latest \(list.first?.title ?? "", privacy: .public)")
        } catch {
            listErrors[column] = error.localizedDescription
            logger.error("list failed: \(column.name, privacy: .public) \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - 播放控制

    func play(_ episode: Episode) {
        if episode == current, playError == nil {
            resume()
            return
        }
        if !episode.isLive { playingColumn = column }
        load(episode)
    }

    func retry() {
        if let current { load(current) }
    }

    private func load(_ episode: Episode) {
        loadGeneration += 1
        let generation = loadGeneration
        // 每次播放都从“仅声音”开始
        gate.revoke()
        clearPicture()
        stopRetrying()
        itemStatus = nil
        frames.detach()
        player.pause()
        player.replaceCurrentItem(with: nil)
        current = episode
        playError = nil
        isLoading = true
        wantsPlay = true
        elapsed = 0
        duration = episode.seconds ?? 0
        showPictureIfDirect()
        setStill(thumbnail: nil)
        speed.start()
        activateSession()
        startTimer()
        publish()

        if episode.isLive {
            fallbackURLs = []
            openLive()
            return
        }
        Task {
            if let url = episode.imageURL, let data = try? await NewsAPI.get(url), let image = UIImage(data: data),
               generation == loadGeneration {
                setStill(thumbnail: image)
                if !gate.allowsVideo || videoStalled { publish() }
            }
        }
        // 锁屏时从车机切换节目：取到新地址前没有声音，申请一点后台时间避免被挂起
        let background = UIApplication.shared.beginBackgroundTask(withName: "load-stream")
        Task {
            defer { UIApplication.shared.endBackgroundTask(background) }
            do {
                let urls = try await NewsAPI.streamURLs(guid: episode.guid)
                guard generation == loadGeneration else { return }
                fallbackURLs = Array(urls.dropFirst())
                open(urls[0], at: 0)
            } catch {
                guard generation == loadGeneration else { return }
                fail(error.localizedDescription)
            }
        }
    }

    private func open(_ url: URL, at position: Double) {
        logger.notice("open \(url.absoluteString, privacy: .public)")
        CarLog.write("open \(current?.title ?? "")")
        let item = AVPlayerItem(url: url)
        itemStatus = item.observe(\.status) { [weak self] item, _ in
            DispatchQueue.main.async { self?.statusChanged(of: item) }
        }
        // 直播只有声音，不取帧
        if !isLive { frames.attach(to: item) }
        player.replaceCurrentItem(with: item)
        if position > 0 { player.seek(to: CMTime(seconds: position, preferredTimescale: 600)) }
        if wantsPlay { player.play() }
    }

    private func statusChanged(of item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            isLoading = false
            publish()
        case .failed:
            if isLive {
                liveFailed(item.error?.localizedDescription ?? "未知错误")
            } else if fallbackURLs.isEmpty {
                fail("视频打不开：\(item.error?.localizedDescription ?? "未知错误")")
            } else {
                open(fallbackURLs.removeFirst(), at: elapsed)
            }
        default:
            break
        }
    }

    private func fail(_ message: String) {
        logger.error("play failed: \(message, privacy: .public)")
        CarLog.write("play failed: \(message)")
        stopRetrying()
        isLoading = false
        wantsPlay = false
        playError = message
        exitBlackScreen(reason: "play error")
        player.pause()
        UIApplication.shared.isIdleTimerDisabled = false
        publish()
    }

    func resume() {
        guard current != nil else { return }
        if playError != nil { retry(); return }
        activateSession()
        if isLive {
            // 暂停过就重新载入，回到直播最新位置，不接着放旧内容
            if wantsPlay {
                player.play()
            } else {
                wantsPlay = true
                logger.notice("live resume: reload")
                openLive()
            }
            publish()
            return
        }
        wantsPlay = true
        if duration > 0, elapsed >= duration - 1 { seek(to: 0) }
        player.play()
        publish()
    }

    func pause() {
        guard current != nil else { return }
        wantsPlay = false
        if isLive {
            stopRetrying()
            isLoading = false
        }
        player.pause()
        UIApplication.shared.isIdleTimerDisabled = false
        publish()
    }

    func togglePlay() { wantsPlay ? pause() : resume() }

    func seek(to seconds: Double) {
        guard !isLive, player.currentItem != nil else { return }
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        elapsed = target
        lastFrameAt = Date()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            DispatchQueue.main.async { self?.publish() }
        }
    }

    func skip(_ seconds: Double) { seek(to: elapsed + seconds) }

    /// +1 为列表中的下一条（更早的节目），-1 为上一条
    @discardableResult
    func step(_ offset: Int) -> Bool {
        // 在正在播放的那一档里切换，不受正在浏览哪一档影响；直播不在任何列表里
        let list = lists[playingColumn] ?? []
        guard let current, let index = list.firstIndex(of: current),
              list.indices.contains(index + offset) else { return false }
        load(list[index + offset])
        return true
    }

    // MARK: - 停车确认与速度

    /// 临时关闭行驶检测（上车排查没有画面的问题）。改回 true 就恢复
    static let motionCheck = false
    /// false：点节目就直接出画面，不用先点“我已停车”
    static let askParked = false

    // 不需要手动确认时自动放行；行驶检测打开的情况下，行驶中仍会被 gate 拒绝，停稳后自动恢复
    private func showPictureIfDirect() {
        guard !Self.askParked, !isLive, current != nil, !gate.allowsVideo else { return }
        confirmParked()
    }

    func confirmParked() {
        // 直播没有画面，永远不进入出画面状态
        guard !isLive else {
            logger.notice("confirm parked: refused (live)")
            return
        }
        now = Date()
        let ok = gate.confirmParked(now: now)
        CarLog.write("confirm parked: \(ok)")
        logger.notice("confirm parked: \(ok ? "accepted" : "refused (moving)", privacy: .public)")
        lastFrameAt = now
    }

    private func speedChanged(_ value: Double, accuracy: Double, at time: Date) {
        #if DEBUG && targetEnvironment(simulator)
        // 模拟器的 speedAccuracy 恒为 -1；验证停稳判断时用 -simSpeedAccuracy 0.5 补一个精度（不改速度，只在模拟器编译）
        let simulated = UserDefaults.standard.double(forKey: "simSpeedAccuracy")
        let accuracy = accuracy < 0 && simulated > 0 ? simulated : accuracy
        #endif
        #if DEBUG
        logger.notice("speed \(value, format: .fixed(precision: 2), privacy: .public) accuracy \(accuracy, format: .fixed(precision: 2), privacy: .public)")
        #endif
        guard Self.motionCheck else { return }
        let wasAllowed = gate.allowsVideo
        gate.update(speed: value, accuracy: accuracy, at: time)
        if wasAllowed, !gate.allowsVideo {
            logger.notice("moving at \(value, privacy: .public) m/s: picture stopped, audio continues")
            clearPicture()
            publish()
        }
    }

    private func clearPicture() {
        frameGeneration += 1
        lastFrame = nil
        lastBuffer = nil
        rerenderPending = false
        videoStalled = false
        preview = still
    }

    // MARK: - 黑屏模式

    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.session.role == .windowApplication }?.screen
    }

    func enterBlackScreen() {
        guard current != nil, playError == nil, let screen else { return }
        let original = screen.brightness
        screen.brightness = dimmer.dim(current: original)
        blackScreen = true
        UIApplication.shared.isIdleTimerDisabled = true
        logger.notice("black screen on: brightness \(original, privacy: .public) -> \(screen.brightness, privacy: .public)")
    }

    func exitBlackScreen(reason: String) {
        if let value = dimmer.restore() {
            screen?.brightness = value
            logger.notice("black screen off (\(reason, privacy: .public)): brightness restored to \(value, privacy: .public), now \(self.screen?.brightness ?? -1, privacy: .public)")
        }
        if blackScreen {
            blackScreen = false
            UIApplication.shared.isIdleTimerDisabled = wantsPlay
        }
    }

    // MARK: - 直播

    private var liveStreamURL: URL {
        #if DEBUG
        // -liveURL <地址>：换掉直播地址验证重试；加 -liveBadOpens N 则只有前 N 次用它
        liveOpens += 1
        let bad = UserDefaults.standard.integer(forKey: "liveBadOpens")
        if let text = UserDefaults.standard.string(forKey: "liveURL"), let url = URL(string: text),
           bad == 0 || liveOpens <= bad {
            return url
        }
        #endif
        return NewsAPI.liveURL
    }

    private func openLive() {
        lastProgressAt = Date()
        lastLiveTime = nil
        isLoading = true
        open(liveStreamURL, at: 0)
    }

    private func liveFailed(_ reason: String) {
        guard isLive, wantsPlay, playError == nil, retryTask == nil else { return }
        let since = failingSince ?? lastProgressAt
        failingSince = since
        if LiveRetry.shouldGiveUp(since: since, now: Date()) {
            fail("直播打不开：\(reason)")
            return
        }
        retryCount += 1
        let delay = LiveRetry.delay(attempt: retryCount)
        logger.notice("live retry \(self.retryCount, privacy: .public) in \(Int(delay), privacy: .public)s: \(reason, privacy: .public)")
        itemStatus = nil
        player.replaceCurrentItem(with: nil)
        reconnecting = true
        isLoading = true
        // 重试间隙没有声音，锁屏时申请一点后台时间
        if retryBackground == .invalid {
            retryBackground = UIApplication.shared.beginBackgroundTask(withName: "live-retry") { [weak self] in
                MainActor.assumeIsolated { self?.endRetryBackground() }
            }
        }
        retryTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            retryTask = nil
            openLive()
        }
        publish()
    }

    // 每秒检查一次：位置在走就是正常；长时间不走（含一直 waiting）就重新载入
    private func checkLive(_ date: Date) {
        guard isLive, wantsPlay else { return }
        let time = player.currentTime().seconds
        let advancing = player.timeControlStatus == .playing && time.isFinite && lastLiveTime.map { time > $0 + 0.2 } == true
        lastLiveTime = time.isFinite ? time : nil
        if advancing {
            if failingSince != nil { logger.notice("live recovered after \(self.retryCount, privacy: .public) retries") }
            lastProgressAt = date
            isLoading = false
            stopRetrying()
        } else if let failingSince, LiveRetry.shouldGiveUp(since: failingSince, now: date) {
            fail("直播打不开：网络连接不上，请稍后重试")
        } else if date.timeIntervalSince(lastProgressAt) > LiveRetry.stallTimeout {
            liveFailed("长时间没有数据")
        }
    }

    private func stopRetrying() {
        retryTask?.cancel()
        retryTask = nil
        retryCount = 0
        failingSince = nil
        reconnecting = false
        endRetryBackground()
    }

    private func endRetryBackground() {
        guard retryBackground != .invalid else { return }
        UIApplication.shared.endBackgroundTask(retryBackground)
        retryBackground = .invalid
    }

    private func setStill(thumbnail: UIImage?) {
        self.thumbnail = thumbnail
        // 直播是纯文字卡片：大字就是节目名，下面不再重复
        let image = VideoFrames.still(thumbnail: thumbnail, title: nowPlayingTitle,
                                      caption: isLive ? "" : current?.label ?? "", zoom: zoom)
        still = image
        stillArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        if !gate.allowsVideo || videoStalled || lastFrame == nil { preview = image }
    }

    // MARK: - 出帧

    // DispatchSourceTimer：画面是给车机的，不跟随手机屏幕刷新，锁屏后也继续。
    // 轮询频率 60 Hz 高于片源，有新帧才处理
    private func startTimer() {
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        let date = Date()
        if gate.allowsVideo { renderNextFrame() }
        if date.timeIntervalSince(lastSecond) >= 1 { everySecond(date) }
    }

    private func renderNextFrame() {
        // 上一帧还在画就不取新帧，不堆积
        guard !rendering, let frame = frames.nextFrame() else { return }
        lastBuffer = frame.buffer
        guard pacer.accept(frame.time, limit: fps == Self.originalFPS ? nil : fps) else { return }
        render(frame.buffer, forcePreview: false)
    }

    // 缩放变化（包括暂停时）：用最近一帧重画
    private func rerender() {
        guard gate.allowsVideo, !videoStalled, let lastBuffer else { return }
        if rendering {
            rerenderPending = true
        } else {
            render(lastBuffer, forcePreview: true)
        }
    }

    private func render(_ buffer: CVPixelBuffer, forcePreview: Bool) {
        rendering = true
        let generation = frameGeneration
        let zoom = zoom
        let context = frames.context(inBackground: UIApplication.shared.applicationState == .background)
        Task.detached(priority: .userInitiated) { [weak self] in
            let image = VideoFrames.render(buffer, zoom: zoom, context: context)
            await self?.rendered(image, generation: generation, forcePreview: forcePreview)
        }
    }

    private func rendered(_ image: UIImage?, generation: Int, forcePreview: Bool) {
        rendering = false
        defer {
            if rerenderPending {
                rerenderPending = false
                rerender()
            }
        }
        // 渲染期间可能开始行驶或换了节目：必须再检查一次
        guard let image, generation == frameGeneration, gate.allowsVideo else { return }
        lastFrame = image
        lastFrameAt = Date()
        if videoStalled { videoStalled = false }
        if forcePreview || lastFrameAt.timeIntervalSince(lastPreview) >= 0.1 {
            lastPreview = lastFrameAt
            preview = image
        }
        publish()
    }

    private func everySecond(_ date: Date) {
        let span = date.timeIntervalSince(lastSecond)
        lastSecond = date
        now = date
        showPictureIfDirect()
        sentFPS = Int((Double(sentThisSecond) / span).rounded())
        takenFPS = Int((Double(delivered.take()) / span).rounded())
        sentThisSecond = 0

        let time = player.currentTime().seconds
        if time.isFinite, player.currentItem?.status == .readyToPlay { elapsed = time }
        if let seconds = player.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 { duration = seconds }

        // 锁屏/后台时系统可能不再给视频帧：封面退回缩略图，声音不受影响
        let playing = player.timeControlStatus == .playing
        if gate.allowsVideo, playing, date.timeIntervalSince(lastFrameAt) > 1.5 {
            videoStalled = true
            lastFrame = nil
            preview = still
        }
        UIApplication.shared.isIdleTimerDisabled = wantsPlay || blackScreen
        checkLive(date)
        // 静态封面或暂停时每秒刷新一次进度和状态
        if !gate.allowsVideo || videoStalled || !playing { publish() }

        logger.notice("STATS sent=\(self.sentFPS, privacy: .public) taken=\(self.takenFPS, privacy: .public) target=\(self.fps, privacy: .public) video=\(self.gate.allowsVideo, privacy: .public) stalled=\(self.videoStalled, privacy: .public) playing=\(playing, privacy: .public) t=\(self.elapsed, format: .fixed(precision: 1), privacy: .public) size=\(Int(self.player.currentItem?.presentationSize.width ?? 0), privacy: .public)x\(Int(self.player.currentItem?.presentationSize.height ?? 0), privacy: .public) push=\(NowPlayingPush.isAvailable, privacy: .public)")
        let state = ["active", "inactive", "background"][UIApplication.shared.applicationState.rawValue]
        let route = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")
        CarLog.write("sent=\(sentFPS) taken=\(takenFPS) target=\(fps) video=\(gate.allowsVideo) stalled=\(videoStalled) playing=\(playing) t=\(Int(elapsed)) app=\(state) route=\(route) push=\(NowPlayingPush.isAvailable)")
        #if DEBUG
        if isLive, let item = player.currentItem, let range = item.seekableTimeRanges.last?.timeRangeValue {
            // behind：离直播最新位置还差多少秒
            logger.notice("LIVE t=\(item.currentTime().seconds, format: .fixed(precision: 1), privacy: .public) edge=\(range.end.seconds, format: .fixed(precision: 1), privacy: .public) behind=\(range.end.seconds - item.currentTime().seconds, format: .fixed(precision: 1), privacy: .public)")
        }
        #endif
    }

    // MARK: - Now Playing

    // 同一期播放过程中固定不变
    private var nowPlayingTitle: String { isLive ? Episode.live.title : playingColumn.name }

    /// 直播和点播的进度字段。IsLiveStream 每次都显式发送，否则车机可能一直显示 LIVE
    nonisolated static func timingInfo(isLive: Bool, elapsed: Double, duration: Double) -> [String: Any] {
        var info: [String: Any] = [MPNowPlayingInfoPropertyIsLiveStream: isLive]
        // 直播不发时长和已播放时间
        guard !isLive else { return info }
        if elapsed.isFinite { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed }
        if duration.isFinite, duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        return info
    }

    private func publish() {
        guard let current else { return }
        let artwork: MPMediaItemArtwork
        if gate.allowsVideo, !videoStalled, let image = lastFrame {
            let delivered = self.delivered
            let ticket = DeliveredFrames.Ticket()
            artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in
                delivered.add(ticket)
                return image
            }
            sentThisSecond += 1
        } else if let stillArtwork {
            artwork = stillArtwork
        } else {
            return
        }
        let time = player.currentTime().seconds
        var info: [String: Any] = [
            // 标题固定：车机对标题变化单独限速
            MPMediaItemPropertyTitle: nowPlayingTitle,
            MPMediaItemPropertyArtist: isLive ? "直播 · 仅声音" : current.label,
            MPMediaItemPropertyArtwork: artwork,
            MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? 1.0 : 0.0,
            // 固定标识：每一帧都是同一首“歌”的新封面
            MPNowPlayingInfoPropertyExternalContentIdentifier: "xwlb.\(current.guid)",
        ]
        let position = (time.isFinite && player.currentItem?.status == .readyToPlay) ? time : elapsed
        info.merge(Self.timingInfo(isLive: isLive, elapsed: position, duration: duration)) { $1 }
        let center = MPNowPlayingInfoCenter.default()
        NowPlayingPush.skipWait(center)
        center.nowPlayingInfo = info
    }

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerModel, MPRemoteCommandEvent) -> Bool) {
            command.addTarget { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, self.current != nil else { return .noActionableNowPlayingItem }
                    return action(self, event) ? .success : .commandFailed
                }
            }
        }
        on(center.playCommand) { model, _ in model.resume(); return true }
        on(center.pauseCommand) { model, _ in model.pause(); return true }
        on(center.togglePlayPauseCommand) { model, _ in model.togglePlay(); return true }
        on(center.nextTrackCommand) { model, _ in model.step(1) }
        on(center.previousTrackCommand) { model, _ in model.step(-1) }
        on(center.changePlaybackPositionCommand) { model, event in
            guard !model.isLive, let event = event as? MPChangePlaybackPositionCommandEvent else { return false }
            model.seek(to: event.positionTime)
            return true
        }
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
    }

    // MARK: - 音频会话与系统事件

    private func activateSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            // 非混音 .playback：只有这样才能成为 Now Playing App
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            logger.error("audio session: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func observeSystem() {
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (PlayerModel, Notification) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    if let self { action(self, note) }
                }
            })
        }
        on(AVAudioSession.interruptionNotification) { model, note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began {
                model.resumeAfterInterruption = model.wantsPlay
                model.pause()
            } else {
                let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if options.contains(.shouldResume), model.resumeAfterInterruption { model.resume() }
                model.resumeAfterInterruption = false
            }
        }
        on(AVAudioSession.routeChangeNotification) { model, note in
            CarLog.write("route change: reason \(note.userInfo?[AVAudioSessionRouteChangeReasonKey] ?? "?")")
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            // 插上 CarPlay 时车上的蓝牙会断开，也会走到这里：声音已经转到 CarPlay，不算离开车
            guard !AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: { $0.portType == .carAudio }) else { return }
            CarLog.write("device gone: paused, picture revoked")
            // CarPlay / 耳机断开：暂停，并回到“仅声音”
            model.resumeAfterInterruption = false
            model.gate.revoke()
            model.clearPicture()
            model.pause()
        }
        on(AVPlayerItem.didPlayToEndTimeNotification) { model, note in
            guard (note.object as? AVPlayerItem) === model.player.currentItem else { return }
            if model.isLive { model.liveFailed("直播流中断") } else { model.pause() }
        }
        on(AVPlayerItem.failedToPlayToEndTimeNotification) { model, note in
            if model.isLive, (note.object as? AVPlayerItem) === model.player.currentItem { model.liveFailed("直播流中断") }
        }
        on(UIApplication.willResignActiveNotification) { model, _ in model.exitBlackScreen(reason: "resign active") }
        on(UIApplication.didEnterBackgroundNotification) { model, _ in model.exitBlackScreen(reason: "background") }
        on(UIApplication.didBecomeActiveNotification) { model, _ in
            // 回到前台：重新挂一次取帧输出，让画面恢复
            if !model.isLive, let item = model.player.currentItem {
                model.frames.attach(to: item)
                model.lastFrameAt = Date()
            }
        }
    }
}
