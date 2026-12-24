import Foundation
import AVFoundation

// The public post and its video use the same ephemeral URLSession, never the login store.
// Keep requests bounded, including when AVFoundation requests the rest of a long file.
final class PawlyGramClipResource: NSObject, AVAssetResourceLoaderDelegate {
    private let session: URLSession
    private let source: URL
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]
    private var length: Int64?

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

    private func read(_ request: AVAssetResourceLoadingRequest) {
        guard !request.isCancelled, !request.isFinished else { return }
        let id = ObjectIdentifier(request)
        let data = request.dataRequest
        let start = max(data?.requestedOffset ?? 0, data?.currentOffset ?? 0)
        var end = start + 524287
        if let data, !data.requestsAllDataToEndOfResource {
            end = min(end, data.requestedOffset + Int64(data.requestedLength) - 1)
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
        var http = URLRequest(url: source, timeoutInterval: 12)
        http.setValue("https://www.tiktok.com/", forHTTPHeaderField: "Referer")
        http.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: http) { [weak self] bytes, response, error in
            DispatchQueue.main.async {
                guard let self, self.tasks.removeValue(forKey: id) != nil,
                      !request.isCancelled, !request.isFinished else { return }
                guard let bytes, !bytes.isEmpty, let response = response as? HTTPURLResponse,
                      response.mimeType == "video/mp4", response.statusCode == 206,
                      let range = response.value(forHTTPHeaderField: "Content-Range"),
                      range.hasPrefix("bytes \(start)-"),
                      let size = range.split(separator: "/").last.flatMap({ Int64($0) }), size > start else {
                    request.finishLoading(with: error ?? URLError(.badServerResponse))
                    return
                }
                self.length = size
                if request.contentInformationRequest == nil { data?.respond(with: bytes) }
                self.read(request)
            }
        }
        tasks[id] = task
        task.resume()
    }
}
