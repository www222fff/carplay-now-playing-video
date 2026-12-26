// Adapted from Video on CarPlay (MIT) — see THIRD_PARTY_LICENSE
import MediaPlayer
import ObjectiveC

// iOS batches Now Playing updates and passes them on at most every half second. MPNowPlayingInfoCenter keeps the time
// of the last push in the private `_pushDate` ivar; moving it into the past before each update sends every frame
// right away. It is private: if the ivar is renamed or missing, nothing is touched (about 2 fps then).
enum NowPlayingPush {
    static let isAvailable: Bool = {
        let cls: AnyClass = MPNowPlayingInfoCenter.self
        return class_getInstanceVariable(cls, "_pushDate") != nil && class_getInstanceVariable(cls, "_accessQueue") != nil
    }()

    // Called right before the next nowPlayingInfo assignment
    static func skipWait(_ center: MPNowPlayingInfoCenter = .default()) {
        guard isAvailable, let queue = center.value(forKey: "accessQueue") as? DispatchQueue else { return }
        queue.sync { center.setValue(Date.distantPast, forKey: "pushDate") }
    }
}

// Counts frames iOS really took: the artwork block is only called for artwork that was passed on. Each frame counts
// once, even if it is asked for in several sizes. The block runs on iOS's own queue, hence the lock.
final class DeliveredFrames: @unchecked Sendable {
    final class Ticket: @unchecked Sendable { fileprivate var taken = false }

    private let lock = NSLock()
    private var count = 0

    func add(_ ticket: Ticket) {
        lock.lock(); defer { lock.unlock() }
        guard !ticket.taken else { return }
        ticket.taken = true
        count += 1
    }

    func take() -> Int {
        lock.lock(); defer { count = 0; lock.unlock() }
        return count
    }
}
