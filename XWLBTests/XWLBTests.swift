import MediaPlayer
import XCTest
@testable import XWLB

final class DrivingGateTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_000_000)

    func testAudioOnlyUntilConfirmed() {
        var gate = DrivingGate()
        XCTAssertFalse(gate.allowsVideo)
        XCTAssertTrue(gate.confirmParked(now: t))
        XCTAssertTrue(gate.allowsVideo)
        gate.revoke()
        XCTAssertFalse(gate.allowsVideo)
    }

    func testMovingRevokesAndNeedsFiveStillSeconds() {
        var gate = DrivingGate()
        gate.confirmParked(now: t)
        gate.update(speed: 1.4, accuracy: 0.5, at: t)
        XCTAssertTrue(gate.allowsVideo)
        gate.update(speed: 5, accuracy: 0.5, at: t + 1)
        XCTAssertFalse(gate.allowsVideo)
        XCTAssertFalse(gate.confirmParked(now: t + 2))
        for second in 3...7 {
            gate.update(speed: 0, accuracy: 0.5, at: t + Double(second))
            XCTAssertFalse(gate.confirmParked(now: t + Double(second)), "只停了 \(second - 3) 秒")
        }
        gate.update(speed: 0, accuracy: 0.5, at: t + 8)
        XCTAssertFalse(gate.allowsVideo, "停稳后也不能自动恢复")
        XCTAssertTrue(gate.confirmParked(now: t + 30), "停稳过一次即可，之后定位不更新也能确认")
    }

    func testSettleStreakRestartsOnGapOrSpeeding() {
        var gate = DrivingGate()
        gate.update(speed: 10, accuracy: 1, at: t)
        for second in [1.0, 2, 3, 8, 9, 10] { gate.update(speed: 0, accuracy: 1, at: t + second) }
        XCTAssertFalse(gate.canConfirm(now: t + 10), "中间断了 5 秒")
        gate.update(speed: 2, accuracy: 0.3, at: t + 11)
        for second in 12...16 { gate.update(speed: 0, accuracy: 1, at: t + Double(second)) }
        XCTAssertFalse(gate.canConfirm(now: t + 16))
        gate.update(speed: 0, accuracy: 1, at: t + 17)
        XCTAssertTrue(gate.canConfirm(now: t + 17))
    }

    func testDriftIsIgnoredButFastAlwaysStops() {
        var gate = DrivingGate()
        gate.confirmParked(now: t)
        gate.update(speed: 2, accuracy: 4, at: t + 1)
        gate.update(speed: 2.5, accuracy: -1, at: t + 2)
        XCTAssertTrue(gate.allowsVideo, "误差比读数大的略超限读数是漂移")
        gate.update(speed: 2, accuracy: 0.5, at: t + 3)
        XCTAssertFalse(gate.allowsVideo, "可靠的超限读数立即停")
        for accuracy in [-1.0, 50] {
            var fast = DrivingGate()
            fast.confirmParked(now: t)
            fast.update(speed: DrivingGate.fastSpeed, accuracy: accuracy, at: t)
            XCTAssertFalse(fast.allowsVideo, "高速读数不看精度")
        }
    }

    func testUnreliableLowSpeedDoesNotCountAsStopped() {
        var gate = DrivingGate()
        gate.update(speed: 10, accuracy: 1, at: t)
        for second in 1...10 { gate.update(speed: 0, accuracy: second.isMultiple(of: 2) ? -1 : 8, at: t + Double(second)) }
        XCTAssertTrue(gate.isMoving(now: t + 10))
        XCTAssertFalse(gate.canConfirm(now: t + 10))
    }

    func testLostLocationKeepsMovingHold() {
        var gate = DrivingGate()
        gate.update(speed: -1, accuracy: -1, at: t)
        XCTAssertFalse(gate.hasFreshSpeed(now: t))
        XCTAssertTrue(gate.confirmParked(now: t))
        gate.update(speed: 10, accuracy: 1, at: t)
        gate.update(speed: -1, accuracy: -1, at: t + 1)
        XCTAssertFalse(gate.confirmParked(now: t + 2))
        XCTAssertFalse(gate.confirmParked(now: t + DrivingGate.movingHold))
        XCTAssertTrue(gate.confirmParked(now: t + DrivingGate.movingHold + 1))
    }
}

final class FramePacerTests: XCTestCase {
    private func accepted(limit: Int?) -> [Int] {
        var pacer = FramePacer()
        return (0..<250).filter { pacer.accept(Double($0) / 25, limit: limit) }
    }

    func testOriginalKeepsEveryFrame() {
        XCTAssertEqual(accepted(limit: nil).count, 250)
    }

    func testLowerLimitsDropEvenly() {
        for limit in [12, 15, 20] {
            let frames = accepted(limit: limit)
            XCTAssertEqual(Double(frames.count) / 10, Double(limit), accuracy: 0.2)
            let gaps = zip(frames, frames.dropFirst()).map { $1 - $0 }
            XCTAssertLessThanOrEqual(gaps.max()! - gaps.min()!, 1, "\(limit) fps 的间隔应只差一帧以内")
        }
    }

    func testSeekBackDoesNotStall() {
        var pacer = FramePacer()
        XCTAssertTrue(pacer.accept(100, limit: 12))
        XCTAssertTrue(pacer.accept(3, limit: 12))
    }
}

final class SettingsTests: XCTestCase {
    func testMigration() {
        let defaults = UserDefaults(suiteName: "xwlb.tests")!
        defaults.removePersistentDomain(forName: "xwlb.tests")
        XCTAssertEqual(PlayerModel.savedFPS(defaults), 25)
        XCTAssertEqual(PlayerModel.savedZoom(defaults), 0)
        defaults.set(24, forKey: "fps")
        defaults.set(true, forKey: "cropSquare")
        XCTAssertEqual(PlayerModel.savedFPS(defaults), 25)
        XCTAssertEqual(PlayerModel.savedZoom(defaults), 1)
        defaults.set(15, forKey: "fps")
        defaults.set(0.4, forKey: "zoom")
        XCTAssertEqual(PlayerModel.savedFPS(defaults), 15)
        XCTAssertEqual(PlayerModel.savedZoom(defaults), 0.4)
        defaults.removePersistentDomain(forName: "xwlb.tests")
    }

    func testZoomScale() {
        XCTAssertEqual(VideoFrames.scale(width: 640, height: 360, zoom: 0), 600.0 / 640, accuracy: 1e-6)
        XCTAssertEqual(VideoFrames.scale(width: 640, height: 360, zoom: 1), 600.0 / 360, accuracy: 1e-6)
        XCTAssertEqual(VideoFrames.scale(width: 640, height: 360, zoom: 0.5), (600.0 / 640 + 600.0 / 360) / 2, accuracy: 1e-6)
    }

    func testStillCoverFollowsZoom() throws {
        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }
        // 左上角：完整画面时是黑边，铺满时是图
        func cornerRed(_ zoom: Double) throws -> UInt8 {
            let cover = VideoFrames.still(thumbnail: thumbnail, caption: "", zoom: zoom)
            let attachment = XCTAttachment(image: cover)
            attachment.lifetime = .keepAlways
            add(attachment)
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(try XCTUnwrap(cover.cgImage?.cropping(to: CGRect(x: 5, y: 5, width: 1, height: 1))), in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return pixel[0]
        }
        XCTAssertLessThan(try cornerRed(0), 30)
        XCTAssertGreaterThan(try cornerRed(1), 200)
    }

    func testDimmerRestoresOriginal() {
        var dimmer = BrightnessDimmer()
        XCTAssertNil(dimmer.restore())
        XCTAssertEqual(dimmer.dim(current: 0.7), 0)
        _ = dimmer.dim(current: 0)
        XCTAssertEqual(dimmer.restore(), 0.7)
        XCTAssertNil(dimmer.restore())
    }
}

final class NewsAPITests: XCTestCase {
    func testHighQualityURL() {
        let url = URL(string: "https://x.example.com/asp/hls/main/0303000a/3/default/abc/main.m3u8?maxbr=2048")!
        XCTAssertEqual(NewsAPI.highQualityURL(from: url)?.absoluteString,
                       "https://x.example.com/asp/hls/850/0303000a/3/default/abc/850.m3u8")
        XCTAssertNil(NewsAPI.highQualityURL(from: URL(string: "https://x.example.com/a.m3u8")!))
    }

    func testParseList() throws {
        let json = #"{"data":{"list":[{"guid":"g","title":"《新闻联播》 20261225 19:00","length":"00:30:01","image":"http://a/b.jpg"}]}}"#
        let episode = try XCTUnwrap(NewsAPI.parseList(Data(json.utf8)).first)
        XCTAssertEqual(episode.label, "12月25日 19:00")
        XCTAssertEqual(episode.seconds, 1801)
        XCTAssertEqual(episode.imageURL?.absoluteString, "https://a/b.jpg")
        XCTAssertThrowsError(try NewsAPI.parseList(Data("<html>".utf8)))
    }
}

final class LiveAndColumnTests: XCTestCase {
    func testColumnTitles() throws {
        for (column, title, label) in [
            (Column.lianbo, "《新闻联播》 20261225 19:00", "12月25日 19:00"),
            (.zhaowen, "《朝闻天下》 20261226 08:00", "12月26日 08:00"),
            (.zhibojian, "《新闻直播间》 20261226 09:00", "12月26日 09:00"),
            (.zhibojian, "《新闻直播间》 20261226 05:00", "12月26日 05:00"),
        ] {
            let json = #"{"data":{"list":[{"guid":"g","title":"\#(title)"}]}}"#
            XCTAssertEqual(try NewsAPI.parseList(Data(json.utf8)).first?.label, label)
            XCTAssertTrue(title.contains(column.name))
            XCTAssertTrue(column.listURL.absoluteString.contains("id=\(column.id)&"))
        }
        XCTAssertEqual(Set(Column.allCases.map(\.id)).count, 3)
        XCTAssertEqual(Episode.live.label, "央视 13 直播")
    }

    func testLatestDay() {
        func episode(_ title: String) -> Episode { Episode(guid: title, title: title, time: nil, length: nil, image: nil) }
        let list = ["《新闻联播》 20261223 07:00", "《新闻联播》 20261225 19:00", "预告", "《新闻联播》 20261225 21:00", "《新闻联播》 20261224 21:00"].map(episode)
        XCTAssertEqual(NewsAPI.latestDay(list).map(\.label), ["12月25日 21:00", "12月25日 19:00"])
        XCTAssertEqual(NewsAPI.latestDay([episode("预告")]).count, 1, "认不出日期时不能变成空列表")
    }

    @MainActor
    func testLiveNeverShowsPicture() {
        let model = PlayerModel()
        model.play(.live)
        XCTAssertTrue(model.isLive)
        model.confirmParked()
        XCTAssertFalse(model.gate.allowsVideo)
        XCTAssertFalse(model.step(1))
        XCTAssertFalse(model.step(-1))
        model.pause()
        model.confirmParked()
        XCTAssertFalse(model.gate.allowsVideo)
    }

    @MainActor
    func testEpisodeShowsPictureDirectlyButLiveDoesNot() {
        let model = PlayerModel()
        model.play(Episode(guid: "test", title: "《新闻联播》 20261225 19:00", time: nil, length: nil, image: nil))
        XCTAssertEqual(model.gate.allowsVideo, !PlayerModel.askParked)
        model.play(.live)
        XCTAssertFalse(model.gate.allowsVideo)
        model.pause()
    }

    func testRetryDelays() {
        XCTAssertEqual((1...6).map { LiveRetry.delay(attempt: $0) }, [2, 4, 8, 8, 8, 8])
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertFalse(LiveRetry.shouldGiveUp(since: start, now: start + 59))
        XCTAssertTrue(LiveRetry.shouldGiveUp(since: start, now: start + 60))
    }

    func testIsLiveStream() {
        let live = PlayerModel.timingInfo(isLive: true, elapsed: .nan, duration: .nan)
        XCTAssertEqual(live[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
        XCTAssertNil(live[MPMediaItemPropertyPlaybackDuration])
        XCTAssertNil(live[MPNowPlayingInfoPropertyElapsedPlaybackTime])
        let vod = PlayerModel.timingInfo(isLive: false, elapsed: 3, duration: 1800)
        XCTAssertEqual(vod[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, false)
        XCTAssertEqual(vod[MPMediaItemPropertyPlaybackDuration] as? Double, 1800)
    }
}
