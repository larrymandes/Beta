import Foundation
import AVFoundation

// Each ephemeral session owns an independent LRU. All mutations and loader callbacks
// run on the main queue. A range is reusable only for the identical, signed media URL.
final class PawlyGramVideoCache {
    private static let sessions = NSMapTable<URLSession, PawlyGramVideoCache>.weakToStrongObjects()
    static func forSession(_ session: URLSession) -> PawlyGramVideoCache {
        if let value = sessions.object(forKey: session) { return value }
        let value = PawlyGramVideoCache()
        sessions.setObject(value, forKey: session)
        return value
    }

    private struct Chunk {
        let url: URL
        let offset: Int64
        let total: Int64
        let bytes: Data
        var end: Int64 { offset + Int64(bytes.count) }
    }
    private var chunks: [Chunk] = []
    private var warming: [URL: URLSessionDataTask] = [:]
    private(set) var byteCount = 0
    private(set) var generation = 0
    private var limit = 0
    var clipCount: Int { Set(chunks.map { $0.url }).count }

    func configure(megabytes: Int) {
        let newLimit = max(0, min(48, megabytes)) * 1024 * 1024
        guard limit != newLimit else { return }
        limit = newLimit
        if limit == 0 { clear() } else { evict() }
    }

    func clear() {
        generation += 1
        cancelWarmup()
        chunks.removeAll()
        byteCount = 0
    }

    func cancelWarmup() {
        for task in warming.values { task.cancel() }
        warming.removeAll()
    }

    private func evict() {
        while byteCount > limit || chunks.count > 160 {
            byteCount -= chunks.removeFirst().bytes.count
        }
    }

    func insert(_ url: URL, start: Int64, bytes: Data, total: Int64, generation: Int) {
        guard self.generation == generation, !bytes.isEmpty, bytes.count <= limit,
              start >= 0, total >= Int64(bytes.count), start <= total - Int64(bytes.count) else { return }
        let new = Chunk(url: url, offset: start, total: total, bytes: bytes)
        for i in chunks.indices.reversed() where chunks[i].url == url {
            let item = chunks[i]
            if item.total != total || (item.offset >= start && item.end <= new.end) {
                byteCount -= chunks.remove(at: i).bytes.count
            } else if item.offset <= start && item.end >= new.end { return }
        }
        chunks.append(new)
        byteCount += bytes.count
        evict()
    }

    func lookup(_ url: URL, from: Int64, through: Int64) -> (Data, Int64)? {
        guard through >= from, let i = chunks.lastIndex(where: { $0.url == url && $0.offset <= from && from < $0.end }) else { return nil }
        let chunk = chunks.remove(at: i)
        chunks.append(chunk)
        let lower = Int(from - chunk.offset)
        let upper = Int(min(through, chunk.end - 1) - chunk.offset) + 1
        return (chunk.bytes.subdata(in: lower ..< upper), chunk.total)
    }

    static func validated(_ bytes: Data?, response: URLResponse?, start: Int64, end: Int64) -> (Data, Int64)? {
        guard let bytes, !bytes.isEmpty, start >= 0, end >= start,
              Int64(bytes.count) - 1 <= end - start,
              let response = response as? HTTPURLResponse, response.statusCode == 206,
              response.mimeType == "video/mp4" || response.mimeType == "application/octet-stream",
              let range = response.value(forHTTPHeaderField: "Content-Range"),
              let total = range.split(separator: "/").last.flatMap({ Int64($0) }),
              total > start, total - start >= Int64(bytes.count), range == "bytes \(start)-\(start + Int64(bytes.count) - 1)/\(total)" else { return nil }
        return (bytes, total)
    }

    func warm(_ url: URL, session: URLSession) {
        guard limit > 0, warming[url] == nil, !chunks.contains(where: { $0.url == url && $0.offset == 0 }) else { return }
        let token = generation
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("https://www.tiktok.com/", forHTTPHeaderField: "Referer")
        request.setValue("bytes=0-524287", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: request) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self, self.generation == token, self.warming.removeValue(forKey: url) != nil,
                      let (bytes, size) = Self.validated(data, response: response, start: 0, end: 524287) else { return }
                self.insert(url, start: 0, bytes: bytes, total: size, generation: token)
            }
        }
        warming[url] = task
        task.resume()
    }
}

// The public post and its video use the same ephemeral URLSession, never the login store.
// Keep requests bounded, including when AVFoundation requests the rest of a long file.
final class PawlyGramClipResource: NSObject, AVAssetResourceLoaderDelegate {
    private let session: URLSession
    private let source: URL
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]
    private var length: Int64?
    var initialRequestFailed: (() -> Void)?

    init(session: URLSession, source: URL) {
        self.session = session
        self.source = source
        super.init()
    }

    func makeItem() -> AVPlayerItem {
        let asset = AVURLAsset(url: URL(string: "pawlygram-media://clip/\(UUID().uuidString).mp4")!)
        asset.resourceLoader.setDelegate(self, queue: .main)
        return AVPlayerItem(asset: asset)
    }

    func cancel() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        read(request)
        return true
    }

    private func read(_ request: AVAssetResourceLoadingRequest, retry: Bool = true) {
        guard !request.isCancelled, !request.isFinished else { return }
        let id = ObjectIdentifier(request)
        let data = request.dataRequest
        let start = max(data?.requestedOffset ?? 0, data?.currentOffset ?? 0)
        guard start >= 0, start <= Int64.max - 524287 else {
            request.finishLoading(with: URLError(.badURL))
            return
        }
        var end = start + 524287
        if let data, !data.requestsAllDataToEndOfResource {
            let (after, overflow) = data.requestedOffset.addingReportingOverflow(Int64(data.requestedLength))
            guard !overflow, after >= 0 else {
                request.finishLoading(with: URLError(.badURL))
                return
            }
            end = min(end, after - 1)
        }
        if let length { end = min(end, length - 1) }
        if let info = request.contentInformationRequest, let length {
            info.contentType = "public.mpeg-4"
            info.contentLength = length
            info.isByteRangeAccessSupported = true
            request.finishLoading()
            return
        }
        if end < start {
            request.finishLoading()
            return
        }
        let cache = PawlyGramVideoCache.forSession(session)
        let token = cache.generation
        if let (bytes, size) = cache.lookup(source, from: start, through: end) {
            length = size
            if request.contentInformationRequest == nil { data?.respond(with: bytes) }
            DispatchQueue.main.async { [weak self] in self?.read(request) }
            return
        }
        let rangeEnd = end
        var http = URLRequest(url: source, timeoutInterval: 12)
        http.setValue("https://www.tiktok.com/", forHTTPHeaderField: "Referer")
        http.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: http) { [weak self] bytes, response, error in
            DispatchQueue.main.async {
                guard let self, self.tasks.removeValue(forKey: id) != nil,
                      !request.isCancelled, !request.isFinished else { return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let code = (error as? URLError)?.code
                if retry && (code == .networkConnectionLost || code == .timedOut || status == 408 || (500...599).contains(status)) {
                    self.read(request, retry: false)
                    return
                }
                guard error == nil, let (bytes, size) = PawlyGramVideoCache.validated(bytes, response: response, start: start, end: rangeEnd),
                      self.length == nil || self.length == size else {
                    request.finishLoading(with: error ?? URLError(.badServerResponse))
                    if self.length == nil && (error as? URLError)?.code != .cancelled {
                        self.initialRequestFailed?()
                    }
                    return
                }
                cache.insert(self.source, start: start, bytes: bytes, total: size, generation: token)
                self.length = size
                if request.contentInformationRequest == nil { data?.respond(with: bytes) }
                self.read(request)
            }
        }
        tasks[id] = task
        task.resume()
    }
}
