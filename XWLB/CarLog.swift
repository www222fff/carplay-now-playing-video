import Foundation

/// 上车排查用：把播放和出帧情况写进 Documents/car-log.txt，只留在手机里。每次启动时超过 2 MB 就清空重来
enum CarLog {
    private static let queue = DispatchQueue(label: "car-log", qos: .utility)
    private static let handle: FileHandle? = {
        let url = URL.documentsDirectory.appending(path: "car-log.txt")
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        // 锁屏后也要能写
        if size == 0 || size > 2_000_000 {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.none])
        }
        let handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        return handle
    }()

    static func write(_ text: String) {
        let line = "\(Date().formatted(.iso8601.time(includingFractionalSeconds: false))) \(text)\n"
        queue.async { try? handle?.write(contentsOf: Data(line.utf8)) }
    }
}
