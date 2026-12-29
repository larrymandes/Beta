#!/bin/bash
# Extra checks for the phone and the cross-language catalog. No network or signing.
set -euo pipefail
cd "$(dirname "$0")/../.."
src=submodules/TelegramUI/Sources
work=$(mktemp -d "${TMPDIR:-/tmp}/pawly-check.XXXXXXXX")
trap 'rm -f "$work/main.swift"; rmdir "$work"' EXIT
xcrun swiftc -typecheck -warnings-as-errors -target arm64-apple-ios15.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
    "$src/PawlyGramClipsRank.swift" "$src/PawlyGramClipsRules.swift" "$src/PawlyGramClipsStatistics.swift"
xcrun swiftc -typecheck -warnings-as-errors -target arm64-apple-ios15.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
    "$src/PawlyGramClipsFeed.swift" "$src/PawlyGramClipsGallery.swift"
cat "$src/PawlyGramClipsRank.swift" "$src/PawlyGramClipsRules.swift" "$src/PawlyGramClipsFeed.swift" > "$work/main.swift"
cat >> "$work/main.swift" <<'SWIFT'

let pgData = Data(base64Encoded: "UEdDMgIAOABlAAAAAAAAAEnSx14BAAAAEAAAAN0AAAC2cYGws/ynOYDzCiZoKYqFEUlT4nMhquTYRxXDGl+7eFt7ImlkIjoxLCJraW5kIjoiVGhlbWUiLCJuYW1lIjoiVG9waWMxIiwibmVlZHMiOltdLCJwYXJlbnRzIjpbXSwidGllciI6Mn0seyJpZCI6Miwia2luZCI6IlRoZW1lIiwibmFtZSI6IlRvcGljMiIsIm5lZWRzIjpbXSwicGFyZW50cyI6WzFdLCJ0aWVyIjoyfSx7ImlkIjozLCJraW5kIjoiVGhlbWUiLCJuYW1lIjoiVG9waWMzIiwibmVlZHMiOltdLCJwYXJlbnRzIjpbXSwidGllciI6Mn1dAQAAAAEAWqxSz05lAgAAAAAAAAABAAAAAAAAAAIAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoCAAAAAgBarFLPTmUDAAAAAAAAAAIAAAAAAAAAAwAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4SgMAAAADAFqsUs9OZQQAAAAAAAAAAwAAAAAAAAACAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKBAAAAAQAWqxSz05lBQAAAAAAAAAEAAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoFAAAABQBarFLPTmUGAAAAAAAAAAUAAAAAAAAAAgAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4SgYAAAAGAFqsUs9OZQcAAAAAAAAABgAAAAAAAAADAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKBwAAAAcAWqxSz05lAQAAAAAAAAAHAAAAAAAAAAIAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoIAAAACABarFLPTmUCAAAAAAAAAAgAAAAAAAAAAwAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4SgkAAAAJAFqsUs9OZQMAAAAAAAAACQAAAAAAAAACAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKCgAAAAoAWqxSz05lBAAAAAAAAAAKAAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoLAAAACwBarFLPTmUFAAAAAAAAAAsAAAAAAAAAAgAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4SgwAAAAMAFqsUs9OZQYAAAAAAAAADAAAAAAAAAADAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKDQAAAA0AWqxSz05lBwAAAAAAAAANAAAAAAAAAAIAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoOAAAADgBarFLPTmUBAAAAAAAAAA4AAAAAAAAAAwAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4Sg8AAAAPAFqsUs9OZQIAAAAAAAAADwAAAAAAAAACAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKEAAAABAAWqxSz05lAwAAAAAAAAAQAAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEo=")!
let pgSnapshot = try PGSnapshot.read(pgData, source: PGChannels.source, newerThan: 100)
let pgModel = PGRanker(pgSnapshot)
let baseline: UInt64 = 7300000000000000000
var damaged = pgData
damaged[damaged.count - 1] ^= 1
let pgHash = PGControl.digest(pgData)
let pgDirectoryJSON = #"{"revision":201,"parts":[{"bucket":0,"mid":88,"revision":101,"size":\#(pgData.count),"digest":"\#(pgHash)","first":1,"last":16,"count":16,"day":19000,"topics":[2,3]}]}"#
let pgDirectoryData = Data(pgDirectoryJSON.utf8)
let pgHeaderText = PGControl.marker + #"{"schema":3,"revision":201,"source":5885121097,"enabled":true,"reason":"","version":"13.5","build":3783,"days":7,"sha256":"\#(PGControl.digest(pgDirectoryData))"}"#
let pgHeader = PGControl.parse(pgHeaderText)!
let pgDir = PGDirectory.read(pgDirectoryData, control: pgHeader, message: 89)!
precondition(pgDir.parts.first?.read(pgData)?.rows.count == 16)
precondition(pgDir.parts.first?.read(damaged) == nil)
precondition(PGDirectory.read(pgDirectoryData, control: pgHeader, message: 88) == nil)
let pgOff = PGControl.parse(pgHeaderText.replacingOccurrences(of: "true", with: "false").replacingOccurrences(of: "\"reason\":\"\"", with: "\"reason\":\"Maintenance\""))!
precondition(!pgOff.enabled && PGDirectory.read(pgDirectoryData, control: pgOff, message: 89) == nil)

let pgNewData = Data(#"{"schema":4,"revision":250,"source":5885121097,"enabled":true,"reason":"","version":"13.5","build":3784,"days":90,"mandatory":true,"subjects":[{"id":999,"name":"Cars","keywords":["cars"],"custom":true}],"parts":[]}"#.utf8)
let pgFilename = "PawlyGramManifest-250-\(PGControl.digest(pgNewData)).json"
let pgNew = PGControl.document(pgNewData, filename: pgFilename)!
precondition(PGControl.document(pgNewData, filename: pgFilename + ".old") == nil)
precondition(PGControl.document(pgNewData + Data([32]), filename: pgFilename) == nil)
precondition(pgNew.requiresUpdate(build: 3783) && !pgNew.requiresUpdate(build: 3784))
precondition(!pgHeader.requiresUpdate(build: 3782))
let pgSubjects = PGDirectory.read(pgNewData, control: pgNew, message: 90)!.subjects!
PGTopics.install(pgSubjects, revision: pgNew.revision)
precondition(PGTopics.shared?.search("#cars") == [999])
precondition(PGTopics.shared?.names[101] == nil)
var pgSample = PGRepostSummary()
pgSample.analyze(["id":"7300000000000000002", "desc":"#fyp#cars"], topics: PGTopics.shared!)
precondition(pgSample.interests.topics["999"] != nil)
let pgBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
let pgTall = PGVideoLayout.fit(CGSize(width: 1080, height: 1920), in: pgBounds, footer: 110)
let pgWide = PGVideoLayout.fit(CGSize(width: 1920, height: 1080), in: pgBounds, footer: 110)
precondition(abs(pgTall.minY) < 0.1 && abs(pgTall.width - 390) < 0.1 && pgTall.maxY < 734)
precondition(abs(pgWide.width - 390) < 0.1 && abs(pgWide.midY - 367) < 0.1)
var pgAlbum = PGViewing()
for tick in 0...8 { pgAlbum.sample(id: 55, time: Double(tick)*0.5, progress: nil, slide: tick / 5, count: 2) }
precondition(pgAlbum.points == 3 && pgAlbum.slides.count == 2)
var pgPhoto = PGViewing()
for tick in 0...4 { pgPhoto.sample(id: 77, time: Double(tick), progress: nil, slide: 0, count: 1) }
precondition(pgPhoto.points == 3 && pgPhoto.slides.count == 1)
var pgPartial = PGViewing()
for tick in 0...5 { pgPartial.sample(id: 88, time: Double(tick), progress: nil, slide: 0, count: 4) }
precondition(pgPartial.points == 0 && pgPartial.slides.count == 1)
pgPartial.sample(id: 99, time: 6, progress: nil, slide: 0, count: 1)
precondition(pgPartial.points == -3)

var pgSignals = PGHistory()
pgSignals.record(baseline + 1, at: 100) { $0.liked = true }
precondition(pgSignals.events[baseline + 1]?.points == 5)
pgSignals.record(baseline + 1, at: 100) { $0.liked = false; $0.commented = true }
precondition(pgSignals.events[baseline + 1]?.points == 3)
pgSignals.record(baseline + 1, at: 100) { $0.commented = false; $0.shared = true }
precondition(pgSignals.events[baseline + 1]?.points == 7)
pgSignals.record(baseline + 1, at: 100) { $0.mark = 1 }
precondition(pgSignals.events[baseline + 1]?.points == 10)
let pgLong = pgModel.learn(pgSignals, now: 100).long[2]!
pgSignals.adjustments = [2: -4]
precondition(abs(pgModel.learn(pgSignals, now: 100).long[2]! - pgLong + 4) < 0.0001)
pgSignals.record(baseline + 1, at: 100) { $0.mark = -1; $0.saveSample(pgAlbum) }
let pgSignalsBytes = try JSONEncoder().encode(pgSignals)
let pgStored = try JSONDecoder().decode(PGHistory.self, from: pgSignalsBytes)
precondition(pgStored.events[baseline + 1]?.points == -15 && pgStored.events[baseline + 1]?.slides == 2)
precondition(pgStored.adjustments?[2] == -4 && pgModel.hidden(baseline + 1, history: pgStored))
pgSignals.hiddenAuthors = [2]
pgSignals.events = [:]
precondition(pgModel.hidden(baseline + 1, history: pgSignals))
let pgCutoff = pgHeader.minimumDay(now: 19007 * 86400.0)
precondition(pgModel.page(history: pgSignals, reserved: [], previous: [], language: 1, now: 100, minDay: pgCutoff).isEmpty)

func parseFixture(_ key: String, _ body: String) -> [PawlyGramClip] {
    let html = "<script id='__UNIVERSAL_DATA_FOR_REHYDRATION__' type='application/json'>{\"__DEFAULT_SCOPE__\":{\"\(key)\":\(body)}}</script>"
    return PawlyGramClip.parse(Data(html.utf8))
}
let hevcFormats = #"{"id":"7300000000000000002","author":{"uniqueId":"sample"},"video":{"playAddr":"https://v16-webapp-prime.tiktok.com/576.mp4","width":576,"height":1024,"bitrate":821830,"bitrateInfo":[{"Bitrate":821830,"CodecType":"h264","PlayAddr":{"Width":576,"Height":1024,"UrlList":["https://v16-webapp-prime.tiktok.com/576.mp4","https://v19-webapp-prime.tiktok.com/576.mp4"]}},{"Bitrate":777047,"CodecType":"h265_hvc1","PlayAddr":{"Width":1080,"Height":1920,"UrlList":["https://v16-webapp-prime.tiktok.com/1080.mp4","https://v19-webapp-prime.tiktok.com/1080.mp4"]}}]}}"#
let hevcFixture = parseFixture("webapp.video-detail", "{\"itemInfo\":{\"itemStruct\":\(hevcFormats)}}").first!
let hevcChoice = hevcFixture.quality(true)
precondition(hevcChoice.media.lastPathComponent == "1080.mp4")
precondition(hevcChoice.quality(false).media.lastPathComponent == "576.mp4")
let hevcMirror = hevcChoice.quality(true, excluding: [hevcChoice.media])
precondition(hevcMirror.media.host == "v19-webapp-prime.tiktok.com")
precondition(hevcMirror.quality(true, excluding: [hevcMirror.media, hevcChoice.media]).media.lastPathComponent == "576.mp4")
precondition(hevcFixture.quality(false, excluding: [hevcFixture.media]).media.host == "v19-webapp-prime.tiktok.com")
// Same document on a fresh public history response, an interrupted request,
// and an explicit restriction must take different paths.
precondition(pgHeader.matches(pgHeader, filename: "pg-manifest-201.json"))
precondition(!pgHeader.matches(pgOff, filename: "pg-manifest-201.json"))
precondition(pgHeader.toleratesInterruption(age: 22))
precondition(!pgHeader.toleratesInterruption(age: 180))
precondition(!pgHeader.toleratesInterruption(age: -1))
precondition(!pgOff.toleratesInterruption(age: 1))
precondition(pgDir.parts[0].matches(pgSnapshot))
let wrappedText = PGControl.marker + #"{"schema":3,"revision":250,"source":5885121097,"enabled":true,"reason":"","version":"13.5","build":3784,"days":90,"mandatory":true,"sha256":"\#(PGControl.digest(pgNewData))"}"#
let wrapped = PGControl.parse(wrappedText)!
precondition(PGDirectory.read(pgNewData, control: wrapped, message: 100)?.subjects?.count == 1)
let inconsistent = PGControl.parse(wrappedText.replacingOccurrences(of: "3784", with: "3785"))!
precondition(PGDirectory.read(pgNewData, control: inconsistent, message: 100) == nil)

// The only previously seen candidate becomes eligible. Negative feedback,
// hidden authors, historical samples and learned weights must survive a restart.
var replay = PGHistory()
for row in pgSnapshot.rows {
    replay.record(row.tiktokId, at: 100) { event in
        event.seen = true
        event.watched = 3
        event.liked = true
        event.seconds = 12
    }
}
let firstClip = pgSnapshot.rows[0].tiktokId
let secondClip = pgSnapshot.rows[1].tiktokId
replay.events[secondClip]?.mark = -1
replay.hiddenAuthors.insert(pgSnapshot.rows[2].author)
let otherClips = Set(pgSnapshot.rows.dropFirst(2).map { $0.tiktokId })
func replayPage(_ state: PGHistory) -> [UInt64] {
    pgModel.page(history: state, reserved: otherClips, previous: [], language: 1, now: 100).map { $0.id }
}
precondition(replayPage(replay).isEmpty)
replay.resetSeen()
var reopened = try JSONDecoder().decode(PGHistory.self, from: JSONEncoder().encode(replay))
precondition(replayPage(reopened) == [firstClip])
precondition(reopened.events[firstClip]?.points == 8 && reopened.events[firstClip]?.seconds == 12)
precondition(reopened.events[firstClip]?.seen == true && reopened.hiddenAuthors == replay.hiddenAuthors)
reopened.events[firstClip]?.saveSample(PGViewing())
precondition(replayPage(reopened).isEmpty)
precondition(PawlyGramClipOrder.pinned([10, 11, 12, 13], displayed: [11, 12]) == [11, 12, 10, 13])
precondition(PawlyGramClipOrder.pinned([10, 11, 13], displayed: [11, 12]) == [11, 10, 13])

let phone = CGRect(x: 0, y: 0, width: 393, height: 852)
let centered = PGVideoLayout.fit(CGSize(width: 1080, height: 1920), in: phone, footer: 105, centeredTop: 59)
precondition(abs(centered.width - phone.width) < 0.1 && centered.minY >= 59 && centered.minY < 70)
for source in [CGSize(width: 540, height: 1280), CGSize(width: 900, height: 900), CGSize(width: 1920, height: 1080)] {
    let box = PGVideoLayout.fit(source, in: phone, footer: 105, centeredTop: 59)
    precondition(box.minY >= 58.99 && box.maxY <= phone.maxY + 0.01 && box.width <= phone.width + 0.01)
    precondition(abs(box.midX - phone.midX) < 0.01 && abs(box.width / box.height - source.width / source.height) < 0.001)
}

let detailId = "7300000000000000002"
let another = hevcFormats.replacingOccurrences(of: detailId, with: "7300000000000000004")
let mixedPage = #"<SCRIPT type="application/json" id = '__UNIVERSAL_DATA_FOR_REHYDRATION__'>{"__DEFAULT_SCOPE__":{"webapp.foryou.video":{"itemList":[\#(another)]},"webapp.reflow.video.detail":{"itemInfo":{"itemStruct":\#(hevcFormats)}}}}</SCRIPT>"#
precondition(PawlyGramClip.parse(Data(mixedPage.utf8), requestedID: detailId).first?.id == detailId)
precondition(PawlyGramClip.parse(Data(mixedPage.utf8), requestedID: "7300000000000000099").isEmpty)
let oldPage = #"<script id="SIGI_STATE">{"ItemModule":{"\#(detailId)":\#(hevcFormats)}}</script>"#
precondition(PawlyGramClip.parse(Data(oldPage.utf8), requestedID: detailId).first?.id == detailId)
print("PawlyGram catalog recovery, replay, centered video, mixed pages, photos and CDN failover passed")
SWIFT
xcrun swift "$work/main.swift"
