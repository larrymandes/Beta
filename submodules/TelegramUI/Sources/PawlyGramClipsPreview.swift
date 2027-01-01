import Foundation
import ImageIO
import UIKit

// Keep automatic chat previews separate from playback. No account cookies,
// referrers, sender parameters, arbitrary redirect hosts or on-disk URL cache.
private final class PGPreviewRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let source = task.originalRequest?.url, let target = request.url else {
            completionHandler(nil)
            return
        }
        let image = PawlyGramClip.postURL(source.absoluteString) == nil
        guard let safe = PawlyGramClip.previewRedirect(target, image: image) else {
            completionHandler(nil)
            return
        }
        var next = URLRequest(url: safe, timeoutInterval: 5)
        if !image { next.setValue("ru-RU,ru;q=0.9,en-US;q=0.5", forHTTPHeaderField: "Accept-Language") }
        completionHandler(next)
    }
}

/// One operation per public link, shared by live cards in an account. State is
/// changed on the main queue. HTML parsing and image decoding run off it.
final class PGClipPreview {
    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config, delegate: PGPreviewRedirects(), delegateQueue: nil)
    }

    let url: URL
    var waiters: [UUID: (UIImage?) -> Void] = [:]
    private let session: URLSession
    private let started = Date()
    private let completed: (PGClipPreview, UIImage?, String) -> Void
    private var task: URLSessionDataTask?
    private var cancelled = false
    private(set) var running = false

    init(url: URL, session: URLSession, completed: @escaping (PGClipPreview, UIImage?, String) -> Void) {
        self.url = url
        self.session = session
        self.completed = completed
    }

    func cancel() {
        cancelled = true
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }

    func start(cached: URL?) {
        guard !running, !cancelled else { return }
        running = true
        if let cached {
            load([cached], refresh: true)
        } else {
            page(url)
        }
    }

    private func finish(_ image: UIImage?, _ reason: String) {
        guard !cancelled else { return }
        task = nil
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        completed(self, image, "\(reason) · \(elapsed) мс")
    }

    private func page(_ link: URL, retry: Bool = false) {
        let knownID = PawlyGramClip.isPostPath(link.path) ? link.lastPathComponent : nil
        var endpoint = link
        if knownID != nil && !retry {
            // TikTok also serves photo gallery details under its video route.
            let path = link.path.replacingOccurrences(of: "/photo/", with: "/video/")
            if let target = URL(string: "https://www.tiktok.com" + path + "?lang=ru-RU&region=US") { endpoint = target }
        }
        var request = URLRequest(url: endpoint, timeoutInterval: 5)
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.5", forHTTPHeaderField: "Accept-Language")
        let operation = session.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let redirectedURL = (response?.url).flatMap { PawlyGramClip.postURL($0.absoluteString) }
            let canonical = redirectedURL.flatMap { PawlyGramClip.isPostPath($0.path) ? $0 : nil }
            // Resolve short links and consume the page returned by the redirect
            // immediately. Never substitute a different clip after a redirect.
            let id = knownID ?? canonical?.lastPathComponent
            let result: (urls: [URL], issue: String)
            if status == 200, let id, let data, canonical?.lastPathComponent == id {
                result = PawlyGramClip.previewCovers(data, id: id)
            } else {
                let code = (error as? URLError)?.code.rawValue
                result = ([], code.map { "сеть \($0)" } ?? "страница HTTP \(status)")
            }
            DispatchQueue.main.async {
                guard let self, !self.cancelled else { return }
                if !result.urls.isEmpty {
                    self.load(result.urls, refresh: false)
                } else if !retry, status == 200, let canonical, canonical.lastPathComponent == id {
                    if knownID == nil {
                        self.page(canonical)
                    } else {
                        self.page(link, retry: true)
                    }
                } else {
                    self.finish(nil, result.issue)
                }
            }
        }
        task = operation
        operation.resume()
    }

    private func load(_ candidates: [URL], refresh: Bool) {
        guard let url = candidates.first, let safe = PawlyGramClip.previewRedirect(url, image: true) else {
            finish(nil, "нет подходящей обложки")
            return
        }
        let operation = session.dataTask(with: URLRequest(url: safe, timeoutInterval: 5)) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let thumbnail = status == 200 ? data.flatMap { Self.thumbnail($0) } : nil
            let code = (error as? URLError)?.code.rawValue
            DispatchQueue.main.async {
                guard let self, !self.cancelled else { return }
                if let thumbnail {
                    self.finish(thumbnail, "получено")
                } else if refresh {
                    self.page(self.url)
                } else if candidates.count > 1 && status != 429 {
                    self.load(Array(candidates.dropFirst()), refresh: false)
                } else {
                    self.finish(nil, code.map { "сеть \($0)" } ?? "картинка HTTP \(status)")
                }
            }
        }
        task = operation
        operation.resume()
    }

    private static func thumbnail(_ data: Data) -> UIImage? {
        guard !data.isEmpty, data.count <= 5_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
