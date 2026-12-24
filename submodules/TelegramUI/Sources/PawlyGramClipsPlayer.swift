import UIKit
import AVFoundation

// The prefetched player buffers while paused. Keep at most one spare and never play two.
private final class ClipPlayback {
    let clip: PawlyGramClip
    let resource: PawlyGramClipResource
    let av: AVQueuePlayer
    private let loop: AVPlayerLooper
    // Attach the video output before buffering. Move this same layer into view.
    let surface = AVPlayerLayer()

    init(clip: PawlyGramClip, session: URLSession, preload: Bool) {
        self.clip = clip
        resource = PawlyGramClipResource(session: session, source: clip.media)
        av = AVQueuePlayer()
        let item = resource.makeItem()
        item.preferredForwardBufferDuration = 3
        loop = AVPlayerLooper(player: av, templateItem: item)
        surface.videoGravity = .resizeAspectFill
        surface.player = av
        av.isMuted = true
        if preload { av.currentItem?.preferredForwardBufferDuration = 4 }
    }

    func activate(audible: Bool) {
        av.isMuted = !audible
        av.play()
    }

    deinit {
        av.pause()
        loop.disableLooping()
        av.removeAllItems()
        resource.cancel()
    }
}

final class PawlyGramClipsPlayer: UIView {
    private var active: ClipPlayback?
    private var prefetched: ClipPlayback?
    private var surface: AVPlayerLayer? { active?.surface }
    private let loader = UIActivityIndicatorView(style: .large)
    private let state = UILabel()
    private let badge = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let playIcon = UIImageView()
    private var displayObservation: NSKeyValueObservation?
    private var observation: NSKeyValueObservation?
    private var status: NSKeyValueObservation?
    private var timeout: DispatchWorkItem?
    private var paused = false
    private var failed = false
    var audioNeeded: ((Bool) -> Void)?
    var audible = false {
        didSet { active?.av.isMuted = !audible }
    }
    var playbackFailed: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        state.textColor = .white
        state.numberOfLines = 0
        state.textAlignment = .center
        state.isUserInteractionEnabled = false
        loader.color = .white
        addSubview(loader)
        addSubview(state)
        badge.isUserInteractionEnabled = false
        badge.clipsToBounds = true
        badge.isHidden = true
        playIcon.image = (UIImage(named: "GlobalMusicPlayer/Play") ?? UIImage(systemName: "play.fill"))?.withRenderingMode(.alwaysTemplate)
        playIcon.tintColor = .white
        playIcon.contentMode = .scaleAspectFit
        badge.contentView.addSubview(playIcon)
        addSubview(badge)
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface?.frame = bounds
        CATransaction.commit()
        loader.center = CGPoint(x: bounds.midX, y: bounds.midY)
        state.frame = bounds.insetBy(dx: 10, dy: 8)
        let side: CGFloat = bounds.width < 200 ? 46 : 78
        badge.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        badge.center = loader.center
        badge.layer.cornerRadius = side / 2
        playIcon.frame = badge.bounds.insetBy(dx: side * 0.27, dy: side * 0.27)
    }

    func clear(loading: Bool = false) {
        timeout?.cancel()
        displayObservation = nil
        observation = nil
        status = nil
        active?.av.pause()
        surface?.removeFromSuperlayer()
        surface?.player = nil
        active = nil
        prefetched = nil
        paused = false
        failed = false
        badge.isHidden = true
        if loading {
            loader.startAnimating()
        } else {
            loader.stopAnimating()
        }
        state.text = nil
    }

    func prepare(_ clip: PawlyGramClip?, session: URLSession) {
        guard let clip, active?.clip.id != clip.id else { prefetched = nil; return }
        if prefetched?.clip.id != clip.id { prefetched = ClipPlayback(clip: clip, session: session, preload: true) }
    }

    func show(_ clip: PawlyGramClip, session: URLSession) {
        if active?.clip.id == clip.id && !failed { return }
        let cached = prefetched?.clip.id == clip.id && prefetched?.av.status != .failed ? prefetched : nil
        // Keep the feed spinner visible until the first clip starts playing.
        clear(loading: active == nil && loader.isAnimating)
        let slot = cached ?? ClipPlayback(clip: clip, session: session, preload: false)
        active = slot
        slot.surface.frame = bounds
        layer.insertSublayer(slot.surface, at: 0)
        displayObservation = slot.surface.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak slot] _, _ in
            DispatchQueue.main.async {
                guard let self, let slot, self.active === slot, slot.surface.isReadyForDisplay else { return }
                self.loader.stopAnimating()
                self.timeout?.cancel()
            }
        }
        observation = slot.av.observe(\.timeControlStatus, options: [.new]) { [weak self, weak slot] _, _ in
            DispatchQueue.main.async {
                guard let self, let slot, self.active === slot else { return }
                if slot.av.timeControlStatus == .playing && slot.surface.isReadyForDisplay {
                    self.timeout?.cancel()
                    self.loader.stopAnimating()
                    self.state.text = nil
                }
            }
        }
        status = slot.av.observe(\.status, options: [.initial, .new]) { [weak self, weak slot] _, _ in
            DispatchQueue.main.async {
                guard let self, let slot, self.active === slot, slot.av.status == .failed else { return }
                self.fail()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak slot] in
            guard let self, let slot, self.active === slot, !self.paused, !self.failed,
                  !slot.surface.isReadyForDisplay else { return }
            self.loader.startAnimating()
        }
        let wasPrefetched = cached != nil
        // Retry once with a fresh unbuffered item if only audio has started.
        DispatchQueue.main.asyncAfter(deadline: .now()+2) { [weak self, weak slot] in
            guard let self, let slot, self.active === slot, wasPrefetched, !self.paused,
                  !self.failed, !slot.surface.isReadyForDisplay, slot.av.timeControlStatus == .playing else { return }
            self.clear(loading: true)
            self.show(clip, session: session)
        }
        let work = DispatchWorkItem { [weak self, weak slot] in
            guard let self, let slot, self.active === slot, !self.paused,
                  !slot.surface.isReadyForDisplay else { return }
            self.fail()
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 16, execute: work)
        audioNeeded?(true)
        slot.activate(audible: audible)
    }

    private func fail() {
        guard !failed else { return }
        failed = true
        audioNeeded?(false)
        active?.av.pause()
        loader.stopAnimating()
        state.text = "Ролик недоступен\nНажмите для повтора"
    }

    func boost(_ enabled: Bool) -> Bool {
        guard let active, !paused, !failed else { return false }
        active.av.rate = enabled ? 2 : 1
        return true
    }

    func toggle() {
        guard let active else { return }
        if failed { playbackFailed?(); return }
        paused.toggle()
        audioNeeded?(!paused)
        badge.isHidden = !paused
        if paused {
            active.av.pause()
            loader.stopAnimating()
        } else {
            active.av.play()
        }
    }
}
