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
        fileprivate let outgoing: Bool
        fileprivate let allowLookup: Bool
        fileprivate let receive: (UIImage) -> Void
        fileprivate weak var owner: PawlyGramChatCovers?
        fileprivate var delivered = false
        public var visible: Bool {
            didSet {
                if visible && !oldValue && !delivered { owner?.pump() }
            }
        }

        fileprivate init(key: String, resource: EngineMediaResource?, outgoing: Bool, allowLookup: Bool,
                         visible: Bool, receive: @escaping (UIImage) -> Void) {
            self.key = key
            self.resource = resource
            self.outgoing = outgoing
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

    public override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(clear(_:)), name: PawlyGramClipCovers.cleared, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(available(_:)), name: PawlyGramClipCovers.changed, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func clear(_ event: Notification) {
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
        let outgoing = message.author?.id == context.account.peerId || message.id.peerId == context.account.peerId
        let card = Card(key: key, resource: resource, outgoing: outgoing,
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
        // Free up Telegram downloads from old, already recycled cells after
        // a long jump. Never discard an image while it is being compressed.
        if active.count >= 4 && cards.contains(where: { $0.visible && active[$0.key] == nil && thumbnails[$0.key] == nil }) {
            let live = Set(cards.map { $0.key })
            for key in Array(active.keys) where !live.contains(key) && active[key]?.canPreempt == true {
                active[key]?.advance()
                active[key] = nil
            }
        }
        var visible: [String] = []
        var nearby: [String] = []
        var sources: [String: Card] = [:]
        for card in cards {
            let key = card.key
            guard active[key] == nil else { continue }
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
            } else if card.resource != nil {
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
            } else if let resource = card.resource {
                read(resource, job: job, context: context, attached: true)
            } else {
                telegramPreview(job, context: context)
            }
        }
    }

    private func visibleSource(_ job: Job, outgoingOnly: Bool = false) -> Bool {
        return observers.contains { observer in
            guard let card = observer.card, card.key == job.key, card.visible, card.allowLookup else { return false }
            return !outgoingOnly || card.outgoing
        }
    }

    // Only fall back to the existing public metadata loader for our own
    // messages. Incoming URLs never go straight to a sender-controlled server.
    private func localFallback(_ job: Job, context: AccountContext) {
        job.advance()
        guard visibleSource(job, outgoingOnly: true), let request = PawlyGramClipCovers.request else {
            finish(job, nil)
            return
        }
        job.canPreempt = false
        let step = job.step
        let timer = DispatchWorkItem { [weak self, weak job] in
            guard let self, let job, job.step == step else { return }
            self.finish(job, nil)
        }
        job.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timer)
        request(context.account.peerId.toInt64(), job.key) { [weak self, weak job] image in
            guard let self, let job, job.step == step, self.active[job.key] === job else { return }
            if let image { self.store(image, job: job) }
            else { self.finish(job, nil) }
        }
    }

    // Missing or expired Telegram preview. Ask Telegram for the public post URL
    // only, without the message body, tracking parameters or the chat identity.
    private func telegramPreview(_ job: Job, context: AccountContext) {
        job.advance()
        guard visibleSource(job) else { finish(job, nil); return }
        let step = job.step
        let timer = DispatchWorkItem { [weak self, weak job] in
            guard let self, let job, job.step == step else { return }
            self.localFallback(job, context: context)
        }
        job.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: timer)
        job.fetch.set((webpagePreview(account: context.account, urls: [job.key])
        |> deliverOnMainQueue).start(next: { [weak self, weak job] value in
            guard let self, let job, job.step == step, case let .result(result) = value else { return }
            guard let page = result?.webpage else { self.localFallback(job, context: context); return }
            if case .Pending = page.content { return }
            guard let resource = Self.resource(page) else { self.localFallback(job, context: context); return }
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
            else { self.localFallback(job, context: context) }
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
