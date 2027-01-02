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

    // The CDN can supply music IDs missing from an older catalog. Only
    // reorder unseen candidates and never discard a clip for lacking audio.
    static func spaceSounds(_ clips: inout [PawlyGramClip], fixed: Int) {
        let start = min(clips.count, max(1, fixed))
        for i in start..<clips.count {
            guard let sound = clips[i].musicId else { continue }
            let recent = clips[max(0, i - 4)..<i].compactMap { $0.musicId }
            guard recent.contains(sound) else { continue }
            let candidates = (i + 1)..<clips.count
            let fresh = candidates.first { j in
                guard let id = clips[j].musicId else { return false }
                return !recent.contains(id)
            }
            if let fresh {
                clips.swapAt(i, fresh)
            } else if clips[i - 1].musicId == sound, let next = candidates.first(where: { clips[$0].musicId != sound }) {
                clips.swapAt(i, next)
            }
        }
    }

    func ids(shuffle: Bool, likedOnly: Bool) -> [Int32] {
        return shuffle && !likedOnly ? shuffled : recent
    }
}

// Compact private review list. Authentication of the Telegram message is
// deliberately separate, and all mutations are revalidated by the bot.
struct PGSubmission {
    let number: Int
    let version: Int
    let approved: Bool
    let link: URL
    let topics: [UInt16]

    static func parse(_ body: String, opened: URL) -> [PGSubmission]? {
        let lines = body.components(separatedBy: "\n")
        let prefix = "Заявки PawlyGram · №"
        guard (4...53).contains(lines.count), lines[0].hasPrefix(prefix),
              let job = Int(lines[0].dropFirst(prefix.count)), job > 0,
              lines[1] == opened.absoluteString else { return nil }
        var result: [PGSubmission] = []
        var numbers = Set<Int>()
        var ids = Set<String>()
        for line in lines.dropFirst(3) {
            let fields = line.components(separatedBy: " ")
            guard fields.count == 3 else { return nil }
            let key = fields[0].components(separatedBy: ".")
            let path = fields[2].components(separatedBy: "/")
            guard key.count == 3, let number = Int(key[0]), number > 0,
                  numbers.insert(number).inserted, let version = Int(key[1]), version > 0,
                  key[2] == "r" || key[2] == "a", path.count == 3, path[0].hasPrefix("@"),
                  path[1] == "v" || path[1] == "p", UInt64(path[2]) != nil,
                  ids.insert(path[2]).inserted else { return nil }
            let kind = path[1] == "v" ? "video" : "photo"
            let raw = "https://www.tiktok.com/\(path[0])/\(kind)/\(path[2])"
            guard let url = PawlyGramClip.postURL(raw), url.absoluteString == raw,
                  PawlyGramClip.isPostPath(url.path) else { return nil }
            var topics = [UInt16]()
            if fields[1] != "-" {
                for value in fields[1].components(separatedBy: ",") {
                    guard topics.count < 8, let topic = UInt16(value), topic > 0,
                          !topics.contains(topic) else { return nil }
                    topics.append(topic)
                }
            }
            result.append(PGSubmission(number: number, version: version, approved: key[2] == "a",
                                       link: url, topics: topics))
        }
        guard result.first?.link == opened else { return nil }
        return result
    }
}

// Only read public post metadata delivered in the HTML. Never serialize page state or cookies.
struct PawlyGramClip {
    var media: URL
    private(set) var sourceSize: CGSize = .zero
    private var original: URL?
    private var streams: [URL] = []
    var audioAlternatives: [URL] {
        let options = [original, standard.first].compactMap { $0 } + streams
        var seen: Set<URL> = [media]
        return Array(options.filter { seen.insert($0).inserted }.prefix(3))
    }
    private var standard: [URL] = []
    var friendKey: String?
    var playbackRevision = 0
    func quality(_ high: Bool, excluding: Set<URL> = []) -> Self {
        var copy = self
        // Quality is a preference, never a filter. SD and HD can each
        // fall back to every playable rendition of this same post.
        let order = high ? streams : standard + streams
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

    private static func playableStreams(_ video: [String: Any], original: URL?) -> (all: [URL], standard: [URL]) {
        let options = video["bitrateInfo"] as? [[String: Any]] ?? video["bitrate_info"] as? [[String: Any]] ?? []
        func dimension(_ item: [String: Any]) -> Int {
            let width = number(item["Width"] ?? item["width"])
            let height = number(item["Height"] ?? item["height"])
            return min(width, height)
        }
        var candidates: [(side: Int, bitrate: Int, urls: [URL], avc: Bool)] = []
        if let original {
            candidates.append((dimension(video), number(video["bitrate"] ?? video["bitRate"]), [original], true))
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
            let rawURLs = info["UrlList"] ?? info["urlList"] ?? info["url_list"] ?? info["URLList"]
            let mirrors = (rawURLs as? [String] ?? []).prefix(4).compactMap { progressive($0) }
            // The first progressive URL is generally also in UrlList.
            // Count only a different host as a backup for this rendition.
            let backup = mirrors.first { $0.host != url.host }
            let urls = backup.map { [url, $0] } ?? [url]
            candidates.append((side, bitrate, urls, !hevc))
        }
        candidates.sort { ($0.side, $0.bitrate) > ($1.side, $1.bitrate) }

        // A top-level playAddr is not necessarily the SD file. Prefer
        // the best standard size below 720p, then a different CDN for it.
        // If only higher qualities exist, keep the smallest playable one.
        let sized = candidates.filter { $0.side > 0 }
        let standardSide = sized.first(where: { $0.side < 720 })?.side
        let standardURLs: [URL]
        if standardSide == nil, let original, !sized.contains(where: { $0.urls.contains(original) }) {
            // With no dimensions for playAddr and no known SD variant,
            // keep TikTok's default. The first bitrate-sorted entry is HD.
            let backup = candidates.first { $0.urls.count > 1 && $0.urls.contains(original) }
            standardURLs = [original] + (backup?.urls.filter { $0 != original } ?? [])
        } else if let targetSide = standardSide ?? sized.last?.side {
            let standard = sized.filter { $0.side == targetSide }
            let preferred = standard.first(where: { $0.avc && $0.urls.count > 1 })
                ?? standard.first(where: { $0.avc }) ?? standard.first
            standardURLs = preferred?.urls ?? []
        } else {
            // No playAddr or dimensions. Pick the lowest advertised bitrate.
            let lightest = candidates.last(where: { $0.bitrate > 0 }) ?? candidates.first
            standardURLs = lightest?.urls ?? []
        }
        var unique = Set<URL>()
        // Keep one alternate CDN at the selected resolution before falling back.
        var result: [URL] = []
        for candidate in candidates {
            for url in candidate.urls where unique.insert(url).inserted {
                result.append(url)
            }
        }
        return (result, standardURLs)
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
    let verified: Bool
    let musicId: String?
    let musicTitle: String?
    let musicArtist: String?
    let musicCover: URL?
    let caption: String
    let cover: URL?
    let avatar: URL?
    let followers: Int?
    let views: Int?
    let posted: Date?
    let counts: [Int?]

    // TikTok lets a tag start immediately after text or another tag. ICU
    // returns UTF-16 ranges, the same coordinate system used by NSAttributedString.
    private static let hashtag = try? NSRegularExpression(pattern: #"#[\p{L}\p{N}_][\p{L}\p{N}\p{M}_]*"#)

    static func hashtags(in text: String) -> [NSRange] {
        let range = NSRange(text.startIndex..., in: text)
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

    private static let shareLink = try? NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{N}_:/])https://(?:(?:www|m|vm|vt)\.)?tiktok\.com/(?:@[a-z0-9_.]{1,64}/(?:video|photo)/[0-9]{12,24}/?|(?:t/)?[a-z0-9_-]{4,64}/?)(?:[?#][^\s<>"«»]*)?(?![a-z0-9_/-])"#
    )

    private static func postLinks(_ text: String) -> [(range: NSRange, url: URL)] {
        let source = text as NSString
        let matches = shareLink?.matches(in: text, range: NSRange(location: 0, length: source.length)) ?? []
        return matches.compactMap { match -> (range: NSRange, url: URL)? in
            guard let url = postURL(source.substring(with: match.range)) else { return nil }
            return (match.range, url)
        }
    }

    static func firstPost(in text: String) -> URL? {
        postLinks(text).first?.url
    }

    static func shareNote(in text: String) -> String? {
        let links = postLinks(text)
        guard !links.isEmpty else { return nil }
        let note = NSMutableString(string: text)
        for link in links.reversed() { note.deleteCharacters(in: link.range) }
        let lines = (note as String).components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let value = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        guard !value.trimmingCharacters(in: CharacterSet(charactersIn: "()[]<>«»., \n")).isEmpty else { return nil }
        return value
    }

    static func postURL(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        var path = parts.path
        if path.hasSuffix("/"), isPostPath(String(path.dropLast())) {
            path.removeLast()
            parts.path = path
        }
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
                return Self.progressive(image["imageURL"] ?? image["imageUrl"] ?? image["image_url"])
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
            let primary = Self.progressive(video["playAddr"] ?? video["play_addr"] ?? video["PlayAddr"])
            let choices = Self.playableStreams(video, original: primary)
            guard let media = primary ?? choices.all.first else { return nil }
            self.photos = []
            self.original = primary
            self.standard = choices.standard
            self.streams = choices.all
            self.media = media
            self.cover = Self.progressive(video["cover"]) ?? Self.progressive(video["originCover"])
                ?? Self.progressive(video["origin_cover"]) ?? Self.progressive(video["Cover"])
            self.audio = nil
        }
        self.id = id
        self.handle = handle
        self.verified = account["verified"] as? Bool == true
        let music = post["music"] as? [String: Any]
        let sound = music?["id"] as? String ?? (music?["id"] as? NSNumber)?.stringValue
        self.musicId = sound.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
        func label(_ key: String) -> String? {
            guard let raw = music?[key] as? String else { return nil }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : String(value.prefix(120))
        }
        self.musicTitle = label("title")
        self.musicArtist = label("authorName") ?? label("author")
        self.musicCover = Self.progressive(music?["coverThumb"]) ?? Self.progressive(music?["coverMedium"])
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
        readPage(data, requestedID: requestedID).clips
    }

    // Only repeated, identical provider responses warrant a longer break.
    // An HTTP 200 on its own says nothing about whether a clip is available.
    static func missingDelay(first: Int?, second: Int?) -> TimeInterval {
        guard let first, first != 0, first == second else { return 60 }
        return 180
    }

    // A public post can have usable artwork even when the response contains
    // no playable stream. Never take the first, unrelated For You thumbnail.
    static func previewCovers(_ data: Data, id: String) -> (urls: [URL], issue: String) {
        var covers: [URL] = []
        let page = readPage(data, requestedID: id, onMatch: { post in
            let author = post["author"] as? [String: Any]
            guard post["isAd"] as? Bool != true, post["isProhibited"] as? Bool != true,
                  post["privateItem"] as? Bool != true, post["secret"] as? Bool != true,
                  author?["privateAccount"] as? Bool != true, author?["isEmbedBanned"] as? Bool != true else { return }
            func add(_ raw: Any?) {
                if let url = progressive(raw), !covers.contains(url), covers.count < 3 { covers.append(url) }
            }
            if let video = post["video"] as? [String: Any] {
                for key in ["cover", "originCover", "origin_cover", "Cover", "OriginCover"] { add(video[key]) }
            }
            if let gallery = post["imagePost"] as? [String: Any] {
                add(gallery["cover"])
                if let images = gallery["images"] as? [[String: Any]], let first = images.first {
                    add(first["imageURL"] ?? first["imageUrl"] ?? first["image_url"])
                }
            }
        })
        return (covers, page.issue.isEmpty ? "нет обложки" : page.issue)
    }

    static func previewRedirect(_ url: URL, image: Bool) -> URL? {
        if image { return mediaURL(url.absoluteString) }
        return postURL(url.absoluteString)
    }

    static func readPage(_ data: Data, requestedID: String?, onMatch: (([String: Any]) -> Void)? = nil) -> (clips: [PawlyGramClip], issue: String, providerCode: Int?) {
        guard data.count <= 8 * 1024 * 1024, let html = String(data: data, encoding: .utf8) else {
            return ([], "неверный размер или кодировка", nil)
        }
        var issue = "нет данных о публикации"
        var providerCode: Int?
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
            onMatch?(post)
            let clip = PawlyGramClip(post)
            if clip == nil { issue = "публикация недоступна или нет подходящего медиа" }
            return clip
        }
        if let scope = script("__UNIVERSAL_DATA_FOR_REHYDRATION__")?["__DEFAULT_SCOPE__"] as? Object {
            issue = "нет нужной записи"
            // Detail and an unrelated For You list can coexist on the same page.
            for key in ["webapp.video-detail", "webapp.reflow.video.detail", "webapp.photo-detail"] {
                guard let detail = scope[key] as? Object else { continue }
                if let code = detail["statusCode"] as? NSNumber, code.intValue != 0 {
                    providerCode = code.intValue
                    issue = "код TikTok " + String(code.intValue)
                }
                let info = detail["itemInfo"] as? Object ?? detail
                guard let post = info["itemStruct"] as? Object else { continue }
                if let clip = matched(post) { return ([clip], "", nil) }
            }
            if let feed = scope["webapp.foryou.video"] as? Object, let posts = feed["itemList"] as? [Object] {
                let clips = posts.compactMap(matched)
                if !clips.isEmpty { return (clips, "", nil) }
            }
        }
        if let requestedID, let state = script("SIGI_STATE"), let items = state["ItemModule"] as? Object,
           var item = items[requestedID] as? Object {
            if let key = item["author"] as? String, let users = state["UserModule"] as? Object,
               let accounts = users["users"] as? Object, let user = accounts[key] as? Object {
                item["author"] = user
            }
            if let clip = matched(item) { return ([clip], "", nil) }
        }
        return ([], issue, providerCode)
    }
}

// A row is a share in Telegram. Downloads may be coalesced by URL, rows may not.
// Both directions are stored nearest-first and stop at their first unresolved row.
struct PGChatWindow {
    typealias Row = (key: String, url: URL)
    private var keys = Set<String>()
    private var rows: [Row] = []

    mutating func append(_ key: String, _ url: URL) {
        if keys.insert(key).inserted { rows.append((key, url)) }
    }

    struct Plan {
        var visible: [Row] = []
        var requests: [URL] = []
        var needsPage = true
        var skippedTail = false
    }

    func plan(limit: Int, skipped: Set<URL>, ready: (URL) -> Bool) -> Plan {
        var plan = Plan()
        var count = 0
        for row in rows {
            if skipped.contains(row.url) {
                plan.skippedTail = true
                continue
            }
            plan.skippedTail = false
            if !ready(row.url) {
                if plan.requests.count < 2 && !plan.requests.contains(row.url) { plan.requests.append(row.url) }
            } else if plan.requests.isEmpty {
                plan.visible.append(row)
            }
            count += 1
            if count >= limit {
                plan.needsPage = false
                break
            }
        }
        return plan
    }
}

enum PGVideoLayout {
    // The presentation controller can report a full-window wrapper, even at
    // a short detent. Use the actual navigation view first, then its height.
    static func sheetTop(measured: CGFloat, panelHeight: CGFloat, windowHeight: CGFloat,
                         safeTop: CGFloat, safeBottom: CGFloat, fraction: CGFloat,
                         expanded: Bool) -> CGFloat? {
        guard !expanded, windowHeight > 0, panelHeight > 0, measured.isFinite else { return nil }
        if measured > 1 { return measured }
        let fromHeight = windowHeight - panelHeight
        if fromHeight > safeTop + 44 { return fromHeight }
        return windowHeight - safeBottom - (windowHeight - safeTop - safeBottom) * fraction
    }

    static func aboveComments(in bounds: CGRect, sheetTop: CGFloat?, safeTop: CGFloat) -> (frame: CGRect?, opacity: CGFloat) {
        guard let y = sheetTop, y.isFinite, bounds.width > 0, bounds.height > 0 else { return (nil, 1) }
        // Blend back to normal framing when approaching the large detent or dismissal.
        let free = y - safeTop
        let lift = min(1, (free - 22) / 68, (bounds.height - y) / 90)
        guard lift > 0 else { return (nil, 1) }
        let top = safeTop * lift
        let bottom = bounds.height - (bounds.height - y + 6) * lift
        return (CGRect(x: 0, y: top, width: bounds.width, height: max(1, bottom - top)), 1 - lift)
    }

    static func canFill(_ source: CGSize, in bounds: CGRect) -> Bool {
        guard source.height > 0, bounds.width > 0, bounds.height > bounds.width else { return false }
        let aspect = source.width / source.height
        // A 9:16 clip on a modern iPhone loses about 18% of the width.
        // Never apply that zoom to wide clips, screen recordings or tablets.
        let coverage = bounds.width / bounds.height / aspect
        return abs(aspect - 9.0 / 16.0) <= 0.035 && min(coverage, 1 / coverage) >= 0.76
    }

    // Limit automatic cropping to 3% of one axis. A phone recording should
    // use the actual display, including the area behind the status bar.
    static func smart(_ source: CGSize, in bounds: CGRect, top: CGFloat, footer: CGFloat) -> CGRect {
        guard source.width.isFinite, source.height.isFinite, source.width > 0, source.height > 0,
              bounds.width > 0, bounds.height > 0 else { return bounds }
        let fullWidthHeight = bounds.width * (source.height / source.width)
        guard fullWidthHeight.isFinite, fullWidthHeight > 0 else { return bounds }
        let ratio = fullWidthHeight / bounds.height
        if bounds.height > bounds.width, source.height > source.width, min(ratio, 1 / ratio) >= 0.97 {
            let width = max(bounds.width, bounds.width / ratio)
            let height = max(bounds.height, fullWidthHeight)
            return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        }
        // Keep the entire frame. Spend the spare height on the two bars
        // before resizing anything. Shrink the margins together on short screens.
        let height = min(bounds.height, fullWidthHeight)
        let width = fullWidthHeight <= bounds.height ? bounds.width : bounds.width / ratio
        let space = bounds.height - height
        let upper = max(0, top)
        let margins = upper + max(0, footer)
        let y = space >= margins ? upper + (space - margins) / 2 : space * (upper / margins)
        return CGRect(x: bounds.midX - width / 2, y: bounds.minY + y, width: width, height: height)
    }

    static func speedEdge(_ point: CGPoint, in bounds: CGRect) -> Bool {
        guard bounds.contains(point) else { return false }
        let edge = min(160, bounds.width / 3)
        return point.x - bounds.minX <= edge || bounds.maxX - point.x <= edge
    }
}
