import UIKit
import WebKit

// One WebKit store per Telegram account. Only TikTok handles the sign-in form.
final class BetaClipsFeed: NSObject, WKNavigationDelegate {
    private let store: WKWebsiteDataStore
    let details = URLSession(configuration: .ephemeral)
    private var request: URLSessionDataTask?
    weak var host: UIView?
    private var page: WKWebView?
    private var handoff: WKWebView?
    private var triedDesktop = false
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

    func login(qr: Bool?, completion: @escaping () -> Void) -> UIViewController {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.allowsInlineMediaPlayback = true
        let browser = WKWebView(frame: .zero, configuration: config)
        let controller = UIViewController()
        controller.view = browser
        controller.title = "www.tiktok.com"
        let nav = UINavigationController(rootViewController: controller)
        nav.isModalInPresentation = true
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak nav] _ in
            nav?.dismiss(animated: true)
        })
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak nav, weak self, weak browser] _ in
            guard let self, let browser else { return }
            self.stop()
            self.handoff = browser
            self.lastRequest = .distantPast
            self.needsLogin = false
            browser.setAllMediaPlaybackSuspended(true, completionHandler: nil)
            nav?.dismiss(animated: true, completion: completion)
        })
        if let qr {
            let path = qr ? "qrcode" : "phone-or-email/email"
            browser.load(URLRequest(url: URL(string: "https://www.tiktok.com/login/\(path)?lang=ru-RU")!))
        } else {
            loadFeed(browser)
        }
        return nav
    }

    func disconnect() {
        stop()
        reset()
        handoff = nil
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
        items.removeAll()
        seen.removeAll()
        lastRequest = .distantPast
    }

    func open() {
        guard !loading, items.isEmpty || Date().timeIntervalSince(lastRequest) > 3 else { return }
        loading = true
        generation += 1
        let token = generation
        issue = "No clips available"
        triedDesktop = false
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.issue = "TikTok timed out"
            self.finish()
        }
        deadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 35, execute: timeout)
        if let web = handoff {
            handoff = nil
            canResume = true
            attach(web)
            if Self.isFeed(web.url) {
                beginScan(web)
            } else {
                loadFeed(web)
            }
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
        triedDesktop = true
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: config)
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
            if webView.url?.host == "www.tiktok.com", webView.url?.path.hasPrefix("/login") == true {
                if !triedDesktop { startDesktop(); return }
                reset()
                needsLogin = true
                canResume = false
            } else {
                issue = "TikTok did not open For You"
            }
            finish()
            return
        }
        let extract = #"""
        (() => {
          const paths = new Set();
          const add = value => {
            try {
              const u = new URL(value,location.href);
              if (!['www.tiktok.com','m.tiktok.com','tiktok.com'].includes(u.hostname)) return;
              const path = u.pathname.replace(/\/$/,'');
              if (/^\/@[a-zA-Z0-9_.]{1,64}\/video\/[0-9]{12,24}$/.test(path)) paths.add(path);
            } catch {}
          };
          add(location.href);
          for (const a of document.querySelectorAll('a[href*="/video/"],link[rel="canonical"],meta[property="og:url"]')) add(a.href || a.content);
          try {
            const scope = JSON.parse(document.getElementById('__UNIVERSAL_DATA_FOR_REHYDRATION__')?.textContent || '{}').__DEFAULT_SCOPE__;
            for (const post of scope?.['webapp.foryou.video']?.itemList || []) {
              if (post.author?.uniqueId && post.id) add('/@'+post.author.uniqueId+'/video/'+post.id);
            }
          } catch {}
          return Array.from(paths).slice(0,20);
        })()
        """#
        webView.evaluateJavaScript(extract, in: nil, in: .defaultClient) { [weak self, weak webView] result in
            guard let self, let webView, self.page === webView, self.scan == scanID else { return }
            let paths = (try? result.get()) as? [String] ?? []
            let fresh = paths.filter { path in
                guard BetaClip.isPostPath(path), let id = path.split(separator: "/").last else { return false }
                return !self.seen.contains(String(id))
            }
            if fresh.isEmpty && attempt < (self.triedDesktop ? 10 : 3) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak webView] in
                    guard let self, let webView else { return }
                    self.collect(webView, attempt: attempt + 1, scanID: scanID)
                }
                return
            }
            if fresh.isEmpty && !self.triedDesktop { self.startDesktop(); return }
            self.releasePage()
            if fresh.isEmpty {
                self.issue = paths.isEmpty ? "No video links in For You" : "No new clips"
                self.finish()
                return
            }
            self.canResume = true
            self.issue = "Video details unavailable"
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
