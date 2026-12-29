import Foundation
import CoreGraphics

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

    static func pinned(_ ranked: [Int32], displayed: [Int32]) -> [Int32] {
        if ranked.starts(with: displayed) { return ranked }
        let visible = Set(displayed)
        let available = Set(ranked)
        return displayed.filter { available.contains($0) } + ranked.filter { !visible.contains($0) }
    }

    func ids(shuffle: Bool, likedOnly: Bool) -> [Int32] {
        return shuffle && !likedOnly ? shuffled : recent
    }
}

// Only read public post metadata delivered in the HTML. Never serialize page state or cookies.
struct PawlyGramClip {
    var media: URL
    private(set) var sourceSize: CGSize = .zero
    private var streams: [URL] = []
    private var mirrors: [URL] = []
    private var original: URL?
    var friendKey: String?
    var playbackRevision = 0
    func quality(_ high: Bool, excluding: Set<URL> = []) -> Self {
        var copy = self
        guard let original else { return copy }
        var order = high ? streams : [original] + mirrors + streams
        if !order.contains(original) { order.append(original) }
        if let next = order.first(where: { !excluding.contains($0) }) { copy.media = next }
        return copy
    }

    private static func number(_ value: Any?) -> Int {
        if let n = value as? NSNumber { return n.intValue }
        return (value as? String).flatMap(Int.init) ?? 0
    }

    private static func progressive(_ value: Any?) -> URL? {
        if let url = mediaURL(value), !url.path.lowercased().hasSuffix(".m3u8") { return url }
        guard let object = value as? [String: Any] else { return nil }
        for key in ["UrlList", "urlList", "url_list", "URLList"] {
            if let urls = object[key] as? [String] {
                for raw in urls {
                    if let url = progressive(raw) { return url }
                }
            }
        }
        return nil
    }

    private static func playableStreams(_ video: [String: Any], original: URL?) -> (all: [URL], mirrors: [URL]) {
        let options = video["bitrateInfo"] as? [[String: Any]] ?? video["bitrate_info"] as? [[String: Any]] ?? []
        func dimension(_ item: [String: Any]) -> Int {
            let width = number(item["Width"] ?? item["width"])
            let height = number(item["Height"] ?? item["height"])
            return min(width, height)
        }
        var candidates: [(Int, Int, [URL])] = []
        var alternates = [URL]()
        if let original {
            candidates.append((dimension(video), number(video["bitrate"] ?? video["bitRate"]), [original]))
        }
        for option in options.prefix(32) {
            let bitrate = number(option["Bitrate"] ?? option["bitRate"] ?? option["bit_rate"] ?? option["bitrate"])
            let raw = option["PlayAddr"] ?? option["playAddr"] ?? option["play_addr"]
            let info = raw as? [String: Any] ?? [:]
            let key = (info["UrlKey"] as? String ?? "").lowercased()
            let declared = (option["CodecType"] ?? option["codecType"] ?? option["codec_type"]) as? String
            let codec = declared?.lowercased() ?? (key.contains("bytevc1") ? "hevc" : "h264")
            let hevc = ["h265", "h.265", "h265_hvc1", "hevc", "hvc1", "bytevc1", "hev1"].contains(codec)
            guard !key.contains("bytevc2"), !key.contains("av01"),
                  hevc || ["h264", "avc1", "avc", "h.264"].contains(codec),
                  let url = progressive(raw) else { continue }
            var side = dimension(info)
            if side == 0 { side = dimension(option) }
            if side == 0, let label = key.split(separator: "_").first(where: { $0.hasSuffix("p") && Int($0.dropLast()) != nil }) {
                side = Int(label.dropLast()) ?? 0
            }
            guard !hevc || side > 0 else { continue }
            let rawURLs = info["UrlList"] ?? info["urlList"] ?? info["url_list"]
            let mirrors = (rawURLs as? [String] ?? []).prefix(4).compactMap { progressive($0) }
            if let original, original == url || mirrors.contains(original) {
                alternates = mirrors.filter { $0.host != original.host }.prefix(1).map { $0 }
            }
            candidates.append((side, bitrate, [url] + mirrors))
        }
        candidates.sort { ($0.0, $0.1) > ($1.0, $1.1) }
        var unique = Set<URL>()
        // Keep one alternate CDN at the selected resolution before falling back.
        var result: [URL] = []
        for candidate in candidates {
            var hosts = Set<String>()
            for url in candidate.2 where hosts.count < 2 {
                guard hosts.insert(url.host ?? "").inserted, unique.insert(url).inserted else { continue }
                result.append(url)
            }
        }
        return (result, alternates)
    }

    // One entry per slide. Never associate a neighbouring slide's motion with a still.
    var motion: [URL?] = []
    private static func motionURL(_ image: [String: Any]) -> URL? {
        for key in ["video", "livePhoto", "livePhotoVideo", "livePhotoVideoURL", "videoURL", "videoUrl", "livePhotoUrl", "livePhotoURL", "live_photo_video"] {
            guard let raw = image[key] else { continue }
            if let url = progressive(raw) { return url }
            guard let object = raw as? [String: Any] else { continue }
            for field in ["playAddr", "PlayAddr", "play_addr", "videoURL", "videoUrl", "playUrl"] {
                if let url = progressive(object[field]) { return url }
            }
        }
        return nil
    }

    let canSave: Bool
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

    private static let hashtag = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}\p{M}_])(?:#[\p{L}\p{N}\p{M}_]+)+"#)

    static func hashtags(in text: String) -> [NSRange] {
        // Apply the word boundary to the entire run, then style each tag in UTF-16.
        let source = text as NSString
        var tags: [NSRange] = []
        for match in hashtag?.matches(in: text, range: NSRange(location: 0, length: source.length)) ?? [] {
            var start = match.range.location
            for tag in source.substring(with: match.range).split(separator: "#") {
                let length = 1 + tag.utf16.count
                tags.append(NSRange(location: start, length: length))
                start += length
            }
        }
        return tags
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
        guard let id = post["id"] as? String ?? (post["id"] as? NSNumber)?.stringValue, id.range(of: "^[0-9]{12,24}$", options: .regularExpression) != nil,
              let account = post["author"] as? [String: Any], let handle = account["uniqueId"] as? String,
              handle.range(of: "^[a-zA-Z0-9_.]{1,64}$", options: .regularExpression) != nil,
              post["isAd"] as? Bool != true, post["isProhibited"] as? Bool != true,
              post["privateItem"] as? Bool != true, account["isEmbedBanned"] as? Bool != true else { return nil }
        let controls = post["itemControl"] as? [String: Any]
        self.canSave = post["downloadOff"] as? Bool != true && controls?["canDownload"] as? Bool != false &&
            post["secret"] as? Bool != true && account["privateAccount"] as? Bool != true
        if let gallery = post["imagePost"] as? [String: Any] {
            guard let images = gallery["images"] as? [[String: Any]], !images.isEmpty, images.count <= 100 else { return nil }
            let slides: [URL] = images.compactMap { image in
                guard let imageURL = image["imageURL"] as? [String: Any], let list = imageURL["urlList"] as? [String] else { return nil }
                return list.compactMap { Self.mediaURL($0) }.first
            }
            guard slides.count == images.count, let first = slides.first else { return nil }
            let music = post["music"] as? [String: Any]
            self.photos = slides
            self.motion = images.map { Self.motionURL($0) }
            self.media = first
            self.cover = first
            self.audio = Self.mediaURL(music?["playUrl"]) ?? Self.mediaURL(music?["playUrlV2"])
        } else {
            guard let video = post["video"] as? [String: Any] else { return nil }
            let width = Self.number(video["width"] ?? video["Width"])
            let height = Self.number(video["height"] ?? video["Height"])
            if (1...32768).contains(width), (1...32768).contains(height) {
                sourceSize = CGSize(width: CGFloat(width), height: CGFloat(height))
            }
            let primary = Self.progressive(video["playAddr"] ?? video["play_addr"])
            let choices = Self.playableStreams(video, original: primary)
            guard let media = primary ?? choices.all.first else { return nil }
            self.photos = []
            self.original = media
            self.streams = choices.all
            self.mirrors = choices.mirrors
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

    static func parse(_ data: Data, requestedID: String? = nil) -> [PawlyGramClip] {
        guard data.count <= 8 * 1024 * 1024, let html = String(data: data, encoding: .utf8) else { return [] }
        typealias Object = [String: Any]
        func script(_ id: String) -> Object? {
            let tag = #"<script\b[^>]*\sid\s*=\s*["']"# + id + #"["'][^>]*>"#
            guard let start = html.range(of: tag, options: [.regularExpression, .caseInsensitive]),
                  let end = html.range(of: "</script>", options: .caseInsensitive, range: start.upperBound..<html.endIndex) else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8))) as? Object
        }
        func matched(_ post: Object) -> PawlyGramClip? {
            let raw = post["id"] as? String ?? (post["id"] as? NSNumber)?.stringValue
            if let requestedID, raw != requestedID { return nil }
            return PawlyGramClip(post)
        }
        if let scope = script("__UNIVERSAL_DATA_FOR_REHYDRATION__")?["__DEFAULT_SCOPE__"] as? Object {
            // Detail and an unrelated For You list can coexist on the same page.
            for key in ["webapp.video-detail", "webapp.reflow.video.detail", "webapp.photo-detail"] {
                guard let detail = scope[key] as? Object, let info = detail["itemInfo"] as? Object,
                      let post = info["itemStruct"] as? Object else { continue }
                if let clip = matched(post) { return [clip] }
            }
            if let feed = scope["webapp.foryou.video"] as? Object, let posts = feed["itemList"] as? [Object] {
                let clips = posts.compactMap(matched)
                if !clips.isEmpty { return clips }
            }
        }
        if let requestedID, let state = script("SIGI_STATE"), let items = state["ItemModule"] as? Object,
           var item = items[requestedID] as? Object {
            if let key = item["author"] as? String, let users = state["UserModule"] as? Object,
               let accounts = users["users"] as? Object, let user = accounts[key] as? Object {
                item["author"] = user
            }
            if let clip = matched(item) { return [clip] }
        }
        return []
    }
}

// Use all available width for a normal portrait clip. The unused region belongs
// below it. Shorter clips drift towards the centre of the unobstructed area.
enum PGVideoLayout {
    static func fit(_ source: CGSize, in bounds: CGRect, footer: CGFloat, centeredTop: CGFloat? = nil) -> CGRect {
        guard source.width > 0, source.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let top = min(bounds.height * 0.25, max(0, centeredTop ?? 0))
        let scale = min(bounds.width / source.width, (bounds.height - top) / source.height)
        let width = source.width * scale
        let height = source.height * scale
        let free = max(0, bounds.height - height)
        let portrait = min(1, max(0, (source.height / source.width - 1.0) / (16.0 / 9.0 - 1.0)))
        // Keep 9:16 edge-to-edge on a tall phone. Shorter frames share the
        // remaining height between the status area and floating bottom bar.
        let y = centeredTop == nil ? max(0, free - footer) * (0.5 - 0.5 * portrait)
            : top + max(0, free - top - max(0, footer)) * 0.5
        return CGRect(x: bounds.midX - width * 0.5, y: bounds.minY + y, width: width, height: height)
    }
}
