import Foundation
import CryptoKit

// PGC2 is shared with the publisher. Validate the entire file before replacing a cached revision.
struct PGSnapshot {
    enum Failure: Error {
        case length, version, peer, revision, digest, dictionary, row
    }

    struct Tag: Decodable {
        let id: UInt16
        let name: String
        let kind: String
        let parents: [UInt16]
        let needs: [UInt16]
        let tier: UInt8
    }

    struct Row {
        let mid: Int32
        let tiktokId: UInt64
        let author: UInt64
        let sound: UInt64
        let tags: [UInt16]
        let duration: UInt16
        let created: UInt32
        let popularity: UInt8
        let language: UInt8
        let photo: Bool
        let flags: UInt8
        let day: UInt16
    }

    static let maxBytes = 64 + 512 * 1024 + 56 * 100_000
    let revision: UInt64
    let source: Int64
    let tags: [Tag]
    let rows: [Row]
    let byTikTokId: [UInt64: Int]
    let byteCount: Int
    let fileDigest: String
    let latestDay: UInt16

    // Start from the media of a message in a trusted, pinned *index* channel.
    // source is the expected raw MTProto ID of the separate *posts* channel.
    static func read(_ data: Data, source: Int64, newerThan minimum: UInt64) throws -> PGSnapshot {
        guard data.count >= 64, data.count <= maxBytes else { throw Failure.length }
        let bytes = [UInt8](data)
        // Explicit little-endian reads. The JSON block has arbitrary length, so fields are unaligned.
        func u16(_ i: Int) -> UInt16 {
            return UInt16(bytes[i]) | (UInt16(bytes[i+1]) << 8)
        }
        func u32(_ i: Int) -> UInt32 {
            return UInt32(u16(i)) | (UInt32(u16(i+2)) << 16)
        }
        func u64(_ i: Int) -> UInt64 {
            return UInt64(u32(i)) | (UInt64(u32(i+4)) << 32)
        }
        guard bytes.prefix(4).elementsEqual("PGC2".utf8), u16(4) == 2, u16(6) == 56 else {
            throw Failure.version
        }
        guard (1...997_852_516_352).contains(source), u64(16) == UInt64(source) else { throw Failure.peer }
        let revision = u64(8)
        guard revision > minimum, revision <= UInt64(Int64.max) else { throw Failure.revision }
        let count = Int(u32(24))
        let size = Int(u32(28))
        guard (1...100_000).contains(count), size <= 512 * 1024, 64 + size + count * 56 == bytes.count else {
            throw Failure.length
        }
        var hash = SHA256()
        hash.update(data: data.prefix(32))
        hash.update(data: data.dropFirst(64))
        guard hash.finalize().elementsEqual(bytes[32..<64]) else { throw Failure.digest }
        let tags = try JSONDecoder().decode([Tag].self, from: Data(bytes[64..<(64+size)]))
        guard (1...4096).contains(tags.count) else { throw Failure.dictionary }
        var known = [UInt16: Tag]()
        for tag in tags {
            guard tag.id > 0, tag.tier <= 2, known[tag.id] == nil,
                  (1...256).contains(tag.name.utf8.count), (1...256).contains(tag.kind.utf8.count),
                  tag.parents.count <= 16, tag.needs.count <= 16,
                  Set(tag.parents).count == tag.parents.count, Set(tag.needs).count == tag.needs.count else {
                throw Failure.dictionary
            }
            known[tag.id] = tag
        }
        var visiting = Set<UInt16>()
        var heights = [UInt16: Int]()
        func height(_ key: UInt16, depth: Int) throws -> Int {
            guard depth < 16, let tag = known[key] else { throw Failure.dictionary }
            if let h = heights[key] {
                guard h + depth <= 16 else { throw Failure.dictionary }
                return h
            }
            guard visiting.insert(key).inserted else { throw Failure.dictionary }
            defer { visiting.remove(key) }
            var h = 1
            for other in tag.needs + tag.parents {
                let child = try height(other, depth: depth+1)
                h = max(h, child+1)
            }
            heights[key] = h
            return h
        }
        for tag in tags {
            _ = try height(tag.id, depth: 0)
        }

        var rows = [Row]()
        var byId = [UInt64: Int]()
        rows.reserveCapacity(count)
        byId.reserveCapacity(count)
        var last: UInt32 = 0
        for index in 0..<count {
            let at = 64 + size + 56 * index
            let mid = u32(at)
            let tid = u64(at+4)
            guard mid > last, mid <= UInt32(Int32.max), tid >= 100_000_000_000,
                  byId[tid] == nil, bytes[at+51] <= 4, bytes[at+52] <= 1, bytes[at+53] <= 2 else {
                throw Failure.row
            }
            var assigned = [UInt16]()
            for n in 0..<8 {
                let tag = u16(at+28+2*n)
                if tag == 0 { continue }
                guard assigned.count == n, known[tag] != nil, !assigned.contains(tag) else {
                    throw Failure.row
                }
                assigned.append(tag)
            }
            byId[tid] = index
            rows.append(Row(mid: Int32(mid), tiktokId: tid, author: u64(at+12), sound: u64(at+20),
                            tags: assigned, duration: u16(at+44), created: u32(at+46),
                            popularity: bytes[at+50], language: bytes[at+51], photo: bytes[at+52] != 0,
                            flags: bytes[at+53], day: u16(at+54)))
            last = mid
        }
        return PGSnapshot(revision: revision, source: source, tags: tags, rows: rows, byTikTokId: byId,
                          byteCount: data.count, fileDigest: PGControl.digest(data), latestDay: rows.map { $0.day }.max() ?? 0)
    }
}


enum PGChannels {
    static let source: Int64 = 5885121097
    static let index: Int64 = 5826406322
}

// The caption is readable before fetching the directory, even when the feed is paused.
struct PGControl: Codable, Equatable {
    static let marker = "PawlyGramManifest\n"
    let schema: Int
    let revision: UInt64
    let source: Int64
    let enabled: Bool
    let reason: String
    let days: Int
    let version: String
    let build: Int
    let sha256: String?
    let mandatory: Bool?

    var requiresUpdate: Bool {
        let local = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        return requiresUpdate(build: local)
    }

    func requiresUpdate(build local: Int) -> Bool {
        mandatory == true && local > 0 && build > local
    }

    static func document(_ data: Data, filename: String) -> Self? {
        guard data.count <= 4 * 1024 * 1024,
              let value = try? JSONDecoder().decode(Self.self, from: data), value.schema == 4,
              filename == "PawlyGramManifest-\(value.revision)-\(digest(data)).json",
              let cached = try? JSONEncoder().encode(value) else { return nil }
        return parse(marker + String(decoding: cached, as: UTF8.self))
    }

    static func parse(_ caption: String) -> Self? {
        guard caption.hasPrefix(marker), caption.utf8.count <= 4096,
              let value = try? JSONDecoder().decode(Self.self, from: Data(caption.dropFirst(marker.count).utf8)),
              (value.schema == 3 || value.schema == 4), value.source == PGChannels.source, value.revision > 0,
              (value.schema == 4 ? value.mandatory != nil : value.sha256?.count == 64), value.reason.count <= 180, value.enabled || !value.reason.isEmpty,
              (0...3650).contains(value.days), value.version.count <= 32, (0...2147483647).contains(value.build) else { return nil }
        return value
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // Only a freshly fetched channel message can validate the in-memory copy.
    func matches(_ caption: Self?, filename: String) -> Bool {
        if schema == 3 { return self == caption }
        return caption == nil && filename.hasPrefix("PawlyGramManifest-")
    }

    func toleratesInterruption(age: TimeInterval) -> Bool {
        enabled && !requiresUpdate && age >= 0 && age < 180
    }

    func minimumDay(now: Double) -> Int {
        days == 0 ? 0 : max(0, Int(now / 86400) - days + 1)
    }
}

struct PGTopicEntry: Codable {
    let id: UInt16
    let name: String
    let keywords: [String]
    let custom: Bool
}

struct PGDirectory: Decodable {
    let subjects: [PGTopicEntry]?
    let sponsors: [Int64]?
    let withdrawn: Set<Int32>?
    struct Part: Decodable {
        let bucket: Int
        let mid: Int32
        let revision: UInt64
        let size: Int
        let digest: String
        let first: Int32
        let last: Int32
        let count: Int
        let day: UInt16
        let topics: [UInt16]

        func matches(_ catalog: PGSnapshot) -> Bool {
            catalog.source == PGChannels.source && catalog.byteCount == size && catalog.fileDigest == digest &&
                catalog.revision == revision && catalog.rows.count == count &&
                catalog.rows.first?.mid == first && catalog.rows.last?.mid == last && catalog.latestDay == day
        }

        func read(_ bytes: Data) -> PGSnapshot? {
            guard bytes.count == size,
                  let catalog = try? PGSnapshot.read(bytes, source: PGChannels.source, newerThan: 0),
                  matches(catalog) else { return nil }
            return catalog
        }
    }
    let revision: UInt64
    let parts: [Part]

    static func read(_ data: Data, control: PGControl, message: Int32) -> Self? {
        guard control.enabled, data.count <= 4 * 1024 * 1024, (control.schema == 4 || PGControl.digest(data) == control.sha256),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.revision == control.revision, value.parts.count <= 12000 else { return nil }
        if control.schema == 3 && value.subjects != nil {
            // v4 payload carried under a v3 transport header. Both copies of
            // the policy must describe exactly the same feed.
            guard let body = try? JSONDecoder().decode(PGControl.self, from: data),
                  body.schema == 4, body.source == control.source, body.enabled == control.enabled,
                  body.days == control.days, body.reason == control.reason, body.build == control.build,
                  body.version == control.version, body.mandatory == control.mandatory else { return nil }
        }
        if control.schema == 4 || value.subjects != nil {
            guard let subjects = value.subjects, (1...4096).contains(subjects.count),
                  Set(subjects.map { $0.id }).count == subjects.count else { return nil }
            for topic in subjects {
                guard topic.id > 0, (1...256).contains(topic.name.utf8.count),
                      topic.keywords.count <= 24, topic.keywords.allSatisfy({ (1...160).contains($0.utf8.count) }) else { return nil }
            }
        }
        var previous = Int.max
        var seen = Set<Int32>()
        for item in value.parts {
            guard item.mid > 0, item.mid < message, seen.insert(item.mid).inserted, item.first > 0, item.last >= item.first,
                  item.bucket < previous, item.bucket == (Int(item.first) - 1) / 10000,
                  item.bucket == (Int(item.last) - 1) / 10000, (1...10000).contains(item.count),
                  (64...PGSnapshot.maxBytes).contains(item.size), item.revision > 0, item.revision <= value.revision,
                  item.digest.count == 64, item.topics.count <= 16 else { return nil }
            previous = item.bucket
        }
        return value
    }
}

// An exported file carries only aggregate topic weights. No peer ids, logs or URLs.
struct PGInterests: Codable {
    var version = 1
    var taxonomy = "pawlygram-v3"
    var topics: [String: Double] = [:]

    mutating func mergeTopics(known: Set<UInt16>) {
        for (old, target) in PGTopics.aliases where !known.contains(old) && known.contains(target) {
            guard let value = topics.removeValue(forKey: String(old)) else { continue }
            let key = String(target)
            if abs(value) > abs(topics[key] ?? 0) { topics[key] = value }
        }
    }

    static func decode(_ data: Data, known: Set<UInt16>) throws -> PGInterests {
        guard data.count <= 131072 else { throw PGSnapshot.Failure.length }
        var value = try JSONDecoder().decode(PGInterests.self, from: data)
        guard value.version == 1, value.taxonomy == "pawlygram-v3",
              !value.topics.isEmpty, value.topics.count <= known.count + PGTopics.aliases.count else { throw PGSnapshot.Failure.version }
        for (key, weight) in value.topics {
            guard let tag = UInt16(key), String(tag) == key,
                  known.contains(tag) || PGTopics.aliases[tag].map({ known.contains($0) }) == true,
                  weight.isFinite, abs(weight) <= 12 else { throw PGSnapshot.Failure.dictionary }
        }
        value.mergeTopics(known: known)
        return value
    }
}

struct PGHistory: Codable {
    struct Event: Codable {
        var at: Double = 0
        var watched = 0
        var seen = false
        // Preserve viewing statistics and learning signals when replay is reset.
        var replayable: Bool?
        var earlierViews: Int?
        var earlierFinishes: Int?
        var earlierSkips: Int?
        var excludedAsSeen: Bool { seen && replayable != true }
        var liked = false
        var commented = false
        var shared = false
        var mark = 0
        // Preserve the evidence after a range has aged out of the active window.
        var features: [UInt16: Double]?
        var author: UInt64?
        var sound: UInt64?
        var photo: Bool?
        var slides: Int?
        var totalSlides: Int?
        var seconds: Double?
        mutating func saveSample(_ sample: PGViewing) {
            if seen && replayable == true {
                earlierViews = (earlierViews ?? 0) + 1
                if watched >= 3 { earlierFinishes = (earlierFinishes ?? 0) + 1 }
                if watched < 0 { earlierSkips = (earlierSkips ?? 0) + 1 }
                watched = sample.points
                seconds = nil
                slides = nil
            }
            replayable = nil
            seconds = max(seconds ?? 0, sample.seconds)
            if sample.slideCount > 0 {
                slides = max(slides ?? 0, sample.slides.count)
                totalSlides = sample.slideCount
                photo = true
            }
        }
        var points: Double {
            if mark != 0 { return mark > 0 ? 10 : -15 }
            let extra = (liked ? 5 : 0) + (commented ? 3 : 0) + (shared ? 7 : 0)
            return Double(min(8, max(-8, watched + extra)))
        }
    }

    // Display order, unlike Event.at, is unaffected by late network acknowledgments.
    var recentDisplays: [UInt64]?
    mutating func noteDisplay(_ id: UInt64) {
        var ids = recentDisplays ?? []
        ids.removeAll { $0 == id }
        ids.append(id)
        recentDisplays = Array(ids.suffix(12))
    }

    var adjustments: [UInt16: Double]?
    var imported = PGInterests()
    var importedAt: Double = 0
    var events: [UInt64: Event] = [:]
    var hiddenTags = Set<UInt16>()
    var hiddenAuthors = Set<UInt64>()
    var authorNames = [UInt64: String]()

    // Fold old positive and negative signals once without multiplying the
    // influence of a clip that carried both the child and its parent.
    mutating func mergeTopics(known: Set<UInt16>) {
        let map = PGTopics.aliases.filter { !known.contains($0.key) && known.contains($0.value) }
        guard !map.isEmpty else { return }
        imported.mergeTopics(known: known)
        func merged(_ source: [UInt16: Double]) -> [UInt16: Double] {
            var result = [UInt16: Double]()
            for key in source.keys.sorted() {
                let target = map[key] ?? key
                if let value = source[key], abs(value) > abs(result[target] ?? 0) { result[target] = value }
            }
            return result
        }
        // Do not turn a single hidden artist into a ban on an entire genre.
        if map[103] == 28, hiddenTags.remove(103) != nil { hiddenTags.insert(28) }
        if let old = adjustments { adjustments = merged(old) }
        for id in Array(events.keys) {
            if let old = events[id]?.features { events[id]?.features = merged(old) }
        }
    }

    mutating func setHiddenCreators(_ creators: [UInt64: String], hidden: Bool) {
        for (id, name) in creators where id != 0 {
            if hidden {
                hiddenAuthors.insert(id)
                authorNames[id] = name
            } else {
                hiddenAuthors.remove(id)
                authorNames[id] = nil
            }
        }
    }

    mutating func setHiddenTopics(_ topics: Set<UInt16>, hidden: Bool) {
        if hidden {
            hiddenTags.formUnion(topics)
        } else {
            hiddenTags.subtract(topics)
        }
    }

    mutating func resetSeen() {
        for id in Array(events.keys) where events[id]?.seen == true && events[id]?.liked != true {
            events[id]?.replayable = true
        }
    }

    mutating func record(_ id: UInt64, at now: Double, _ change: (inout Event) -> Void) {
        var value = events[id] ?? Event()
        change(&value)
        value.at = now
        events[id] = value
        if events.count > 12000 {
            for entry in events.sorted(by: { $0.value.at < $1.value.at }).prefix(1000) {
                events.removeValue(forKey: entry.key)
            }
        }
    }
}

// This sampler only sees active foreground playback. Seeking across a range does not count it.
struct PGViewing {
    var id: UInt64?
    var seconds = 0.0
    var duration = 0.0
    var intervals: [ClosedRange<Double>] = []
    var slides = Set<Int>()
    var slideCount = 0
    var last: (Double, Double)?
    var completed = false
    var manualReturn = false

    mutating func sample(id: UInt64, time: Double, progress: (Double, Double)?, slide: Int, count: Int) {
        if self.id != id { self = PGViewing(id: id) }
        let position = progress?.0 ?? 0
        defer { last = (time, position) }
        if count > 0 {
            slides.insert(slide)
            slideCount = count
        }
        guard let last else {
            if seconds == 0 {
                if count > 0 { seconds = 0.25 }
                else if (0.01...1.0).contains(position) {
                    seconds = min(position, 0.5)
                    intervals = [0...position]
                    duration = progress?.1 ?? 0
                }
            }
            return
        }
        let elapsed = time - last.0
        guard elapsed > 0, elapsed <= 1.2 else { return }
        if count > 0 { seconds += elapsed; return }
        guard let progress, progress.1.isFinite, progress.1 > 0 else { return }
        duration = progress.1
        let delta = position - last.1
        guard delta > 0, delta <= elapsed * 2.2 + 0.08 else { return }
        seconds += elapsed
        var merged = max(0, last.1)...max(0, position)
        var remaining = [ClosedRange<Double>]()
        for part in intervals {
            if part.overlaps(merged) {
                merged = min(merged.lowerBound, part.lowerBound)...max(merged.upperBound, part.upperBound)
            } else { remaining.append(part) }
        }
        if remaining.count < 128 { remaining.append(merged) }
        intervals = remaining
    }

    var points: Int {
        if slideCount > 0 {
            let ratio = Double(slides.count) / Double(slideCount)
            if seconds >= 4 && ratio >= 0.8 { return manualReturn ? 4 : 3 }
            if seconds >= 2 && ratio >= 0.5 { return 1 }
        } else if duration > 0 {
            let ratio = intervals.reduce(0.0) { $0 + $1.upperBound - $1.lowerBound } / duration
            if ratio >= 0.95 { return manualReturn ? 4 : 3 }
            if ratio >= 0.5 { return 1 }
            if seconds >= 1 && ratio < 0.25 { return -1 }
        }
        return seconds < 1 ? -3 : 0
    }
}

final class PGRanker {
    typealias Table = [UInt16: Double]
    let snapshot: PGSnapshot
    private let tags: [UInt16: PGSnapshot.Tag]
    private var features = [Table]()
    private var prevalence = Table()
    private var related = [[UInt16]]()

    init(_ snapshot: PGSnapshot) {
        self.snapshot = snapshot
        let tax = Dictionary(uniqueKeysWithValues: snapshot.tags.map { ($0.id, $0) })
        tags = tax
        var ancestors = [UInt16: Set<UInt16>]()
        func parents(_ tag: UInt16) -> Set<UInt16> {
            if let cached = ancestors[tag] { return cached }
            guard let node = tax[tag] else { return [] }
            var result = Set(node.parents + node.needs)
            for key in node.parents + node.needs { result.formUnion(parents(key)) }
            ancestors[tag] = result
            return result
        }
        for row in snapshot.rows {
            var inherited = Set<UInt16>()
            for tag in row.tags { inherited.formUnion(parents(tag)) }
            let leaves = Set(row.tags).subtracting(inherited)
            related.append(Array(Set(leaves.flatMap { tax[$0]?.parents ?? [] })))
            var weights = Table()
            for id in leaves.union(inherited) {
                guard let tag = tax[id] else { continue }
                var weight = inherited.contains(id) ? 0.32 : 1.0
                if row.flags != 2 { weight *= [0.25, 0.75, 1.0][Int(tag.tier)] }
                if tag.kind == "Настроение" { weight *= 0.25 }
                weights[id] = weight * (row.flags == 1 ? 0.24 : 1)
            }
            features.append(weights)
            let divisor = max(1.0, weights.values.reduce(0,+)) * Double(snapshot.rows.count)
            for (id, w) in weights { prevalence[id, default: 0] += w / divisor }
        }
    }

    func weights(_ id: UInt64) -> Table? {
        snapshot.byTikTokId[id].map { features[$0] }
    }

    func hidden(_ id: UInt64, history: PGHistory) -> Bool {
        if history.events[id]?.mark == -1 { return true }
        guard let i = snapshot.byTikTokId[id] else { return false }
        return history.hiddenAuthors.contains(snapshot.rows[i].author) || !history.hiddenTags.isDisjoint(with: features[i].keys)
    }

    func learn(_ history: PGHistory, now: Double) -> (long: Table, recent: Table, authors: [UInt64: Double], sounds: [UInt64: Double]) {
        var long = Table(), recent = Table(), authors = [UInt64: Double]()
        var sounds = [UInt64: Double]()
        var mass = 0.0, recentMass = 0.0
        for (id, event) in history.events {
            guard event.points != 0 else { continue }
            let age = max(0, now - event.at) / 86400
            let a = pow(2.0, -age / 21), b = pow(2.0, -age / 1.5)
            let row = snapshot.byTikTokId[id].map { snapshot.rows[$0] }
            let author = row?.author ?? event.author ?? 0
            let sound = event.sound ?? row?.sound ?? 0
            if sound != 0 {
                // A video like is a weak music preference. Repeated skips still matter.
                let signal = max(-5.0, min(5.0, event.points))
                sounds[sound, default: 0] += signal * pow(2.0, -age / 5.0)
            }
            if author != 0 { authors[author, default: 0] += event.points * a }
            guard let weights = self.weights(id) ?? event.features else { continue }
            let scale = event.points / max(1.0, weights.values.reduce(0,+))
            mass += max(0, event.points) / 7 * a
            recentMass += max(0, event.points) / 7 * b
            for (tag, w) in weights {
                if tags[tag]?.kind == "Настроение" && event.mark == 0 { continue }
                long[tag, default: 0] += scale * w * a
                recent[tag, default: 0] += scale * w * b
            }
        }
        func adjust(_ table: inout Table, _ count: Double) {
            guard count > 12 else { return }
            let blend = min(1.0, (count - 12) / 18)
            for (tag, score) in table where score > 0 {
                let observed = score / 7
                let expected = (prevalence[tag] ?? 0) * count
                let scaled = 3.2 * log((observed + 2) / (expected + 2)) * observed / (observed + 1)
                table[tag] = score * (1 - blend) + scaled * blend
            }
        }
        adjust(&long, mass)
        adjust(&recent, recentMass)
        let decay = pow(2.0, -max(0, now - history.importedAt) / (42 * 86400))
        for (key, weight) in history.imported.topics {
            if let tag = UInt16(key), tags[tag] != nil { long[tag, default: 0] += weight * decay }
        }
        for (tag, adjustment) in history.adjustments ?? [:] where adjustment.isFinite {
            long[tag, default: 0] += min(12, max(-12, adjustment))
        }
        return (long, recent, authors, sounds)
    }

    struct Scope {
        enum Match { case topic(UInt16), sound(UInt64) }
        // Grid demand is independent of the player's preload setting. The
        // Telegram reader still verifies candidates in batches of ten.
        static let gridPageSize = 15
        static func needsMore(loaded: Int, lastVisible: Int?, loading: Bool, finished: Bool, failed: Bool) -> Bool {
            guard !loading, !finished, !failed, loaded > 0, let lastVisible else { return false }
            return lastVisible >= loaded - 5
        }

        let match: Match
        let title: String
    }

    // Intentional browsing includes seen/liked clips, while respecting exclusions.
    func matching(_ scope: Scope, history: PGHistory, reserved: Set<UInt64>, minDay: Int) -> [UInt64] {
        var ids: [UInt64] = []
        for (index, row) in snapshot.rows.enumerated() {
            if Int(row.day) < minDay || reserved.contains(row.tiktokId) { continue }
            switch scope.match {
            case let .topic(key):
                guard row.tags.contains(key) || features[index][key] != nil else { continue }
            case let .sound(key):
                guard key != 0 && row.sound == key else { continue }
            }
            if hidden(row.tiktokId, history: history) { continue }
            ids.append(row.tiktokId)
            if ids.count == 10 { break }
        }
        return ids
    }

    struct Pick {
        let id: UInt64
        let reason: Int
        let topic: UInt16?
        let weight: Double
        let authorWeight: Double
        let soundWeight: Double
        let languageMatch: Bool
    }
    func page(history: PGHistory, reserved: Set<UInt64>, previous: [UInt64], language: UInt8, now: Double, includeSeen: Bool = false, minDay: Int = 0) -> [Pick] {
        let model = learn(history, now: now)
        var near = Table()
        for (tag, w) in model.long {
            for parent in tags[tag]?.parents ?? [] { near[parent] = max(near[parent] ?? 0, w) }
        }
        // A reset never reopens liked or explicitly rejected clips.
        let justSeen = Set(history.events.filter { $0.value.replayable == true }
            .sorted { $0.value.at > $1.value.at }.prefix(10).map { $0.key })
        let impressions = history.recentDisplays ?? []
        let recentIds = Set(impressions).union(justSeen)
        var pools = Array(repeating: [(Double, Int)](), count: 5)
        for (i, row) in snapshot.rows.enumerated() {
            if Int(row.day) < minDay || reserved.contains(row.tiktokId) || history.hiddenAuthors.contains(row.author) { continue }
            if let event = history.events[row.tiktokId], event.liked || event.mark < 0 || (event.excludedAsSeen && !includeSeen) { continue }
            let weights = features[i]
            if !history.hiddenTags.isDisjoint(with: weights.keys) { continue }
            func affinity(_ table: Table) -> Double {
                var hi = 0.0, lo = 0.0
                for (id, w) in weights {
                    let x = w * (table[id] ?? 0)
                    hi = max(hi, x)
                    lo = min(lo, x)
                }
                return tanh((hi + lo) / 5)
            }
            let a = affinity(model.long), b = affinity(model.recent)
            let neighbor = related[i].map { near[$0] ?? 0 }.max() ?? 0
            let age = now - Double(row.created)
            let channelAge = max(0, now / 86400 - Double(row.day))
            let arrival = pow(2.0, -channelAge / 7.0)
            let fresh = row.created == 0 ? 0.0 : pow(2.0, -max(0, age) / 2592000)
            var bias = 0.12 * Double(row.popularity) / 255.0 + Double.random(in: 0..<0.22)
            if recentIds.contains(row.tiktokId) { bias -= 3 }
            bias += 0.15 * arrival
            if row.language == language { bias += 0.08 }
            bias += 0.34 * tanh((model.authors[row.author] ?? 0) / 8)
            bias += 0.13 * tanh((model.sounds[row.sound] ?? 0) / 7)
            pools[0].append((bias + a + 0.15 * b + 0.07 * fresh, i))
            if b > 0.01 { pools[1].append((bias + b + 0.15 * a, i)) }
            if neighbor > 0 && a < 0.25 { pools[2].append((bias + 0.4 * tanh(neighbor / 5) + min(0, a), i)) }
            if row.created > 0 && age >= 0 && age <= 2592000 { pools[3].append((bias + 0.3 * fresh + 0.2 * a, i)) }
            if a <= 0.25 { pools[4].append((Double.random(in: 0..<1) + 0.1 * bias + min(0, a), i)) }
        }
        for i in pools.indices { pools[i].sort { $0.0 > $1.0 } }
        var trail = (previous.isEmpty ? impressions : previous).suffix(9).compactMap { snapshot.byTikTokId[$0] }
        let hasAlternative = pools[0].count > 1
        var selected = Set<Int>()
        var output = [Pick]()
        for slot in [0,1,0,2,0,3,1,0,4,0] {
            var authors = [UInt64: Int](), topics = [UInt16: Int]()
            for i in trail.suffix(9) {
                authors[snapshot.rows[i].author, default: 0] += 1
                for tag in features[i].keys { topics[tag, default: 0] += 1 }
            }
            let last = trail.last.map { snapshot.rows[$0] }
            // Relax only diversity when the initial catalog has too few distinct authors.
            var pick: Int?
            var reason = 0
            let sounds = Set(trail.suffix(4).map { snapshot.rows[$0].sound })
            for (source, level) in [(slot,0),(0,0),(4,0),(0,1),(0,2),(0,3),(0,4)] {
                for (_, i) in pools[source] where !selected.contains(i) {
                    let row = snapshot.rows[i]
                    if output.isEmpty && hasAlternative && row.tiktokId == impressions.last { continue }
                    if level < 2 && row.author > 0 && (last?.author == row.author || (authors[row.author] ?? 0) >= 2) { continue }
                    if row.sound > 0 {
                        if level < 3 && sounds.contains(row.sound) { continue }
                        if level < 4 && last?.sound == row.sound { continue }
                    }
                    if level == 0 {
                        if features[i].keys.contains(where: { key in
                            let cap = tags[key]?.kind == "Настроение" || tags[key]?.needs.isEmpty == false ? 2 : 4
                            return (topics[key] ?? 0) >= cap
                        }) { continue }
                    }
                    pick = i
                    reason = source
                    break
                }
                if pick != nil { break }
            }
            guard let i = pick else { break }
            selected.insert(i)
            trail.append(i)
            let row = snapshot.rows[i]
            let table = reason == 1 ? model.recent : model.long
            let signals = features[i].map { ($0.key, $0.value * (table[$0.key] ?? 0)) }
            let best = signals.max { $0.1 < $1.1 }
            output.append(Pick(id: row.tiktokId, reason: reason, topic: best?.0, weight: best?.1 ?? 0,
                               authorWeight: model.authors[row.author] ?? 0,
                               soundWeight: model.sounds[row.sound] ?? 0, languageMatch: row.language == language))
        }
        return output
    }
}
