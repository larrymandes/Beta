import UIKit
import AVFoundation

final class BetaClipsPlayer: UIView {
    private var resource: BetaClipResource?
    private var session: URLSession?
    private let av = AVPlayer()
    private let surface = AVPlayerLayer()
    private let loader = UIActivityIndicatorView(style: .large)
    private let state = UILabel()
    private var observation: NSKeyValueObservation?
    private var timeout: DispatchWorkItem?
    private var current: BetaClip?
    private var paused = false
    var ended: (() -> Void)?
    var unavailable: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        surface.player = av
        surface.videoGravity = .resizeAspectFill
        layer.addSublayer(surface)
        state.textColor = .white
        state.numberOfLines = 0
        state.textAlignment = .center
        state.isUserInteractionEnabled = false
        loader.color = .white
        addSubview(loader)
        addSubview(state)
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.frame = bounds
        CATransaction.commit()
        loader.center = CGPoint(x: bounds.midX, y: bounds.midY)
        state.frame = bounds.insetBy(dx: 12, dy: 8)
    }

    func clear() {
        timeout?.cancel()
        timeout = nil
        observation = nil
        NotificationCenter.default.removeObserver(self)
        av.pause()
        av.replaceCurrentItem(with: nil)
        resource?.cancel()
        resource = nil
        current = nil
        paused = false
        loader.stopAnimating()
        state.text = nil
    }

    func show(_ clip: BetaClip, session: URLSession) {
        clear()
        current = clip
        loader.startAnimating()
        self.session = session
        let resource = BetaClipResource(session: session, source: clip.media)
        self.resource = resource
        let item = resource.makeItem()
        item.preferredForwardBufferDuration = 3
        NotificationCenter.default.addObserver(self, selector: #selector(finished(_:)), name: .AVPlayerItemDidPlayToEndTime, object: item)
        NotificationCenter.default.addObserver(self, selector: #selector(failed(_:)), name: .AVPlayerItemFailedToPlayToEndTime, object: item)
        av.replaceCurrentItem(with: item)
        observation = av.observe(\.timeControlStatus, options: [.new]) { [weak self, weak item] _, _ in
            DispatchQueue.main.async {
                guard let self, let item, self.av.currentItem === item else { return }
                if item.status == .failed {
                    self.fail(item)
                } else if self.av.timeControlStatus == .playing {
                    self.timeout?.cancel()
                    self.loader.stopAnimating()
                    self.state.text = nil
                }
            }
        }
        let work = DispatchWorkItem { [weak self, weak item] in
            guard let self, let item, !self.paused else { return }
            self.fail(item)
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
        av.play()
    }

    @objc private func finished(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.av.currentItem === item else { return }
            self.ended?()
        }
    }

    @objc private func failed(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem else { return }
        DispatchQueue.main.async { [weak self] in self?.fail(item) }
    }

    private func fail(_ item: AVPlayerItem) {
        guard av.currentItem === item else { return }
        observation = nil
        timeout?.cancel()
        av.replaceCurrentItem(with: nil)
        loader.stopAnimating()
        state.text = "Video unavailable\nSwipe for the next clip"
        unavailable?()
    }

    func toggle() {
        guard let current else { return }
        if av.currentItem == nil, let session { show(current, session: session); return }
        if paused {
            paused = false
            state.text = nil
            av.play()
        } else {
            paused = true
            av.pause()
            loader.stopAnimating()
            state.text = "▶"
        }
    }
}
