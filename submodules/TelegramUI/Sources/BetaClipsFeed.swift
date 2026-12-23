import Foundation

// Only read public post metadata delivered in the HTML. Never serialize page state or cookies.
struct BetaClip {
    let id: String
    let handle: String
    let author: String
    let caption: String
    let avatar: URL?
    let followers: Int?
    let counts: [Int?]

    var link: URL {
        return URL(string: "https://www.tiktok.com/@\(handle)/video/\(id)")!
    }

    init?(_ post: [String: Any]) {
        guard let id = post["id"] as? String, id.range(of: "^[0-9]{12,24}$", options: .regularExpression) != nil,
              let account = post["author"] as? [String: Any], let handle = account["uniqueId"] as? String,
              handle.range(of: "^[a-zA-Z0-9_.]{1,64}$", options: .regularExpression) != nil,
              post["isAd"] as? Bool != true, post["isProhibited"] as? Bool != true,
              post["privateItem"] as? Bool != true, account["isEmbedBanned"] as? Bool != true,
              post["imagePost"] == nil, post["video"] != nil else { return nil }
        self.id = id
        self.handle = handle
        self.author = account["nickname"] as? String ?? handle
        self.caption = post["desc"] as? String ?? ""
        if let string = account["avatarThumb"] as? String, let url = URL(string: string),
           url.scheme == "https", let host = url.host, host.hasSuffix(".tiktokcdn.com") || host.hasSuffix(".tiktokcdn-eu.com") || host.hasSuffix(".tiktokcdn-us.com") {
            self.avatar = url
        } else {
            self.avatar = nil
        }
        let authorStats = post["authorStats"] as? [String: Any]
        self.followers = authorStats?["followerCount"] as? Int
        let stats = post["stats"] as? [String: Any]
        self.counts = ["diggCount", "commentCount", "shareCount"].map { stats?[$0] as? Int }
    }

    static func parse(_ data: Data) -> [BetaClip] {
        guard let html = String(data: data, encoding: .utf8),
              let start = html.range(of: #"<script[^>]+id=["']__UNIVERSAL_DATA_FOR_REHYDRATION__["'][^>]*>"#, options: .regularExpression),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let page = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any],
              let scope = page["__DEFAULT_SCOPE__"] as? [String: Any] else { return [] }
        if let feed = scope["webapp.foryou.video"] as? [String: Any], let posts = feed["itemList"] as? [[String: Any]] {
            return posts.compactMap { BetaClip($0) }
        }
        if let detail = scope["webapp.video-detail"] as? [String: Any], let info = detail["itemInfo"] as? [String: Any],
           let post = info["itemStruct"] as? [String: Any], let clip = BetaClip(post) {
            return [clip]
        }
        return []
    }
}

final class BetaClipsFeed {
    // Public permalink fallbacks from the initial selection. No private API, account or stored media URLs.
    private let initial = [
        "@misha_litenergy/video/7716567640017292577",
        "@velasha.aa/video/7707242399264771336",
        "@aimade_ru/video/7722393586884545805",
        "@erik.vaganyan/video/7720595040300666114",
        "@esli_chitaesh/video/7710575500128767254",
        "@alysonkern/video/7700012004093791501",
        "@beanieclaps/video/7719657909940014366",
        "@w_cody_tvc_2612/video/7720965053989637398",
        "@mimizalzalii/video/7715905886224534806"
    ]
    private let session: URLSession
    private var queue: [String] = []
    private var task: URLSessionDataTask?
    private var generation = 0
    private var seen = Set<String>()
    private var nextIndex = 0
    private var lastRefresh = Date.distantPast
    private(set) var items: [BetaClip] = []
    var changed: (() -> Void)?
    var loading: Bool { return task != nil || !queue.isEmpty }

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["Accept-Language": "ru-RU,ru;q=0.9,en-US;q=0.5"]
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: config)
        enqueueNext()
        pump()
    }

    deinit { session.invalidateAndCancel() }

    private func enqueueNext() {
        guard nextIndex < initial.count else { return }
        queue.append(initial[nextIndex])
        nextIndex += 1
    }

    func open(refresh: Bool = false) {
        if (refresh || lastRefresh == .distantPast) && Date().timeIntervalSince(lastRefresh) >= 20 {
            lastRefresh = Date()
            queue.insert("foryou", at: 0)
        }
        while nextIndex < initial.count && queue.count < 3 { enqueueNext() }
        pump()
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        queue.removeAll()
        nextIndex = 0
        lastRefresh = .distantPast
    }

    private func pump() {
        guard task == nil else { return }
        while let path = queue.first {
            queue.removeFirst()
            if let id = path.split(separator: "/").last, seen.contains(String(id)) { continue }
            let url = URL(string: "https://www.tiktok.com/\(path)?lang=ru-RU&region=US")!
            let activeGeneration = generation
            let request = session.dataTask(with: url) { [weak self] data, response, _ in
                let clips = (response as? HTTPURLResponse)?.statusCode == 200 ? data.map(BetaClip.parse) ?? [] : []
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.task?.originalRequest?.url == url, self.generation == activeGeneration else { return }
                    self.task = nil
                    for clip in clips where self.seen.insert(clip.id).inserted {
                        self.items.append(clip)
                    }
                    self.pump()
                    self.changed?()
                }
            }
            task = request
            request.resume()
            break
        }
    }
}
