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
print("PawlyGram manifest, preferences, photo completion, HEVC and CDN failover passed")
SWIFT
xcrun swift "$work/main.swift"
