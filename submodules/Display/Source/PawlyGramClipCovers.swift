import UIKit

// Cache covers of opened clips and links sent by the local account. Reading an incoming message
// must never contact the sender's URL or disclose a private chat to TikTok.
public enum PawlyGramClipCovers {
    private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 32
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    /// Local sender only. The completion always runs on the main queue, including
    /// when the directory is offline or the clip has no usable thumbnail.
    public static var request: ((Int64, String, @escaping (UIImage?) -> Void) -> Void)?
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
