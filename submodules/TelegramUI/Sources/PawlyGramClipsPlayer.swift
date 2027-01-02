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
    var videoSize: CGSize = .zero
    var inspectedAudio = false

    init(clip: PawlyGramClip, session: URLSession, preload: Bool) {
        self.clip = clip
        videoSize = clip.sourceSize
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
    // A single canvas for video, stills and motion slides. Zoom never replaces
    // the player item or changes the playback / pause state.
    private let mediaCanvas = UIView()
    private let galleryView = UIView()
    private let photoViews: [UIImageView] = (0..<3).map { _ in UIImageView() }
    private var slotURLs: [Int: URL] = [:]
    private var photoOffset: CGFloat = 0
    private var swipeAnimator: UIViewPropertyAnimator?
    private var photoAnimationID = 0
    private let dots = UIPageControl()
    private var finishScrub: DispatchWorkItem?
    var onPhotoScrub: (() -> Void)?
    var log: ((String) -> Void)?
    var audioStreamFound: ((PawlyGramClip, URL) -> Void)?
    private var audioProbe: Task<Void, Never>?
    private var audioCandidate: PawlyGramClipResource?
    private func cancelAudioProbe() {
        audioProbe?.cancel()
        audioProbe = nil
        audioCandidate?.cancel()
        audioCandidate = nil
    }

    // Only switch if another rendition of the same post has a playable audio
    // and video track. A separate song preview may be a different mix or cut.
    private func inspectAudio(_ slot: ClipPlayback) {
        guard isCurrentRole, active === slot, let item = slot.av.currentItem,
              item.status == .readyToPlay, !failed, let session else { return }
        let audio = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
        if let track = audio.first, !audio.contains(where: { $0.isEnabled }) {
            track.isEnabled = true
            log?("Видео · включена звуковая дорожка")
        }
        guard !slot.inspectedAudio else { return }
        if !audio.isEmpty { slot.inspectedAudio = true; return }
        guard audioProbe == nil else { return }
        audioProbe = Task { @MainActor [weak self, weak slot] in
            guard let slot else { return }
            defer {
                if !Task.isCancelled {
                    self?.audioCandidate = nil
                    self?.audioProbe = nil
                }
            }
            guard let tracks = try? await item.asset.loadTracks(withMediaType: .audio),
                  !Task.isCancelled, self?.active === slot, self?.isCurrentRole == true else { return }
            slot.inspectedAudio = true
            guard tracks.isEmpty else { return }
            self?.log?("Видео · в потоке нет аудиодорожки")
            for url in slot.clip.audioAlternatives {
                guard !Task.isCancelled, self?.active === slot, self?.isCurrentRole == true else { return }
                let resource = PawlyGramClipResource(session: session, source: url)
                self?.audioCandidate = resource
                let candidate = resource.makeItem()
                defer { resource.cancel() }
                guard let audio = try? await candidate.asset.loadTracks(withMediaType: .audio), !audio.isEmpty,
                      let video = try? await candidate.asset.loadTracks(withMediaType: .video), !video.isEmpty,
                      !Task.isCancelled, self?.active === slot, self?.isCurrentRole == true,
                      self?.paused == false, self?.failed == false else { continue }
                self?.log?("Видео · найден вариант со звуком")
                self?.audioStreamFound?(slot.clip, url)
                return
            }
            if !Task.isCancelled { self?.log?("Видео · подходящего варианта со звуком нет") }
        }
    }
    var dotCenterY: CGFloat? {
        didSet { if dotCenterY != oldValue { setNeedsLayout() } }
    }
    private let cache = NSCache<NSURL, UIImage>()
    // NSCache may evict even a recently displayed image. Keep the active album
    // separate, sizing decoded thumbnails to the number of pages, not visits.
    private var album: [URL: UIImage] = [:]
    private var albumSize: CGSize {
        let pages = max(1, gallery?.photos.count ?? 1)
        let bytes = CGFloat(imageBudget <= 8 ? 32 : 64) * 1024 * 1024
        let factor = min(1, sqrt(bytes / (CGFloat(pages) * 1280 * 1920 * 4)))
        return CGSize(width: ceil(1280 * factor), height: ceil(1920 * factor))
    }
    private var requests: [URL: (task: URLSessionDataTask, token: UUID)] = [:]
    private var gallery: PawlyGramClip?
    private var slide = 0
    private var session: URLSession?
    private var isCurrentRole = true
    private var reportedAudio = false
    var russian = false
    var imageBudget = 16 { didSet { cache.totalCostLimit = imageBudget * 1024 * 1024 } }
    var hasSlides: Bool { (gallery?.photos.count ?? 0) > 1 }
    private var currentPhoto: URL? {
        guard let gallery, gallery.photos.indices.contains(slide) else { return nil }
        return gallery.photos[slide]
    }
    private var surface: AVPlayerLayer? { active?.surface }
    private let loader = UIActivityIndicatorView(style: .large)
    private let state = UILabel()
    private let badge: UIButton = {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) {
            config = .glass()
        } else {
            config = .filled()
            config.baseBackgroundColor = UIColor.black.withAlphaComponent(0.44)
        }
        config.cornerStyle = .capsule
        config.baseForegroundColor = .white
        config.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold))
        return UIButton(configuration: config)
    }()
    private var movingSlide: ClipPlayback?
    private var motionReady: NSKeyValueObservation?
    private var displayedMotion: URL?
    private func syncMotion() {
        let url: URL?
        if isCurrentRole, finishScrub == nil, let gallery, gallery.motion.indices.contains(slide) {
            url = gallery.motion[slide]
        } else { url = nil }
        if url != displayedMotion {
            motionReady = nil
            movingSlide?.av.pause()
            movingSlide?.surface.removeFromSuperlayer()
            movingSlide = nil
            displayedMotion = url
            if let url, var clip = gallery, let session {
                clip.media = url
                let video = ClipPlayback(clip: clip, session: session, preload: false)
                movingSlide = video
                let target = photoViews[slide % 3]
                video.surface.videoGravity = .resizeAspect
                video.surface.frame = target.bounds
                video.surface.isHidden = true
                target.layer.addSublayer(video.surface)
                motionReady = video.surface.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak video] _, _ in
                    DispatchQueue.main.async {
                        guard let self, let video, self.movingSlide === video else { return }
                        video.surface.isHidden = !video.surface.isReadyForDisplay
                    }
                }
            }
        }
        if paused || failed { movingSlide?.av.pause() }
        else { movingSlide?.activate(audible: false) }
    }

    func resumeIfExpected() {
        guard isCurrentRole, !paused, !failed else { return }
        if let active, active.av.rate == 0 { active.activate(audible: audible) }
        if let activeAudio, activeAudio.av.rate == 0 { activeAudio.activate(audible: audible) }
        syncMotion()
    }

    private var currentItemObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var displayObservation: NSKeyValueObservation?
    private var observation: NSKeyValueObservation?
    private var itemStatus: NSKeyValueObservation?
    private var status: NSKeyValueObservation?
    private var audioStatus: NSKeyValueObservation?
    private var audioFailure: NSObjectProtocol?
    private var timeout: DispatchWorkItem?
    private var stall: DispatchWorkItem?
    private var paused = false
    var visibleSlide: Int { slide }
    var commentViewport: CGRect? {
        didSet {
            if oldValue != commentViewport {
                dots.alpha = commentViewport == nil ? 1 : 0
                setNeedsLayout()
                layoutIfNeeded()
            }
        }
    }
    var fillPortrait = false { didSet { if oldValue != fillPortrait { setNeedsLayout() } } }
    var fitInsets: UIEdgeInsets? {
        didSet { if oldValue != fitInsets { setNeedsLayout() } }
    }
    private func positionVideo(_ layer: AVPlayerLayer?) {
        guard let layer, let active, active.surface === layer else { return }
        if let size = active.av.currentItem?.presentationSize, size.width.isFinite, size.height.isFinite,
           size.width > 0, size.height > 0 { active.videoSize = size }
        if let rect = commentViewport {
            layer.videoGravity = .resizeAspect
            layer.frame = rect
            return
        }
        let fill = fillPortrait && PGVideoLayout.canFill(active.videoSize, in: bounds)
        layer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        guard !fill, let fitInsets, active.videoSize.width > 0 else {
            layer.frame = bounds
            return
        }
        layer.frame = PGVideoLayout.smart(active.videoSize, in: bounds, top: fitInsets.top, footer: fitInsets.bottom)
    }

    var advancing: Bool { !paused && (gallery != nil || (active?.av.rate ?? 0) > 0) }
    var isPausedVideo: Bool { paused && !resumeAfterVoice && active != nil && !failed }
    var hasFrame: Bool {
        guard isCurrentRole, !failed else { return false }
        if gallery != nil { return photoViews[slide % 3].image != nil }
        return surface?.isReadyForDisplay == true
    }
    var progress: (Double, Double)? {
        guard let av = active?.av, let duration = av.currentItem?.duration.seconds,
              duration.isFinite, duration > 0 else { return nil }
        let seconds = av.currentTime().seconds
        return (seconds.isFinite ? seconds : 0, duration)
    }

    func seek(to seconds: Double) {
        guard isCurrentRole, isPausedVideo, let (_, duration) = progress, seconds.isFinite else { return }
        active?.av.seek(to: CMTime(seconds: min(max(seconds, 0), max(0, duration - 0.05)), preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func startVideo(_ slot: ClipPlayback) {
        guard isCurrentRole, !paused, !failed else { return }
        timeout?.cancel()
        if slot.surface.isReadyForDisplay {
            loader.stopAnimating()
        } else {
            loader.startAnimating()
            let work = DispatchWorkItem { [weak self, weak slot] in
                guard let self, let slot, self.active === slot, self.isCurrentRole,
                      !self.paused, !slot.surface.isReadyForDisplay else { return }
                self.fail()
            }
            timeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
        }
        slot.activate(audible: audible)
        inspectAudio(slot)
        observeBuffering(slot)
    }

    private func observeBuffering(_ slot: ClipPlayback) {
        stall?.cancel()
        guard isCurrentRole, !paused, !failed, slot.av.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        let work = DispatchWorkItem { [weak self, weak slot] in
            guard let self, let slot, self.active === slot, self.window != nil,
                  self.isCurrentRole, !self.paused, !self.failed,
                  UIApplication.shared.applicationState == .active,
                  slot.av.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
            self.fail()
        }
        stall = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }
    private var resumeAfterVoice = false
    func suspendForVoice() {
        guard !paused, !failed, isCurrentRole else { return }
        resumeAfterVoice = true
        toggle()
    }

    func restoreAfterVoice() {
        guard resumeAfterVoice else { return }
        resumeAfterVoice = false
        if paused && !failed && isCurrentRole { toggle() }
    }

    private var failed = false
    var needsRetry: Bool { failed && state.text != nil }
    var streamFailed: ((URL) -> Bool)?
    var audioNeeded: ((Bool) -> Void)?
    var audible = false {
        didSet {
            active?.av.isMuted = !(isCurrentRole && audible)
            activeAudio?.av.isMuted = !(isCurrentRole && audible)
        }
    }
    var playbackFailed: (() -> Void)?

    private var needsAudio: Bool {
        guard isCurrentRole, !paused, !failed else { return false }
        return active != nil || activeAudio != nil
    }

    private func reportAudio(_ active: Bool) {
        let value = active && isCurrentRole
        guard reportedAudio != value else { return }
        reportedAudio = value
        audioNeeded?(value)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        cache.totalCostLimit = imageBudget * 1024 * 1024
        galleryView.clipsToBounds = true
        galleryView.isHidden = true
        addSubview(mediaCanvas)
        mediaCanvas.addSubview(galleryView)
        for view in photoViews {
            view.contentMode = .scaleAspectFit
            view.backgroundColor = .clear
            view.isHidden = true
            galleryView.addSubview(view)
        }
        dots.layer.shadowColor = UIColor.black.cgColor
        dots.layer.shadowOffset = CGSize(width: 0, height: 1)
        dots.layer.shadowOpacity = 0.85
        dots.layer.shadowRadius = 2.5
        dots.hidesForSinglePage = true
        dots.isUserInteractionEnabled = false
        dots.allowsContinuousInteraction = true
        dots.semanticContentAttribute = .forceLeftToRight
        dots.addTarget(self, action: #selector(scrubPhoto(_:)), for: .valueChanged)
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
        badge.overrideUserInterfaceStyle = .dark
        addSubview(badge)
    }

    required init?(coder: NSCoder) { return nil }

    func zoom(from anchor: CGPoint, to center: CGPoint, scale: CGFloat) {
        let factor = min(5, max(1, scale))
        func offset(_ from: CGFloat, _ to: CGFloat, _ half: CGFloat) -> CGFloat {
            let limit = half * (factor - 1)
            return max(-limit, min(limit, to - half - factor * (from - half)))
        }
        mediaCanvas.transform = CGAffineTransform(a: factor, b: 0, c: 0, d: factor,
            tx: offset(anchor.x, center.x, bounds.midX), ty: offset(anchor.y, center.y, bounds.midY))
        dots.alpha = 0
        badge.alpha = 0
    }

    func resetZoom(animated: Bool) {
        let reset = {
            self.mediaCanvas.transform = .identity
            self.dots.alpha = 1
            self.badge.alpha = 1
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction], animations: reset)
        } else {
            reset()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A transformed view's frame is undefined, including during bar transitions.
        mediaCanvas.bounds = bounds
        mediaCanvas.center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        positionVideo(surface)
        CATransaction.commit()
        galleryView.frame = commentViewport ?? bounds
        layoutStrip()
        // Keep a 44pt touch target around the indicators, leaving both edges
        // free for swiping and the right action rail.
        let compact = bounds.width < 200
        let available = max(0, bounds.width - (compact ? 12 : 128))
        let controlWidth = min(available, max(88, dots.intrinsicContentSize.width + 16))
        let centerY = compact ? bounds.height - 23 : (dotCenterY ?? bounds.height - 220)
        dots.frame = CGRect(x: (bounds.width - controlWidth) / 2, y: max(0, centerY - 22), width: controlWidth, height: 44)
        let viewport = commentViewport ?? bounds
        loader.center = CGPoint(x: viewport.midX, y: viewport.midY)
        state.frame = viewport.insetBy(dx: 10, dy: 8)
        let side: CGFloat = bounds.width < 200 ? 46 : 66
        badge.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        badge.center = loader.center
        badge.layer.cornerRadius = side / 2
        movingSlide?.surface.frame = photoViews[slide % 3].bounds
    }

    private func layoutStrip() {
        guard let gallery else { return }
        let w = galleryView.bounds.width
        let h = galleryView.bounds.height
        guard w > 0, h > 0 else { return }
        var used = Set<Int>()
        for delta in -1...1 {
            let index = slide + delta
            guard gallery.photos.indices.contains(index) else { continue }
            let slot = ((index % 3) + 3) % 3
            used.insert(slot)
            let view = photoViews[slot]
            view.isHidden = false
            view.frame = CGRect(x: CGFloat(delta) * w + photoOffset, y: 0, width: w, height: h)
        }
        for slot in 0..<3 where !used.contains(slot) {
            photoViews[slot].isHidden = true
        }
    }

    @objc func trim() {
        spares.removeAll()
        audioSpares.removeAll()
        cache.removeAllObjects()
        let keep = currentPhoto
        let urls = requests.keys.filter { $0 != keep }
        for url in urls { requests.removeValue(forKey: url)?.task.cancel() }
    }

    func setCurrent(_ current: Bool) {
        guard isCurrentRole != current else { return }
        isCurrentRole = current
        if !current { cancelAudioProbe() }
        if current {
            for (slot, url) in slotURLs { album[url] = photoViews[slot].image }
            ensurePhotoSlots()
        } else {
            album.removeAll()
        }
        dots.isUserInteractionEnabled = current && hasSlides
        syncMotion()
        if current {
            if failed, let slot = active { recover(slot) }
            if let active, !paused, !failed {
                startVideo(active)
            }
            if activeAudio != nil || gallery != nil {
                if let audio = activeAudio, !paused, !failed {
                    audio.activate(audible: audible)
                } else {
                    activeAudio?.deactivate()
                }
            }
            reportAudio(needsAudio)
        } else {
            reportAudio(false)
            timeout?.cancel()
            paused = false
            badge.isHidden = true
            active?.av.isMuted = true
            active?.av.pause()
            active?.av.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            activeAudio?.deactivate()
            activeAudio?.av.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func clear(loading: Bool = false, reuse: Bool = false) {
        cancelAudioProbe()
        resumeAfterVoice = false
        finishScrub?.cancel()
        finishScrub = nil
        slide = 0
        if let gallery {
            for url in gallery.photos { requests.removeValue(forKey: url)?.task.cancel() }
        }
        album.removeAll()
        gallery = nil
        syncMotion()
        photoOffset = 0
        photoAnimationID += 1
        if let animator = swipeAnimator {
            animator.stopAnimation(true)
            swipeAnimator = nil
        }
        for view in photoViews {
            view.image = nil
            view.isHidden = true
        }
        slotURLs.removeAll()
        galleryView.isHidden = true
        dots.numberOfPages = 0
        dots.isUserInteractionEnabled = false
        reportAudio(false)
        timeout?.cancel()
        stall?.cancel()
        currentItemObservation = nil
        sizeObservation = nil
        displayObservation = nil
        observation = nil
        status = nil
        itemStatus = nil
        stopObservingAudio()
        active?.av.pause()
        surface?.removeFromSuperlayer()
        if reuse, let active, !failed {
            active.av.isMuted = true
            active.av.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            spares[active.clip.id] = active
        } else {
            surface?.player = nil
        }
        activeAudio?.deactivate()
        if reuse, let activeAudio, !failed, !activeAudio.hasFailed {
            activeAudio.av.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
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
                if clip.audio != nil, audioSpares[clip.id] == nil, audioSpares.count < 2,
                   let audio = ClipAudio(clip: clip, preload: true) {
                    audioSpares[clip.id] = audio
                }
            } else if spares[clip.id] == nil && spares.count < 3 {
                spares[clip.id] = ClipPlayback(clip: clip, session: session, preload: true)
            }
        }
    }

    private func assignPhoto(_ photo: UIImage?, for url: URL) {
        guard let gallery, gallery.photos.contains(url) else { return }
        if isCurrentRole, let photo { album[url] = photo }
        var matching = false
        for (slot, slotURL) in slotURLs where slotURL == url {
            photoViews[slot].image = photo
            matching = true
        }
        guard matching || currentPhoto == url else { return }
        if currentPhoto == url {
            loader.stopAnimating()
            if let photo {
                // The current slot is always mapped while the gallery is visible.
                let slot = ((slide % 3) + 3) % 3
                photoViews[slot].image = photo
            } else {
                fail()
            }
        }
    }

    private func fetch(_ url: URL, session: URLSession) {
        if let photo = album[url] ?? cache.object(forKey: url as NSURL) {
            assignPhoto(photo, for: url)
            return
        }
        guard requests[url] == nil else { return }
        // Bound in-flight decodes on a fast pass over a large album. Only
        // discard an unfinished, off-screen request. Pinned images stay put.
        if requests.count >= 5, let gallery, gallery.photos.contains(url) {
            let near = gallery.photos[max(0, slide - 1)...min(gallery.photos.count - 1, slide + 1)]
            if let stale = requests.keys.first(where: { !near.contains($0) }) {
                requests.removeValue(forKey: stale)?.task.cancel()
            }
        }
        let size = gallery?.photos.contains(url) == true ? albumSize : CGSize(width: 1280, height: 1920)
        let started = CACurrentMediaTime()
        let token = UUID()
        let task = session.dataTask(with: URLRequest(url: url, timeoutInterval: 15)) { [weak self] data, response, error in
            if (error as? URLError)?.code == .cancelled { return }
            let photo = data.flatMap { $0.count <= 20000000 ? UIImage(data: $0) : nil }?.preparingThumbnail(of: size)
            DispatchQueue.main.async {
                guard let self, self.requests[url]?.token == token else { return }
                self.requests[url] = nil
                if let photo { self.cache.setObject(photo, forKey: url as NSURL, cost: Int(photo.size.width * photo.size.height * 4)) }
                let elapsed = Int((CACurrentMediaTime() - started) * 1000)
                if photo == nil || elapsed > 1800 {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    self.log?("Карусель · HTTP \(status) · \(elapsed) мс · фото \(photo != nil) · код \((error as NSError?)?.code ?? 0)")
                }
                if photo == nil {
                    for (slot, slotURL) in self.slotURLs where slotURL == url {
                        self.slotURLs.removeValue(forKey: slot)
                        if self.gallery?.photos.indices.contains(self.slide) == true {
                            let slotForCurrent = ((self.slide % 3) + 3) % 3
                            if slot != slotForCurrent { self.photoViews[slot].image = nil }
                        }
                    }
                }
                self.assignPhoto(photo, for: url)
            }
        }
        requests[url] = (task, token)
        task.resume()
    }

    private func ensurePhotoSlots(onlyCurrent: Bool = false) {
        guard let gallery, !gallery.photos.isEmpty else { return }
        let count = gallery.photos.count
        let positions = onlyCurrent ? [slide] : [slide, slide - 1, slide + 1]
        for index in positions where index >= 0 && index < count {
            let slot = index % 3
            let url = gallery.photos[index]
            if slotURLs[slot] == url, photoViews[slot].image != nil { continue }
            if slotURLs[slot] != url {
                slotURLs[slot] = url
                photoViews[slot].image = nil
            }
            if let cached = album[url] ?? cache.object(forKey: url as NSURL) {
                if isCurrentRole { album[url] = cached }
                photoViews[slot].image = cached
            } else if let session {
                fetch(url, session: session)
            }
        }
        let currentSlot = ((slide % 3) + 3) % 3
        if photoViews[currentSlot].image == nil {
            loader.startAnimating()
        } else {
            loader.stopAnimating()
        }
    }

    func holds(_ clip: PawlyGramClip) -> Bool {
        if let gallery { return gallery.id == clip.id && gallery.photos == clip.photos }
        guard let active else { return false }
        return active.clip.id == clip.id && active.clip.media == clip.media && active.clip.playbackRevision == clip.playbackRevision && active.surface.superlayer === mediaCanvas.layer
    }

    func show(_ clip: PawlyGramClip, session: URLSession, allowRecovery: Bool = true) {
        self.session = session
        if gallery?.id == clip.id, gallery?.photos == clip.photos {
            if failed { retryCurrentPhoto() }
            return
        }
        if active?.clip.id == clip.id && active?.clip.media == clip.media && active?.clip.playbackRevision == clip.playbackRevision && !failed { return }
        let cached = spares.removeValue(forKey: clip.id)
        let cachedAudio = audioSpares.removeValue(forKey: clip.id)
        clear(loading: false, reuse: true)
        if !clip.photos.isEmpty {
            gallery = clip
            galleryView.isHidden = false
            slide = 0
            photoOffset = 0
            slotURLs.removeAll()
            for view in photoViews {
                view.image = nil
                view.isHidden = true
            }
            dots.numberOfPages = clip.photos.count
            dots.isUserInteractionEnabled = isCurrentRole && hasSlides
            dots.currentPage = 0
            setNeedsLayout()
            paused = false
            failed = false
            state.text = nil
            badge.isHidden = true
            ensurePhotoSlots()
            layoutStrip()
            syncMotion()
            if photoViews[0].image == nil {
                loader.startAnimating()
            }
            if clip.audio != nil {
                let audio: ClipAudio
                if let cachedAudio, cachedAudio.clip.audio == clip.audio, !cachedAudio.hasFailed {
                    audio = cachedAudio
                } else if let fresh = ClipAudio(clip: clip, preload: false) {
                    audio = fresh
                } else {
                    reportAudio(false)
                    return
                }
                activeAudio = audio
                observeAudio(audio)
                if isCurrentRole {
                    reportAudio(true)
                    audio.activate(audible: audible)
                }
            } else {
                reportAudio(false)
            }
            return
        }
        galleryView.isHidden = true
        let slot: ClipPlayback
        if let cached, cached.av.status != .failed, cached.clip.media == clip.media, cached.clip.playbackRevision == clip.playbackRevision {
            slot = cached
        } else {
            slot = ClipPlayback(clip: clip, session: session, preload: false)
        }
        active = slot
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        positionVideo(slot.surface)
        mediaCanvas.layer.insertSublayer(slot.surface, at: 0)
        CATransaction.commit()
        slot.resource.initialRequestFailed = { [weak self, weak slot] in
            guard let self, let slot, self.active === slot, !slot.surface.isReadyForDisplay else { return }
            self.fail()
        }
        // AVPlayerLooper rotates currentItem. Keep the last known size while
        // the next item reports zero, and follow subsequent size/status changes.
        currentItemObservation = slot.av.observe(\.currentItem, options: [.initial, .new]) { [weak self, weak slot] _, _ in
            DispatchQueue.main.async {
                guard let self, let slot, self.active === slot else { return }
                self.observeItem(slot)
            }
        }
        displayObservation = slot.surface.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak slot] _, _ in
            DispatchQueue.main.async {
                guard let self, let slot, self.active === slot, !self.failed, slot.surface.isReadyForDisplay else { return }
                self.loader.stopAnimating()
                self.timeout?.cancel()
            }
        }
        observation = slot.av.observe(\.timeControlStatus, options: [.new]) { [weak self, weak slot] _, _ in
            DispatchQueue.main.async {
                guard let self, let slot, self.active === slot else { return }
                self.observeBuffering(slot)
                if !self.failed && slot.av.timeControlStatus == .playing && slot.surface.isReadyForDisplay {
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
            guard let self, let slot, self.active === slot, self.isCurrentRole, !self.paused, !self.failed,
                  !slot.surface.isReadyForDisplay else { return }
            self.loader.startAnimating()
        }
        // A tab transition can leave an AVPlayer running without a drawable first
        // frame, including on cold start. Never restart a user pause or a slow fetch.
        if allowRecovery {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self, weak slot] in
                guard let self, let slot, self.active === slot, self.isCurrentRole,
                      !self.paused, !self.failed, self.window != nil,
                      UIApplication.shared.applicationState == .active,
                      !slot.surface.isReadyForDisplay, slot.av.timeControlStatus != .waitingToPlayAtSpecifiedRate else { return }
                self.clear(loading: true)
                self.show(clip, session: session, allowRecovery: false)
            }
        }
        if isCurrentRole {
            reportAudio(true)
            startVideo(slot)
        } else {
            slot.av.pause()
        }
    }

    private func observeItem(_ slot: ClipPlayback) {
        sizeObservation = slot.av.currentItem?.observe(\.presentationSize, options: [.initial, .new]) { [weak self, weak slot] _, _ in
            DispatchQueue.main.async {
                guard let self, let slot, self.active === slot else { return }
                self.setNeedsLayout()
            }
        }
        itemStatus = slot.av.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self, weak slot] item, _ in
            DispatchQueue.main.async {
                guard let self, let slot, self.active === slot, slot.av.currentItem === item else { return }
                if item.status == .readyToPlay { self.inspectAudio(slot) }
                if item.status == .failed { self.fail() }
            }
        }
    }

    private func retryCurrentPhoto() {
        guard let gallery, gallery.photos.indices.contains(slide) else { return }
        failed = false
        state.text = nil
        badge.isHidden = true
        paused = false
        let url = gallery.photos[slide]
        for (slot, slotURL) in slotURLs where slotURL == url {
            slotURLs.removeValue(forKey: slot)
            photoViews[slot].image = nil
        }
        ensurePhotoSlots()
        layoutStrip()
        if activeAudio == nil, gallery.audio != nil, let audio = ClipAudio(clip: gallery, preload: false) {
            activeAudio = audio
            observeAudio(audio)
        }
        if isCurrentRole {
            reportAudio(activeAudio != nil)
            if !paused, let audio = activeAudio {
                audio.activate(audible: audible)
            }
        }
    }

    func beginPhotoDrag() {
        guard hasSlides else { return }
        if let finishScrub {
            finishScrub.cancel()
            self.finishScrub = nil
            ensurePhotoSlots()
            syncMotion()
        }
        interruptPhotoAnimation()
    }

    private func interruptPhotoAnimation() {
        guard let animator = swipeAnimator else { return }
        let w = bounds.width
        let slot = ((slide % 3) + 3) % 3
        let presentationX = photoViews[slot].layer.presentation()?.frame.minX
        photoAnimationID += 1
        animator.stopAnimation(false)
        animator.finishAnimation(at: .current)
        swipeAnimator = nil
        if let presentationX, w > 0 {
            photoOffset = max(-w, min(w, presentationX))
            layoutStrip()
        }
    }

    func setPhotoOffset(_ offset: CGFloat) {
        guard let gallery, gallery.photos.count > 1 else { return }
        let w = bounds.width
        guard w > 0 else { return }
        var value = offset
        if value < 0 {
            if slide + 1 < gallery.photos.count {
                value = max(value, -w)
            } else {
                value = -min(w * 0.32, -value * 0.32)
            }
        } else if value > 0 {
            if slide > 0 {
                value = min(value, w)
            } else {
                value = min(w * 0.32, value * 0.32)
            }
        }
        photoOffset = value
        layoutStrip()
    }

    func completePhotoSwipe(step: Int, session: URLSession) {
        guard let gallery, gallery.photos.count > 1 else { return }
        interruptPhotoAnimation()
        let w = bounds.width
        guard w > 0 else { return }
        let target = slide + step
        if step == 0 || !gallery.photos.indices.contains(target) {
            animatePhotoOffsetToZero()
            return
        }
        photoOffset += CGFloat(step) * w
        selectPhoto(target, scrubbing: false)
        animatePhotoOffsetToZero()
    }

    @objc private func scrubPhoto(_ control: UIPageControl) {
        guard isCurrentRole, let gallery, gallery.photos.indices.contains(control.currentPage),
              control.currentPage != slide else { return }
        onPhotoScrub?()
        interruptPhotoAnimation()
        photoOffset = 0
        selectPhoto(control.currentPage, scrubbing: true)
    }

    private func selectPhoto(_ target: Int, scrubbing: Bool) {
        guard let gallery, gallery.photos.indices.contains(target) else { return }
        let restartAudio = failed && !paused
        finishScrub?.cancel()
        finishScrub = nil
        slide = target
        if dots.currentPage != slide { dots.currentPage = slide }
        failed = false
        state.text = nil
        badge.isHidden = !paused
        if scrubbing {
            // Let already requested pages finish so a scrub back never restarts them.
            // Don't create an AVPlayer or decode two extra images for each
            // intermediate dot when moving quickly through a large album.
            let settle = DispatchWorkItem { [weak self] in
                guard let self, self.slide == target else { return }
                self.finishScrub = nil
                self.ensurePhotoSlots()
                self.log?("Карусель · в памяти \(self.album.count) из \(self.gallery?.photos.count ?? 0) · запросов \(self.requests.count)")
                self.syncMotion()
            }
            finishScrub = settle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: settle)
        }
        ensurePhotoSlots(onlyCurrent: scrubbing)
        layoutStrip()
        syncMotion()
        if restartAudio { resumePhotoAudio() }
    }

    private func animatePhotoOffsetToZero() {
        photoAnimationID += 1
        let id = photoAnimationID
        guard abs(photoOffset) > 0.5, !UIAccessibility.isReduceMotionEnabled, window != nil else {
            photoOffset = 0
            layoutStrip()
            return
        }
        let animator = UIViewPropertyAnimator(duration: 0.26, curve: .easeOut) { [weak self] in
            guard let self else { return }
            self.photoOffset = 0
            self.layoutStrip()
        }
        swipeAnimator = animator
        animator.addCompletion { [weak self] _ in
            guard let self, self.photoAnimationID == id else { return }
            self.swipeAnimator = nil
        }
        animator.startAnimation()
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
        reportAudio(false)
    }

    private func resumePhotoAudio() {
        guard let gallery, gallery.audio != nil else { return }
        if activeAudio == nil, let audio = ClipAudio(clip: gallery, preload: false) {
            activeAudio = audio
            observeAudio(audio)
        }
        guard activeAudio != nil else { return }
        if isCurrentRole {
            reportAudio(!paused)
            if !paused {
                activeAudio?.activate(audible: audible)
            }
        }
    }

    private func fail() {
        guard !failed else { return }
        if isCurrentRole {
            let code = (active?.av.currentItem?.error as NSError?)?.code ?? (active?.av.error as NSError?)?.code ?? 0
            log?("Плеер · сбой · код \(code) · кадр \(hasFrame) · фото в памяти \(album.count)")
        }
        failed = true
        movingSlide?.av.pause()
        reportAudio(false)
        active?.av.pause()
        activeAudio?.deactivate()
        timeout?.cancel()
        if let slot = active {
            state.text = nil
            if isCurrentRole { recover(slot) }
        } else {
            recoveryFailed()
        }
    }

    func waitingForRecovery() {
        guard failed else { return }
        state.text = nil
        badge.isHidden = true
        loader.startAnimating()
    }

    private func recover(_ slot: ClipPlayback) {
        waitingForRecovery()
        DispatchQueue.main.async { [weak self, weak slot] in
            guard let self, let slot, self.active === slot, self.failed, self.isCurrentRole else { return }
            let scheduled = self.streamFailed?(slot.clip.media) == true
            // Selecting a fallback may already have replaced this slot.
            if !scheduled && self.active === slot { self.recoveryFailed() }
        }
    }

    func recoveryFailed() {
        guard failed else { return }
        loader.stopAnimating()
        state.text = russian ? "Публикация недоступна\nНажмите для повтора" : "Post unavailable\nTap to retry"
    }

    func boost(_ enabled: Bool) -> Bool {
        guard let active, !paused, !failed, isCurrentRole else { return false }
        active.av.rate = enabled ? 2 : 1
        return true
    }

    func toggle() {
        if failed { if needsRetry { playbackFailed?() }; return }
        guard active != nil || activeAudio != nil || movingSlide != nil else { return }
        paused.toggle()
        syncMotion()
        reportAudio(needsAudio)
        badge.isHidden = !paused
        if paused {
            timeout?.cancel()
            active?.av.pause()
            activeAudio?.deactivate()
            if active != nil { loader.stopAnimating() }
        } else {
            if let active { startVideo(active) }
            activeAudio?.activate(audible: audible)
        }
    }
}
