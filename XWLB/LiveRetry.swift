import Foundation

/// 直播断流后的重试节奏
enum LiveRetry {
    /// 连续这么久放不出声音就停止重试，显示错误
    static let giveUpAfter: TimeInterval = 60
    /// 播放位置这么久不动（一直 waiting、没有 failed）就当作断流
    static let stallTimeout: TimeInterval = 15

    /// 第 1、2 次重试前等 2、4 秒，之后固定 8 秒
    static func delay(attempt: Int) -> TimeInterval {
        min(8, pow(2, Double(max(1, attempt))))
    }

    static func shouldGiveUp(since: Date, now: Date) -> Bool {
        now.timeIntervalSince(since) >= giveUpAfter
    }
}
