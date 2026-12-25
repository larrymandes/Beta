import Foundation

// Append each page once. Loading more posts must not move the clip on screen.
struct PawlyGramClipOrder {
    private(set) var recent: [Int32] = []
    private var shuffled: [Int32] = []
    private var known = Set<Int32>()

    mutating func append(_ ids: [Int32]) {
        var fresh: [Int32] = []
        for id in ids where known.insert(id).inserted {
            fresh.append(id)
        }
        recent.append(contentsOf: fresh)
        shuffled.append(contentsOf: fresh.shuffled())
    }

    func ids(shuffle: Bool, likedOnly: Bool) -> [Int32] {
        return shuffle && !likedOnly ? shuffled : recent
    }
}

// Only read public post metadata delivered in the HTML. Never serialize page state or cookies.
struct PawlyGramClip {
    var media: URL
    private var hd: URL?
    private var original: URL?
    var friendKey: String?
    func quality(_ high: Bool) -> Self {
        var copy = self
        if let original { copy.media = high ? (hd ?? original) : original }
        return copy
    }

    // Only progressive MP4 variants. The resource loader cannot play HEVC-only or HLS playlists here.
    private static func higherQuality(_ video: [String: Any]) -> URL? {
        let options = video["bitrateInfo"] as? [[String: Any]] ?? video["bitrate_info"] as? [[String: Any]] ?? []
        var best = video["bitrate"] as? Int ?? 0
        var result: URL?
        for option in options {
            guard let bitrate = option["Bitrate"] as? Int, bitrate > best,
                  (option["CodecType"] as? String ?? "h264").lowercased() == "h264",
                  let source = option["PlayAddr"] as? [String: Any],
                  let urls = source["UrlList"] as? [String],
                  let url = urls.compactMap({ mediaURL($0) }).first(where: { !$0.path.hasSuffix(".m3u8") }) else { continue }
            best = bitrate
            result = url
        }
        return result
    }
    let photos: [URL]
    let audio: URL?
    var channelId: Int32?
    var source: URL?

    private static func mediaURL(_ value: Any?) -> URL? {
        guard let raw = value as? String, let url = URL(string: raw),
              url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(),
              [".tiktok.com", ".tiktokcdn.com", ".tiktokcdn-eu.com", ".tiktokcdn-us.com"].contains(where: { host.hasSuffix($0) }) else { return nil }
        return url
    }

    let id: String
    let handle: String
    let author: String
    let caption: String
    let cover: URL?
    let avatar: URL?
    let followers: Int?
    let views: Int?
    let posted: Date?
    let counts: [Int?]

    private static let hashtag = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}_])#[\p{L}\p{N}\p{M}_]+"#)

    static func hashtags(in text: String) -> [NSRange] {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return hashtag?.matches(in: text, range: range).map { $0.range } ?? []
    }

    func matches(channelLink: URL, sharedLink: URL, knownId: String?) -> Bool {
        if let knownId { return knownId == id }
        if Self.isPostPath(channelLink.path) { return channelLink.lastPathComponent == id }
        return channelLink.host == sharedLink.host && channelLink.lastPathComponent == sharedLink.lastPathComponent
    }

    static func isPostPath(_ path: String) -> Bool {
        return path.range(of: #"^/@[a-zA-Z0-9_.]{1,64}/(?:photo|video)/[0-9]{12,24}$"#, options: .regularExpression) != nil
    }

    static func firstPost(in text: String) -> URL? {
        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            let value = String(token).trimmingCharacters(in: CharacterSet(charactersIn: ".,;()[]<>!"))
            if let url = postURL(value) { return url }
        }
        return nil
    }

    static func postURL(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let path = parts.path
        if ["www.tiktok.com", "m.tiktok.com", "tiktok.com"].contains(host), isPostPath(path) {
            parts.host = "www.tiktok.com"
        } else if ["vm.tiktok.com", "vt.tiktok.com"].contains(host) {
            guard path.range(of: #"^/[a-zA-Z0-9_-]{4,64}/?$"#, options: .regularExpression) != nil else { return nil }
        } else if host != "www.tiktok.com" || path.range(of: #"^/t/[a-zA-Z0-9_-]{4,64}/?$"#, options: .regularExpression) == nil {
            return nil
        }
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    var link: URL {
        return URL(string: "https://www.tiktok.com/@\(handle)/\(photos.isEmpty ? "video" : "photo")/\(id)")!
    }

    init?(_ post: [String: Any]) {
        guard let id = post["id"] as? String, id.range(of: "^[0-9]{12,24}$", options: .regularExpression) != nil,
              let account = post["author"] as? [String: Any], let handle = account["uniqueId"] as? String,
              handle.range(of: "^[a-zA-Z0-9_.]{1,64}$", options: .regularExpression) != nil,
              post["isAd"] as? Bool != true, post["isProhibited"] as? Bool != true,
              post["privateItem"] as? Bool != true, account["isEmbedBanned"] as? Bool != true else { return nil }
        if let gallery = post["imagePost"] as? [String: Any] {
            guard let images = gallery["images"] as? [[String: Any]], !images.isEmpty, images.count <= 100 else { return nil }
            let slides: [URL] = images.compactMap { image in
                guard let imageURL = image["imageURL"] as? [String: Any], let list = imageURL["urlList"] as? [String] else { return nil }
                return list.compactMap { Self.mediaURL($0) }.first
            }
            guard slides.count == images.count, let first = slides.first else { return nil }
            let music = post["music"] as? [String: Any]
            self.photos = slides
            self.media = first
            self.cover = first
            self.audio = Self.mediaURL(music?["playUrl"]) ?? Self.mediaURL(music?["playUrlV2"])
        } else {
            guard let video = post["video"] as? [String: Any], let media = Self.mediaURL(video["playAddr"]) else { return nil }
            self.photos = []
            self.original = media
            self.hd = Self.higherQuality(video)
            self.media = media
            self.cover = Self.mediaURL(video["cover"]) ?? Self.mediaURL(video["originCover"])
            self.audio = nil
        }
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
        let statsV2 = post["statsV2"] as? [String: Any]
        self.views = stats?["playCount"] as? Int ?? (statsV2?["playCount"] as? String).flatMap { Int($0) }
        let timestamp = (post["createTime"] as? NSNumber)?.doubleValue ?? (post["createTime"] as? String).flatMap { Double($0) }
        self.posted = timestamp.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        self.counts = ["diggCount", "commentCount", "shareCount"].map { stats?[$0] as? Int ?? (statsV2?[$0] as? String).flatMap { Int($0) } }
    }

    static func parse(_ data: Data) -> [PawlyGramClip] {
        guard let html = String(data: data, encoding: .utf8),
              let start = html.range(of: #"<script[^>]+id=["']__UNIVERSAL_DATA_FOR_REHYDRATION__["'][^>]*>"#, options: .regularExpression),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let page = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any],
              let scope = page["__DEFAULT_SCOPE__"] as? [String: Any] else { return [] }
        if let feed = scope["webapp.foryou.video"] as? [String: Any], let posts = feed["itemList"] as? [[String: Any]] {
            return posts.compactMap { PawlyGramClip($0) }
        }
        if let detail = scope["webapp.video-detail"] as? [String: Any], let info = detail["itemInfo"] as? [String: Any],
           let post = info["itemStruct"] as? [String: Any], let clip = PawlyGramClip(post) {
            return [clip]
        }
        return []
    }
}
