import UIKit

// Shared, small cache for public clip artwork. Chat lifetime and visibility
// are managed separately by the chat's own controller.
public enum PawlyGramClipCovers {
    private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 32
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    /// Main queue. Only a normalized clip link is passed to the account's loader.
    /// Releasing the last subscriber cancels the outstanding network request.
    public typealias Request = (String, @escaping (UIImage?) -> Void) -> (() -> Void)
    public static var requests: [Int64: Request] = [:]
    public static let preferencesChanged = Notification.Name("PawlyGramClipCoverPreferencesChanged")
    public static let changed = Notification.Name("PawlyGramClipCoverAvailable")
    public static let cleared = Notification.Name("PawlyGramClipCoversCleared")

    public static func clear(keepingOpenChats: Bool = false) {
        images.removeAllObjects()
        if !keepingOpenChats { NotificationCenter.default.post(name: cleared, object: nil) }
    }

    public static func image(for key: String) -> UIImage? {
        return images.object(forKey: key as NSString)
    }

    public static func save(_ image: UIImage, for key: String) {
        images.setObject(image, forKey: key as NSString, cost: 4 * Int(image.size.width * image.size.height))
        NotificationCenter.default.post(name: changed, object: key)
    }
}
