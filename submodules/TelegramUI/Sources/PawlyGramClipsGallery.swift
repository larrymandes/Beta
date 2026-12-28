import UIKit
import Photos

// One temporary directory per operation. Prepare all files before asking Photos
// to commit a single transaction, preserving carousel order even on retries.
final class PGGallery {
    private var download: URLSessionDownloadTask?
    private var working: URL?
    private var committing = false
    private var ticket = 0

    func cancel() {
        guard !committing else { return }
        ticket += 1
        download?.cancel()
        download = nil
        if let working { try? FileManager.default.removeItem(at: working) }
        working = nil
    }
    deinit { cancel() }

    func save(clip: PawlyGramClip, slide: Int?, session: URLSession, russian: Bool, report: @escaping (String) -> Void) {
        guard clip.canSave, working == nil else {
            report(russian ? "Сохранение недоступно или уже идёт" : "Saving unavailable or already in progress")
            return
        }
        let video = clip.photos.isEmpty
        let sources: [URL]
        if video { sources = [clip.media] }
        else if let slide {
            guard clip.photos.indices.contains(slide) else { return }
            sources = [clip.photos[slide]]
        } else { sources = clip.photos }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PG-" + UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
        catch { report(russian ? "Не хватает места для сохранения" : "Cannot prepare files"); return }
        working = folder
        ticket += 1
        let token = ticket
        let fail = russian ? "Не удалось сохранить. Повторите позже" : "Could not save. Try again later"
        let files = sources.indices.map { folder.appendingPathComponent("\($0)." + (video ? "mp4" : "jpg")) }
        func finish(_ message: String) {
            guard self.ticket == token else { return }
            self.committing = false
            self.cancel()
            report(message)
        }
        func store() {
            self.committing = true
            PHPhotoLibrary.shared().performChanges({
                for url in files {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: video ? .video : .photo, fileURL: url, options: nil)
                }
            }, completionHandler: { ok, _ in
                DispatchQueue.main.async {
                    finish(ok ? (russian ? "Сохранено в «Фото» · \(files.count)" : "Saved to Photos · \(files.count)") : fail)
                }
            })
        }
        func fetch(_ index: Int, url: URL, retry: Bool) {
            guard self.ticket == token else { return }
            var request = URLRequest(url: url, timeoutInterval: 60)
            request.setValue("https://www.tiktok.com/", forHTTPHeaderField: "Referer")
            self.download = session.downloadTask(with: request) { location, response, error in
                let success: Bool = autoreleasepool {
                    guard let location, error == nil, let http = response as? HTTPURLResponse,
                          http.statusCode == 200, http.url?.scheme == "https",
                          let size = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size > 0, size <= (video ? 512_000_000 : 32_000_000) else { return false }
                    do {
                        if video {
                            guard http.mimeType?.hasPrefix("video/") == true || http.mimeType == "application/octet-stream" else { return false }
                            try FileManager.default.moveItem(at: location, to: files[index])
                        } else {
                            guard let image = UIImage(contentsOfFile: location.path),
                                  image.size.width * image.size.height < 50000000 else { return false }
                            if http.mimeType == "image/jpeg" {
                                try FileManager.default.moveItem(at: location, to: files[index])
                            } else if let bytes = image.jpegData(compressionQuality: 0.98) {
                                try bytes.write(to: files[index], options: .atomic)
                            } else { return false }
                        }
                        return true
                    } catch { return false }
                }
                DispatchQueue.main.async {
                    guard self.ticket == token else { return }
                    if !success {
                        let other = clip.quality(true, excluding: [url]).media
                        if video && !retry && other != url { fetch(index, url: other, retry: true) }
                        else { finish(fail) }
                    } else if index + 1 == files.count { store() }
                    else { fetch(index + 1, url: sources[index + 1], retry: false) }
                }
            }
            self.download?.resume()
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { access in
            DispatchQueue.main.async {
                guard self.ticket == token else { return }
                guard access == .authorized || access == .limited else {
                    finish(russian ? "Разрешите добавление в «Фото» в настройках iOS" : "Allow adding photos in iOS Settings")
                    return
                }
                report(russian ? "Сохраняем в «Фото»…" : "Saving to Photos…")
                fetch(0, url: sources[0], retry: false)
            }
        }
    }
}
