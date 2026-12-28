import Foundation
import UIKit
import TelegramCore
import AccountContext
import SwiftSignalKit

// Session-only, per account. Callers use fixed messages and numeric diagnostics,
// never message text, account identifiers, CDN URLs or request headers.
final class PGJournal {
    private var entries = [String]()
    private let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
    func add(_ line: String) {
        entries.append(time.string(from: Date()) + "  " + line)
        if entries.count > 240 { entries.removeFirst(entries.count - 240) }
    }
    func clear() { entries.removeAll() }
    var text: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return (["PawlyGram · \(build) · iOS \(UIDevice.current.systemVersion)"] + entries).joined(separator: "\n")
    }
}

final class PGJournalScreen: UIViewController {
    private let log: PGJournal
    private let ru: Bool
    private let body = UITextView()
    init(_ log: PGJournal, russian: Bool) {
        self.log = log
        self.ru = russian
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = ru ? "Журнал клипов" : "Clips log"
        body.backgroundColor = .systemGroupedBackground
        body.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        body.isEditable = false
        body.textContainerInset = UIEdgeInsets(top: 18, left: 12, bottom: 24, right: 12)
        body.frame = view.bounds
        body.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(body)
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        let menu = UIMenu(children: [
            UIAction(title: ru ? "Скопировать журнал" : "Copy log", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                guard let self else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text": self.log.text]], options: [.localOnly: true])
                self.navigationItem.prompt = self.ru ? "Скопировано" : "Copied"
            },
            UIAction(title: ru ? "Очистить" : "Clear", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.log.clear()
                self?.reload()
            }
        ])
        navigationItem.rightBarButtonItems = [UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: menu),
            UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(reload))]
        reload()
    }
    @objc private func close() { dismiss(animated: true) }
    @objc private func reload() {
        navigationItem.prompt = nil
        body.text = log.text
        body.scrollRangeToVisible(NSRange(location: (body.text as NSString).length, length: 0))
    }
}

enum PGDocument {
    static func fetch(_ message: EngineMessage, file: TelegramMediaFile, context: AccountContext, log: PGJournal, completion: @escaping (Data?) -> Void) -> Disposable {
        let start = Date()
        let disposables = DisposableSet()
        let mid = message.id.id
        guard let size = file.size, (1...Int64(PGSnapshot.maxBytes)).contains(size) else {
            log.add("Документ #\(mid) · неверный размер")
            completion(nil)
            return disposables
        }
        let resource = EngineMediaResource(file.resource)
        let ref = MediaResourceReference.media(media: .message(message: MessageReference(message._asMessage()), media: file), resource: file.resource)
        log.add("Документ #\(mid) · запрос \(size) Б")
        var finished = false
        func finish(_ bytes: Data?, _ status: String) {
            guard !finished else { return }
            finished = true
            disposables.dispose()
            log.add("Документ #\(mid) · \(status) · \(Int(Date().timeIntervalSince(start) * 1000)) мс")
            completion(bytes)
        }
        let read = context.engine.resources.data(resource: resource) |> filter { $0.isComplete } |> take(1)
        disposables.add((read |> deliverOn(Queue.concurrentDefaultQueue())).start(next: { value in
            let bytes = value.availableSize == size ? value.read() : nil
            DispatchQueue.main.async {
                if let bytes, bytes.count == size { finish(bytes, "получено \(size) Б") }
                else { finish(nil, "неполный файл \(value.availableSize)/\(size)") }
            }
        }))
        disposables.add((context.engine.resources.fetch(reference: ref, userLocation: .peer(message.id.peerId), userContentType: .file, reportResultStatus: true)
            |> deliverOnMainQueue).start(error: { error in finish(nil, "ошибка Telegram \(String(describing: error))") }))
        return disposables
    }
}

// Only server-confirmed messages from the resolved channel can enter the feed.
// If getMessages returns nothing, try the same public history path as chat preview.
enum PGPublicMessages {
    static func read(_ ids: [EngineMessage.Id], context: AccountContext, log: PGJournal, completion: @escaping ([EngineMessage]?) -> Void) -> Disposable {
        let tasks = DisposableSet()
        guard let last = ids.max(by: { $0.id < $1.id }) else { completion(nil); return tasks }
        var started = false
        func history() {
            guard !started else { return }
            started = true
            log.add("Проверка постов · запрос истории до #\(last.id)")
            tasks.add((context.engine.messages.clipHistory(peer: last.peerId, endingAt: last)
            |> take(1) |> deliverOnMainQueue).start(next: { messages in
                let confirmed = messages.filter { ids.contains($0.id) }
                log.add("История · совпало \(confirmed.count) из \(ids.count)")
                completion(messages.isEmpty ? nil : confirmed)
            }))
        }
        let direct = context.engine.messages.getVerifiedClipMessages(ids)
        tasks.add((direct |> deliverOnMainQueue).start(next: { value in
            guard case let .result(messages) = value, !started else { return }
            if messages.isEmpty { history(); return }
            started = true
            completion(messages.map { EngineMessage($0) })
        }, error: { _ in history() }, completed: { history() }))
        return tasks
    }
}
