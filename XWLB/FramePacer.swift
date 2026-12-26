/// 按片源时间戳把帧率降到上限，丢帧分布均匀
struct FramePacer {
    private var due: Double?

    /// limit 为 nil 表示不限速（原始帧率）
    mutating func accept(_ time: Double, limit: Int?) -> Bool {
        guard let limit, limit > 0 else {
            due = nil
            return true
        }
        let interval = 1 / Double(limit)
        guard let next = due, abs(time - next) < interval * 2 else {
            // 第一帧，或快进/后退之后
            due = time + interval
            return true
        }
        if time < next - 0.002 { return false }
        // 落后太多就以当前帧为基准，避免之后连续放行
        due = time - next < interval ? next + interval : time + interval
        return true
    }
}
