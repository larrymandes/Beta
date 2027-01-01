import Foundation

/// Rebuild the waiting list from live cards on each completion. Recycled cards
/// don't leave stale requests ahead of the visible messages after a fast scroll.
public enum PawlyGramCoverQueue {
    static func canLoadFromTikTok(visible: Bool, allowed: Bool, hasLoader: Bool) -> Bool {
        return visible && allowed && hasLoader
    }

    static func key(_ link: String) -> String {
        guard var parts = URLComponents(string: link) else { return link }
        parts.query = nil
        parts.fragment = nil
        if parts.host == "m.tiktok.com" || parts.host == "tiktok.com" {
            parts.host = "www.tiktok.com"
        }
        if parts.path.contains("/video/") || parts.path.contains("/photo/") {
            if parts.path.hasSuffix("/") { parts.path.removeLast() }
        }
        return parts.string ?? link
    }

    // Look behind the oldest visible entry only. The two nearest links
    // define the window even when their thumbnails are already cached.
    public static func earlier(count: Int, oldest: Int) -> [Int] {
        guard oldest > 0 && oldest <= count else { return [] }
        return Array(stride(from: oldest - 1, through: max(0, oldest - 6), by: -1))
    }

    static func next(visible: [String], nearby: [String], active: Set<String>) -> [String] {
        var scheduled = active
        var result: [String] = []
        for key in visible {
            if scheduled.count >= 4 { break }
            if scheduled.insert(key).inserted { result.append(key) }
        }
        // Leave at least two slots for the next visible messages.
        for key in nearby {
            if scheduled.count >= 2 { break }
            if scheduled.insert(key).inserted { result.append(key) }
        }
        return result
    }
}
