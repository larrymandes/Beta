import AccountContext
import Display
import Foundation
import SwiftSignalKit
import TelegramCore
import UIKit

/// Owned by ChatControllerInteraction, never by a global URL cache. Only the
/// live message views retain decoded bitmaps. Keep a compact JPEG for every
/// successful load until the chat goes away, including Telegram's own photos.
public final class PawlyGramChatCovers: NSObject {
    public final class Card {
        fileprivate let key: String
        fileprivate let resource: EngineMediaResource?
        fileprivate let allowLookup: Bool
        fileprivate let receive: (UIImage) -> Void
        fileprivate weak var owner: PawlyGramChatCovers?
        fileprivate var delivered = false
        public var visible: Bool {
            didSet {
                if visible && !oldValue && !delivered { owner?.pump() }
            }
        }

        fileprivate init(key: String, resource: EngineMediaResource?, allowLookup: Bool,
                         visible: Bool, receive: @escaping (UIImage) -> Void) {
            self.key = key
            self.resource = resource
            self.allowLookup = allowLookup
            self.visible = visible
            self.receive = receive
        }
    }

    private struct Observer {
        weak var card: Card?
    }

    private final class Job {
        let key: String
        let resourceId: EngineMediaResource.Id?
        let fetch = MetaDisposable()
        let data = MetaDisposable()
        var timer: DispatchWorkItem?
        var step = 0
        var canPreempt = true
        var fallbackTimer: DispatchWorkItem?
        var cancelFallback: (() -> Void)?
        var directStarted = false
        var directEnded = false
        var telegramEnded = false

        func stopFallback() {
            fallbackTimer?.cancel()
            fallbackTimer = nil
            cancelFallback?()
            cancelFallback = nil
        }

        init(_ card: Card) {
            self.key = card.key
            self.resourceId = card.resource?.id
        }

        func advance() {
            step += 1
            timer?.cancel()
            timer = nil
            fetch.set(nil)
            data.set(nil)
        }

        deinit {
            fallbackTimer?.cancel()
            if let cancel = cancelFallback {
                if Thread.isMainThread { cancel() } else { DispatchQueue.main.async { cancel() } }
            }
            timer?.cancel()
            fetch.dispose()
            data.dispose()
        }
    }

    private static let decode = DispatchQueue(label: "PawlyGram.ChatCovers", qos: .userInitiated)
    private var observers: [Observer] = []
    private var active: [String: Job] = [:]
    private var thumbnails: [String: Data] = [:]
    private var failed: [String: (resourceId: EngineMediaResource.Id?, deadline: Date, offscreen: Bool)] = [:]
    private weak var context: AccountContext?
    private var pumping = false
    private var earlierCards: [Card] = []
    private var pendingWindow: DispatchWorkItem?
    private var windowKeys: [String] = []
    private var windowVisible: (() -> Bool)?

    public override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged(_:)), name: PawlyGramClipCovers.preferencesChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clear(_:)), name: PawlyGramClipCovers.cleared, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(available(_:)), name: PawlyGramClipCovers.changed, object: nil)
    }

    deinit {
        pendingWindow?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    /// The history can see links before ListView creates their bubble nodes.
    /// Keep a bounded, debounced window. Never walk further after a cache hit.
    public func prepareEarlier(_ items: [(String, EngineRawMessage)], context: AccountContext, isVisible: @escaping () -> Bool) {
        var unique = Set<String>()
        var next: [Card] = []
        for (link, message) in items where message.id.peerId.namespace != Namespaces.Peer.SecretChat {
            let key = PawlyGramCoverQueue.key(link)
            guard unique.insert(key).inserted else { continue }
            let resource = message.media.compactMap { $0 as? TelegramMediaWebpage }.compactMap { Self.resource($0) }.first
            next.append(Card(key: key, resource: resource, allowLookup: true, visible: false, receive: { _ in }))
            if next.count == 2 { break }
        }
        let keys = next.map { $0.key }
        guard keys != windowKeys else { return }
        self.context = context
        windowKeys = keys
        windowVisible = keys.isEmpty ? nil : isVisible
        pendingWindow?.cancel()
        pendingWindow = nil
        earlierCards.removeAll()
        if keys.isEmpty { pump(); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.windowKeys == keys else { return }
            self.pendingWindow = nil
            guard isVisible(), UIApplication.shared.applicationState == .active,
                  !ProcessInfo.processInfo.isLowPowerModeEnabled else {
                self.windowKeys.removeAll()
                self.pump()
                return
            }
            self.earlierCards = next
            self.pump()
        }
        pendingWindow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    @objc private func preferencesChanged(_ event: Notification) {
        guard let context, let account = event.object as? Int64,
              account == context.account.peerId.toInt64() else { return }
        failed.removeAll()
        for job in Array(active.values) {
            job.stopFallback()
            job.directStarted = false
            job.directEnded = false
            if !job.canPreempt { continue }
            if job.telegramEnded { startFallback(job, context: context) }
            else { scheduleFallback(job, context: context) }
        }
        pump()
    }

    @objc private func clear(_ event: Notification) {
        pendingWindow?.cancel()
        pendingWindow = nil
        earlierCards.removeAll()
        windowKeys.removeAll()
        windowVisible = nil
        active.removeAll()
        thumbnails.removeAll()
        failed.removeAll()
    }

    @objc private func available(_ event: Notification) {
        guard let link = event.object as? String else { return }
        let key = PawlyGramCoverQueue.key(link)
        // A clip opened in the player may now have an image that was missing
        // on Telegram. Do not retain images for unrelated links in this chat.
        guard observers.contains(where: { $0.card?.key == key && $0.card?.delivered == false }),
              let image = PawlyGramClipCovers.image(for: link) else { return }
        failed[key] = nil
        if let job = active[key] {
            store(image, job: job)
        } else {
            pump()
        }
    }

    private static func resource(_ page: TelegramMediaWebpage) -> EngineMediaResource? {
        guard case let .Loaded(content) = page.content else { return nil }
        let photos = content.image?.representations ?? []
        let choices = photos.isEmpty ? (content.file?.previewRepresentations ?? []) : photos
        guard let rep = choices.min(by: { abs(Int($0.dimensions.width) - 400) < abs(Int($1.dimensions.width) - 400) }) else { return nil }
        return EngineMediaResource(rep.resource)
    }

    /// Hold the returned object for the lifetime of the card. Neither a message
    /// nor a message node is held by a download after it leaves the screen.
    public func observe(_ link: String, context: AccountContext, message: EngineRawMessage, visible: Bool,
                        allowLookup: Bool, receive: @escaping (UIImage) -> Void) -> Card {
        self.context = context
        let key = PawlyGramCoverQueue.key(link)
        let resource = message.media.compactMap { $0 as? TelegramMediaWebpage }.compactMap { Self.resource($0) }.first
        let card = Card(key: key, resource: resource,
                        allowLookup: allowLookup && message.id.peerId.namespace != Namespaces.Peer.SecretChat,
                        visible: visible, receive: receive)
        card.owner = self
        observers.append(Observer(card: card))
        if let resource, let failure = failed[key], failure.resourceId != resource.id {
            failed[key] = nil
        }
        pump()
        return card
    }

    private func pump() {
        guard !pumping, let context else { return }
        pumping = true
        defer { pumping = false }
        observers.removeAll { $0.card == nil || $0.card?.delivered == true }
        let cards = observers.compactMap { $0.card }
        let visibleKeys = Set(cards.filter { $0.visible }.map { $0.key })
        let nearbyKeys = Set(earlierCards.map { $0.key })
        let congested = active.count >= 4 && visibleKeys.contains { active[$0] == nil && thumbnails[$0] == nil }
        for key in Array(active.keys) where !visibleKeys.contains(key) && (congested || !nearbyKeys.contains(key)) {
            guard let job = active[key], job.canPreempt else { continue }
            active[key] = nil
            job.stopFallback()
            job.advance()
        }
        var visible: [String] = []
        var nearby: [String] = []
        var sources: [String: Card] = [:]
        for card in cards + earlierCards {
            let key = card.key
            let isEarlier = earlierCards.contains { $0 === card }
            if isEarlier && thumbnails[key] != nil { continue }
            if let current = active[key] {
                if (card.visible || isEarlier) && card.allowLookup && current.canPreempt {
                    scheduleFallback(current, context: context)
                }
                continue
            }
            if let bytes = thumbnails[key], let image = UIImage(data: bytes) {
                card.delivered = true
                card.receive(image)
                continue
            }
            if let failure = failed[key] {
                if failure.offscreen && card.visible && card.allowLookup {
                    failed[key] = nil
                } else if failure.deadline > Date() {
                    continue
                }
            }
            if card.visible && (card.resource != nil || card.allowLookup) {
                visible.append(key)
            } else if isEarlier {
                nearby.append(key)
            } else {
                continue
            }
            if let source = sources[key], source.visible && (!card.visible || source.resource != nil) { continue }
            sources[key] = card
        }
        let keys = PawlyGramCoverQueue.next(visible: visible, nearby: nearby, active: Set(active.keys))
        for key in keys {
            guard let card = sources[key] else { continue }
            let job = Job(card)
            active[key] = job
            if let image = PawlyGramClipCovers.image(for: key) {
                store(image, job: job)
            } else {
                scheduleFallback(job, context: context)
                if let resource = card.resource {
                    read(resource, job: job, context: context, attached: true)
                } else {
                    telegramPreview(job, context: context)
                }
            }
        }
    }

    private func earlierSource(_ job: Job) -> Bool {
        return windowVisible?() == true && !ProcessInfo.processInfo.isLowPowerModeEnabled && UIApplication.shared.applicationState == .active &&
            earlierCards.contains(where: { $0.key == job.key && $0.allowLookup })
    }

    private func visibleSource(_ job: Job) -> Bool {
        return observers.contains { observer in
            guard let card = observer.card else { return false }
            return card.key == job.key && card.visible && card.allowLookup && !card.delivered
        }
    }

    // Give Telegram the first chance. If it is slow, keep the request alive
    // and accept whichever image arrives first. Only the explicit preview window may start early.
    private func scheduleFallback(_ job: Job, context: AccountContext) {
        guard !job.directStarted, job.fallbackTimer == nil, visibleSource(job) || earlierSource(job),
              PawlyGramClipCovers.requests[context.account.peerId.toInt64()] != nil else { return }
        let delay = DispatchWorkItem { [weak self, weak job] in
            guard let self, let job else { return }
            job.fallbackTimer = nil
            self.startFallback(job, context: context)
        }
        job.fallbackTimer = delay
        DispatchQueue.main.asyncAfter(deadline: .now() + (job.resourceId == nil ? 0.25 : 0.65), execute: delay)
    }

    private func startFallback(_ job: Job, context: AccountContext) {
        guard active[job.key] === job, job.canPreempt, !job.directStarted else { return }
        job.fallbackTimer?.cancel()
        job.fallbackTimer = nil
        let request = PawlyGramClipCovers.requests[context.account.peerId.toInt64()]
        let eligible = observers.contains { observer in
            guard let card = observer.card, card.key == job.key, !card.delivered else { return false }
            return PawlyGramCoverQueue.canLoadFromTikTok(visible: card.visible, allowed: card.allowLookup, hasLoader: request != nil)
        }
        guard eligible || earlierSource(job), let request else {
            if job.telegramEnded { finish(job, nil) }
            return
        }
        job.directStarted = true
        job.cancelFallback = request(job.key) { [weak self, weak job] image in
            guard let self, let job, self.active[job.key] === job, job.canPreempt else { return }
            job.directEnded = true
            if let image { self.store(image, job: job) }
            else if job.telegramEnded { self.finish(job, nil) }
        }
    }

    private func telegramFailed(_ job: Job, context: AccountContext) {
        job.advance()
        job.telegramEnded = true
        if !job.directStarted { startFallback(job, context: context) }
        // A disabled loader or an in-memory hit can finish synchronously.
        guard active[job.key] === job, job.canPreempt else { return }
        if job.directEnded {
            finish(job, nil)
        } else {
            let timer = DispatchWorkItem { [weak self, weak job] in
                guard let self, let job, job.canPreempt else { return }
                self.finish(job, nil)
            }
            job.timer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 16, execute: timer)
        }
    }

    // Missing or expired Telegram preview. Ask Telegram for the public post URL
    // only, without the message body, tracking parameters or the chat identity.
    private func telegramPreview(_ job: Job, context: AccountContext) {
        job.advance()
        guard visibleSource(job) || earlierSource(job) else { telegramFailed(job, context: context); return }
        let step = job.step
        let timer = DispatchWorkItem { [weak self, weak job] in
            guard let self, let job, job.step == step else { return }
            self.telegramFailed(job, context: context)
        }
        job.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: timer)
        job.fetch.set((webpagePreview(account: context.account, urls: [job.key])
        |> deliverOnMainQueue).start(next: { [weak self, weak job] value in
            guard let self, let job, job.step == step, case let .result(result) = value else { return }
            guard let page = result?.webpage else { self.telegramFailed(job, context: context); return }
            if case .Pending = page.content { return }
            guard let resource = Self.resource(page) else { self.telegramFailed(job, context: context); return }
            self.read(resource, job: job, context: context, attached: false)
        }))
    }

    private func read(_ resource: EngineMediaResource, job: Job, context: AccountContext, attached: Bool) {
        job.advance()
        let step = job.step
        let resources = context.engine.resources
        let unavailable = { [weak self, weak job] in
            guard let self, let job, job.step == step else { return }
            if attached { self.telegramPreview(job, context: context) }
            else { self.telegramFailed(job, context: context) }
        }
        let timer = DispatchWorkItem(block: unavailable)
        job.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timer)
        job.data.set((resources.data(resource: resource)
        |> filter { $0.isComplete }
        |> take(1)
        |> deliverOn(Queue.concurrentDefaultQueue())
        |> map { value -> UIImage? in
            guard value.availableSize <= 5_000_000, let bytes = value.read() else { return nil }
            return Self.thumbnail(bytes)
        }
        |> deliverOnMainQueue).start(next: { [weak self, weak job] image in
            guard let self, let job, job.step == step else { return }
            if let image { self.store(image, job: job) } else { unavailable() }
        }))
        job.fetch.set((resources.fetchedResource(resource: resource)
        |> deliverOnMainQueue).start(error: { _ in unavailable() }))
    }

    private static func thumbnail(_ data: Data) -> UIImage? {
        guard data.count <= 5_000_000, let image = UIImage(data: data) else { return nil }
        return image.preparingThumbnail(of: CGSize(width: 360, height: 480))
    }

    private func store(_ image: UIImage, job: Job) {
        job.advance()
        job.canPreempt = false
        job.stopFallback()
        // Paint first. Only JPEG compression runs behind the serial queue.
        deliver(image, key: job.key)
        Self.decode.async { [weak self, weak job] in
            let bytes = image.jpegData(compressionQuality: 0.8)
            DispatchQueue.main.async {
                guard let self, let job, self.active[job.key] === job else { return }
                self.thumbnails[job.key] = bytes
                self.finish(job, image)
            }
        }
    }

    private func deliver(_ image: UIImage, key: String) {
        for observer in observers {
            if let card = observer.card, card.key == key, !card.delivered {
                card.delivered = true
                card.receive(image)
            }
        }
    }

    private func finish(_ job: Job, _ image: UIImage?) {
        guard active[job.key] === job else { return }
        job.advance()
        active[job.key] = nil
        job.stopFallback()
        if let image {
            failed[job.key] = nil
            deliver(image, key: job.key)
        } else {
            let offscreen = !visibleSource(job)
            let retry = !offscreen && failed[job.key] == nil
            failed[job.key] = (job.resourceId, Date().addingTimeInterval(retry ? 2 : 30), offscreen)
            if retry {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.1) { [weak self] in self?.pump() }
            }
        }
        DispatchQueue.main.async { [weak self] in self?.pump() }
    }
}
