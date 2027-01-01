import Foundation

/// Rebuild the waiting list from live cards on each completion. Recycled cards
/// don't leave stale requests ahead of the visible messages after a fast scroll.
enum PawlyGramCoverQueue {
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

    static func next(visible: [String], nearby: [String], active: Set<String>) -> [String] {
        var scheduled = active
        var result: [String] = []
        for key in visible {
            if scheduled.count >= 4 { break }
            if scheduled.insert(key).inserted { result.append(key) }
        }
        // Only prefetch embedded Telegram thumbnails. Keep capacity for a scroll.
        for key in nearby {
            if scheduled.count >= 2 { break }
            if scheduled.insert(key).inserted { result.append(key) }
        }
        return result
    }
}
