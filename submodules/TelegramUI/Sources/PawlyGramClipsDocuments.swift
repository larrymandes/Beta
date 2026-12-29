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
        if entries.count > 500 { entries.removeFirst(entries.count - 500) }
    }
    func clear() { entries.removeAll() }
    var text: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return (["PawlyGram · \(build) · iOS \(UIDevice.current.systemVersion)"] + entries).joined(separator: "\n")
    }
}

final class PGJournalScreen: UIViewController, UISearchBarDelegate {
    private let log: PGJournal
    private let ru: Bool
    private let body = UITextView()
    private let search = UISearchBar()
    private var shownText = ""
    init(_ log: PGJournal, russian: Bool) {
        self.log = log
        self.ru = russian
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = ru ? "Журнал клипов" : "Clips log"
        view.backgroundColor = .systemGroupedBackground
        search.searchBarStyle = .minimal
        search.placeholder = ru ? "Поиск по журналу" : "Search log"
        search.autocapitalizationType = .none
        search.autocorrectionType = .no
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(search)
        body.backgroundColor = .secondarySystemGroupedBackground
        body.layer.cornerRadius = 18
        body.layer.cornerCurve = .continuous
        body.keyboardDismissMode = .interactive
        body.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        body.isEditable = false
        body.textContainerInset = UIEdgeInsets(top: 18, left: 12, bottom: 24, right: 12)
        body.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(body)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: safe.topAnchor),
            search.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 4),
            search.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -4),
            body.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
            body.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            body.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            body.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -10)
        ])
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        let menu = UIMenu(children: [
            UIAction(title: ru ? "Сохранить журнал в файл" : "Export log file", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.exportLog()
            },
            UIAction(title: ru ? "Скопировать журнал" : "Copy log", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                guard let self else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text": self.log.text]], options: [.localOnly: true])
                self.navigationItem.prompt = self.ru ? "Скопировано" : "Copied"
            },
            UIAction(title: ru ? "Скопировать видимые записи" : "Copy filtered log", image: UIImage(systemName: "line.3.horizontal.decrease.circle")) { [weak self] _ in
                guard let self else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text": self.shownText]], options: [.localOnly: true])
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
    private func exportLog() {
        search.resignFirstResponder()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PawlyGram-\(UUID().uuidString.prefix(8)).txt")
        do {
            try Data(log.text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.first
            sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url) }
            present(sheet, animated: true)
        } catch {
            navigationItem.prompt = ru ? "Не удалось создать файл" : "Could not create file"
        }
    }

    @objc private func close() { dismiss(animated: true) }
    @objc private func reload() {
        navigationItem.prompt = nil
        let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = log.text.components(separatedBy: "\n")
        let visible = lines.dropFirst().filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        shownText = ([lines.first ?? "PawlyGram"] + visible).joined(separator: "\n")
        let empty = query.isEmpty ? (ru ? "Записей пока нет" : "No entries yet") : (ru ? "Ничего не найдено" : "No matches")
        let display = visible.isEmpty ? shownText + "\n\n" + empty : shownText
        let formatted = NSMutableAttributedString(string: display, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: UIColor.label
        ])
        var start = 0
        for line in display.components(separatedBy: "\n") {
            let count = line.utf16.count
            if start == 0 {
                formatted.addAttribute(.foregroundColor, value: UIColor.systemBlue, range: NSRange(location: 0, length: count))
            } else if count > 12 && !visible.isEmpty {
                formatted.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: NSRange(location: start, length: 12))
            }
            start += count + 1
        }
        body.attributedText = formatted
        body.scrollRangeToVisible(NSRange(location: formatted.length, length: 0))
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        reload()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }
}

enum PGDocument {
    static func fetch(_ message: EngineMessage, file: TelegramMediaFile, context: AccountContext, log: PGJournal, cache: URL? = nil, digest: String? = nil, completion: @escaping (Data?) -> Void) -> Disposable {
        let start = Date()
        let disposables = DisposableSet()
        let mid = message.id.id
        guard let size = file.size, (1...Int64(PGSnapshot.maxBytes)).contains(size) else {
            log.add("Документ #\(mid) · неверный размер")
            completion(nil)
            return disposables
        }
        var finished = false
        // This disposable and callbacks are confined to the main queue.
        disposables.add(ActionDisposable { finished = true })
        func finish(_ bytes: Data?, _ status: String) {
            guard !finished else { return }
            finished = true
            disposables.dispose()
            log.add("Документ #\(mid) · \(status) · \(Int(Date().timeIntervalSince(start) * 1000)) мс")
            completion(bytes)
        }

        func download(_ source: EngineMessage, _ document: TelegramMediaFile) {
            guard !finished else { return }
            let resource = EngineMediaResource(document.resource)
            let ref = MediaResourceReference.media(media: .message(message: MessageReference(source._asMessage()), media: document), resource: document.resource)
            let read = context.engine.resources.data(resource: resource, attemptSynchronously: true)
            |> filter { $0.isComplete } |> take(1) |> deliverOn(Queue.concurrentDefaultQueue())
            disposables.add(read.start(next: { value in
                let bytes = value.availableSize == size ? value.read() : nil
                if let cache, let digest, let bytes, bytes.count == size, PGControl.digest(bytes) == digest {
                    try? bytes.write(to: cache, options: .atomic)
                }
                DispatchQueue.main.async {
                    if let bytes, bytes.count == size { finish(bytes, "получено \(size) Б") }
                    else { finish(nil, "неполный файл \(value.availableSize)/\(size)") }
                }
            }))
            disposables.add((context.engine.resources.fetch(reference: ref, userLocation: .peer(source.id.peerId), userContentType: .file, reportResultStatus: true)
                |> deliverOnMainQueue).start(error: { error in
                    guard !finished else { return }
                    log.add("Документ #\(mid) · ошибка Telegram \(String(describing: error))")
                }))
        }
        func startDownload() {
            guard !finished else { return }
            log.add("Документ #\(mid) · запрос \(size) Б")
            download(message, file)
            // Recover a stalled MediaBox observation or an expired file reference
            // once, keeping the original transfer alive. Never substitute a new file.
            let retry = DispatchWorkItem {
                guard !finished else { return }
                log.add("Документ #\(mid) · повтор с обновлением ссылки")
                disposables.add(PGPublicMessages.read([message.id], context: context, log: log) { result in
                    guard !finished else { return }
                    if let fresh = result?.first(where: { $0.id == message.id }),
                       let updated = fresh.media.compactMap({ $0 as? TelegramMediaFile }).first,
                       updated.fileId == file.fileId, updated.size == size, updated.fileName == file.fileName {
                        download(fresh, updated)
                    } else {
                        download(message, file)
                    }
                })
            }
            disposables.add(ActionDisposable { retry.cancel() })
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: retry)
        }
        if let cache, let digest {
            DispatchQueue.global(qos: .userInitiated).async {
                if let bytes = try? Data(contentsOf: cache), bytes.count == size, PGControl.digest(bytes) == digest {
                    DispatchQueue.main.async { finish(bytes, "локальная копия · хеш совпал") }
                } else {
                    DispatchQueue.main.async { startDownload() }
                }
            }
        } else {
            startDownload()
        }
        return disposables
    }
}

// Only server-confirmed messages from the resolved channel can enter the feed.
// If getMessages returns nothing, try the same public history path as chat preview.
enum PGPublicMessages {
    static func read(_ ids: [EngineMessage.Id], context: AccountContext, log: PGJournal, completion: @escaping ([EngineMessage]?) -> Void) -> Disposable {
        let tasks = DisposableSet()
        guard let last = ids.max(by: { $0.id < $1.id }) else { completion(nil); return tasks }
        var finished = false
        var readingHistory = false
        var directDone = false
        var fallback: [EngineMessage]?
        func finish(_ result: [EngineMessage]?) {
            guard !finished else { return }
            finished = true
            tasks.dispose()
            completion(result)
        }
        func history() {
            guard !finished, !readingHistory else { return }
            readingHistory = true
            log.add("Проверка постов · запрос истории до #\(last.id)")
            tasks.add((context.engine.messages.clipHistory(peer: last.peerId, endingAt: last)
            |> take(1) |> deliverOnMainQueue).start(next: { messages in
                guard !finished else { return }
                let confirmed = messages.filter { ids.contains($0.id) }
                log.add("История · совпало \(confirmed.count) из \(ids.count)")
                fallback = confirmed
                if directDone || confirmed.count == ids.count {
                    finish(confirmed.isEmpty ? nil : confirmed)
                } else {
                    // A 100-message history page may not span all requested IDs.
                    // Give the direct request a chance to deliver the full window.
                    let grace = DispatchWorkItem { finish(confirmed.isEmpty ? nil : confirmed) }
                    tasks.add(ActionDisposable { grace.cancel() })
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: grace)
                }
            }))
        }
        func useHistory() {
            directDone = true
            if let fallback { finish(fallback.isEmpty ? nil : fallback) }
            else { history() }
        }
        let backup = DispatchWorkItem { history() }
        tasks.add(ActionDisposable { finished = true; backup.cancel() })
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: backup)
        let direct = context.engine.messages.getVerifiedClipMessages(ids)
        tasks.add((direct |> deliverOnMainQueue).start(next: { value in
            guard case let .result(messages) = value, !finished else { return }
            if messages.isEmpty { useHistory(); return }
            finish(messages.map { EngineMessage($0) })
        }, error: { _ in useHistory() }, completed: { useHistory() }))
        return tasks
    }
}
