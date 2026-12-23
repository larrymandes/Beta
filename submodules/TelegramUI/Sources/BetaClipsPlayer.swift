import UIKit
import WebKit

private final class ClipEvents: NSObject, WKScriptMessageHandler {
    var callback: ((String) -> Void)?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.frameInfo.isMainFrame, let value = message.body as? String { callback?(value) }
    }
}

final class BetaClipsPlayer: UIView {
    private let events = ClipEvents()
    private let web: WKWebView
    private let loader = UIActivityIndicatorView(style: .large)
    private let state = UILabel()
    private var currentId: String?
    private var paused = false
    private var failed = false
    var ended: (() -> Void)?

    override init(frame: CGRect) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(events, name: "playback")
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
        events.callback = { [weak self] value in
            guard let self, self.currentId != nil else { return }
            switch value {
            case "error":
                self.failed = true
                self.loader.stopAnimating()
                self.state.text = "Video unavailable\nTap to retry or swipe up"
            case "playing":
                self.loader.stopAnimating()
                self.failed = false
                self.state.text = nil
                self.paused = false
            case "ended": self.ended?()
            case "paused":
                if !self.failed {
                    self.loader.stopAnimating()
                    self.paused = true
                    self.state.text = "▶"
                }
            default: break
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        web.frame = bounds
        loader.center = CGPoint(x: bounds.midX, y: bounds.midY)
        state.frame = bounds.insetBy(dx: 16, dy: 12)
    }

    func clear() {
        currentId = nil
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
        loader.stopAnimating()
        state.text = nil
    }

    func toggle() {
        guard let id = currentId else { return }
        if failed {
            show(id)
        } else {
            paused.toggle()
            web.evaluateJavaScript(paused ? "send('pause')" : "send('unMute');send('play')", completionHandler: nil)
        }
    }

    func show(_ id: String) {
        currentId = id
        paused = false
        failed = false
        state.text = nil
        loader.startAnimating()
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>*{margin:0;border:0}body{background:black}iframe{position:fixed;inset:0;width:100%;height:100%}</style>
        <iframe allow="autoplay; fullscreen" src="https://www.tiktok.com/player/v1/\(id)?controls=0&autoplay=1&loop=0&description=0&music_info=0&lang=ru-RU"></iframe>
        <script>
        const f=document.querySelector('iframe'), originURL='https://www.tiktok.com';
        function send(type){f.contentWindow.postMessage({'x-tiktok-player':true,type},originURL)}
        function report(s){window.webkit.messageHandlers.playback.postMessage(s)}
        const deadline=setTimeout(()=>report('error'),18000);
        addEventListener('message',e=>{
          if(e.origin!==originURL||e.source!==f.contentWindow||!e.data||!e.data['x-tiktok-player'])return;
          const {type,value}=e.data;
          if(type==='onPlayerReady')send('play');
          if(type==='onPlayerError'||type==='onError'){clearTimeout(deadline);report('error')}
          if(type==='onStateChange'){
            if(value===1){clearTimeout(deadline);report('playing')}
            if(value===2){clearTimeout(deadline);report('paused')}
            if(value===0)report('ended')
          }
        })
        </script>
        """
        web.loadHTMLString(html, baseURL: nil)
    }
}
