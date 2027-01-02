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
    "$src/PawlyGramClipsFeed.swift" "$src/PawlyGramClipsPreview.swift" "$src/PawlyGramClipsGallery.swift" "$src/PawlyGramClipsDust.swift"
badge=submodules/Display/Source/PawlyGramSupportBadge.swift
settings=submodules/SettingsUI/Sources/PawlyGramClipsSettings.swift
art=submodules/TelegramUI/Resources/Animations
test -s "$art/PawlyGramSupporter.tgs"
test -s "$art/PawlyGramSupporter.png"
test -s "$art/PawlyGramSupporterFrames.png"
test -s "$art/PawlyGramSupportHero.png"
test -s "$art/PawlyGramSupportHeroFrames.png"
xcrun swiftc -typecheck -warnings-as-errors -target arm64-apple-ios15.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
    "$badge" "$src/PawlyGramClipsHidden.swift" "$src/PawlyGramClipsStatus.swift"
xcrun swiftc -frontend -parse \
    "$src/PawlyGramSupportSheet.swift" \
    submodules/ChatListUI/Sources/Node/ChatListItem.swift \
    submodules/TelegramUI/Components/Chat/ChatMessageForwardInfoNode/Sources/ChatMessageForwardInfoNode.swift \
    submodules/TelegramUI/Components/ChatTitleView/Sources/ChatTitleView.swift \
    submodules/TelegramUI/Components/ChatTitleView/Sources/ChatTitleComponent.swift \
    submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/ProfileScreenComponent.swift \
    submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/Settings/SettingsScreenComponent.swift \
    submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoHeaderNode.swift
chat=submodules/TelegramUI/Components/ChatControllerInteraction/Sources
xcrun swiftc -frontend -parse "$chat/ChatControllerInteraction.swift" "$chat/PawlyGramChatCovers.swift" \
    submodules/TabBarUI/Sources/TabBarContollerNode.swift submodules/TabBarUI/Sources/TabBarController.swift \
    "$src/ChatHistoryListNode.swift"
cat "$src/PawlyGramClipsRank.swift" "$src/PawlyGramClipsRules.swift" "$src/PawlyGramClipsFeed.swift" "$chat/PawlyGramCoverQueue.swift" > "$work/main.swift"
# Exercise the real serializers and registry in a disposable preferences suite.
cat >> "$work/main.swift" <<'SWIFT'

public struct AccountContext {
    struct Account { let id: Int }
    let account: Account
}
let pgSuite = "PawlyGram.tests." + UUID().uuidString
let pgDefaults = UserDefaults(suiteName: pgSuite)!
defer { pgDefaults.removePersistentDomain(forName: pgSuite) }
SWIFT
sed -n '/^public struct PawlyGramClipsSettings:/,/^private struct ClipsSettingsActions {/p' "$settings" \
    | sed '/^private struct ClipsSettingsActions {/d;s/UserDefaults.standard/pgDefaults/g' >> "$work/main.swift"
sed -n '/^public enum PawlyGramSupporters {/,/^}/p' "$badge" \
    | sed 's/UserDefaults.standard/pgDefaults/g' >> "$work/main.swift"
# Exercise the exact scope constraints without issuing any deletion or network call.
sed -n '/^private enum PawlyGramCommentScope {/,/^}/p' \
    submodules/TelegramCore/Sources/TelegramEngine/Messages/SearchMessages.swift >> "$work/main.swift"
cat >> "$work/main.swift" <<'SWIFT'
do {
    typealias Scope = PawlyGramCommentScope
    precondition(Scope.source == PGChannels.source && Scope.group != Scope.source)
    precondition(Scope.clip("https://www.tiktok.com/@demo/video/7580000000000000001"))
    precondition(Scope.clip("https://www.tiktok.com/@demo/photo/7580000000000000001"))
    precondition(!Scope.clip("https://www.tiktok.com.example.org/@demo/video/7580000000000000001"))
    precondition(!Scope.clip("Group rules"))
    precondition(Scope.root(id: 101, top: nil, reply: 5, isMine: true, sameChat: true) == 5)
    precondition(Scope.root(id: 103, top: 5, reply: 99, isMine: true, sameChat: true) == 5)
    precondition(Scope.root(id: 103, top: nil, reply: nil, isMine: true, sameChat: true) == nil)
    precondition(Scope.root(id: 103, top: 5, reply: 99, isMine: false, sameChat: true) == nil)
    precondition(Scope.root(id: 103, top: 5, reply: 99, isMine: true, sameChat: false) == nil)
    precondition(Scope.root(id: 103, top: 103, reply: 5, isMine: true, sameChat: true) == nil)
    precondition(Scope.selected(candidates: [101: 5, 103: 5, 104: 6], verified: [5]) == [101: 5, 103: 5])
    precondition(Scope.selected(candidates: [101: 5], verified: []).isEmpty)
    precondition(Scope.older(103, than: 0) && Scope.older(80, than: 103))
    precondition(!Scope.older(0, than: 0) && !Scope.older(103, than: 103) && !Scope.older(104, than: 103))
    print("PawlyGram comment ownership, clip roots and pagination passed")
}
SWIFT
# Exercise the exact RPC classification and counter model used by the app.
sed -n '/^public enum ClipReactionStatus: String {/,/^}/p' \
    submodules/TelegramCore/Sources/TelegramEngine/Messages/TelegramEngineMessages.swift >> "$work/main.swift"
sed -n '/^struct ClipHeart {/,/^}/p' "$src/PawlyGramClipsSession.swift" >> "$work/main.swift"
cat >> "$work/main.swift" <<'SWIFT'
do {
    precondition(PawlyGramCoverQueue.earlier(count: 0, oldest: 0).isEmpty)
    precondition(PawlyGramCoverQueue.earlier(count: 90, oldest: 92).isEmpty)
    precondition(PawlyGramCoverQueue.earlier(count: 90, oldest: 2) == [1, 0])
    precondition(PawlyGramCoverQueue.earlier(count: 90, oldest: 30) == [29, 28, 27, 26, 25, 24])
    let links = (0..<96).map { "cover-\($0)" }
    let nearby = ["offscreen", "offscreen-2", "offscreen-3"]
    let initial = PawlyGramCoverQueue.next(visible: [], nearby: nearby, active: [])
    precondition(initial == Array(nearby.prefix(2)))
    let first = PawlyGramCoverQueue.next(visible: [links[0], links[0], links[1], links[2]], nearby: nearby, active: Set(initial))
    precondition(first == Array(links.prefix(2)))
    var pending = links
    var running = Set<String>()
    var finished = Set<String>()
    // Both failed and successful completions must release a slot. Keep pumping
    // well beyond the old four-request and 32-image limits.
    while !pending.isEmpty {
        let next = PawlyGramCoverQueue.next(visible: pending + pending, nearby: [], active: running)
        precondition(Set(next).count == next.count && running.isDisjoint(with: next))
        running.formUnion(next)
        precondition(running.count <= 4 && running.contains(pending[0]))
        let done = pending.removeFirst()
        running.remove(done)
        finished.insert(done)
    }
    precondition(finished == Set(links) && running.isEmpty)
    let bare = "https://www.tiktok.com/@demo/video/7300000000000000099"
    precondition(PawlyGramCoverQueue.key("https://m.tiktok.com/@demo/video/7300000000000000099?a=1#title") == bare)
    precondition(PawlyGramCoverQueue.key(bare) == bare)
    precondition(PawlyGramCoverQueue.key(bare + "/?share=1") == bare)
    for visible in [true, false] {
        for allowed in [true, false] {
            for enabled in [true, false] {
                let expected = visible && allowed && enabled
                precondition(PawlyGramCoverQueue.canLoadFromTikTok(visible: visible, allowed: allowed, hasLoader: enabled) == expected)
            }
        }
    }
    let clip = PawlyGramClip(["id": "7300000000000000099", "author": ["uniqueId": "demo"],
        "video": ["playAddr": "https://v16.tiktokcdn.com/test.mp4", "cover": ["urlList": ["https://v16.tiktokcdn.com/thumb.jpeg"]]]])
    precondition(clip?.cover?.lastPathComponent == "thumb.jpeg")
    let thumb = "https://p16-common-sign.tiktokcdn-eu.com/test.jpeg"
    let postId = "7300000000000000099"
    let otherId = "7300000000000000011"
    func preview(_ values: [String: Any], requested: String) -> [URL] {
        var object = values
        object["id"] = postId
        let payload = try! JSONSerialization.data(withJSONObject: object)
        let json = String(decoding: payload, as: UTF8.self)
        let page = #"<script id="__UNIVERSAL_DATA_FOR_REHYDRATION__">{"__DEFAULT_SCOPE__":{"webapp.video-detail":{"itemInfo":{"itemStruct":\#(json)}}}}</script>"#
        return PawlyGramClip.previewCovers(Data(page.utf8), id: requested).urls
    }
    // Cover-only metadata may be usable even if the player needs a new page.
    let artwork = ["video": ["cover": thumb, "originCover": thumb]]
    precondition(preview(artwork, requested: postId).map { $0.absoluteString } == [thumb])
    precondition(preview(artwork, requested: otherId).isEmpty)
    precondition(preview(["video": ["cover": thumb], "privateItem": true], requested: postId).isEmpty)
    let gallery = ["imagePost": ["images": [["imageURL": ["urlList": [thumb]]]]]]
    precondition(preview(gallery, requested: postId).first?.absoluteString == thumb)
    precondition(PawlyGramClip.previewRedirect(URL(string: bare + "?track=1")!, image: false)?.absoluteString == bare)
    for bad in ["https://tiktok.com.other.invalid/example", "http://www.tiktok.com/@demo/video/7300000000000000099", "https://example.org/thumb.jpg"] {
        let url = URL(string: bad)!
        precondition(PawlyGramClip.previewRedirect(url, image: false) == nil)
        precondition(PawlyGramClip.previewRedirect(url, image: true) == nil)
    }
}
do {
    precondition(ClipHeart.isHeart("❤") && ClipHeart.isHeart("❤️") && !ClipHeart.isHeart("💔"))
    var chat = ClipHeart(count: 2, liked: false)
    let channel = ClipHeart(count: 55, liked: false)
    let unchanged = ClipReactionStatus.rpcError("MESSAGE_NOT_MODIFIED", code: 400)
    precondition(chat.outcome(for: true, status: unchanged) == .applied)
    let denied = ClipReactionStatus.rpcError("CHANNEL_PRIVATE", code: 400)
    precondition(channel.outcome(for: true, status: denied) == .restricted)
    precondition(ClipReactionStatus.rpcError("CHAT_WRITE_FORBIDDEN", code: 403) == .restricted)
    precondition(ClipReactionStatus.rpcError("FLOOD_WAIT_3", code: 420) == .limited)
    precondition(ClipReactionStatus.rpcError("MESSAGE_ID_INVALID", code: 400) == .unavailable)
    let lost = ClipReactionStatus.rpcError("TIMEOUT", code: 500)
    precondition(chat.outcome(for: true, status: lost) == .uncertain)
    chat.select(true)
    chat.select(true)
    precondition(chat.liked && chat.count == 3 && !channel.liked && channel.count == 55)
    precondition(chat.outcome(for: true, status: lost) == .applied)
    precondition(chat.outcome(for: true, status: denied) == .restricted)
    chat.select(false)
    chat.select(false)
    precondition(!chat.liked && chat.count == 2)
    chat.select(true)
    precondition(chat.count == 3 && chat.liked)
}
// Keep fixture-local names out of the shared catalog and chat test scope.
do {
    let primaryAccount = AccountContext(account: .init(id: 1))
    let secondaryAccount = AccountContext(account: .init(id: 2))
    let pgInitial = PawlyGramClipsSettings(context: primaryAccount)
    precondition(!pgInitial.fitVideo && pgInitial.preferHD && pgInitial.recommendations && !pgInitial.shuffle)
    var pgChanged = pgInitial
    precondition(pgInitial.showRelationships && pgInitial.showVoiceComments && pgInitial.showStickerComments)
    precondition(pgInitial.reactToShares && pgInitial.showShareNotes)
    precondition(pgInitial.chatCovers)
    precondition(pgInitial.glassTabs && pgInitial.glassActions && pgInitial.glassComments)
    precondition(pgInitial.clipsTab && pgInitial.contactsTab && !pgInitial.callsTab)
    precondition(!pgInitial.showMusic && !pgInitial.liftVideo)
    pgChanged.glassComments = false
    pgChanged.glassTabs = false
    pgChanged.glassActions = false
    pgChanged.showMusic = true
    pgChanged.liftVideo = true
    pgChanged.callsTab = true
    pgChanged.clipsTab = false
    pgChanged.contactsTab = false
    pgChanged.chatCovers = false
    pgChanged.reactToShares = false
    pgChanged.showShareNotes = false
    pgChanged.ignoredCommenters = ["441": "Test"]
    pgChanged.showRelationships = false
    pgChanged.showStickerComments = false
    pgChanged.showVoiceComments = false
    pgChanged.fitVideo = true
    pgChanged.shuffle = true
    pgChanged.recommendations = false
    pgChanged.excludedChats = ["123": "Example"]
    pgChanged.save(context: primaryAccount)
    precondition(PawlyGramClipsSettings(context: primaryAccount) == pgChanged)
    precondition(PawlyGramClipsSettings(context: secondaryAccount) == pgInitial)
    pgChanged.save(context: secondaryAccount)
    PawlyGramClipsSettings().save(context: primaryAccount)
    precondition(PawlyGramClipsSettings(context: primaryAccount) == pgInitial)
    precondition(PawlyGramClipsSettings(context: secondaryAccount) == pgChanged)
    PawlyGramSupporters.install([42, 42], revision: 81)
    PawlyGramSupporters.install([8], revision: 80)
    PawlyGramSupporters.install([-1], revision: 82)
    precondition(PawlyGramSupporters.contains(42) && !PawlyGramSupporters.contains(8))
    PawlyGramSupporters.install([], revision: 83)
    precondition(!PawlyGramSupporters.contains(42))

    var pgExcluded = PGHistory()
    pgExcluded.setHiddenCreators([7: "first", 8: "second"], hidden: true)
    pgExcluded.setHiddenTopics([3, 5], hidden: true)
    pgExcluded.setHiddenCreators([7: "first"], hidden: false)
    pgExcluded.setHiddenTopics([3], hidden: false)
    let pgExclusions = try JSONDecoder().decode(PGHistory.self, from: JSONEncoder().encode(pgExcluded))
    precondition(pgExclusions.hiddenAuthors == [8] && pgExclusions.authorNames == [8: "second"])
    precondition(pgExclusions.hiddenTags == [5])
    pgExcluded.setHiddenTopics(pgExclusions.hiddenTags, hidden: false)
    pgExcluded.setHiddenCreators(pgExclusions.authorNames, hidden: false)
    precondition(pgExcluded.hiddenTags.isEmpty && pgExcluded.hiddenAuthors.isEmpty && pgExcluded.authorNames.isEmpty)
}
print("PawlyGram settings, account separation, supporter revisions and exception lists passed")


let pgData = Data(base64Encoded: "UEdDMgIAOABlAAAAAAAAAEnSx14BAAAAEAAAAN0AAAC2cYGws/ynOYDzCiZoKYqFEUlT4nMhquTYRxXDGl+7eFt7ImlkIjoxLCJraW5kIjoiVGhlbWUiLCJuYW1lIjoiVG9waWMxIiwibmVlZHMiOltdLCJwYXJlbnRzIjpbXSwidGllciI6Mn0seyJpZCI6Miwia2luZCI6IlRoZW1lIiwibmFtZSI6IlRvcGljMiIsIm5lZWRzIjpbXSwicGFyZW50cyI6WzFdLCJ0aWVyIjoyfSx7ImlkIjozLCJraW5kIjoiVGhlbWUiLCJuYW1lIjoiVG9waWMzIiwibmVlZHMiOltdLCJwYXJlbnRzIjpbXSwidGllciI6Mn1dAQAAAAEAWqxSz05lAgAAAAAAAAABAAAAAAAAAAIAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoCAAAAAgBarFLPTmUDAAAAAAAAAAIAAAAAAAAAAwAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4SgMAAAADAFqsUs9OZQQAAAAAAAAAAwAAAAAAAAACAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKBAAAAAQAWqxSz05lBQAAAAAAAAAEAAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoFAAAABQBarFLPTmUGAAAAAAAAAAUAAAAAAAAAAgAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4SgYAAAAGAFqsUs9OZQcAAAAAAAAABgAAAAAAAAADAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKBwAAAAcAWqxSz05lAQAAAAAAAAAHAAAAAAAAAAIAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoIAAAACABarFLPTmUCAAAAAAAAAAgAAAAAAAAAAwAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4SgkAAAAJAFqsUs9OZQMAAAAAAAAACQAAAAAAAAACAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKCgAAAAoAWqxSz05lBAAAAAAAAAAKAAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoLAAAACwBarFLPTmUFAAAAAAAAAAsAAAAAAAAAAgAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4SgwAAAAMAFqsUs9OZQYAAAAAAAAADAAAAAAAAAADAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKDQAAAA0AWqxSz05lBwAAAAAAAAANAAAAAAAAAAIAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEoOAAAADgBarFLPTmUBAAAAAAAAAA4AAAAAAAAAAwAAAAAAAAAAAAAAAAAAAA8AgIfsZTUBAAI4Sg8AAAAPAFqsUs9OZQIAAAAAAAAADwAAAAAAAAACAAAAAAAAAAAAAAAAAAAADwCAh+xlNQEAAjhKEAAAABAAWqxSz05lAwAAAAAAAAAQAAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAPAICH7GU1AQACOEo=")!
let pgSnapshot = try PGSnapshot.read(pgData, source: PGChannels.source, newerThan: 100)
let pgModel = PGRanker(pgSnapshot)
let baseline: UInt64 = 7300000000000000000
var damaged = pgData
damaged[damaged.count - 1] ^= 1
let pgHash = PGControl.digest(pgData)
let pgDirectoryJSON = #"{"revision":201,"sponsors":[42],"parts":[{"bucket":0,"mid":88,"revision":101,"size":\#(pgData.count),"digest":"\#(pgHash)","first":1,"last":16,"count":16,"day":19000,"topics":[2,3]}]}"#
let pgDirectoryData = Data(pgDirectoryJSON.utf8)
let pgHeaderText = PGControl.marker + #"{"schema":3,"revision":201,"source":5885121097,"enabled":true,"reason":"","version":"13.5","build":3783,"days":7,"sha256":"\#(PGControl.digest(pgDirectoryData))"}"#
let pgHeader = PGControl.parse(pgHeaderText)!
let pgDir = PGDirectory.read(pgDirectoryData, control: pgHeader, message: 89)!
precondition(pgDir.sponsors == [42])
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
let pgReviewURL = URL(string: "https://www.tiktok.com/@demo/video/7580000000000000001")!
let pgEnvelope = "Заявки PawlyGram · №8\n\(pgReviewURL.absoluteString)\nОткрыть\n47.1.r - @demo/v/7580000000000000001\n48.2.a 28,107 @other/p/7580000000000000002"
let pgBatch = PGSubmission.parse(pgEnvelope, opened: pgReviewURL)
precondition(pgBatch?.count == 2 && pgBatch?.first?.approved == false)
precondition(pgBatch?.last?.topics == [28,107] && pgBatch?.last?.approved == true)
precondition(PGSubmission.parse(pgEnvelope + "\n47.1.r - @demo/v/7580000000000000001", opened: pgReviewURL) == nil)
precondition(PGSubmission.parse(pgEnvelope.replacingOccurrences(of: "28,107", with: "0"), opened: pgReviewURL) == nil)
precondition(PGSubmission.parse(pgEnvelope.replacingOccurrences(of: "demo/v/", with: "other/v/"), opened: pgReviewURL) == nil)
precondition(PGTopics.shared?.names.count == 89 && PGTopics.shared?.names[103] == nil)
precondition(PGTopics.shared?.search("#hotline_miami").contains(1) == true)
let pgChecks = PGTopics.shared!.classify(["desc":"#hotline_miami #ванпанчмен #грустноещп"])
precondition(pgChecks[1] != nil && pgChecks[108] != nil && pgChecks[28] != nil && pgChecks[103] == nil)
var pgMigrated = PGHistory()
pgMigrated.hiddenTags.insert(103)
pgMigrated.imported.topics = ["103": 3.0, "28": 2.0]
pgMigrated.mergeTopics(known: Set(PGTopics.shared!.names.keys))
precondition(pgMigrated.imported.topics == ["28":3.0] && pgMigrated.hiddenTags == Set<UInt16>([28]))
PGTopics.install(pgSubjects, revision: pgNew.revision)
precondition(PGTopics.shared?.search("#cars") == [999])
precondition(PGTopics.shared?.names[101] == nil)
var pgSample = PGRepostSummary()
pgSample.analyze(["id":"7300000000000000002", "desc":"#fyp#cars"], topics: PGTopics.shared!)
precondition(pgSample.interests.topics["999"] != nil)
let pgBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
let pgTall = PGVideoLayout.smart(CGSize(width: 1080, height: 1920), in: pgBounds, top: 47, footer: 83)
let pgWide = PGVideoLayout.smart(CGSize(width: 1920, height: 1080), in: pgBounds, top: 47, footer: 83)
precondition(abs(pgTall.midY - 404) < 0.1 && abs(pgTall.width - 390) < 0.1 && pgTall.maxY < 761)
precondition(abs(pgWide.width - 390) < 0.1 && abs(pgWide.midY - 404) < 0.1)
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
do {
    var likedHistory = replay
    likedHistory.events[firstClip]?.liked = true
    likedHistory.events[firstClip]?.seen = false
    precondition(replayPage(likedHistory).isEmpty)
    likedHistory.events[firstClip]?.seen = true
    likedHistory.resetSeen()
    precondition(replayPage(likedHistory).isEmpty)
    var impressions = PGHistory()
    for _ in 0..<24 {
        let nextPicks = pgModel.page(history: impressions, reserved: [], previous: [], language: 1, now: 100)
        guard let next = nextPicks.first else { fatalError("Missing refresh candidate") }
        precondition(next.id != impressions.recentDisplays?.last)
        impressions.noteDisplay(next.id)
    }
    precondition((impressions.recentDisplays ?? []).count <= 12)
}
var reopened = try JSONDecoder().decode(PGHistory.self, from: JSONEncoder().encode(replay))
precondition(replayPage(reopened) == [firstClip])
precondition(reopened.events[firstClip]?.points == 3 && reopened.events[firstClip]?.seconds == 12)
precondition(reopened.events[firstClip]?.seen == true && reopened.hiddenAuthors == replay.hiddenAuthors)
reopened.events[firstClip]?.saveSample(PGViewing())
precondition(replayPage(reopened).isEmpty)
precondition(reopened.events[firstClip]?.earlierViews == 1 && reopened.events[firstClip]?.earlierFinishes == 1)
precondition(reopened.events[firstClip]?.liked == false && reopened.events[firstClip]?.seconds == 0)

// An explicit topic spans multiple Telegram reads, including child topics,
// watched clips and likes. A short grid must fetch even without a scroll.
do {
    let rows = pgSnapshot.rows.map { row in
        PGSnapshot.Row(mid: row.mid, tiktokId: row.tiktokId, author: row.author,
            sound: 9, tags: [2], duration: row.duration, created: row.created,
            popularity: row.popularity, language: row.language, photo: row.photo,
            flags: row.flags, day: row.day)
    }
    let catalog = PGSnapshot(revision: pgSnapshot.revision, source: pgSnapshot.source,
        tags: pgSnapshot.tags, rows: rows, byTikTokId: pgSnapshot.byTikTokId,
        byteCount: pgSnapshot.byteCount, fileDigest: pgSnapshot.fileDigest, latestDay: pgSnapshot.latestDay)
    let model = PGRanker(catalog)
    var state = PGHistory()
    for row in rows { state.record(row.tiktokId, at: 100) { $0.liked = true; $0.seen = true } }
    for match in [PGRanker.Scope.Match.topic(1), .topic(2), .sound(9)] {
        let selection = PGRanker.Scope(match: match, title: "Test")
        let first = model.matching(selection, history: state, reserved: [], minDay: 19000)
        let second = model.matching(selection, history: state, reserved: Set(first), minDay: 19000)
        precondition(first.count == 10 && second.count == 6)
        precondition(first + second == rows.map { $0.tiktokId })
        precondition(model.matching(selection, history: state, reserved: Set(first + second), minDay: 19000).isEmpty)
        precondition(model.matching(selection, history: state, reserved: [], minDay: 19001).isEmpty)
    }
    state.hiddenTags = [1]
    let child = PGRanker.Scope(match: .topic(2), title: "Test")
    precondition(model.matching(child, history: state, reserved: [], minDay: 0).isEmpty)
    typealias Scope = PGRanker.Scope
    precondition(Scope.needsMore(loaded: 4, lastVisible: 3, loading: false, finished: false, failed: false))
    precondition(Scope.needsMore(loaded: 15, lastVisible: 10, loading: false, finished: false, failed: false))
    precondition(!Scope.needsMore(loaded: 15, lastVisible: 8, loading: false, finished: false, failed: false))
    precondition(!Scope.needsMore(loaded: 15, lastVisible: nil, loading: false, finished: false, failed: false))
    precondition(!Scope.needsMore(loaded: 15, lastVisible: 14, loading: true, finished: false, failed: false))
    precondition(!Scope.needsMore(loaded: 15, lastVisible: 14, loading: false, finished: true, failed: false))
    precondition(!Scope.needsMore(loaded: 15, lastVisible: 14, loading: false, finished: false, failed: true))
}

// Diversity still applies in a small catalog where every author is the same.
let soundRows = pgSnapshot.rows.enumerated().map { i, row in
    PGSnapshot.Row(mid: row.mid, tiktokId: row.tiktokId, author: 1, sound: UInt64(i % 2 + 1), tags: row.tags,
        duration: row.duration, created: row.created, popularity: row.popularity, language: row.language,
        photo: row.photo, flags: row.flags, day: row.day)
}
let soundCatalog = PGSnapshot(revision: pgSnapshot.revision, source: pgSnapshot.source, tags: pgSnapshot.tags,
    rows: soundRows, byTikTokId: pgSnapshot.byTikTokId, byteCount: pgSnapshot.byteCount,
    fileDigest: pgSnapshot.fileDigest, latestDay: pgSnapshot.latestDay)
let soundsRanker = PGRanker(soundCatalog)
do {
    let scope = PGRanker.Scope(match: .sound(1), title: "Test")
    let matches = soundsRanker.matching(scope, history: PGHistory(), reserved: [], minDay: 0)
    precondition(matches.count == 8)
    precondition(matches.allSatisfy { soundRows[soundCatalog.byTikTokId[$0]!].sound == 1 })
    precondition(soundsRanker.matching(scope, history: PGHistory(), reserved: Set(matches), minDay: 0).isEmpty)
    var state = PGHistory()
    state.record(matches[0], at: 100) { $0.liked = true; $0.seen = true }
    precondition(soundsRanker.matching(scope, history: state, reserved: [], minDay: 0).contains(matches[0]))
    state.hiddenAuthors = [1]
    precondition(soundsRanker.matching(scope, history: state, reserved: [], minDay: 0).isEmpty)
    let byTopic = PGRanker.Scope(match: .topic(2), title: "Topic")
    let topic = soundsRanker.matching(byTopic, history: PGHistory(), reserved: [], minDay: 0)
    precondition(!topic.isEmpty && topic.count <= 10)
    precondition(topic.allSatisfy { soundRows[soundCatalog.byTikTokId[$0]!].tags.contains(2) || soundsRanker.weights($0)?[2] != nil })
    precondition(soundsRanker.matching(byTopic, history: PGHistory(), reserved: [], minDay: 65536).isEmpty)
    precondition(PGModerationTarget.matches("@name [123456] отправил(а) ссылку.\nДо 01.01.2027", account: 123456))
    precondition(PGModerationTarget.matches("@name [\u{60}123456\u{60}] link", account: 123456))
    precondition(!PGModerationTarget.matches("@name [123456] ссылка [23456]", account: 23456))
    precondition(!PGModerationTarget.matches("@name отправил ссылку\n[123456]", account: 123456))
    precondition(!PGModerationTarget.matches("@test [1234567]", account: 123456))
}
do {
    var listening = PGHistory()
    listening.record(soundRows[0].tiktokId, at: 100) { $0.liked = true }
    listening.record(soundRows[1].tiktokId, at: 100) { $0.mark = -1 }
    let learned = soundsRanker.learn(listening, now: 100)
    precondition((learned.sounds[1] ?? 0) > 0 && (learned.sounds[2] ?? 0) < 0)
    precondition((learned.authors[1] ?? 0) < 0)
    let available = soundsRanker.page(history: listening, reserved: [], previous: [], language: 1, now: 100)
    precondition(!available.contains { $0.id == soundRows[0].tiktokId || $0.id == soundRows[1].tiktokId })
}
let soundPage = soundsRanker.page(history: PGHistory(), reserved: [], previous: [], language: 1, now: 100).map { $0.id }
let soundEnd = soundsRanker.page(history: PGHistory(), reserved: Set(soundPage), previous: soundPage, language: 1, now: 100).map { $0.id }
precondition(soundPage.count == 10 && soundEnd.count == 6 && Set(soundPage + soundEnd).count == 16)
let soundOrder = (soundPage + soundEnd).map { soundRows[soundCatalog.byTikTokId[$0]!].sound }
for i in 1..<soundOrder.count { precondition(soundOrder[i] != soundOrder[i - 1]) }

func audioClip(_ id: String, _ music: String, _ verified: Bool) -> PawlyGramClip {
    PawlyGramClip(["id": id, "author": ["uniqueId": "sample", "verified": verified],
                   "music": ["id": music], "video": ["playAddr": "https://v16.tiktokcdn.com/test.mp4"]])!
}
var fromNetwork = [audioClip("7300000000000000001", "111", true), audioClip("7300000000000000002", "111", false),
                   audioClip("7300000000000000003", "222", false)]
PawlyGramClipOrder.spaceSounds(&fromNetwork, fixed: 1)
precondition(fromNetwork[0].verified && !fromNetwork[1].verified)
precondition(fromNetwork.compactMap { $0.musicId } == ["111", "222", "111"])
precondition(PawlyGramClipOrder.pinned([10, 11, 12, 13], displayed: [11, 12]) == [11, 12, 10, 13])
precondition(PawlyGramClipOrder.pinned([10, 11, 13], displayed: [11, 12]) == [11, 10, 13])

let phone = CGRect(x: 0, y: 0, width: 393, height: 852)
do {
    func top(_ y: CGFloat, _ panel: CGFloat, large: Bool = false) -> CGFloat? {
        PGVideoLayout.sheetTop(measured: y, panelHeight: panel, windowHeight: phone.height,
            safeTop: 59, safeBottom: 34, fraction: 0.67, expanded: large)
    }
    precondition(top(325, 520) == 325)
    precondition(top(0, 527) == 325)
    let fallback = top(0, phone.height)!
    precondition(fallback > 300 && fallback < 325)
    precondition(top(0, phone.height, large: true) == nil)
    precondition(top(110, 742, large: true) == nil)
    precondition(top(.nan, 500) == nil)
    for screen in [phone, CGRect(x: 0, y: 0, width: 320, height: 568), CGRect(x: 0, y: 0, width: 820, height: 1180)] {
        let edge = screen.height * 0.38
        let lifted = PGVideoLayout.aboveComments(in: screen, sheetTop: edge, safeTop: 59)
        let frame = lifted.frame!
        precondition(lifted.opacity == 0 && frame.minY == 59 && abs(frame.maxY - edge + 6) < 0.01)
        precondition(frame.width == screen.width && frame.height > 0)
        let restored: [CGFloat?] = [nil, 0, 60, screen.height, screen.height + 10]
        for y in restored {
            let normal = PGVideoLayout.aboveComments(in: screen, sheetTop: y, safeTop: 59)
            precondition(normal.frame == nil && normal.opacity == 1)
        }
    }
}
precondition(PGVideoLayout.canFill(CGSize(width: 1080, height: 1920), in: phone))
for size in [CGSize(width: 1920, height: 1080), CGSize(width: 720, height: 720), CGSize(width: 576, height: 1256)] {
    precondition(!PGVideoLayout.canFill(size, in: phone))
}
let recording = CGSize(width: 576, height: 1256)
let display = PGVideoLayout.smart(recording, in: phone, top: 59, footer: 83)
precondition(abs(display.width - phone.width) < 0.01 && display.minY <= 0 && display.maxY >= 852)
let landscape = PGVideoLayout.smart(CGSize(width: 922, height: 720), in: phone, top: 59, footer: 83)
precondition(abs(landscape.midY - 414) < 0.01 && abs(landscape.width - phone.width) < 0.01)
for screen in [phone, pgBounds, CGRect(x: 0, y: 0, width: 375, height: 667), CGRect(x: 0, y: 0, width: 844, height: 390)] {
    for source in [recording, CGSize(width: 540, height: 1280), CGSize(width: 900, height: 900), CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920)] {
        let box = PGVideoLayout.smart(source, in: screen, top: 59, footer: 83)
        precondition(abs(box.midX - screen.midX) < 0.01 && abs(box.width / box.height - source.width / source.height) < 0.001)
        let visible = box.intersection(screen)
        precondition(visible.width * visible.height / (box.width * box.height) >= 0.96999)
        if source.width >= source.height { precondition(abs(visible.height - box.height) < 0.01 && abs(visible.width - box.width) < 0.01) }
    }
}
precondition(PGVideoLayout.smart(.zero, in: phone, top: 0, footer: 0) == phone)
precondition(PGVideoLayout.speedEdge(CGPoint(x: 15, y: 620), in: phone))
precondition(PGVideoLayout.speedEdge(CGPoint(x: 350, y: 420), in: phone))
precondition(!PGVideoLayout.speedEdge(CGPoint(x: phone.midX, y: 200), in: phone))

let detailId = "7300000000000000002"
let pgShareA = hevcFixture.link
let pgShareB = URL(string: "https://vm.tiktok.com/ABCD1234/")!
let pgShareText = "🐶 мы\n\n\(pgShareA.absoluteString)/?lang=ru\n  смотри \n\(pgShareB.absoluteString)"
precondition(PawlyGramClip.firstPost(in: pgShareText) == pgShareA)
precondition(PawlyGramClip.shareNote(in: pgShareText) == "🐶 мы\nсмотри")
precondition(PawlyGramClip.shareNote(in: pgShareB.absoluteString) == nil)
precondition(PawlyGramClip.shareNote(in: "\(pgShareB.absoluteString)\n??") == "??")
precondition(PawlyGramClip.firstPost(in: "https://vm.tiktok.com.other.site/ABCD1234/") == nil)
precondition(PawlyGramClip.firstPost(in: "https://example.org/https://vm.tiktok.com/ABCD1234/") == nil)
precondition(hevcFixture.matches(channelLink: pgShareA, sharedLink: pgShareB, knownId: nil))
precondition(hevcFixture.matches(channelLink: pgShareB, sharedLink: pgShareA, knownId: detailId))
precondition(!hevcFixture.matches(channelLink: pgShareB, sharedLink: pgShareA, knownId: "7300000000000000003"))

// Allow identical links in distinct messages. A later, faster result may
// not jump over the neighbour that the user just swiped towards.
var pgChat = PGChatWindow()
pgChat.append("room.41", pgShareA)
pgChat.append("room.41", pgShareA)
pgChat.append("room.42", pgShareA)
pgChat.append("room.43", pgShareB)
let pgPending = pgChat.plan(limit: 3, skipped: []) { $0 == pgShareB }
precondition(pgPending.visible.isEmpty && pgPending.requests == [pgShareA] && !pgPending.needsPage)
let pgReady = pgChat.plan(limit: 4, skipped: []) { _ in true }
precondition(pgReady.visible.map { $0.key } == ["room.41", "room.42", "room.43"] && pgReady.needsPage)
let pgLimited = pgChat.plan(limit: 1, skipped: []) { _ in true }
precondition(pgLimited.visible.count == 1 && !pgLimited.needsPage)
let pgOmitted = pgChat.plan(limit: 3, skipped: [pgShareB]) { _ in true }
precondition(pgOmitted.skippedTail && pgOmitted.visible.count == 2 && pgOmitted.needsPage)
let pgOther = pgChat.plan(limit: 3, skipped: [pgShareA]) { _ in true }
precondition(!pgOther.skippedTail && pgOther.visible.first?.key == "room.43")

// A top-level HD playAddr, a single-stream clip, and a bitrate-only clip
// must all survive toggling back and forth without a new metadata request.
let pgHDMain = hevcFormats.replacingOccurrences(of: #""playAddr":"https://v16-webapp-prime.tiktok.com/576.mp4","width":576,"height":1024"#, with: #""playAddr":"https://v16-webapp-prime.tiktok.com/1080.mp4","width":1080,"height":1920"#)
let pgDual = parseFixture("webapp.video-detail", "{\"itemStruct\":\(pgHDMain)}").first!
let pgSD = pgDual.quality(false)
let pgBackup = pgSD.quality(false, excluding: [pgSD.media])
precondition(pgSD.media.lastPathComponent == "576.mp4" && pgBackup.media.host == "v19-webapp-prime.tiktok.com")
precondition(pgSD.quality(true).media.lastPathComponent == "1080.mp4")
precondition(pgSD.quality(false, excluding: [pgSD.media, pgBackup.media]).media.lastPathComponent == "1080.mp4")
let pgOnly = #"{"id":"7300000000000000002","author":{"uniqueId":"sample"},"video":{"PlayAddr":{"URLList":["https://v16-webapp-prime.tiktok.com/one.mp4"]}}}"#
let pgSoundMeta = pgOnly.replacingOccurrences(of: #""video":{"#, with: #""music":{"id":"888","title":"Test","authorName":"Demo","coverThumb":"https://v1.tiktokcdn.com/cover.jpg"},"video":{"#)
let pgWithMusic = parseFixture("webapp.video-detail", "{\"itemStruct\":\(pgSoundMeta)}").first!
precondition(pgWithMusic.musicId == "888" && pgWithMusic.musicArtist == "Demo" && pgWithMusic.musicTitle == "Test")
precondition(pgWithMusic.musicCover?.lastPathComponent == "cover.jpg" && pgWithMusic.audioAlternatives.isEmpty)
precondition(!pgSD.audioAlternatives.contains(pgSD.media) && pgSD.audioAlternatives.first?.lastPathComponent == "1080.mp4")
let pgOne = parseFixture("webapp.video-detail", "{\"itemStruct\":\(pgOnly)}").first!
precondition(pgOne.quality(false).quality(true).media == pgOne.media)
let pgNoPrimary = hevcFormats.replacingOccurrences(of: #""playAddr":"https://v16-webapp-prime.tiktok.com/576.mp4","#, with: "")
let pgVariants = parseFixture("webapp.video-detail", "{\"itemStruct\":\(pgNoPrimary)}").first!
precondition(pgVariants.quality(false).media.lastPathComponent == "576.mp4" && pgVariants.quality(true).media.lastPathComponent == "1080.mp4")
// Some pages report bitrate but no dimensions. Toggling HD off must
// restore playAddr and use its mirror before trying a higher bitrate.
let pgUnscaled = #"{"id":"7300000000000000002","author":{"uniqueId":"sample"},"video":{"playAddr":"https://v16.tiktok.com/normal.mp4","bitrateInfo":[{"Bitrate":5000,"playAddr":{"urlList":["https://v16.tiktok.com/high.mp4"]}},{"Bitrate":1000,"playAddr":{"urlList":["https://v16.tiktok.com/normal.mp4","https://v19.tiktok.com/normal.mp4"]}},{"Bitrate":400,"playAddr":"https://v16.tiktok.com/low.mp4"}]}}"#
let pgDefault = parseFixture("webapp.video-detail", "{\"itemStruct\":\(pgUnscaled)}").first!
let pgBest = pgDefault.quality(true)
let pgNormal = pgBest.quality(false)
let pgMirror = pgNormal.quality(false, excluding: [pgNormal.media])
precondition(pgBest.media.lastPathComponent == "high.mp4")
precondition(pgNormal.media == pgDefault.media && pgNormal.media.lastPathComponent == "normal.mp4")
precondition(pgMirror.media.host == "v19.tiktok.com" && pgMirror.media.lastPathComponent == "normal.mp4")
precondition(pgMirror.quality(false, excluding: [pgNormal.media, pgMirror.media]).media == pgBest.media)
let pgBitratesOnly = pgUnscaled.replacingOccurrences(of: #""playAddr":"https://v16.tiktok.com/normal.mp4","#, with: "")
let pgNoSizes = parseFixture("webapp.video-detail", "{\"itemStruct\":\(pgBitratesOnly)}").first!
precondition(pgNoSizes.quality(true).media.lastPathComponent == "high.mp4")
precondition(pgNoSizes.quality(true).quality(false).media.lastPathComponent == "low.mp4")

let pgNoItem = #"<script id="__UNIVERSAL_DATA_FOR_REHYDRATION__">{"__DEFAULT_SCOPE__":{"webapp.video-detail":{"statusCode":10216}}}</script>"#
do {
    let samples: [(String, [String])] = [
        ("🐶 #клипы и #Paw_2 не#тег #love#fyp#кот #cafe\u{301}#123", ["#клипы", "#Paw_2", "#тег", "#love", "#fyp", "#кот", "#cafe\u{301}", "#123"]),
        ("written characters#thesopranos #glitchcore", ["#thesopranos", "#glitchcore"]),
        ("🐶привет#кино#друзья_2!#夏", ["#кино", "#друзья_2", "#夏"]),
        ("🔥#cafe\u{301} #42 #hi👋", ["#cafe\u{301}", "#42", "#hi"]),
        ("C# и #, ## 🐾", [])
    ]
    for (sample, expected) in samples {
        let tags = PawlyGramClip.hashtags(in: sample).map { (sample as NSString).substring(with: $0) }
        precondition(tags == expected, "Hashtag regression in \(sample): expected \(expected), got \(tags)")
    }
}
let pgError = PawlyGramClip.readPage(Data(pgNoItem.utf8), requestedID: detailId)
precondition(pgError.clips.isEmpty && pgError.issue.contains("10216") && pgError.providerCode == 10216)
precondition(PawlyGramClip.missingDelay(first: pgError.providerCode, second: pgError.providerCode) == 180)
precondition(PawlyGramClip.missingDelay(first: 10231, second: 10204) == 60)
precondition(PawlyGramClip.missingDelay(first: nil, second: nil) == 60)
precondition(PawlyGramClip.missingDelay(first: 0, second: 0) == 60)
let another = hevcFormats.replacingOccurrences(of: detailId, with: "7300000000000000004")
let mixedPage = #"<SCRIPT type="application/json" id = '__UNIVERSAL_DATA_FOR_REHYDRATION__'>{"__DEFAULT_SCOPE__":{"webapp.foryou.video":{"itemList":[\#(another)]},"webapp.reflow.video.detail":{"itemInfo":{"itemStruct":\#(hevcFormats)}}}}</SCRIPT>"#
precondition(PawlyGramClip.parse(Data(mixedPage.utf8), requestedID: detailId).first?.id == detailId)
precondition(PawlyGramClip.parse(Data(mixedPage.utf8), requestedID: "7300000000000000099").isEmpty)
let oldPage = #"<script id="SIGI_STATE">{"ItemModule":{"\#(detailId)":\#(hevcFormats)}}</script>"#
precondition(PawlyGramClip.parse(Data(oldPage.utf8), requestedID: detailId).first?.id == detailId)
print("PawlyGram catalog recovery, replay, shared messages, smart layout, HD/SD failover, mixed pages and photos passed")
SWIFT
xcrun swift "$work/main.swift"
