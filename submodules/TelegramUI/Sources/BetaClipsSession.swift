import UIKit
import WebKit

// One WebKit store per Telegram account. Only TikTok handles the sign-in form.
final class BetaClipsFeed: NSObject, WKNavigationDelegate {
    private let store: WKWebsiteDataStore
    let details = URLSession(configuration: .ephemeral)
    private var request: URLSessionDataTask?
    private var page: WKWebView?
    private var generation = 0
    private var deadline: DispatchWorkItem?
    private var lastRequest = Date.distantPast
    private var seen = Set<String>()
    private(set) var items: [BetaClip] = []
    private(set) var loading = false
    private(set) var needsLogin = false
    var changed: (() -> Void)?

    init(accountKey: String) {
        if #available(iOS 17.0, *) {
            let key = "DoggyGram.Clips.store." + accountKey
            let identifier = UserDefaults.standard.string(forKey: key).flatMap { UUID(uuidString: $0) } ?? UUID()
            UserDefaults.standard.set(identifier.uuidString, forKey: key)
            store = WKWebsiteDataStore(forIdentifier: identifier)
        } else {
            store = .nonPersistent()
        }
        super.init()
    }

    func login(qr: Bool, completion: @escaping () -> Void) -> UIViewController {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        let browser = WKWebView(frame: .zero, configuration: config)
        let controller = UIViewController()
        controller.view = browser
        controller.title = "www.tiktok.com"
        let nav = UINavigationController(rootViewController: controller)
        nav.isModalInPresentation = true
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak nav] _ in
            nav?.dismiss(animated: true)
        })
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak nav] _ in
            nav?.dismiss(animated: true, completion: completion)
        })
        let path = qr ? "qrcode" : "phone-or-email/email"
        browser.load(URLRequest(url: URL(string: "https://www.tiktok.com/login/\(path)?lang=ru-RU")!))
        return nav
    }

    func disconnect() {
        stop()
        reset()
        loading = true
        let token = generation
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
            guard let self, self.generation == token else { return }
            self.needsLogin = true
            self.finish()
        }
    }

    deinit { details.invalidateAndCancel() }

    private func reset() {
        items.removeAll()
        seen.removeAll()
        lastRequest = .distantPast
    }

    func open() {
        guard !loading, Date().timeIntervalSince(lastRequest) > 3 else { return }
        loading = true
        generation += 1
        let token = generation
        // Check presence only. Never copy session values into requests, logs or app storage.
        store.httpCookieStore.getAllCookies { [weak self] entries in
            guard let self, self.generation == token else { return }
            self.needsLogin = !entries.contains {
                ($0.domain == "tiktok.com" || $0.domain.hasSuffix(".tiktok.com")) &&
                ["sessionid", "sessionid_ss"].contains($0.name) && ($0.expiresDate ?? .distantFuture) > Date()
            }
            if self.needsLogin {
                self.reset()
                self.finish()
                return
            }
            self.lastRequest = Date()
            let config = WKWebViewConfiguration()
            config.websiteDataStore = self.store
            config.defaultWebpagePreferences.preferredContentMode = .desktop
            config.mediaTypesRequiringUserActionForPlayback = .all
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1100, height: 850), configuration: config)
            self.page = web
            web.navigationDelegate = self
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.generation == token else { return }
                self.finish()
            }
            self.deadline = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: timeout)
            var request = URLRequest(url: URL(string: "https://www.tiktok.com/foryou?lang=ru-RU&region=US")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            request.setValue("ru-RU,ru;q=0.9,en-US;q=0.5", forHTTPHeaderField: "Accept-Language")
            web.load(request)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === page else { return }
        collect(webView, attempt: 0)
    }

    private func collect(_ webView: WKWebView, attempt: Int) {
        guard webView === page else { return }
        guard let url = webView.url, url.scheme == "https", url.host == "www.tiktok.com",
              ["", "/", "/foryou", "/foryou/"].contains(url.path) else {
            if webView.url?.path.hasPrefix("/login") == true { reset(); needsLogin = true }
            finish()
            return
        }
        // Read public post links from the rendered feed only. Never run this on the login view.
        let extract = """
        (() => {
          const links = Array.from(document.links)
            .filter(a => a.origin === location.origin && a.pathname.includes('/video/'))
            .map(a => a.pathname);
          return Array.from(new Set(links)).slice(0, 20);
        })()
        """
        webView.evaluateJavaScript(extract, in: nil, in: .defaultClient) { [weak self, weak webView] result in
            guard let self, let webView, self.page === webView else { return }
            let paths = (try? result.get()) as? [String] ?? []
            let fresh = paths.filter { path in
                guard BetaClip.isPostPath(path), let id = path.split(separator: "/").last else { return false }
                return !self.seen.contains(String(id))
            }
            if fresh.count < 3 && attempt < 6 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak webView] in
                    guard let self, let webView else { return }
                    self.collect(webView, attempt: attempt + 1)
                }
                return
            }
            self.page?.navigationDelegate = nil
            self.page?.stopLoading()
            self.page = nil
            if fresh.isEmpty && self.items.isEmpty {
                self.needsLogin = true
            }
            self.resolve(Array(fresh.prefix(5)), generation: self.generation)
        }
    }

    private func resolve(_ paths: [String], generation token: Int) {
        guard generation == token else { return }
        guard let path = paths.first, let url = URL(string: "https://www.tiktok.com" + path + "?lang=ru-RU&region=US") else {
            finish()
            return
        }
        var detail = URLRequest(url: url, timeoutInterval: 6)
        detail.setValue("ru-RU,ru;q=0.9,en-US;q=0.5", forHTTPHeaderField: "Accept-Language")
        request = details.dataTask(with: detail) { [weak self] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode
            let clip = status == 200 ? data.flatMap { BetaClip.parse($0).first } : nil
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                if let clip, path.hasSuffix("/" + clip.id), self.seen.insert(clip.id).inserted {
                    self.items.append(clip)
                    self.changed?()
                }
                if status == 429 || status == 403 { self.finish(); return }
                self.resolve(Array(paths.dropFirst()), generation: token)
            }
        }
        request?.resume()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === page { finish() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === page { finish() }
    }

    private func finish() {
        stop()
        changed?()
    }

    func stop() {
        generation += 1
        request?.cancel()
        request = nil
        deadline?.cancel()
        deadline = nil
        page?.navigationDelegate = nil
        page?.stopLoading()
        page = nil
        loading = false
    }
}
