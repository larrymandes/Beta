import Foundation
import UIKit
import AccountContext
import SettingsUI
import TelegramCore
import SwiftSignalKit

// Caller resolves the trusted channel first, uses the main queue, and retains this object.
// This is a read path. A Postbox value alone is not proof of a server-side write.
final class PGTelegramWindow {
    struct Bound {
        let row: PGSnapshot.Row
        let message: EngineMessage
        let link: URL
    }

    enum Result {
        case ready([Bound], missing: [UInt64])
        case unavailable
    }

    private let pending = MetaDisposable()
    private var generation = 0

    deinit {
        pending.dispose()
    }

    func cancel() {
        generation &+= 1
        pending.set(nil)
    }

    func read(
        context: AccountContext,
        snapshot: PGSnapshot,
        log: PGJournal,
        peerId: EnginePeer.Id,
        ids: [UInt64],
        completion: @escaping (Result) -> Void
    ) {
        cancel()
        guard peerId.namespace == Namespaces.Peer.CloudChannel,
              peerId.id._internalGetInt64Value() == snapshot.source,
              (1...20).contains(ids.count), Set(ids).count == ids.count else {
            completion(.unavailable)
            return
        }
        let rows: [PGSnapshot.Row] = ids.compactMap { id in
            guard let index = snapshot.byTikTokId[id] else { return nil }
            return snapshot.rows[index]
        }
        guard rows.count == ids.count else {
            completion(.unavailable)
            return
        }
        let request = rows.map {
            EngineMessage.Id(peerId: peerId, namespace: Namespaces.Message.Cloud, id: $0.mid)
        }
        let token = generation
        let subscription = MetaDisposable()
        pending.set(subscription)
        let finish: (Result) -> Void = { [weak self] value in
            guard let self, self.generation == token else { return }
            self.cancel()
            completion(value)
        }
        subscription.set(PGPublicMessages.read(request, context: context, log: log) { result in
            guard let messages = result else { finish(.unavailable); return }
            var byId = [EngineMessage.Id: EngineMessage]()
            var repeated = Set<EngineMessage.Id>()
            for message in messages {
                if byId.updateValue(message, forKey: message.id) != nil {
                    repeated.insert(message.id)
                }
            }
            var ready = [Bound]()
            var missing = [UInt64]()
            for (row, key) in zip(rows, request) {
                guard !repeated.contains(key), let message = byId[key],
                      let link = PawlyGramClip.firstPost(in: message.text),
                      PawlyGramClip.isPostPath(link.path),
                      message.text.trimmingCharacters(in: .whitespacesAndNewlines) == link.absoluteString,
                      link.lastPathComponent == String(row.tiktokId) else {
                    missing.append(row.tiktokId)
                    continue
                }
                ready.append(Bound(row: row, message: message, link: link))
            }
            finish(.ready(ready, missing: missing))
        })
    }
}


// No TikTok request or discussion lookup is needed to read the kill switch.
final class PGIndexMonitor {
    struct Reference {
        let header: PGControl
        let message: EngineMessage.Id
        let parsed: PGDirectory?
        let recent: [EngineMessage]
        let filename: String
        let size: Int64
    }
    private let context: AccountContext
    let log = PGJournal()
    private let key: String
    private let request = MetaDisposable()
    private var timeout: DispatchWorkItem?
    private var generation = 0
    private var checkedAt = Date.distantPast
    private var verifiedAt = Date.distantPast
    private var retrying = false
    private let cache: URL?
    private(set) var resolved = false
    private(set) var legacy = false
    private(set) var directory: Reference?
    private(set) var lastHeader: PGControl?
    var changed: (() -> Void)?

    init(_ context: AccountContext) {
        self.context = context
        key = "PawlyGram.Control." + String(describing: context.account.id)
        cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent(key + ".json")
        if let text = UserDefaults.standard.string(forKey: key) {
            lastHeader = PGControl.parse(text)
        }
    }

    var checking: Bool { timeout != nil }
    var needsUpdate: Bool { lastHeader?.requiresUpdate == true }
    var allowed: Bool { resolved && !needsUpdate && (legacy || directory?.header.enabled == true) }
    var reason: String? {
        guard let lastHeader, !lastHeader.enabled else { return nil }
        return lastHeader.reason
    }

    deinit { timeout?.cancel(); request.dispose() }

    func check(force: Bool = false) {
        guard timeout == nil, force || Date().timeIntervalSince(checkedAt) >= (retrying ? 6 : (allowed ? 45 : 15)) else { return }
        generation &+= 1
        let token = generation
        log.add("Проверка канала индексов")
        let timer = DispatchWorkItem { [weak self] in
            self?.log.add("Манифест · тайм-аут")
            self?.finish(token, nil, transient: true)
        }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 22, execute: timer)
        let resolver = MetaDisposable()
        request.set(resolver)
        resolver.set((context.engine.peers.resolvePeerByName(name: "pawlygramindexes", referrer: nil)
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self, self.generation == token, case let .result(peer) = value else { return }
            guard let id = peer?.id, id.namespace == Namespaces.Peer.CloudChannel,
                  id.id._internalGetInt64Value() == PGChannels.index else {
                self.log.add("Не удалось подтвердить канал индексов")
                self.finish(token, nil, transient: peer == nil)
                return
            }
            if case let .channel(channel)? = peer {
                self.log.add("Канал индексов · \(channel.participationStatus)")
            }
            self.search(id, token: token, targeted: false)
        }))
    }

    private func search(_ peer: EnginePeer.Id, token: Int, targeted: Bool) {
        let location = SearchMessagesLocation.peer(peerId: peer, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
        let search = MetaDisposable()
        request.set(search)
        search.set((context.engine.messages.searchMessages(location: location, query: targeted ? "PawlyGramManifest" : "", state: nil, limit: 12)
        |> take(1) |> deliverOnMainQueue).start(next: { [weak self] result in
            guard let self, token == self.generation else { return }
            let messages = result.0.messages.filter { $0.id.peerId == peer }.sorted { $0.id.id > $1.id.id }
            self.log.add("Индексы · сообщений \(messages.count) · поиск \(targeted)")
            for raw in messages {
                let message = EngineMessage(raw)
                let file = message.media.compactMap { $0 as? TelegramMediaFile }.first
                let name = file?.fileName ?? ""
                let modern = name.hasPrefix("PawlyGramManifest-") && name.hasSuffix(".json")
                guard modern || message.text.hasPrefix("PawlyGramManifest") else { continue }
                let old = modern ? nil : PGControl.parse(message.text)
                guard let file, let size = file.size, (1...4194304).contains(size),
                      modern || (old?.schema == 3 && name == "pg-manifest-\(old?.revision ?? 0).json") else {
                    self.log.add("Манифест · неверное имя или размер")
                    self.finish(token, nil)
                    return
                }
                let recent = messages.map { EngineMessage($0) }
                if let current = self.directory, current.message == message.id,
                   current.filename == name, current.size == size,
                   current.header.matches(old, filename: name) {
                    self.log.add("Манифест · #\(message.id.id) без изменений, проверенная копия")
                    self.finish(token, Reference(header: current.header, message: message.id, parsed: current.parsed, recent: recent, filename: name, size: size))
                    return
                }
                if let old, (!old.enabled || old.requiresUpdate), old.revision >= (self.lastHeader?.revision ?? 0) {
                    self.finish(token, Reference(header: old, message: message.id, parsed: nil, recent: recent, filename: name, size: size))
                    return
                }
                let task = MetaDisposable()
                self.request.set(task)
                task.set(PGDocument.fetch(message, file: file, context: self.context, log: self.log, cache: self.cache, digest: old?.sha256) { [weak self] bytes in
                    guard let self, self.generation == token else { return }
                    guard let bytes else { self.finish(token, nil, transient: true); return }
                    let minimum = self.lastHeader?.revision ?? 0
                    DispatchQueue.global(qos: .userInitiated).async {
                        let header = old ?? PGControl.document(bytes, filename: name)
                        let parsed = header.flatMap { PGDirectory.read(bytes, control: $0, message: message.id.id) }
                        if let header, header.revision >= minimum, let subjects = parsed?.subjects {
                            PGTopics.install(subjects, revision: header.revision)
                        }
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == token else { return }
                            guard let header, header.revision >= (self.lastHeader?.revision ?? 0),
                                  !header.enabled || parsed != nil else {
                                self.log.add("Манифест · ошибка версии, хеша или структуры")
                                self.finish(token, nil)
                                return
                            }
                            self.finish(token, Reference(header: header, message: message.id, parsed: parsed, recent: recent, filename: name, size: size))
                        }
                    }
                })
                return
            }
            if !targeted {
                if self.lastHeader == nil && messages.first?.text.hasPrefix("PawlyGram · PGC2") == true {
                    self.finish(token, nil, legacy: true)
                } else {
                    self.search(peer, token: token, targeted: true)
                }
            } else { self.finish(token, nil, transient: messages.isEmpty) }
        }))
    }

    private func finish(_ token: Int, _ reference: Reference?, legacy: Bool = false, transient: Bool = false) {
        guard generation == token else { return }
        generation &+= 1
        request.set(nil)
        timeout?.cancel()
        timeout = nil
        checkedAt = Date()
        retrying = transient
        // Network errors must not evict a playing window. Never extend the grace
        // period on failure or carry it over to a new process or a policy denial.
        if transient, let directory, directory.parsed != nil,
           directory.header.toleratesInterruption(age: checkedAt.timeIntervalSince(verifiedAt)) {
            log.add("Сеть · временно используем проверенный каталог, повтор через 6 с")
            changed?()
            return
        }
        if reference != nil { verifiedAt = checkedAt }
        self.legacy = legacy
        directory = reference
        if let reference {
            if let parsed = reference.parsed {
                PawlyGramSupportBadge.install(parsed.sponsors ?? [], revision: parsed.revision)
            }
            let previous = lastHeader
            lastHeader = reference.header
            if previous != reference.header, let data = try? JSONEncoder().encode(reference.header) {
                UserDefaults.standard.set(PGControl.marker + String(decoding: data, as: UTF8.self), forKey: key)
            }
            let format = reference.header.schema == 3 && reference.parsed?.subjects != nil ? "v4 (заголовок v3)" : "v\(reference.header.schema)"
            log.add("Манифест \(format) · \(reference.header.revision) · частей \(reference.parsed?.parts.count ?? 0) · доступ \(reference.header.enabled) · обновление \(needsUpdate)")
        } else { log.add(legacy ? "Каталог PGC2" : "Манифест недоступен") }
        resolved = true
        changed?()
    }
}

// All mutable UI/session state is owned by the main queue. Catalog parsing, disk I/O
// and recommendation work are serial per account, outside the UI thread.
final class PGRecommendations: PGInterestModel, PGStatisticsModel {
    var publishedVersion: PGControl? { monitor.lastHeader }
    private let context: AccountContext
    let monitor: PGIndexMonitor
    private var pendingParts = [PGDirectory.Part]()
    private var activeDirectory: PGIndexMonitor.Reference?
    private var served = [UInt64: PGSnapshot.Row]()
    private var servedWeights = [UInt64: PGRanker.Table]()
    private(set) var catalogFailed = false
    private let worker = DispatchQueue(label: "PawlyGram.Index", qos: .userInitiated)
    private let folder: URL
    private let subscription = MetaDisposable()
    private let fetch = MetaDisposable()
    private let window = PGTelegramWindow()
    private var timeout: DispatchWorkItem?
    private var generation = 0
    private var ranker: PGRanker?
    private var checked = false
    private(set) var preparingSharedCatalog = false
    private var previous: [UInt64] = []
    private var reserved = Set<UInt64>()
    private var misses = 0
    private var reasons = [UInt64: PGRanker.Pick]()

    func hidden(_ id: UInt64) -> Bool {
        if let row = served[id] {
            if history.hiddenAuthors.contains(row.author) || history.events[id]?.mark == -1 { return true }
            if let weights = servedWeights[id] { return !history.hiddenTags.isDisjoint(with: weights.keys) }
        }
        if let ranker { return ranker.hidden(id, history: history) }
        return history.events[id]?.mark == -1
    }

    func row(_ id: UInt64) -> PGSnapshot.Row? {
        if let row = served[id] { return row }
        guard let catalog = ranker?.snapshot, let i = catalog.byTikTokId[id] else { return nil }
        return catalog.rows[i]
    }

    func why(_ id: UInt64, russian: Bool) -> String {
        guard let pick = reasons[id], let row = row(id) else {
            return russian ? "Клип из канала без персонального подбора." : "This clip came directly from the channel."
        }
        let names = PGTopics.shared?.names ?? [:]
        let topics = row.tags.compactMap { names[$0] }.prefix(3).joined(separator: ", ")
        let ru = russian
        var lines: [String] = []
        let topic = pick.topic.flatMap { names[$0] }
        switch pick.reason {
        case 1: lines.append(ru ? "Вы недавно смотрели похожие клипы." : "This matches your recent interests.")
        case 2: lines.append(ru ? "Эта тема близка к тем, которые вам нравятся." : "This is related to topics you like.")
        case 3: lines.append(ru ? "Свежий клип за последние 30 дней." : "A recent clip from the last 30 days.")
        case 4: lines.append(ru ? "Иногда мы предлагаем что-то новое, чтобы лента была разнообразнее." : "An occasional new topic adds variety to your feed.")
        default:
            if let topic, pick.weight > 0.01 {
                lines.append(ru ? "Вам интересна тема «\(topic)»." : "This matches your interest in \(topic).")
            } else {
                lines.append(ru ? "Мы учитываем свежесть и популярность клипов." : "We consider how new and popular clips are.")
            }
        }
        if pick.authorWeight > 0 { lines.append(ru ? "Вам уже нравились клипы этого автора." : "You’ve enjoyed this creator before.") }
        if !topics.isEmpty { lines.append((ru ? "Темы — " : "Topics · ") + topics) }
        lines.append(ru ? "Чтобы изменить подборку, нажмите «Интересно» или «Неинтересно» в меню клипа." : "Choose Interested or Not interested in the clip menu to tune your feed.")
        return lines.joined(separator: "\n\n")
    }

    func toggle(author: UInt64, handle: String) {
        if history.hiddenAuthors.remove(author) == nil {
            history.hiddenAuthors.insert(author)
            history.authorNames[author] = handle
        } else { history.authorNames[author] = nil }
        reloadNeeded = true
        persist()
    }

    func toggle(topic: UInt16) {
        if history.hiddenTags.remove(topic) == nil { history.hiddenTags.insert(topic) }
        reloadNeeded = true
        persist()
    }
    private(set) var exhausted = false
    private(set) var fallback = false
    private(set) var order: [Int32] = []
    var language: UInt8 = 1
    var reloadNeeded = false
    private(set) var history = PGHistory()
    private var loaded = false
    private var waiting: [() -> Void] = []
    private var saveJob: DispatchWorkItem?

    init(context: AccountContext) {
        self.context = context
        monitor = PGIndexMonitor(context)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.folder = base.appendingPathComponent("PawlyGramRank-" + String(describing: context.account.id), isDirectory: true)
        let folder = self.folder
        let marks = UserDefaults.standard.stringArray(forKey: "PawlyGram.Clips.interest." + String(describing: context.account.id)) ?? []
        worker.async { [weak self] in
            var directory = folder
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var properties = URLResourceValues()
            properties.isExcludedFromBackup = true
            try? directory.setResourceValues(properties)
            let data = try? Data(contentsOf: directory.appendingPathComponent("state.json"))
            var state = data.flatMap { try? JSONDecoder().decode(PGHistory.self, from: $0) } ?? PGHistory()
            if data == nil {
                for mark in marks.reversed() {
                    if let id = UInt64(mark.dropFirst()), mark.first == "-" || mark.first == "+" {
                        // Undated legacy marks have no recent-interest boost.
                        state.record(id, at: Date().timeIntervalSince1970 - 21 * 86400) { $0.mark = mark.first == "+" ? 1 : -1 }
                    }
                }
            }
            let history = state
            let cached = try? Data(contentsOf: directory.appendingPathComponent("catalog.bin"))
            let ranker = cached.flatMap { try? PGSnapshot.read($0, source: PGChannels.source, newerThan: 0) }.map(PGRanker.init)
            DispatchQueue.main.async {
                guard let self else { return }
                self.history = history
                self.ranker = ranker
                self.loaded = true
                let tasks = self.waiting
                self.waiting.removeAll()
                for task in tasks { task() }
            }
        }
    }

    deinit {
        timeout?.cancel()
        subscription.dispose()
        fetch.dispose()
    }

    func whenReady(_ block: @escaping () -> Void) {
        if loaded { block() } else { waiting.append(block) }
    }

    private func persist() {
        saveJob?.cancel()
        let url = folder.appendingPathComponent("state.json")
        let current = history
        let job = DispatchWorkItem {
            guard let data = try? JSONEncoder().encode(current) else { return }
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        saveJob = job
        worker.async(execute: job)
    }

    func record(_ id: UInt64, _ change: @escaping (inout PGHistory.Event) -> Void) {
        whenReady { [weak self] in
            guard let self else { return }
            let row = self.row(id)
            let weights = self.servedWeights[id] ?? self.ranker?.weights(id)
            self.history.record(id, at: Date().timeIntervalSince1970) { event in
                change(&event)
                if let row {
                    event.author = row.author
                    event.features = weights
                    event.photo = row.photo
                }
            }
            self.persist()
        }
    }

    func resetSeen() {
        monitor.log.add("Рекомендации · сброс просмотров · \(history.events.values.filter { $0.excludedAsSeen }.count)")
        history.resetSeen()
        reloadNeeded = true
        persist()
    }

    func apply(_ value: PGInterests, reset: Bool = false) {
        if reset {
            history.adjustments = nil
            history.events = history.events.filter { $0.value.mark < 0 }
            UserDefaults.standard.removeObject(forKey: "PawlyGram.Clips.interest." + String(describing: context.account.id))
        }
        history.imported = value
        history.importedAt = Date().timeIntervalSince1970
        reloadNeeded = true
        persist()
    }

    func export(_ completion: @escaping (PGInterests) -> Void) {
        let model = ranker, current = history
        worker.async {
            var result = current.imported
            if let model {
                let profile = model.learn(current, now: Date().timeIntervalSince1970)
                for (id, value) in profile.long {
                    result.topics[String(id)] = max(-12, min(value, 12))
                }
            }
            if model == nil {
                for (id, delta) in current.adjustments ?? [:] {
                    let key = String(id)
                    result.topics[key] = max(-12, min(12, (result.topics[key] ?? 0) + delta))
                }
            }
            if let topics = PGTopics.shared {
                result.topics = result.topics.filter { UInt16($0.key).flatMap { topics.names[$0] } != nil }
            }
            let value = result
            DispatchQueue.main.async { completion(value) }
        }
    }

    func adjust(_ tag: UInt16, by delta: Double) {
        guard delta.isFinite else { return }
        var values = history.adjustments ?? [:]
        let value = min(12, max(-12, delta))
        values[tag] = value == 0 ? nil : value
        history.adjustments = values
        reloadNeeded = true
        persist()
    }

    func statistics(_ completion: @escaping (PGStatistics) -> Void) {
        let state = history, model = ranker
        worker.async {
            let stats = PGStatistics(state, ranker: model)
            DispatchQueue.main.async { completion(stats) }
        }
    }

    func reset() {
        cancel()
        preparingSharedCatalog = false
        reasons.removeAll()
        served.removeAll()
        servedWeights.removeAll()
        activeDirectory = nil
        pendingParts.removeAll()
        catalogFailed = false
        previous.removeAll()
        reserved.removeAll()
        order.removeAll()
        fallback = false
        exhausted = false
        checked = false
        misses = 0
    }

    private func cancel() {
        generation &+= 1
        subscription.set(nil)
        fetch.set(nil)
        timeout?.cancel()
        timeout = nil
        window.cancel()
    }

    func retryCatalog() {
        guard catalogFailed else { return }
        checked = false
        exhausted = false
        catalogFailed = false
        misses = 0
    }

    func useLatestForNextPage() {
        guard checked, let header = monitor.directory?.header, header.enabled,
              header.revision != activeDirectory?.header.revision else { return }
        checked = false
        exhausted = false
        fallback = false
        catalogFailed = false
        misses = 0
    }

    // Entering Friends before For You must not depend on pages already played.
    // Reuse the validated catalog without advancing the recommendation cursor.
    func prepareSharedCatalog(_ completion: @escaping () -> Void) {
        guard !checked, monitor.allowed, monitor.directory?.parsed != nil else { return }
        checked = true
        preparingSharedCatalog = true
        let token = generation
        whenReady { [weak self] in
            guard let self, self.generation == token else { return }
            self.loadCatalog { [weak self] in
                self?.preparingSharedCatalog = false
                completion()
            }
        }
    }

    func next(peer: EnginePeer.Id, completion: @escaping ([PGTelegramWindow.Bound]) -> Void) {
        let token = generation
        whenReady { [weak self] in
            guard let self, self.generation == token else { return }
            if self.checked {
                self.select(peer, completion)
            } else {
                self.checked = true
                self.loadCatalog { [weak self] in self?.select(peer, completion) }
            }
        }
    }

    private func loadCatalog(_ done: @escaping () -> Void) {
        if monitor.legacy { loadLegacy(done); return }
        guard let reference = monitor.directory, reference.header.enabled else {
            catalogFailed = true
            exhausted = true
            done()
            return
        }
        activeDirectory = reference
        cancel()
        let token = generation
        let finish: (PGDirectory?) -> Void = { [weak self] directory in
            guard let self, self.generation == token else { return }
            self.cancel()
            guard let directory else {
                self.catalogFailed = true
                self.exhausted = true
                done()
                return
            }
            let day = reference.header.minimumDay(now: Date().timeIntervalSince1970)
            self.pendingParts = directory.parts.filter { Int($0.day) >= day }
            // Start with the newest range. Prefer fresh ranges with known interests next.
            let manual = self.history.adjustments ?? [:]
            let seed = self.history.imported.topics
            var profile = manual
            for (key, weight) in seed {
                if let tag = UInt16(key) { profile[tag, default: 0] += weight }
            }
            for event in self.history.events.values where event.points != 0 {
                for (key, weight) in event.features ?? [:] { profile[key, default: 0] += weight * event.points }
            }
            if self.pendingParts.count > 2 {
                let first = self.pendingParts.removeFirst()
                let scored = self.pendingParts.map { part -> (PGDirectory.Part, Double) in
                    let weight = part.topics.prefix(8).reduce(0.0) { $0 + (profile[$1] ?? 0) }
                    return (part, Double(part.day) + 10 * tanh(weight / 16))
                }
                self.pendingParts = [first] + scored.sorted { $0.1 > $1.1 }.map { $0.0 }
            }
            self.loadPart(done)
        }
        finish(reference.parsed)
    }

    private func loadPart(_ done: @escaping () -> Void) {
        guard let reference = activeDirectory, !pendingParts.isEmpty else {
            exhausted = true
            done()
            return
        }
        let part = pendingParts.removeFirst()
        let cache = order.isEmpty ? folder.appendingPathComponent("catalog.bin") : nil
        cancel()
        let token = generation
        let key = EngineMessage.Id(peerId: reference.message.peerId, namespace: Namespaces.Message.Cloud, id: part.mid)
        let finish: (PGRanker?) -> Void = { [weak self] model in
            guard let self, token == self.generation else { return }
            self.cancel()
            if let model {
                self.ranker = model
                self.rememberFeatures(model)
            } else {
                self.exhausted = true
                self.catalogFailed = true
            }
            done()
        }
        let log = monitor.log
        log.add("Часть \(part.bucket) · #\(part.mid) · \(part.count) клипов")
        if let ranker, part.matches(ranker.snapshot) {
            log.add("Часть · проверенная копия в памяти")
            finish(ranker)
            return
        }
        let work = DispatchWorkItem { log.add("Часть · тайм-аут"); finish(nil) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 24, execute: work)
        let download: (EngineMessage) -> Void = { [weak self] message in
            guard let self, self.generation == token else { return }
            guard message.id == key, let file = message.media.compactMap({ $0 as? TelegramMediaFile }).first,
                  file.fileName == "pg-part-\(part.bucket)-\(part.revision).bin", file.size == Int64(part.size) else {
                log.add("Часть · не совпадает имя или размер")
                finish(nil)
                return
            }
            let task = MetaDisposable()
            self.fetch.set(task)
            task.set(PGDocument.fetch(message, file: file, context: self.context, log: log) { [weak self] bytes in
                guard let self, self.generation == token else { return }
                guard let bytes else { finish(nil); return }
                self.worker.async {
                    guard let snapshot = part.read(bytes) else {
                        DispatchQueue.main.async { log.add("Часть · не прошла проверку хеша или записей"); finish(nil) }
                        return
                    }
                    if let cache { try? bytes.write(to: cache, options: .atomic) }
                    let model = PGRanker(snapshot)
                    DispatchQueue.main.async { log.add("Проверено записей \(snapshot.rows.count)"); finish(model) }
                }
            })
        }
        let resolvePart: () -> Void = { [weak self] in
            guard let self, self.generation == token else { return }
            if let message = reference.recent.first(where: { $0.id == key }) {
                log.add("Часть · из истории публичного канала")
                download(message)
                return
            }
            let resolve = MetaDisposable()
            self.subscription.set(resolve)
            resolve.set(PGPublicMessages.read([key], context: self.context, log: log) { [weak self] messages in
                guard let self, token == self.generation else { return }
                guard let message = messages?.first(where: { $0.id == key }) else {
                    log.add("Часть · сообщение недоступно")
                    finish(nil)
                    return
                }
                download(message)
            })
        }
        guard let cache else { resolvePart(); return }
        worker.async {
            guard let bytes = try? Data(contentsOf: cache), let catalog = part.read(bytes) else {
                DispatchQueue.main.async { resolvePart() }
                return
            }
            let model = PGRanker(catalog)
            DispatchQueue.main.async {
                log.add("Часть · локальная копия, проверено записей \(catalog.rows.count)")
                finish(model)
            }
        }
    }

    private func rememberFeatures(_ model: PGRanker) {
        var changed = false
        for id in Array(history.events.keys) where history.events[id]?.features == nil {
            if let i = model.snapshot.byTikTokId[id] {
                let row = model.snapshot.rows[i]
                history.events[id]?.features = model.weights(id)
                history.events[id]?.author = row.author
                history.events[id]?.photo = row.photo
                changed = true
            }
        }
        if changed { persist() }
    }

    private func loadLegacy(_ done: @escaping () -> Void) {
        cancel()
        let token = generation
        let current = ranker?.snapshot.revision ?? 0
        let finish: (PGRanker?, Data?) -> Void = { [weak self] model, bytes in
            guard let self, self.generation == token else { return }
            self.cancel()
            if let model, let bytes {
                self.ranker = model
                let path = self.folder.appendingPathComponent("catalog.bin")
                self.worker.async { try? bytes.write(to: path, options: .atomic) }
            }
            done()
        }
        let timer = DispatchWorkItem { finish(nil, nil) }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + (current == 0 ? 12 : 4), execute: timer)
        let resolver = MetaDisposable()
        subscription.set(resolver)
        resolver.set((context.engine.peers.resolvePeerByName(name: "pawlygramindexes", referrer: nil)
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self, self.generation == token, case let .result(peer) = value else { return }
            guard let id = peer?.id, id.namespace == Namespaces.Peer.CloudChannel,
                  id.id._internalGetInt64Value() == PGChannels.index else { finish(nil, nil); return }
            let location = SearchMessagesLocation.peer(peerId: id, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
            let search = MetaDisposable()
            self.subscription.set(search)
            search.set((self.context.engine.messages.searchMessages(location: location, query: "", state: nil, limit: 12)
            |> take(1) |> deliverOnMainQueue).start(next: { [weak self] result in
                guard let self, self.generation == token else { return }
                for message in result.0.messages.sorted(by: { $0.id.id > $1.id.id }) where message.id.peerId == id {
                    guard let file = message.media.compactMap({ $0 as? TelegramMediaFile }).first,
                          let name = file.fileName, name.hasPrefix("pawlygram-"), name.hasSuffix(".bin"),
                          let revision = UInt64(name.dropFirst(10).dropLast(4)),
                          let size = file.size, size >= 64, size <= Int64(PGSnapshot.maxBytes) else { continue }
                    guard revision > current else { finish(nil, nil); return }
                    let resource = EngineMediaResource(file.resource)
                    let read = MetaDisposable()
                    self.subscription.set(read)
                    read.set((self.context.engine.resources.data(resource: resource)
                    |> filter { $0.isComplete } |> take(1) |> deliverOnMainQueue).start(next: { [weak self] data in
                        guard let self, self.generation == token else { return }
                        self.worker.async {
                            guard data.availableSize == size, let bytes = data.read(), bytes.count == Int(size),
                                  let snapshot = try? PGSnapshot.read(bytes, source: PGChannels.source, newerThan: current),
                                  snapshot.revision == revision else {
                                DispatchQueue.main.async { finish(nil, nil) }
                                return
                            }
                            let model = PGRanker(snapshot)
                            DispatchQueue.main.async { finish(model, bytes) }
                        }
                    }))
                    self.fetch.set((self.context.engine.resources.fetch(reference: .media(media: .message(message: MessageReference(message), media: file), resource: file.resource), userLocation: .peer(id), userContentType: .file)
                    |> deliverOnMainQueue).start(error: { _ in finish(nil, nil) }))
                    return
                }
                finish(nil, nil)
            }))
        }))
    }

    private func select(_ peer: EnginePeer.Id, _ done: @escaping ([PGTelegramWindow.Bound]) -> Void) {
        guard !exhausted else { done([]); return }
        guard let model = ranker else { fallback = true; done([]); return }
        let token = generation, history = self.history, recent = previous, blocked = reserved, language = self.language
        let minDay = activeDirectory?.header.minimumDay(now: Date().timeIntervalSince1970) ?? 0
        worker.async { [weak self] in
            let now = Date().timeIntervalSince1970
            let picks = model.page(history: history, reserved: blocked, previous: recent, language: language, now: now, minDay: minDay)
            let ids = picks.map { $0.id }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.monitor.log.add("Подборка · \(ids.count) кандидатов · пропущено ранее \(blocked.count) · просмотрено \(history.events.values.filter { $0.excludedAsSeen }.count)")
                guard !ids.isEmpty else {
                    if !self.pendingParts.isEmpty {
                        self.loadPart { [weak self] in self?.select(peer, done) }
                        return
                    }
                    if self.activeDirectory == nil && self.order.isEmpty && self.misses > 0 { self.fallback = true }
                    else { self.exhausted = true }
                    done([])
                    return
                }
                let finish: (PGTelegramWindow.Result) -> Void = { [weak self] result in
                    guard let self, self.generation == token else { return }
                    self.cancel()
                    guard case let .ready(rows, missing) = result else {
                        self.monitor.log.add("Посты · ошибка запроса или тайм-аут")
                        if self.activeDirectory != nil { self.catalogFailed = true; self.exhausted = true }
                        else { self.fallback = true }
                        done([])
                        return
                    }
                    self.monitor.log.add("Посты · подтверждено \(rows.count) из \(ids.count), отсутствуют \(missing.count)")
                    for pick in picks { self.reasons[pick.id] = pick }
                    for bound in rows {
                        self.served[bound.row.tiktokId] = bound.row
                        self.servedWeights[bound.row.tiktokId] = model.weights(bound.row.tiktokId)
                    }
                    self.reserved.formUnion(ids)
                    self.previous = Array((self.previous + rows.map { $0.row.tiktokId }).suffix(9))
                    self.order.append(contentsOf: rows.map { $0.row.mid })
                    self.misses = rows.isEmpty ? self.misses + 1 : 0
                    if self.misses >= 3 {
                        if self.activeDirectory != nil { self.catalogFailed = true; self.exhausted = true }
                        else { self.fallback = true }
                    }
                    done(rows)
                }
                let timer = DispatchWorkItem { finish(.unavailable) }
                self.timeout = timer
                DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timer)
                self.window.read(context: self.context, snapshot: model.snapshot, log: self.monitor.log, peerId: peer, ids: ids, completion: finish)
            }
        }
    }
}


final class PGHiddenScreen: UITableViewController {
    private let model: PGRecommendations
    private let ru: Bool
    private var topics: [UInt16] = []
    private var authors: [UInt64] = []

    init(model: PGRecommendations, russian: Bool) {
        self.model = model
        ru = russian
        super.init(style: .insetGrouped)
        topics = model.history.hiddenTags.filter { PGTopics.shared?.names[$0] != nil }.sorted()
        authors = model.history.hiddenAuthors.sorted()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = ru ? "Скрытые" : "Hidden"
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
    }
    @objc private func close() { dismiss(animated: true) }
    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? topics.count : authors.count
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? (ru ? "Темы" : "Topics") : (ru ? "Авторы" : "Creators")
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        if topics.isEmpty && authors.isEmpty { return ru ? "Ничего не скрыто" : "Nothing hidden" }
        return ru ? "Нажмите на строку, чтобы снова видеть такие клипы." : "Tap an entry to show these clips again."
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        if indexPath.section == 0 {
            let key = topics[indexPath.row]
            cell.textLabel?.text = PGTopics.shared?.names[key] ?? "#\(key)"
        } else {
            let key = authors[indexPath.row]
            cell.textLabel?.text = "@" + (model.history.authorNames[key] ?? String(key))
        }
        cell.imageView?.image = UIImage(systemName: "eye.slash")
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section == 0 { model.toggle(topic: topics.remove(at: indexPath.row)) }
        else { model.toggle(author: authors.remove(at: indexPath.row), handle: "") }
        tableView.reloadData()
    }
}
