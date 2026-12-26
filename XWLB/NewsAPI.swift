import Foundation

struct Episode: Identifiable, Equatable, Decodable {
    let guid: String
    let title: String
    let time: String?
    let length: String?
    let image: String?

    var id: String { guid }

    /// 央视 13 声音直播：不在任何节目列表里，没有时长
    static let live = Episode(guid: "live.cctv13", title: "央视 13 直播", time: nil, length: nil, image: nil)
    var isLive: Bool { guid == Episode.live.guid }

    /// “12月25日 19:00”。标题形如「《新闻联播》 20261225 19:00」，解析不了就用 time 或原标题
    var label: String {
        if let match = title.firstMatch(of: /(\d{4})(\d{2})(\d{2})\s+(\d{2}:\d{2})/),
           let month = Int(match.2), let day = Int(match.3) {
            return "\(month)月\(day)日 \(match.4)"
        }
        return time ?? title
    }

    /// 排序和筛选用的“202612251900”，取自标题
    var airTime: String? {
        title.firstMatch(of: /(\d{8})\s+(\d{2}):(\d{2})/).map { "\($0.1)\($0.2)\($0.3)" }
    }

    var seconds: Double? {
        guard let length else { return nil }
        let parts = length.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    var imageURL: URL? { image.flatMap { URL(string: NewsAPI.https($0)) } }
}

struct NewsError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 可回看的栏目。ID 取自 tv.cctv.com/lm/ 下各栏目页源码
enum Column: CaseIterable {
    case lianbo, zhaowen, zhibojian

    var name: String {
        switch self {
        case .lianbo: "新闻联播"
        case .zhaowen: "朝闻天下"
        case .zhibojian: "新闻直播间"
        }
    }

    var id: String {
        switch self {
        case .lianbo: "TOPC1451528971114112"
        case .zhaowen: "TOPC1451558496100826"
        case .zhibojian: "TOPC1451559129520755"
        }
    }

    var listURL: URL {
        URL(string: "https://api.cntv.cn/NewVideo/getVideoListByColumn?id=\(id)&n=20&sort=desc&p=1&mode=0&serviceId=tvcctv")!
    }
}

enum NewsAPI {
    /// 央视官方的 13 套声音流（只有一路 AAC，没有画面）
    static let liveURL = URL(string: "https://piccpndks.v.kcdnvip.com/audio/cctv13_2.m3u8")!

    private struct ListResponse: Decodable {
        struct Payload: Decodable { let list: [Episode] }
        let data: Payload
    }

    private struct VideoInfo: Decodable { let hls_url: String? }

    static func https(_ text: String) -> String {
        text.hasPrefix("http://") ? "https://" + text.dropFirst(7) : text
    }

    static func parseList(_ data: Data) throws -> [Episode] {
        guard let response = try? JSONDecoder().decode(ListResponse.self, from: data) else {
            throw NewsError(message: "节目列表解析失败（接口可能已改版）")
        }
        guard !response.data.list.isEmpty else { throw NewsError(message: "节目列表是空的") }
        return response.data.list
    }

    static func fetchList(_ column: Column) async throws -> [Episode] {
        latestDay(try parseList(try await get(column.listURL)))
    }

    /// 只留最近有节目的那一天，新的在前（接口返回的顺序不完全按时间）。日期都认不出时原样返回
    static func latestDay(_ list: [Episode]) -> [Episode] {
        let dated = list.compactMap { episode in episode.airTime.map { (episode, $0) } }
        guard let day = dated.map({ $0.1.prefix(8) }).max() else { return list }
        return dated.filter { $0.1.hasPrefix(day) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// main 清单默认给 270p；/850/ 实测为 360p（个别节目另有 720p，这里不用）
    static func highQualityURL(from url: URL) -> URL? {
        let text = url.absoluteString
        guard text.contains("/main/"), let name = text.range(of: "main.m3u8") else { return nil }
        let replaced = String(text[..<name.lowerBound]) + "850.m3u8"
        return URL(string: replaced.replacingOccurrences(of: "/main/", with: "/850/"))
    }

    /// 按优先级返回可尝试的播放地址：850（能打开时），然后原始 hls_url
    static func streamURLs(guid: String) async throws -> [URL] {
        var components = URLComponents(string: "https://vdn.apps.cntv.cn/api/getHttpVideoInfo.do")!
        components.queryItems = [URLQueryItem(name: "pid", value: guid)]
        let data = try await get(components.url!)
        guard let info = try? JSONDecoder().decode(VideoInfo.self, from: data),
              let text = info.hls_url, !text.isEmpty, let original = URL(string: https(text)) else {
            throw NewsError(message: "没有拿到播放地址（接口可能已改版，或该节目暂不可看）")
        }
        if let high = highQualityURL(from: original),
           let playlist = try? await get(high),
           String(decoding: playlist.prefix(7), as: UTF8.self) == "#EXTM3U" {
            return [high, original]
        }
        return [original]
    }

    static func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw NewsError(message: "服务器返回错误 \(http.statusCode)")
            }
            return data
        } catch let error as NewsError {
            throw error
        } catch {
            throw NewsError(message: "网络连接失败：\(error.localizedDescription)")
        }
    }
}
