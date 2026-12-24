import UIKit

// Only cache covers of explicitly opened clips. Reading an incoming message
// must never contact the sender's URL or disclose a private chat to TikTok.
public enum PawlyGramClipCovers {
    private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 32
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    public static let changed = Notification.Name("PawlyGramClipCoverAvailable")

    public static func image(for key: String) -> UIImage? {
        return images.object(forKey: key as NSString)
    }

    public static func save(_ image: UIImage, for key: String) {
        images.setObject(image, forKey: key as NSString, cost: 4 * Int(image.size.width * image.size.height))
        NotificationCenter.default.post(name: changed, object: key)
    }
}
