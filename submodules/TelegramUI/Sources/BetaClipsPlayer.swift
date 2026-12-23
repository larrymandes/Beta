import UIKit
import WebKit

private final class ClipEvents: NSObject, WKScriptMessageHandler {
    var callback: ((String, [String: Any]) -> Void)?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let url = message.frameInfo.request.url,
              url.scheme == "https", url.host == "www.tiktok.com",
              let event = message.body as? [String: Any] else { return }
        callback?(url.lastPathComponent, event)
    }
}

// Use the public post page's own player. Only observe standard HTML media events.
// The web view retains its layout size when moved into the small chat overlay.
final class BetaClipsPlayer: UIView {
    private let events = ClipEvents()
    private let web: WKWebView
    private let loader = UIActivityIndicatorView(style: .large)
    private let state = UILabel()
    private var currentClip: BetaClip?
    private var failed = false
    private var videoRect: CGRect?
    private var deadline: DispatchWorkItem?
    var ended: (() -> Void)?

    private static let observe = """
    (() => {
      const notify = data => window.webkit.messageHandlers.playback.postMessage(data);
      let active;
      function measure(){
        if(!active || !active.isConnected)return;
        const r=active.getBoundingClientRect();
        if(r.width>80 && r.height>80) notify({type:'layout', x:r.x, y:r.y, w:r.width, h:r.height, width:innerWidth});
      }
      const resize=new ResizeObserver(measure);
      document.addEventListener('playing', e=>{
        if(!(e.target instanceof HTMLVideoElement))return;
        if(e.target.getBoundingClientRect().width<=80)return;
        active=e.target;
        active.loop=false;
        resize.disconnect();
        resize.observe(active);
        measure();
        notify({type:'playing'});
      },true);
      document.addEventListener('pause',e=>{if(e.target===active)notify({type:'paused'})},true);
      document.addEventListener('ended',e=>{if(e.target===active)notify({type:'ended'})},true);
      addEventListener('resize',measure);
      addEventListener('scroll',measure,true);
      document.addEventListener('loadedmetadata',e=>{
        if(e.target instanceof HTMLVideoElement){
          e.target.playsInline=true;
          if(e.target.getBoundingClientRect().width>80 && e.target.paused)notify({type:'available'});
        }
      },true);
      window.toggleClip=()=>{
        const v=active||Array.from(document.querySelectorAll('video')).find(el=>el.getBoundingClientRect().width>80);
        if(!v)return;
        if(!v.paused&&!v.muted)v.pause();
        else {v.muted=false;v.play().catch(()=>notify({type:'paused'}))}
      };
    })();
    """

    override init(frame: CGRect) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let scripts = config.userContentController
        scripts.add(events, contentWorld: .defaultClient, name: "playback")
        scripts.addUserScript(WKUserScript(source: Self.observe, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        web = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isUserInteractionEnabled = false
        addSubview(web)
        loader.color = .white
        addSubview(loader)
        state.textColor = .white
        state.font = .systemFont(ofSize: 16, weight: .semibold)
        state.textAlignment = .center
        state.numberOfLines = 0
        addSubview(state)
        events.callback = { [weak self] id, event in
            guard let self, self.currentClip?.id == id else { return }
            switch event["type"] as? String {
            case "layout":
                if let x = event["x"] as? Double, let y = event["y"] as? Double,
                   let width = event["w"] as? Double, let height = event["h"] as? Double,
                   let viewport = event["width"] as? Double, viewport > 0, width > 1, height > 1 {
                    let k = 390.0 / viewport
                    self.videoRect = CGRect(x: x*k, y: y*k, width: width*k, height: height*k)
                    self.setNeedsLayout()
                }
            case "available":
                self.loader.stopAnimating()
                self.state.text = "Tap to play"
            case "playing":
                self.deadline?.cancel()
                self.loader.stopAnimating()
                self.failed = false
                self.state.text = nil
                self.web.alpha = 1
            case "ended": self.ended?()
            case "paused":
                self.state.text = "▶"
            default: break
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let viewport = CGRect(x: 0, y: 0, width: 390, height: 844)
        web.bounds = viewport
        let box = videoRect ?? viewport
        let scale = max(bounds.width / box.width, bounds.height / box.height, 0.01)
        web.transform = CGAffineTransform(scaleX: scale, y: scale)
        web.center = CGPoint(x: bounds.midX + (viewport.midX - box.midX) * scale, y: bounds.midY + (viewport.midY - box.midY) * scale)
        loader.center = CGPoint(x: bounds.midX, y: bounds.midY)
        state.frame = bounds.insetBy(dx: 16, dy: 12)
    }

    func clear() {
        deadline?.cancel()
        currentClip = nil
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
        loader.stopAnimating()
        state.text = nil
    }

    func toggle() {
        guard let clip = currentClip else { return }
        if failed {
            show(clip)
        } else {
            web.evaluateJavaScript("window.toggleClip?.()", in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    func show(_ clip: BetaClip) {
        deadline?.cancel()
        currentClip = clip
        failed = false
        videoRect = nil
        setNeedsLayout()
        state.text = nil
        loader.startAnimating()
        web.alpha = 0.01
        var request = URLRequest(url: URL(string: clip.link.absoluteString + "?lang=ru-RU")!)
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.5", forHTTPHeaderField: "Accept-Language")
        web.load(request)
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.loader.stopAnimating()
            self.failed = true
            self.state.text = "Video unavailable\nTap to retry or use … to open TikTok"
        }
        deadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 22, execute: timeout)
    }
}
