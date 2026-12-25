import UIKit
import AVFoundation

// The prefetched player buffers while paused. Only the current slot can be audible.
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

// Photo posts carry their own sound track, independent from the still images.
private final class ClipAudio {
    let clip: PawlyGramClip
    let av: AVQueuePlayer
    private let loop: AVPlayerLooper

    init?(clip: PawlyGramClip, preload: Bool) {
        guard let source = clip.audio else { return nil }
        self.clip = clip
        av = AVQueuePlayer()
        let item = AVPlayerItem(url: source)
        item.preferredForwardBufferDuration = 3
        loop = AVPlayerLooper(player: av, templateItem: item)
        av.isMuted = true
        if preload { av.currentItem?.preferredForwardBufferDuration = 4 }
    }

    var hasFailed: Bool {
        return av.status == .failed || av.currentItem?.status == .failed
    }

    func activate(audible: Bool) {
        av.isMuted = !audible
        av.play()
    }

    func deactivate() {
        av.pause()
        av.isMuted = true
    }

    deinit {
        av.pause()
        loop.disableLooping()
        av.removeAllItems()
    }
}

final class PawlyGramClipsPlayer: UIView {
    private var active: ClipPlayback?
    private var spares: [String: ClipPlayback] = [:]
    private var activeAudio: ClipAudio?
    private var audioSpares: [String: ClipAudio] = [:]
    private let image = UIImageView()
    private let dots = UIPageControl()
    private let cache = NSCache<NSURL, UIImage>()
    private var requests: [URL: URLSessionDataTask] = [:]
    private var gallery: PawlyGramClip?
    private var slide = 0
    var russian = false
    var hasSlides: Bool { (gallery?.photos.count ?? 0) > 1 }
    private var currentPhoto: URL? { gallery?.photos[slide] }
    private var surface: AVPlayerLayer? { active?.surface }
    private let loader = UIActivityIndicatorView(style: .large)
    private let state = UILabel()
    private let badge = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let playIcon = UIImageView()
    private var displayObservation: NSKeyValueObservation?
    private var observation: NSKeyValueObservation?
    private var status: NSKeyValueObservation?
    private var audioStatus: NSKeyValueObservation?
    private var audioFailure: NSObjectProtocol?
    private var timeout: DispatchWorkItem?
    private var paused = false
    private var failed = false
    var audioNeeded: ((Bool) -> Void)?
    var audible = false {
        didSet {
            active?.av.isMuted = !audible
            activeAudio?.av.isMuted = !audible
        }
    }
    var playbackFailed: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        cache.totalCostLimit = 32 * 1024 * 1024
        image.contentMode = .scaleAspectFit
        addSubview(image)
        dots.hidesForSinglePage = true
        dots.isUserInteractionEnabled = false
        addSubview(dots)
        NotificationCenter.default.addObserver(self, selector: #selector(trim), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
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
        image.frame = bounds
        dots.frame = CGRect(x: 0, y: max(0, bounds.height - (bounds.width < 200 ? 34 : 234)), width: bounds.width, height: 28)
        loader.center = CGPoint(x: bounds.midX, y: bounds.midY)
        state.frame = bounds.insetBy(dx: 10, dy: 8)
        let side: CGFloat = bounds.width < 200 ? 46 : 78
        badge.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        badge.center = loader.center
        badge.layer.cornerRadius = side / 2
        playIcon.frame = badge.bounds.insetBy(dx: side * 0.27, dy: side * 0.27)
    }

    @objc private func trim() {
        spares.removeAll()
        audioSpares.removeAll()
        cache.removeAllObjects()
        let urls = requests.keys.filter { $0 != currentPhoto }
        for url in urls { requests.removeValue(forKey: url)?.cancel() }
    }

    func clear(loading: Bool = false, reuse: Bool = false) {
        image.image = nil
        gallery = nil
        slide = 0
        dots.numberOfPages = 0
        timeout?.cancel()
        displayObservation = nil
        observation = nil
        status = nil
        stopObservingAudio()
        active?.av.pause()
        surface?.removeFromSuperlayer()
        if reuse, let active, !failed {
            active.av.isMuted = true
            spares[active.clip.id] = active
        } else {
            surface?.player = nil
        }
        activeAudio?.deactivate()
        if reuse, let activeAudio, !failed, !activeAudio.hasFailed {
            audioSpares[activeAudio.clip.id] = activeAudio
        }
        activeAudio = nil
        if !reuse { trim() }
        active = nil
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

    func prepare(_ neighbors: [PawlyGramClip], session: URLSession) {
        let keep = Set(neighbors.map { $0.id })
        spares = spares.filter { keep.contains($0.key) }
        audioSpares = audioSpares.filter { keep.contains($0.key) }
        for clip in neighbors where clip.id != active?.clip.id && clip.id != gallery?.id {
            if let url = clip.photos.first {
                fetch(url, session: session)
                if clip.audio != nil, audioSpares[clip.id] == nil, audioSpares.count < 5,
                   let audio = ClipAudio(clip: clip, preload: true) {
                    audioSpares[clip.id] = audio
                }
            } else if spares[clip.id] == nil && spares.count < 5 {
                spares[clip.id] = ClipPlayback(clip: clip, session: session, preload: true)
            }
        }
    }

    private func fetch(_ url: URL, session: URLSession) {
        if let photo = cache.object(forKey: url as NSURL) {
            if currentPhoto == url {
                image.image = photo
                loader.stopAnimating()
            }
            return
        }
        guard requests[url] == nil else { return }
        let task = session.dataTask(with: URLRequest(url: url, timeoutInterval: 15)) { [weak self] data, _, error in
            if (error as? URLError)?.code == .cancelled { return }
            let photo = data.flatMap { $0.count <= 20000000 ? UIImage(data: $0) : nil }?.preparingThumbnail(of: CGSize(width: 1280, height: 1920))
            DispatchQueue.main.async {
                guard let self else { return }
                self.requests[url] = nil
                if let photo { self.cache.setObject(photo, forKey: url as NSURL, cost: Int(photo.size.width * photo.size.height * 4)) }
                if self.currentPhoto == url {
                    self.loader.stopAnimating()
                    self.image.image = photo
                    if photo == nil { self.fail() }
                }
            }
        }
        requests[url] = task
        task.resume()
    }

    func advancePhoto(_ step: Int, session: URLSession) {
        guard let gallery, gallery.photos.indices.contains(slide + step) else { return }
        let wasFailed = failed
        slide += step
        dots.currentPage = slide
        failed = false
        state.text = nil
        image.image = nil
        loader.startAnimating()
        for i in [slide, slide + 1, slide - 1] where gallery.photos.indices.contains(i) {
            fetch(gallery.photos[i], session: session)
        }
        if wasFailed {
            paused = false
            badge.isHidden = true
            resumePhotoAudio()
        }
    }

    func show(_ clip: PawlyGramClip, session: URLSession) {
        if gallery?.id == clip.id {
            if failed { advancePhoto(0, session: session) }
            return
        }
        if active?.clip.id == clip.id && !failed { return }
        let cached = spares.removeValue(forKey: clip.id)
        let cachedAudio = audioSpares.removeValue(forKey: clip.id)
        clear(loading: active == nil && loader.isAnimating, reuse: true)
        if !clip.photos.isEmpty {
            gallery = clip
            dots.numberOfPages = clip.photos.count
            advancePhoto(0, session: session)
            if clip.audio != nil {
                let audio: ClipAudio
                if let cachedAudio, cachedAudio.clip.audio == clip.audio, !cachedAudio.hasFailed {
                    audio = cachedAudio
                } else if let fresh = ClipAudio(clip: clip, preload: false) {
                    audio = fresh
                } else {
                    audioNeeded?(false)
                    return
                }
                activeAudio = audio
                observeAudio(audio)
                audioNeeded?(true)
                audio.activate(audible: audible)
            } else {
                audioNeeded?(false)
            }
            return
        }
        let slot: ClipPlayback
        if let cached, cached.av.status != .failed, cached.clip.media == clip.media {
            slot = cached
        } else {
            slot = ClipPlayback(clip: clip, session: session, preload: false)
        }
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

    private func stopObservingAudio() {
        audioStatus = nil
        if let audioFailure {
            NotificationCenter.default.removeObserver(audioFailure)
            self.audioFailure = nil
        }
    }

    private func observeAudio(_ audio: ClipAudio) {
        stopObservingAudio()
        audioStatus = audio.av.observe(\.status, options: [.initial, .new]) { [weak self, weak audio] _, _ in
            DispatchQueue.main.async {
                guard let self, let audio, self.activeAudio === audio else { return }
                if audio.hasFailed {
                    self.failAudio(audio)
                }
            }
        }
        audioFailure = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self, weak audio] note in
            guard let self, let audio, self.activeAudio === audio, let item = note.object as? AVPlayerItem else { return }
            if audio.av.currentItem === item || audio.av.items().contains(where: { $0 === item }) || audio.hasFailed {
                self.failAudio(audio)
            }
        }
    }

    private func failAudio(_ audio: ClipAudio) {
        guard activeAudio === audio else { return }
        audio.deactivate()
        activeAudio = nil
        stopObservingAudio()
        if paused {
            paused = false
            badge.isHidden = true
        }
        audioNeeded?(false)
    }

    private func resumePhotoAudio() {
        guard let gallery, gallery.audio != nil else { return }
        if activeAudio == nil, let audio = ClipAudio(clip: gallery, preload: false) {
            activeAudio = audio
            observeAudio(audio)
        }
        guard activeAudio != nil else { return }
        audioNeeded?(true)
        activeAudio?.activate(audible: audible)
    }

    private func fail() {
        guard !failed else { return }
        failed = true
        audioNeeded?(false)
        active?.av.pause()
        activeAudio?.deactivate()
        loader.stopAnimating()
        state.text = russian ? "Публикация недоступна\nНажмите для повтора" : "Post unavailable\nTap to retry"
    }

    func boost(_ enabled: Bool) -> Bool {
        guard let active, !paused, !failed else { return false }
        active.av.rate = enabled ? 2 : 1
        return true
    }

    func toggle() {
        if failed { playbackFailed?(); return }
        guard active != nil || activeAudio != nil else { return }
        paused.toggle()
        audioNeeded?(!paused)
        badge.isHidden = !paused
        if paused {
            active?.av.pause()
            activeAudio?.deactivate()
            if active != nil { loader.stopAnimating() }
        } else {
            active?.av.play()
            activeAudio?.activate(audible: audible)
        }
    }
}
