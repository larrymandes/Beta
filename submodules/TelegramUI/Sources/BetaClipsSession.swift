import UIKit
import WebKit

// One WebKit store per Telegram account. Only TikTok handles the sign-in form.
final class BetaClipsFeed: NSObject, WKNavigationDelegate {
    private let store: WKWebsiteDataStore
    let details = URLSession(configuration: .ephemeral)
    private var request: URLSessionDataTask?
    weak var host: UIView?
    private var page: WKWebView?
    private var queuedPaths: [String] = []
    private var showingVerification = false
    private(set) var requiresVerification = false
    private var scan = 0
    private let resumeKey: String
    private(set) var issue = "No clips available"
    private var canResume: Bool {
        get { UserDefaults.standard.bool(forKey: resumeKey) }
        set { UserDefaults.standard.set(newValue, forKey: resumeKey) }
    }
    private var generation = 0
    private var deadline: DispatchWorkItem?
    private var lastRequest = Date.distantPast
    private var seen = Set<String>()
    private(set) var items: [BetaClip] = []
    private(set) var loading = false
    private(set) var needsLogin = false
    var changed: (() -> Void)?

    init(accountKey: String) {
        resumeKey = "DoggyGram.Clips.resume." + accountKey
        if #available(iOS 17.0, *) {
            let key = "DoggyGram.Clips.store." + accountKey
            let identifier = UserDefaults.standard.string(forKey: key).flatMap { UUID(uuidString: $0) } ?? UUID()
            UserDefaults.standard.set(identifier.uuidString, forKey: key)
            store = WKWebsiteDataStore(forIdentifier: identifier)
        } else {
            store = .nonPersistent()
            UserDefaults.standard.removeObject(forKey: resumeKey)
        }
        super.init()
    }

    private func makeBrowser(desktop: Bool) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        if desktop { config.defaultWebpagePreferences.preferredContentMode = .desktop }
        config.userContentController.addUserScript(WKUserScript(
            source: BetaClipsDiscovery.observe, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        return WKWebView(frame: .zero, configuration: config)
    }

    func login(qr: Bool?, completion: @escaping () -> Void) -> UIViewController {
        // Keep a pending verification in the same WebKit document. Never move a
        // controller's root view between hierarchies or reattach a dismissed view.
        let pending = qr == nil ? page : nil
        if let pending {
            page = nil
            pending.navigationDelegate = nil
            pending.removeFromSuperview()
        }
        stop()
        showingVerification = true
        let browser = pending ?? makeBrowser(desktop: qr == nil)
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        browser.isUserInteractionEnabled = true
        browser.accessibilityElementsHidden = false
        browser.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(browser)
        let guide = controller.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            browser.topAnchor.constraint(equalTo: guide.topAnchor),
            browser.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            browser.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: guide.trailingAnchor)
        ])
        controller.title = "www.tiktok.com"
        let nav = UINavigationController(rootViewController: controller)
        nav.isModalInPresentation = true
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak nav, weak self] _ in
            nav?.dismiss(animated: true) { self?.showingVerification = false }
        })
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak nav, weak self, weak browser, weak controller] _ in
            guard let self, let browser, let nav, let controller else { return }
            controller.navigationItem.rightBarButtonItem?.isEnabled = false
            controller.navigationItem.leftBarButtonItem?.isEnabled = false
            let close: ([String]) -> Void = { [weak self, weak nav] paths in
                guard let self, let nav else { return }
                self.queuedPaths = paths
                self.canResume = true
                self.needsLogin = false
                self.requiresVerification = false
                self.lastRequest = .distantPast
                nav.dismiss(animated: true) { [weak self] in
                    self?.showingVerification = false
                    completion()
                }
            }
            guard Self.isFeed(browser.url) else { close([]); return }
            browser.evaluateJavaScript(BetaClipsDiscovery.snapshot, in: nil, in: .page) { [weak self, weak controller] result in
                guard let self, self.showingVerification else { return }
                let data = (try? result.get()) as? [String: Any]
                if data?["gate"] as? Bool == true {
                    controller?.title = "Complete verification"
                    controller?.navigationItem.rightBarButtonItem?.isEnabled = true
                    controller?.navigationItem.leftBarButtonItem?.isEnabled = true
                    return
                }
                close(self.freshPaths(data))
            }
        })
        if let qr {
            let path = qr ? "qrcode" : "phone-or-email/email"
            browser.load(URLRequest(url: URL(string: "https://www.tiktok.com/login/\(path)?lang=ru-RU")!))
        } else if pending == nil {
            loadFeed(browser)
        }
        return nav
    }

    func disconnect() {
        stop()
        reset()
        requiresVerification = false
        canResume = false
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
        queuedPaths.removeAll()
        items.removeAll()
        seen.removeAll()
        lastRequest = .distantPast
    }

    func open() {
        guard !showingVerification, !requiresVerification, !loading, items.isEmpty || !queuedPaths.isEmpty || Date().timeIntervalSince(lastRequest) > 3 else { return }
        loading = true
        generation += 1
        let token = generation
        issue = "No clips available"
        requiresVerification = false
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.issue = "TikTok timed out"
            self.finish()
        }
        deadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 35, execute: timeout)
        if !queuedPaths.isEmpty {
            resolveNextBatch()
        } else if canResume || !items.isEmpty {
            startDesktop()
        } else {
            // Recover existing installations without copying any TikTok cookie values.
            store.httpCookieStore.getAllCookies { [weak self] entries in
                guard let self, self.generation == token else { return }
                let existing = entries.contains {
                    ($0.domain == "tiktok.com" || $0.domain.hasSuffix(".tiktok.com")) &&
                    ["sessionid", "sessionid_ss"].contains($0.name) && ($0.expiresDate ?? .distantFuture) > Date()
                }
                if existing {
                    self.startDesktop()
                } else {
                    self.needsLogin = true
                    self.finish()
                }
            }
        }
    }

    private static func isFeed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https",
              ["www.tiktok.com", "m.tiktok.com", "tiktok.com"].contains(url.host ?? "") else { return false }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return ["", "foryou", "for-you"].contains(path) || BetaClip.isPostPath(url.path)
    }

    private func attach(_ web: WKWebView) {
        releasePage()
        page = web
        lastRequest = Date()
        needsLogin = false
        web.navigationDelegate = self
        web.isUserInteractionEnabled = false
        web.accessibilityElementsHidden = true
        web.frame = CGRect(x: 0, y: 0, width: 1100, height: 850)
        host?.insertSubview(web, at: 0)
    }

    private func releasePage() {
        scan += 1
        page?.navigationDelegate = nil
        page?.stopLoading()
        page?.removeFromSuperview()
        page = nil
    }

    private func startDesktop() {
        let web = makeBrowser(desktop: true)
        attach(web)
        loadFeed(web)
    }

    private func loadFeed(_ web: WKWebView) {
        var request = URLRequest(url: URL(string: "https://www.tiktok.com/foryou?lang=ru-RU&region=US")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.5", forHTTPHeaderField: "Accept-Language")
        web.load(request)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === page else { return }
        beginScan(webView)
    }

    private func beginScan(_ web: WKWebView) {
        scan += 1
        collect(web, attempt: 0, scanID: scan)
    }

    private func collect(_ webView: WKWebView, attempt: Int, scanID: Int) {
        guard webView === page, scanID == scan else { return }
        guard Self.isFeed(webView.url) else {
            if let url = webView.url, ["www.tiktok.com", "m.tiktok.com"].contains(url.host ?? ""),
               url.path.hasPrefix("/captcha") || url.path.hasPrefix("/verify") {
                requireVerification()
                return
            }
            if webView.url?.host == "www.tiktok.com", webView.url?.path.hasPrefix("/login") == true {
                if canResume {
                    requireVerification()
                    return
                }
                reset()
                needsLogin = true
                canResume = false
            } else {
                issue = "TikTok did not open For You"
            }
            finish()
            return
        }
        webView.evaluateJavaScript(BetaClipsDiscovery.snapshot, in: nil, in: .page) { [weak self, weak webView] result in
            guard let self, let webView, self.page === webView, self.scan == scanID else { return }
            let data = (try? result.get()) as? [String: Any]
            if data?["gate"] as? Bool == true {
                self.requireVerification()
                return
            }
            let fresh = self.freshPaths(data)
            if (fresh.isEmpty || (fresh.count < 3 && attempt < 2)) && attempt < 12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak webView] in
                    guard let self, let webView else { return }
                    self.collect(webView, attempt: attempt + 1, scanID: scanID)
                }
                return
            }
            if fresh.isEmpty {
                if data == nil {
                    self.issue = "Could not read the feed"
                } else if (data?["players"] as? Int ?? 0) > 0 {
                    self.issue = "No new playable posts"
                } else {
                    self.issue = "TikTok did not return posts"
                }
                self.finish()
                return
            }
            self.releasePage()
            self.canResume = true
            self.queuedPaths = fresh
            self.resolveNextBatch()
        }
    }

    private func requireVerification() {
        deadline?.cancel()
        deadline = nil
        scan += 1
        page?.navigationDelegate = nil
        loading = false
        requiresVerification = true
        issue = "TikTok verification required"
        changed?()
    }

    private func freshPaths(_ data: [String: Any]?) -> [String] {
        let paths = data?["paths"] as? [String] ?? []
        var ids = seen
        return paths.prefix(40).filter { path in
            guard BetaClip.isPostPath(path), let id = path.split(separator: "/").last else { return false }
            return ids.insert(String(id)).inserted
        }
    }

    private func resolveNextBatch() {
        issue = "Video details unavailable"
        let batch = Array(queuedPaths.prefix(5))
        queuedPaths.removeFirst(batch.count)
        resolve(batch, generation: generation)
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
                if let status, status == 429 || status == 403 {
                    self.issue = "TikTok returned HTTP \(status)"
                    self.finish()
                    return
                }
                self.resolve(Array(paths.dropFirst()), generation: token)
            }
        }
        request?.resume()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === page else { return }
        issue = "TikTok page stopped"
        finish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === page && (error as NSError).code != NSURLErrorCancelled {
            issue = "TikTok page failed to load"
            finish()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === page && (error as NSError).code != NSURLErrorCancelled {
            issue = "TikTok page failed to load"
            finish()
        }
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
        releasePage()
        loading = false
    }
}
