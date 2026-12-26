import Foundation

/// “是否允许显示动态画面”的纯逻辑。没有任何关闭开关。
struct DrivingGate: Equatable {
    /// 约 5 km/h
    static let speedLimit: Double = 1.4
    /// 达到这个速度（约 11 km/h）的读数，不管精度如何都立即停画面
    static let fastSpeed: Double = 3
    /// 低速读数的 speedAccuracy 超过这个值就不当作“停稳”的证据
    static let reliableAccuracy: Double = 2
    /// 检测到行驶后，需要连续这么久的有效低速才接受“我已停车”
    static let settleTime: TimeInterval = 5
    /// 两个低速读数间隔超过这个值就不算连续
    static let settleGap: TimeInterval = 3
    /// 超过这么久没有新的有效速度，就认为当前无法自动检测
    static let speedFreshness: TimeInterval = 10
    /// 最后一次检测到行驶后即使丢了定位（隧道等），这段时间内仍按行驶处理
    static let movingHold: TimeInterval = 60

    private(set) var userConfirmedParked = false
    /// 检测到过行驶，还没有停稳
    private(set) var needsSettle = false
    private var lastSpeed: Double?
    private var lastSpeedAt: Date?
    private var lastMovingAt: Date?
    private var stillSince: Date?
    private var stillLast: Date?

    /// 只有用户确认过停车才可能为 true；一旦检测到行驶，确认立即作废
    var allowsVideo: Bool { userConfirmedParked }

    func isMoving(now: Date) -> Bool {
        guard let lastSpeed, let lastSpeedAt, lastSpeed > Self.speedLimit else { return false }
        return now.timeIntervalSince(lastSpeedAt) <= Self.movingHold
    }

    func hasFreshSpeed(now: Date) -> Bool {
        guard let lastSpeedAt else { return false }
        return now.timeIntervalSince(lastSpeedAt) <= Self.speedFreshness
    }

    func canConfirm(now: Date) -> Bool {
        guard needsSettle else { return true }
        // 行驶后丢了定位：过了 movingHold 才放行
        guard let lastMovingAt else { return true }
        return !hasFreshSpeed(now: now) && now.timeIntervalSince(lastMovingAt) > Self.movingHold
    }

    /// CoreLocation 的 speed / speedAccuracy 小于 0 表示无效
    mutating func update(speed: Double, accuracy: Double, at time: Date) {
        guard speed >= 0 else { return }
        if speed > Self.speedLimit {
            stillSince = nil
            // GPS 漂移：略超限但误差比读数本身还大，不据此停画面
            if speed < Self.fastSpeed, accuracy < 0 || accuracy >= speed { return }
            userConfirmedParked = false
            needsSettle = true
            lastMovingAt = time
        } else {
            guard accuracy >= 0, accuracy <= Self.reliableAccuracy else { return }
            if let stillSince, let stillLast, time.timeIntervalSince(stillLast) <= Self.settleGap {
                if time.timeIntervalSince(stillSince) >= Self.settleTime { needsSettle = false }
            } else {
                stillSince = time
            }
            stillLast = time
        }
        lastSpeed = speed
        lastSpeedAt = time
    }

    /// 用户点“我已停车”。行驶中或尚未停稳一律拒绝。
    @discardableResult
    mutating func confirmParked(now: Date) -> Bool {
        userConfirmedParked = canConfirm(now: now)
        return userConfirmedParked
    }

    /// 换节目、断开车机：回到“仅声音”
    mutating func revoke() {
        userConfirmedParked = false
    }
}
