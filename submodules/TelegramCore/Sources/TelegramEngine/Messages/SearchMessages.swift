import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit


public enum SearchMessagesLocation: Equatable {
    case general(scope: TelegramSearchPeersScope, groupId: PeerGroupId?, tags: MessageTags?, minDate: Int32?, maxDate: Int32?, folderId: Int32?, communityId: PeerId?)
    case peer(peerId: PeerId, fromId: PeerId?, tags: MessageTags?, reactions: [MessageReaction.Reaction]?, threadId: Int64?, minDate: Int32?, maxDate: Int32?)
    case sentMedia(tags: MessageTags?)
}

private struct SearchMessagesPeerState: Equatable {
    let messages: [Message]
    let readStates: [PeerId: CombinedPeerReadState]
    let threadInfo: [MessageId: MessageHistoryThreadData]
    let totalCount: Int32
    let completed: Bool
    let nextRate: Int32?
    
    static func ==(lhs: SearchMessagesPeerState, rhs: SearchMessagesPeerState) -> Bool {
        if lhs.totalCount != rhs.totalCount {
            return false
        }
        if lhs.completed != rhs.completed {
            return false
        }
        if lhs.messages.count != rhs.messages.count {
            return false
        }
        for i in 0 ..< lhs.messages.count {
            if lhs.messages[i].id != rhs.messages[i].id {
                return false
            }
        }
        if lhs.nextRate != rhs.nextRate {
            return false
        }
        return true
    }
}

public struct SearchMessagesResult: Equatable {
    // A failed anchored request must not be interpreted as the end of a conversation.
    var clipPageUnavailable = false
    public let messages: [Message]
    public let threadInfo: [MessageId: MessageHistoryThreadData]
    public let readStates: [PeerId: CombinedPeerReadState]
    public let totalCount: Int32
    public let completed: Bool
    
    public init(messages: [Message], readStates: [PeerId: CombinedPeerReadState], threadInfo:[MessageId : MessageHistoryThreadData], totalCount: Int32, completed: Bool) {
        self.messages = messages
        self.threadInfo = threadInfo
        self.readStates = readStates
        self.totalCount = totalCount
        self.completed = completed
    }
    
    public static func ==(lhs: SearchMessagesResult, rhs: SearchMessagesResult) -> Bool {
        if lhs.messages.count != rhs.messages.count {
            return false
        }
        for i in 0 ..< lhs.messages.count {
            if lhs.messages[i].index != rhs.messages[i].index {
                return false
            }
            if lhs.messages[i].stableVersion != rhs.messages[i].stableVersion {
                return false
            }
        }
        return true
    }
}

public struct SearchMessagesState: Equatable {
    fileprivate let main: SearchMessagesPeerState
    fileprivate let additional: SearchMessagesPeerState?
}

private func mergedState(transaction: Transaction, seedConfiguration: SeedConfiguration, accountPeerId: PeerId, state: SearchMessagesPeerState?, result: Api.messages.Messages?) -> SearchMessagesPeerState? {
    guard let result = result else {
        return state
    }
    let messages: [Api.Message]
    let chats: [Api.Chat]
    let users: [Api.User]
    let totalCount: Int32
    let nextRate: Int32?
    switch result {
        case let .channelMessages(channelMessagesData):
            let (_, _, count, _, apiMessages, apiTopics, apiChats, apiUsers) = (channelMessagesData.flags, channelMessagesData.pts, channelMessagesData.count, channelMessagesData.offsetIdOffset, channelMessagesData.messages, channelMessagesData.topics, channelMessagesData.chats, channelMessagesData.users)
            messages = apiMessages
            let _ = apiTopics
            chats = apiChats
            users = apiUsers
            totalCount = count
            nextRate = nil
        case let .messages(messagesData):
            let (apiMessages, _, apiChats, apiUsers) = (messagesData.messages, messagesData.topics, messagesData.chats, messagesData.users)
            messages = apiMessages
            chats = apiChats
            users = apiUsers
            totalCount = Int32(messages.count)
            nextRate = nil
        case let .messagesSlice(messagesSliceData):
            let (_, count, apiNextRate, _, _, apiMessages, _, apiChats, apiUsers) = (messagesSliceData.flags, messagesSliceData.count, messagesSliceData.nextRate, messagesSliceData.offsetIdOffset, messagesSliceData.searchFlood, messagesSliceData.messages, messagesSliceData.topics, messagesSliceData.chats, messagesSliceData.users)
            messages = apiMessages
            chats = apiChats
            users = apiUsers
            totalCount = count
            nextRate = apiNextRate
        case let .messagesNotModified(messagesNotModifiedData):
            let _ = messagesNotModifiedData.count
            messages = []
            chats = []
            users = []
            totalCount = 0
            nextRate = nil
    }
    
    var peers: [PeerId: Peer] = [:]
    
    for user in users {
        if let user = TelegramUser.merge(transaction.getPeer(user.peerId) as? TelegramUser, rhs: user) {
            peers[user.id] = user
        }
    }
    
    for chat in chats {
        if let groupOrChannel = parseTelegramGroupOrChannel(chat: chat) {
            peers[groupOrChannel.id] = groupOrChannel
        }
    }
    
    var peerIdsSet: Set<PeerId> = Set()
    var readStates: [PeerId: CombinedPeerReadState] = [:]
    var threadInfo: [MessageId : MessageHistoryThreadData] = [:]
    if let state = state {
        threadInfo = state.threadInfo
    }
    
    var renderedMessages: [Message] = []
    for message in messages {
        var peerIsForum = false
        if let peerId = message.peerId, let peer = peers[peerId], peer.isForumOrMonoForum {
            peerIsForum = true
        }
        if let message = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: peerIsForum) {
            var associatedThreadInfo: Message.AssociatedThreadInfo?
            if let threadId = message.threadId, let threadInfo = transaction.getMessageHistoryThreadInfo(peerId: message.id.peerId, threadId: threadId) {
                associatedThreadInfo = seedConfiguration.decodeMessageThreadInfo(threadInfo.data)
            }
            if let renderedMessage = locallyRenderedMessage(message: message, peers: peers, associatedThreadInfo: associatedThreadInfo) {
                let peerId = renderedMessage.id.peerId
                renderedMessages.append(renderedMessage)
                peerIdsSet.insert(peerId)
                for attribute in renderedMessage.attributes {
                    if let attribute = attribute as? ReplyMessageAttribute {
                        if let threadMessageId = attribute.threadMessageId {
                            let threadId = Int64(threadMessageId.id)
                            if let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) {
                                threadInfo[renderedMessage.id] = data
                                break
                            }
                        }
                    }
                }
            }
        }
    }
    
    for peerId in peerIdsSet {
        if let readState = transaction.getCombinedPeerReadState(peerId) {
            readStates[peerId] = readState
        }
    }
    
    renderedMessages.sort(by: { lhs, rhs in
        return lhs.index > rhs.index
    })
        
    let completed = renderedMessages.isEmpty || renderedMessages.count == totalCount
    if let previous = state {
        var currentIds = Set<MessageId>()
        var mergedMessages: [Message] = []
        for message in previous.messages {
            if currentIds.contains(message.id) {
                continue
            }
            currentIds.insert(message.id)
            mergedMessages.append(message)
        }
        for message in renderedMessages {
            if currentIds.contains(message.id) {
                continue
            }
            currentIds.insert(message.id)
            mergedMessages.append(message)
        }
        mergedMessages.sort(by: { lhs, rhs in
            return lhs.index > rhs.index
        })
        return SearchMessagesPeerState(messages: mergedMessages, readStates: readStates, threadInfo: threadInfo, totalCount: completed ? Int32(mergedMessages.count) : totalCount, completed: completed, nextRate: nextRate)
    } else {
        return SearchMessagesPeerState(messages: renderedMessages, readStates: readStates, threadInfo: threadInfo, totalCount: completed ? Int32(renderedMessages.count) : totalCount, completed: completed, nextRate: nextRate)
    }
}

// PawlyGram: the scope is fixed. Never accept peer or message ids from a link,
// a bot, a local preference or a submitted manifest.
private enum PawlyGramCommentScope {
    static let source: Int64 = 5885121097
    static let group: Int64 = 5650704347

    static func clip(_ text: String) -> Bool {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return link.range(of: #"^https://(?:www\.)?tiktok\.com/@[A-Za-z0-9._]{1,64}/(?:video|photo)/[0-9]{12,24}/?$"#, options: .regularExpression) != nil
    }

    static func root(id: Int32, top: Int32?, reply: Int32?, isMine: Bool, sameChat: Bool) -> Int32? {
        guard isMine, sameChat, let key = top ?? reply, key > 0, key < id else { return nil }
        return key
    }

    static func older(_ id: Int32, than offset: Int32) -> Bool {
        id > 0 && (offset == 0 || id < offset)
    }

    static func selected(candidates: [Int32: Int32], verified: Set<Int32>) -> [Int32: Int32] {
        candidates.filter { verified.contains($0.value) }
    }
}
// End PawlyGram comment scope

/// One read-only page. The ids and account binding cannot be supplied by UI code.
public struct PawlyGramCommentPage {
    fileprivate let owner: PeerId
    fileprivate let accessHash: Int64
    fileprivate let targets: [Int32: Int32]
    public let checked: Int
    public let unresolved: Int
    public let nextOffset: Int32?
    public var count: Int { targets.count }
}

private enum PawlyGramDiscussion {
    static let source = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(PawlyGramCommentScope.source))
    static let group = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(PawlyGramCommentScope.group))

    static func channel(_ hash: Int64) -> Api.InputChannel {
        .inputChannel(.init(channelId: PawlyGramCommentScope.group, accessHash: hash))
    }

    static func lookup(_ account: Account) -> Signal<Int64?, NoError> {
        // Works on a new device without a locally cached chat or a Clips session.
        return account.network.request(Api.functions.contacts.resolveUsername(flags: 0, username: "pawlygramvideos", referer: nil), automaticFloodWait: false)
        |> mapToSignal { result -> Signal<Int64?, MTRpcError> in
            guard case let .resolvedPeer(value) = result, value.peer.peerId == source else { return .single(nil) }
            for chat in value.chats {
                guard case let .channel(info) = chat, info.id == PawlyGramCommentScope.source,
                      let hash = info.accessHash else { continue }
                let input = Api.InputChannel.inputChannel(.init(channelId: PawlyGramCommentScope.source, accessHash: hash))
                return account.network.request(Api.functions.channels.getFullChannel(channel: input), automaticFloodWait: false)
                |> map { response -> Int64? in
                    guard case let .chatFull(full) = response,
                          case let .channelFull(link) = full.fullChat,
                          link.linkedChatId == PawlyGramCommentScope.group else { return nil }
                    for other in full.chats {
                        if case let .channel(c) = other, c.id == PawlyGramCommentScope.group, let access = c.accessHash {
                            return access
                        }
                    }
                    return nil
                }
            }
            return .single(nil)
        }
        |> `catch` { _ -> Signal<Int64?, NoError> in .single(nil) }
    }

    static func messages(_ value: Api.messages.Messages) -> [Api.Message]? {
        switch value {
        case let .channelMessages(x): return x.messages
        case let .messages(x): return x.messages
        case let .messagesSlice(x): return x.messages
        case .messagesNotModified: return nil
        }
    }

    static func read(_ account: Account, hash: Int64, ids: Set<Int32>) -> Signal<[Api.Message]?, NoError> {
        guard !ids.isEmpty else { return .single([]) }
        guard ids.count <= 100, ids.allSatisfy({ $0 > 0 }) else { return .single(nil) }
        let keys = ids.sorted().map { Api.InputMessage.inputMessageID(.init(id: $0)) }
        return account.network.request(Api.functions.channels.getMessages(channel: channel(hash), id: keys), automaticFloodWait: false)
        |> map { messages($0) }
        |> `catch` { _ -> Signal<[Api.Message]?, NoError> in .single(nil) }
    }

    static func target(_ item: Api.Message, owner: PeerId) -> (Int32, Int32)? {
        guard case let .message(m) = item, m.peerId.peerId == group,
              let reply = m.replyTo, case let .messageReplyHeader(header) = reply,
              let root = PawlyGramCommentScope.root(id: m.id, top: header.replyToTopId, reply: header.replyToMsgId,
                  isMine: m.fromId?.peerId == owner,
                  sameChat: header.replyToPeerId == nil || header.replyToPeerId?.peerId == group) else { return nil }
        return (m.id, root)
    }

    static func isRoot(_ item: Api.Message) -> Int32? {
        guard case let .message(m) = item, m.peerId.peerId == group, m.fromId?.peerId == source,
              let forward = m.fwdFrom, case let .messageFwdHeader(f) = forward,
              f.fromId?.peerId == source, (f.channelPost ?? 0) > 0,
              PawlyGramCommentScope.clip(m.message) else { return nil }
        return m.id
    }
}

public extension TelegramEngine.Messages {
    func pawlyGramCommentPage(after previous: PawlyGramCommentPage?) -> Signal<PawlyGramCommentPage?, NoError> {
        let account = self.account
        let offset: Int32
        let lookup: Signal<Int64?, NoError>
        if let previous {
            guard previous.owner == account.peerId, let next = previous.nextOffset else { return .single(nil) }
            offset = next
            lookup = .single(previous.accessHash)
        } else {
            offset = 0
            lookup = PawlyGramDiscussion.lookup(account)
        }
        return lookup |> mapToSignal { hash -> Signal<PawlyGramCommentPage?, NoError> in
            guard let hash else { return .single(nil) }
            let peer = Api.InputPeer.inputPeerChannel(.init(channelId: PawlyGramCommentScope.group, accessHash: hash))
            return account.network.request(Api.functions.messages.search(flags: 1, peer: peer, q: "", fromId: .inputPeerSelf,
                savedPeerId: nil, savedReaction: nil, topMsgId: nil, filter: .inputMessagesFilterEmpty,
                minDate: 0, maxDate: 0, offsetId: offset, addOffset: 0, limit: 100, maxId: 0, minId: 0, hash: 0),
                automaticFloodWait: false)
            |> map { PawlyGramDiscussion.messages($0) }
            |> `catch` { _ -> Signal<[Api.Message]?, NoError> in .single(nil) }
            |> mapToSignal { result -> Signal<PawlyGramCommentPage?, NoError> in
                guard let result else { return .single(nil) }
                var scanned = Set<Int32>()
                var candidates = [Int32: Int32]()
                for item in result {
                    let id: Int32
                    switch item {
                    case let .message(x): id = x.id
                    case let .messageEmpty(x): id = x.id
                    case let .messageService(x): id = x.id
                    }
                    guard PawlyGramCommentScope.older(id, than: offset), scanned.insert(id).inserted else { continue }
                    if let (_, root) = PawlyGramDiscussion.target(item, owner: account.peerId) { candidates[id] = root }
                }
                guard result.isEmpty || !scanned.isEmpty else { return .single(nil) }
                // A short page need not be the last one. Continue until an empty response.
                return PawlyGramDiscussion.read(account, hash: hash, ids: Set(candidates.values))
                |> map { roots -> PawlyGramCommentPage? in
                    guard let roots else { return nil }
                    let valid = Set(roots.compactMap(PawlyGramDiscussion.isRoot))
                    let selected = PawlyGramCommentScope.selected(candidates: candidates, verified: valid)
                    return PawlyGramCommentPage(owner: account.peerId, accessHash: hash, targets: selected,
                        checked: scanned.count, unresolved: candidates.count - selected.count, nextOffset: scanned.min())
                }
            }
        }
    }

    /// Recheck the author and thread immediately before issuing an explicit, bounded delete.
    /// Only clear local rows after Telegram confirms the request and a read verifies absence.
    func removePawlyGramComments(_ page: PawlyGramCommentPage) -> Signal<Int?, NoError> {
        let account = self.account
        guard page.owner == account.peerId, (1...100).contains(page.count) else { return .single(nil) }
        let ids = Set(page.targets.keys)
        let hash = page.accessHash
        return PawlyGramDiscussion.read(account, hash: hash, ids: ids)
        |> mapToSignal { latest -> Signal<Int?, NoError> in
            guard let latest else { return .single(nil) }
            var verified = Set<Int32>()
            for item in latest {
                if let (id, root) = PawlyGramDiscussion.target(item, owner: account.peerId), page.targets[id] == root {
                    verified.insert(id)
                }
            }
            // The signed-in author and the root must still match the approved snapshot.
            let targets = verified.sorted()
            guard !targets.isEmpty else { return .single(0) }
            return account.network.request(Api.functions.channels.deleteMessages(channel: PawlyGramDiscussion.channel(hash), id: targets), automaticFloodWait: false)
            |> map { response -> Bool in
                switch response {
                case let .affectedMessages(change):
                    account.stateManager.addUpdateGroups([.updateChannelPts(channelId: PawlyGramCommentScope.group, pts: change.pts, ptsCount: change.ptsCount)])
                }
                return true
            }
            |> `catch` { _ -> Signal<Bool, NoError> in .single(false) }
            |> mapToSignal { acknowledged -> Signal<Int?, NoError> in
                guard acknowledged else { return .single(nil) }
                return PawlyGramDiscussion.read(account, hash: hash, ids: Set(targets))
                |> mapToSignal { remaining -> Signal<Int?, NoError> in
                    guard let remaining else { return .single(nil) }
                    var gone = Set(targets)
                    for item in remaining {
                        switch item {
                        case let .message(m): gone.remove(m.id)
                        case let .messageService(m): gone.remove(m.id)
                        case .messageEmpty: break
                        }
                    }
                    guard !gone.isEmpty else { return .single(0) }
                    let deleted = gone.map { MessageId(peerId: PawlyGramDiscussion.group, namespace: Namespaces.Message.Cloud, id: $0) }
                    return account.postbox.transaction { transaction -> Int? in
                        self.deleteMessages(transaction: transaction, ids: deleted)
                        return deleted.count
                    }
                }
            }
        }
    }
}

public extension TelegramEngine.Messages {
    // Use the channel post as the read key. Telegram returns comments with
    // message ids belonging to the linked discussion group.
    func channelPostComments(postId: EngineMessage.Id, before: Int32) -> Signal<([EngineMessage], Int32)?, NoError> {
        let account = self.account
        return account.postbox.transaction { transaction -> Api.InputPeer? in
            guard let peer = transaction.getPeer(postId.peerId) else { return nil }
            return apiInputPeer(peer)
        }
        |> mapToSignal { input -> Signal<([EngineMessage], Int32)?, NoError> in
            guard let input else { return .single(nil) }
            return account.network.request(Api.functions.messages.getReplies(
                peer: input, msgId: postId.id, offsetId: before, offsetDate: 0,
                addOffset: 0, limit: 40, maxId: 0, minId: 0, hash: 0
            ))
            |> map(Optional.init)
            |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in .single(nil) }
            |> mapToSignal { result -> Signal<([EngineMessage], Int32)?, NoError> in
                return account.postbox.transaction { transaction -> ([EngineMessage], Int32)? in
                    guard let page = mergedState(transaction: transaction, seedConfiguration: account.postbox.seedConfiguration,
                        accountPeerId: account.peerId, state: nil, result: result) else { return nil }
                    return (page.messages.map { EngineMessage($0) }, page.totalCount)
                }
            }
        }
    }
}

private func mergedResult(_ state: SearchMessagesState) -> SearchMessagesResult {
    var messages: [Message] = state.main.messages
    if let additional = state.additional {
        if state.main.completed {
            messages.append(contentsOf: additional.messages)
        } else if let lastMessage = state.main.messages.last {
            let earliestIndex = lastMessage.index
            messages.append(contentsOf: additional.messages.filter({ $0.index > earliestIndex }))
        }
    }
    messages.sort(by: { lhs, rhs in
        return lhs.index > rhs.index
    })
    
    var readStates: [PeerId: CombinedPeerReadState] = [:]
    for message in messages {
        let readState = state.main.readStates[message.id.peerId] ?? state.additional?.readStates[message.id.peerId]
        if let readState = readState {
            readStates[message.id.peerId] = readState
        }
    }
    
    var threadInfo: [MessageId: MessageHistoryThreadData] = [:]
    for message in messages {
        let data = state.main.threadInfo[message.id] ?? state.additional?.threadInfo[message.id]
        if let data = data {
            threadInfo[message.id] = data
        }
    }
    
    return SearchMessagesResult(messages: messages, readStates: readStates, threadInfo: threadInfo, totalCount: state.main.totalCount + (state.additional?.totalCount ?? 0), completed: state.main.completed && (state.additional?.completed ?? true))
}

func _internal_getSearchMessageCount(account: Account, location: SearchMessagesLocation, query: String) -> Signal<Int?, NoError> {
    guard case let .peer(peerId, fromId, _, _, threadId, _, _) = location else {
        return .single(nil)
    }
    return account.postbox.transaction { transaction -> (Api.InputPeer?, Api.InputPeer?, Api.InputPeer?) in
        var chatPeer = transaction.getPeer(peerId)
        var fromPeer: Api.InputPeer?
        var savedPeer: Api.InputPeer?
        if let fromId {
            if let value = transaction.getPeer(fromId).flatMap(apiInputPeer) {
                fromPeer = value
            } else {
                chatPeer = nil
            }
        }
        
        if let threadId, let channel = chatPeer as? TelegramChannel, channel.isMonoForum {
            savedPeer = transaction.getPeer(PeerId(threadId)).flatMap(apiInputPeer)
        }
        
        return (chatPeer.flatMap(apiInputPeer), fromPeer, savedPeer)
    }
    |> mapToSignal { inputPeer, fromPeer, savedPeer -> Signal<Int?, NoError> in
        guard let inputPeer else {
            return .single(nil)
        }
        
        var flags: Int32 = 0
        
        if let _ = fromPeer {
            flags |= (1 << 0)
        }
        
        var topMsgId: Int32?
        var savedPeerId: Api.InputPeer?
        if let savedPeer {
            flags |= (1 << 2)
            savedPeerId = savedPeer
        } else if let threadId {
            flags |= (1 << 1)
            topMsgId = Int32(clamping: threadId)
        }
        
        return account.network.request(Api.functions.messages.search(flags: flags, peer: inputPeer, q: query, fromId: fromPeer, savedPeerId: savedPeerId, savedReaction: nil, topMsgId: topMsgId, filter: .inputMessagesFilterEmpty, minDate: 0, maxDate: 0, offsetId: 0, addOffset: 0, limit: 1, maxId: 0, minId: 0, hash: 0))
        |> map { result -> Int? in
            switch result {
            case let .channelMessages(channelMessagesData):
                let count = channelMessagesData.count
                return Int(count)
            case let .messages(messagesData):
                let messages = messagesData.messages
                return messages.count
            case let .messagesNotModified(messagesNotModifiedData):
                let count = messagesNotModifiedData.count
                return Int(count)
            case let .messagesSlice(messagesSliceData):
                let count = messagesSliceData.count
                return Int(count)
            }
        }
        |> `catch` { _ -> Signal<Int?, NoError> in
            return .single(nil)
        }
    }
}

func _internal_searchMessages(account: Account, location: SearchMessagesLocation, query: String, state: SearchMessagesState?, centerId: MessageId?, limit: Int32 = 100, clipOffset: Int32? = nil) -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> {
    if case let .peer(peerId, fromId, tags, reactions, threadId, minDate, maxDate) = location, fromId == nil, tags == nil, peerId == account.peerId, let reactions, let reaction = reactions.first, (minDate == nil || minDate == 0), (maxDate == nil || maxDate == 0) {
        return account.postbox.transaction { transaction -> (SearchMessagesResult, SearchMessagesState) in
            let messages = transaction.getMessagesWithCustomTag(peerId: peerId, namespace: Namespaces.Message.Cloud, threadId: threadId, customTag: ReactionsMessageAttribute.messageTag(reaction: reaction), from: MessageIndex.upperBound(peerId: peerId, namespace: Namespaces.Message.Cloud), includeFrom: false, to: MessageIndex.lowerBound(peerId: peerId, namespace: Namespaces.Message.Cloud), limit: 500)
            
            return (
                SearchMessagesResult(
                    messages: messages,
                    readStates: [:],
                    threadInfo: [:],
                    totalCount: Int32(messages.count),
                    completed: true
                ),
                SearchMessagesState(
                    main: SearchMessagesPeerState(
                        messages: messages,
                        readStates: [:],
                        threadInfo: [:],
                        totalCount: Int32(messages.count),
                        completed: true,
                        nextRate: nil
                    ),
                    additional: nil
                )
            )
        }
    }
    
    let remoteSearchResult: Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError>
    switch location {
        case let .peer(peerId, fromId, tags, reactions, threadId, minDate, maxDate):
            if peerId.namespace == Namespaces.Peer.SecretChat {
                return account.postbox.transaction { transaction -> (SearchMessagesResult, SearchMessagesState) in
                    var readStates: [PeerId: CombinedPeerReadState] = [:]
                    var threadInfo: [MessageId: MessageHistoryThreadData] = [:]
                    if let readState = transaction.getCombinedPeerReadState(peerId) {
                        readStates[peerId] = readState
                    }
                    let result = transaction.searchMessages(peerId: peerId, query: query, tags: tags)
                    
                    for message in result {
                        for attribute in message.attributes {
                            if let attribute = attribute as? ReplyMessageAttribute {
                                if let threadMessageId = attribute.threadMessageId {
                                    let threadId = Int64(threadMessageId.id)
                                    if let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) {
                                        threadInfo[message.id] = data
                                        break
                                    }
                                }
                            }
                        }
                    }
                    
                    return (SearchMessagesResult(messages: result, readStates: readStates, threadInfo: threadInfo, totalCount: Int32(result.count), completed: true), SearchMessagesState(main: SearchMessagesPeerState(messages: [], readStates: [:], threadInfo: [:], totalCount: 0, completed: true, nextRate: nil), additional: nil))
                }
            }
            
            let filter: Api.MessagesFilter = tags.flatMap { messageFilterForTagMask($0) } ?? .inputMessagesFilterEmpty
            remoteSearchResult = account.postbox.transaction { transaction -> (peer: Peer, additionalPeer: Peer?, from: Peer?, subPeer: Peer?)? in
                guard let peer = transaction.getPeer(peerId) else {
                    return nil
                }
                var additionalPeer: Peer?
                if let _ = peer as? TelegramChannel, let cachedData = transaction.getPeerCachedData(peerId: peerId) as? CachedChannelData, let migrationReference = cachedData.migrationReference {
                    additionalPeer = transaction.getPeer(migrationReference.maxMessageId.peerId)
                }
                var subPeer: Peer?
                if peerId == account.peerId || peer.isMonoForum, let threadId {
                    subPeer = transaction.getPeer(PeerId(threadId))
                }
                
                return (peer: peer, additionalPeer: additionalPeer, from: fromId.flatMap(transaction.getPeer), subPeer: subPeer)
            }
            |> mapToSignal { values -> Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError> in
                guard let values = values else {
                    return .single((nil, nil))
                }
                let peer = values.peer
                guard let inputPeer = apiInputPeer(peer) else {
                    return .single((nil, nil))
                }
                var fromInputPeer: Api.InputPeer? = nil
                var flags: Int32 = 0
                if let from = values.from {
                    fromInputPeer = apiInputPeer(from)
                    if let _ = fromInputPeer {
                        flags |= (1 << 0)
                    }
                }
                var inputSavedPeer: Api.InputPeer? = nil
                if let subPeer = values.subPeer {
                    if let inputPeer = apiInputPeer(subPeer) {
                        inputSavedPeer = inputPeer
                        flags |= (1 << 2)
                    }
                }
                var topMsgId: Int32?
                if peerId == account.peerId || inputSavedPeer != nil {
                } else if let threadId = threadId {
                    flags |= (1 << 1)
                    topMsgId = Int32(clamping: threadId)
                }
                
                let peerMessages: Signal<Api.messages.Messages?, NoError>
                if let completed = state?.main.completed, completed {
                    peerMessages = .single(nil)
                } else {
                    let lowerBound = state?.main.messages.last.flatMap({ $0.index })
                    let signal: Signal<Api.messages.Messages, MTRpcError>
                    if (peer.id.namespace == Namespaces.Peer.CloudChannel || clipOffset != nil) && query.isEmpty && fromId == nil && tags == nil && minDate == nil && maxDate == nil && threadId == nil {
                        let anchor = clipOffset == nil ? nil : centerId?.id
                        signal = account.network.request(Api.functions.messages.getHistory(peer: inputPeer, offsetId: anchor ?? lowerBound?.id.id ?? 0, offsetDate: 0, addOffset: clipOffset ?? 0, limit: limit, maxId: Int32.max - 1, minId: 0, hash: 0))
                    } else {
                        var savedReactions: [Api.Reaction]?
                        if let reactions = reactions {
                            savedReactions = reactions.map {
                                $0.apiReaction
                            }
                        }
                        
                        if savedReactions != nil {
                            flags |= 1 << 3
                        }
                        
                        // Only the explicit Clips request supplies an offset. Ordinary
                        // Telegram searches keep their existing cursor and ordering.
                        let anchored = clipOffset != nil && centerId?.peerId == peer.id && state == nil
                        let offset = anchored ? (centerId?.id ?? 0) : (lowerBound?.id.id ?? 0)
                        signal = account.network.request(Api.functions.messages.search(flags: flags, peer: inputPeer, q: query, fromId: fromInputPeer, savedPeerId: inputSavedPeer, savedReaction: savedReactions, topMsgId: topMsgId, filter: filter, minDate: minDate ?? 0, maxDate: maxDate ?? (Int32.max - 1), offsetId: offset, addOffset: anchored ? (clipOffset ?? 0) : 0, limit: limit, maxId: Int32.max - 1, minId: 0, hash: 0))
                    }
                    peerMessages = signal
                    |> map(Optional.init)
                    |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
                        return .single(nil)
                    }
                }
                let additionalPeerMessages: Signal<Api.messages.Messages?, NoError>
                if let inputPeer = values.additionalPeer.flatMap(apiInputPeer) {
                    let mainCompleted = state?.main.completed ?? false
                    let hasAdditional = state?.additional != nil
                    if let completed = state?.additional?.completed, completed {
                        additionalPeerMessages = .single(nil)
                    } else if mainCompleted || !hasAdditional {
                        let lowerBound = state?.additional?.messages.last.flatMap({ $0.index })
                        
                        var savedReactions: [Api.Reaction]?
                        if let reactions = reactions {
                            savedReactions = reactions.map {
                                $0.apiReaction
                            }
                        }
                        
                        if savedReactions != nil {
                            flags |= 1 << 3
                        }
                        
                        additionalPeerMessages = account.network.request(Api.functions.messages.search(flags: flags, peer: inputPeer, q: query, fromId: fromInputPeer, savedPeerId: inputSavedPeer, savedReaction: savedReactions, topMsgId: topMsgId, filter: filter, minDate: minDate ?? 0, maxDate: maxDate ?? (Int32.max - 1), offsetId: lowerBound?.id.id ?? 0, addOffset: 0, limit: limit, maxId: Int32.max - 1, minId: 0, hash: 0))
                        |> map(Optional.init)
                        |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
                            return .single(nil)
                        }
                    } else {
                        additionalPeerMessages = .single(nil)
                    }
                } else {
                    additionalPeerMessages = .single(nil)
                }
                return combineLatest(peerMessages, additionalPeerMessages)
            }
        case let .general(scope, groupId, tags, minDate, maxDate, _, communityId):
            var flags: Int32 = 0
            let folderId: Int32?
            if let groupId {
                folderId = groupId.rawValue
                flags |= (1 << 0)
            } else {
                folderId = nil
            }
        
            if case let .globalPosts(allowPaidStars) = scope {
                remoteSearchResult = account.postbox.transaction { transaction -> (Int32, MessageIndex?, Api.InputPeer) in
                    var lowerBound: MessageIndex?
                    if let state = state, let message = state.main.messages.last {
                        lowerBound = message.index
                    }
                    if let lowerBound = lowerBound, let peer = transaction.getPeer(lowerBound.id.peerId), let inputPeer = apiInputPeer(peer) {
                        return (state?.main.nextRate ?? 0, lowerBound, inputPeer)
                    } else {
                        return (0, lowerBound, .inputPeerEmpty)
                    }
                }
                |> mapToSignal { (nextRate, lowerBound, inputPeer) in
                    var flags: Int32 = 0
                    flags |= 1 << 1
                    if allowPaidStars != nil {
                        flags |= 1 << 2
                    }
                    return account.network.request(Api.functions.channels.searchPosts(flags: flags, hashtag: nil, query: query, offsetRate: nextRate, offsetPeer: inputPeer, offsetId: lowerBound?.id.id ?? 0, limit: limit, allowPaidStars: allowPaidStars.flatMap(Int64.init)), automaticFloodWait: false)
                    |> map { result -> (Api.messages.Messages?, Api.messages.Messages?) in
                        return (result, nil)
                    }
                    |> `catch` { _ -> Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError> in
                        return .single((nil, nil))
                    }
                }
            } else {
                switch scope {
                case .everywhere:
                    break
                case .channels:
                    flags |= (1 << 1)
                case .groups:
                    flags |= (1 << 2)
                case .privateChats, .bots:
                    flags |= (1 << 3)
                case .globalPosts:
                    break
                }
                let filter: Api.MessagesFilter = tags.flatMap { messageFilterForTagMask($0) } ?? .inputMessagesFilterEmpty
                remoteSearchResult = account.postbox.transaction { transaction -> (Int32, MessageIndex?, Api.InputPeer, Api.InputChannel?) in
                    var inputCommunity: Api.InputChannel?
                    if let communityId, let community = transaction.getPeer(communityId) {
                        inputCommunity = apiInputChannel(community)
                    }
                    var lowerBound: MessageIndex?
                    if let state = state, let message = state.main.messages.last {
                        lowerBound = message.index
                    }
                    if let lowerBound = lowerBound, let peer = transaction.getPeer(lowerBound.id.peerId), let inputPeer = apiInputPeer(peer) {
                        return (state?.main.nextRate ?? 0, lowerBound, inputPeer, inputCommunity)
                    } else {
                        return (0, lowerBound, .inputPeerEmpty, inputCommunity)
                    }
                }
                |> mapToSignal { (nextRate, lowerBound, inputPeer, inputCommunity) in
                    var flags = flags
                    var folderId = folderId
                    if inputCommunity != nil {
                        flags = 0
                        folderId = nil
                        flags |= (1 << 4)
                    }
                    return account.network.request(Api.functions.messages.searchGlobal(flags: flags, folderId: folderId, community: inputCommunity, q: query, filter: filter, minDate: minDate ?? 0, maxDate: maxDate ?? (Int32.max - 1), offsetRate: nextRate, offsetPeer: inputPeer, offsetId: lowerBound?.id.id ?? 0, limit: limit), automaticFloodWait: false)
                    |> map { result -> (Api.messages.Messages?, Api.messages.Messages?) in
                        return (result, nil)
                    }
                    |> `catch` { _ -> Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError> in
                        return .single((nil, nil))
                    }
                }
            }
        case let .sentMedia(tags):
            let filter: Api.MessagesFilter = tags.flatMap { messageFilterForTagMask($0) } ?? .inputMessagesFilterEmpty
        
            let peerMessages: Signal<Api.messages.Messages?, NoError>
            if let completed = state?.main.completed, completed {
                peerMessages = .single(nil)
            } else {
                peerMessages = account.network.request(Api.functions.messages.searchSentMedia(q: query, filter: filter, limit: limit))
                |> map(Optional.init)
                |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
                    return .single(nil)
                }
            }
            remoteSearchResult = combineLatest(peerMessages, .single(nil))
    }
    
    return remoteSearchResult
    |> mapToSignal { result, additionalResult -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> in
        return account.postbox.transaction { transaction -> (SearchMessagesResult, SearchMessagesState) in
            var additional: SearchMessagesPeerState? = mergedState(transaction: transaction, seedConfiguration: account.postbox.seedConfiguration, accountPeerId: account.peerId, state: state?.additional, result: additionalResult)
            
            if state?.additional == nil {
                switch location {
                    case let .general(_, _, tags, minDate, maxDate, _, communityId):
                        let secretMessages: [Message]
                        if let _ = communityId {
                            secretMessages = []
                        } else if case let .general(scope, _, _, _, _, _, _) = location, case .channels = scope {
                            secretMessages = []
                        } else {
                            secretMessages = transaction.searchMessages(peerId: nil, query: query, tags: tags)
                        }
                        
                        var filteredMessages: [Message] = []
                        var readStates: [PeerId: CombinedPeerReadState] = [:]
                        var threadInfo: [MessageId: MessageHistoryThreadData] = [:]
                        for message in secretMessages {
                            var match = true
                            if let minDate = minDate, message.timestamp < minDate {
                                match = false
                            }
                            if let maxDate = maxDate, message.timestamp > maxDate {
                                match = false
                            }
                            if match {
                                filteredMessages.append(message)
                                if let readState = transaction.getCombinedPeerReadState(message.id.peerId) {
                                    readStates[message.id.peerId] = readState
                                }
                                for attribute in message.attributes {
                                    if let attribute = attribute as? ReplyMessageAttribute {
                                        if let threadMessageId = attribute.threadMessageId {
                                            let threadId = Int64(threadMessageId.id)
                                            if let data = transaction.getMessageHistoryThreadInfo(peerId: message.id.peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) {
                                                threadInfo[message.id] = data
                                                break
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        additional = SearchMessagesPeerState(messages: filteredMessages, readStates: readStates, threadInfo: threadInfo, totalCount: Int32(filteredMessages.count), completed: true, nextRate: nil)
                    default:
                        break
                }
            }
            
            if let result {
                switch result {
                case let .messagesSlice(messagesSliceData):
                    let searchFlood = messagesSliceData.searchFlood
                    if let searchFlood {
                        transaction.updatePreferencesEntry(key: PreferencesKeys.globalPostSearchState(), { _ in
                            switch searchFlood {
                            case let .searchPostsFlood(searchPostsFloodData):
                                let (_, totalDaily, remains, waitTill, starsAmount) = (searchPostsFloodData.flags, searchPostsFloodData.totalDaily, searchPostsFloodData.remains, searchPostsFloodData.waitTill, searchPostsFloodData.starsAmount)
                                return PreferencesEntry(TelegramGlobalPostSearchState(
                                    totalFreeSearches: totalDaily,
                                    remainingFreeSearches: remains,
                                    price: StarsAmount(value: starsAmount, nanos: 0),
                                    unlockTimestamp: waitTill
                                ))
                            }
                        })
                    }
                default:
                    break
                }
            }
            
            let updatedState = SearchMessagesState(main: mergedState(transaction: transaction, seedConfiguration: account.postbox.seedConfiguration, accountPeerId: account.peerId, state: state?.main, result: result) ?? SearchMessagesPeerState(messages: [], readStates: [:], threadInfo: [:], totalCount: 0, completed: true, nextRate: nil), additional: additional)
            var page = mergedResult(updatedState)
            page.clipPageUnavailable = clipOffset != nil && result == nil
            return (page, updatedState)
        }
    }
}

func _internal_searchHashtagPosts(account: Account, hashtag: String, state: SearchMessagesState?, limit: Int32 = 100) -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> {
    let remoteSearchResult = account.postbox.transaction { transaction -> (Int32, MessageIndex?, Api.InputPeer) in
        var lowerBound: MessageIndex?
        var peer: Peer?
        if let state = state, let message = state.main.messages.last {
            lowerBound = message.index
            peer = message.peers[message.id.peerId]
        }
        if let lowerBound = lowerBound, let peer, let inputPeer = apiInputPeer(peer) {
            return (state?.main.nextRate ?? 0, lowerBound, inputPeer)
        } else {
            return (0, lowerBound, .inputPeerEmpty)
        }
    }
    |> mapToSignal { (nextRate, lowerBound, inputPeer) in
        return account.network.request(Api.functions.channels.searchPosts(flags: 1 << 0, hashtag: hashtag, query: nil, offsetRate: nextRate, offsetPeer: inputPeer, offsetId: lowerBound?.id.id ?? 0, limit: limit, allowPaidStars: nil), automaticFloodWait: false)
        |> map { result -> (Api.messages.Messages?, Api.messages.Messages?) in
            return (result, nil)
        }
        |> `catch` { _ -> Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError> in
            return .single((nil, nil))
        }
    }
    return remoteSearchResult
    |> mapToSignal { result, additionalResult -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> in
        return account.postbox.transaction { transaction -> (SearchMessagesResult, SearchMessagesState) in
            let updatedState = SearchMessagesState(main: mergedState(transaction: transaction, seedConfiguration: account.postbox.seedConfiguration, accountPeerId: account.peerId, state: state?.main, result: result) ?? SearchMessagesPeerState(messages: [], readStates: [:], threadInfo: [:], totalCount: 0, completed: true, nextRate: nil), additional: nil)
            return (mergedResult(updatedState), updatedState)
        }
    }
}

func _internal_downloadMessage(accountPeerId: PeerId, postbox: Postbox, network: Network, messageId: MessageId) -> Signal<Message?, NoError> {
    return postbox.transaction { transaction -> Message? in
        return transaction.getMessage(messageId)
    } |> mapToSignal { message in
        if let _ = message {
            return .single(message)
        } else {
            return postbox.loadedPeerWithId(messageId.peerId)
            |> mapToSignal { peer -> Signal<Message?, NoError> in
                let signal: Signal<Api.messages.Messages, MTRpcError>
                if messageId.peerId.namespace == Namespaces.Peer.CloudChannel {
                    if let channel = apiInputChannel(peer) {
                        signal = network.request(Api.functions.channels.getMessages(channel: channel, id: [Api.InputMessage.inputMessageID(.init(id: messageId.id))]))
                    } else {
                        signal = .complete()
                    }
                } else {
                    signal = network.request(Api.functions.messages.getMessages(id: [Api.InputMessage.inputMessageID(.init(id: messageId.id))]))
                }
                
                return signal
                |> map(Optional.init)
                |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
                    return .single(nil)
                }
                |> mapToSignal { result -> Signal<Message?, NoError> in
                    guard let result = result else {
                        return .single(nil)
                    }
                    let messages: [Api.Message]
                    let chats: [Api.Chat]
                    let users: [Api.User]
                    switch result {
                        case let .channelMessages(channelMessagesData):
                            let (_, _, _, _, apiMessages, apiTopics, apiChats, apiUsers) = (channelMessagesData.flags, channelMessagesData.pts, channelMessagesData.count, channelMessagesData.offsetIdOffset, channelMessagesData.messages, channelMessagesData.topics, channelMessagesData.chats, channelMessagesData.users)
                            messages = apiMessages
                            let _ = apiTopics
                            chats = apiChats
                            users = apiUsers
                        case let .messages(messagesData):
                            let (apiMessages, _, apiChats, apiUsers) = (messagesData.messages, messagesData.topics, messagesData.chats, messagesData.users)
                            messages = apiMessages
                            chats = apiChats
                            users = apiUsers
                        case let .messagesSlice(messagesSliceData):
                            let (_, _, _, _, _, apiMessages, _, apiChats, apiUsers) = (messagesSliceData.flags, messagesSliceData.count, messagesSliceData.nextRate, messagesSliceData.offsetIdOffset, messagesSliceData.searchFlood, messagesSliceData.messages, messagesSliceData.topics, messagesSliceData.chats, messagesSliceData.users)
                            messages = apiMessages
                            chats = apiChats
                            users = apiUsers
                        case let .messagesNotModified(messagesNotModifiedData):
                            let _ = messagesNotModifiedData.count
                            messages = []
                            chats = []
                            users = []
                    }

                    let postboxSignal = postbox.transaction { transaction -> Message? in
                        var peers: [PeerId: Peer] = [:]
                        
                        for user in users {
                            if let user = TelegramUser.merge(transaction.getPeer(user.peerId) as? TelegramUser, rhs: user) {
                                peers[user.id] = user
                            }
                        }
                        
                        for chat in chats {
                            if let groupOrChannel = mergeGroupOrChannel(lhs: transaction.getPeer(chat.peerId), rhs: chat) {
                                peers[groupOrChannel.id] = groupOrChannel
                            }
                        }
                        
                        var renderedMessages: [Message] = []
                        for message in messages {
                            if let message = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: peer.isForumOrMonoForum), let renderedMessage = locallyRenderedMessage(message: message, peers: peers) {
                                renderedMessages.append(renderedMessage)
                            }
                        }
                        
                        return renderedMessages.first
                    }
                    
                    return postboxSignal
                }
            }
            |> `catch` { _ -> Signal<Message?, NoError> in
            }
        }
    }
}

func fetchRemoteMessage(accountPeerId: PeerId, postbox: Postbox, source: FetchMessageHistoryHoleSource, message: MessageReference) -> Signal<Message?, NoError> {
    guard case let .message(peer, _, id, _, _, _, threadId) = message.content else {
        return .single(nil)
    }
    let signal: Signal<Api.messages.Messages, MTRpcError>
    if id.namespace == Namespaces.Message.ScheduledCloud {
        signal = source.request(Api.functions.messages.getScheduledMessages(peer: peer.inputPeer, id: [id.id]))
    } else if id.namespace == Namespaces.Message.QuickReplyCloud {
        if let threadId {
            signal = source.request(Api.functions.messages.getQuickReplyMessages(flags: 1 << 0, shortcutId: Int32(clamping: threadId), id: [id.id], hash: 0))
        } else {
            signal = .never()
        }
    } else if id.peerId.namespace == Namespaces.Peer.CloudChannel {
        if let channel = peer.inputChannel {
            signal = source.request(Api.functions.channels.getMessages(channel: channel, id: [Api.InputMessage.inputMessageID(.init(id: id.id))]))
        } else {
            signal = .fail(MTRpcError(errorCode: 400, errorDescription: "Peer Not Found"))
        }
    } else if id.peerId.namespace == Namespaces.Peer.CloudUser || id.peerId.namespace == Namespaces.Peer.CloudGroup {
        signal = source.request(Api.functions.messages.getMessages(id: [Api.InputMessage.inputMessageID(.init(id: id.id))]))
    } else {
        signal = .fail(MTRpcError(errorCode: 400, errorDescription: "Invalid Peer"))
    }
    
    return signal
    |> map(Optional.init)
    |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
        return .single(nil)
    }
    |> mapToSignal { result -> Signal<Message?, NoError> in
        guard let result = result else {
            return .single(nil)
        }
        let messages: [Api.Message]
        let chats: [Api.Chat]
        let users: [Api.User]
        switch result {
            case let .channelMessages(channelMessagesData):
                let (_, _, _, _, apiMessages, apiTopics, apiChats, apiUsers) = (channelMessagesData.flags, channelMessagesData.pts, channelMessagesData.count, channelMessagesData.offsetIdOffset, channelMessagesData.messages, channelMessagesData.topics, channelMessagesData.chats, channelMessagesData.users)
                messages = apiMessages
                let _ = apiTopics
                chats = apiChats
                users = apiUsers
            case let .messages(messagesData):
                let (apiMessages, _, apiChats, apiUsers) = (messagesData.messages, messagesData.topics, messagesData.chats, messagesData.users)
                messages = apiMessages
                chats = apiChats
                users = apiUsers
            case let .messagesSlice(messagesSliceData):
                let (_, _, _, _, _, apiMessages, _, apiChats, apiUsers) = (messagesSliceData.flags, messagesSliceData.count, messagesSliceData.nextRate, messagesSliceData.offsetIdOffset, messagesSliceData.searchFlood, messagesSliceData.messages, messagesSliceData.topics, messagesSliceData.chats, messagesSliceData.users)
                messages = apiMessages
                chats = apiChats
                users = apiUsers
            case let .messagesNotModified(messagesNotModifiedData):
                let _ = messagesNotModifiedData.count
                messages = []
                chats = []
                users = []
        }

        return postbox.transaction { transaction -> Message? in
            let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: users)
            updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
            
            var renderedMessages: [Message] = []
            for message in messages {
                var peerIsForum = false
                if let peerId = message.peerId, let peer = transaction.getPeer(peerId) ?? parsedPeers.get(peerId), peer.isForumOrMonoForum {
                    peerIsForum = true
                }
                if let message = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: peerIsForum, namespace: id.namespace), case let .Id(updatedId) = message.id {
                    var addedExisting = false
                    if transaction.getMessage(updatedId) != nil {
                        transaction.updateMessage(updatedId, update: { _ in
                            return .update(message)
                        })
                        if let updatedMessage = transaction.getMessage(updatedId) {
                            renderedMessages.append(updatedMessage)
                            addedExisting = true
                        }
                    }
                    
                    var peers: [PeerId: Peer] = [:]
                    for id in parsedPeers.allIds {
                        if let peer = transaction.getPeer(id) {
                            peers[peer.id] = peer
                        }
                    }
                    if !addedExisting, let renderedMessage = locallyRenderedMessage(message: message, peers: peers) {
                        renderedMessages.append(renderedMessage)
                    }
                }
            }
            
            return renderedMessages.first
        }
    }
    |> `catch` { _ -> Signal<Message?, NoError> in
    }
}

func _internal_searchMessageIdByTimestamp(account: Account, peerId: PeerId, threadId: Int64?, timestamp: Int32) -> Signal<MessageId?, NoError> {
    return account.postbox.transaction { transaction -> Signal<MessageId?, NoError> in
        if peerId.namespace == Namespaces.Peer.SecretChat {
            return .single(transaction.findClosestMessageIdByTimestamp(peerId: peerId, timestamp: timestamp))
        } else if let peer = transaction.getPeer(peerId), let inputPeer = apiInputPeer(peer) {
            if let threadId = threadId {
                if peerId.namespace == Namespaces.Peer.CloudChannel {
                    let primaryIndex = account.network.request(Api.functions.messages.getReplies(peer: inputPeer, msgId: Int32(clamping: threadId), offsetId: 0, offsetDate: timestamp, addOffset: -1, limit: 1, maxId: 0, minId: 0, hash: 0))
                    |> map { result -> MessageIndex? in
                        let messages: [Api.Message]
                        switch result {
                        case let .messages(messagesData):
                            let apiMessages = messagesData.messages
                            messages = apiMessages
                        case let .channelMessages(channelMessagesData):
                            let apiMessages = channelMessagesData.messages
                            messages = apiMessages
                        case let .messagesSlice(messagesSliceData):
                            let apiMessages = messagesSliceData.messages
                            messages = apiMessages
                        case let .messagesNotModified(messagesNotModifiedData):
                            let _ = messagesNotModifiedData.count
                            messages = []
                        }
                        for message in messages {
                            if let message = StoreMessage(apiMessage: message, accountPeerId: account.peerId, peerIsForum: peer.isForumOrMonoForum) {
                                return message.index
                            }
                        }
                        return nil
                    }
                    |> `catch` { _ -> Signal<MessageIndex?, NoError> in
                        return .single(nil)
                    }
                    return primaryIndex
                    |> map { primaryIndex -> MessageId? in
                        return primaryIndex?.id
                    }
                } else if peerId == account.peerId {
                    guard let subPeer = transaction.getPeer(PeerId(threadId)), let inputSubPeer = apiInputPeer(subPeer) else {
                        return .single(nil)
                    }
                    var getSavedHistoryFlags: Int32 = 0
                    var parentPeer: Api.InputPeer?
                    if peer.id != account.peerId {
                        getSavedHistoryFlags |= 1 << 0
                        parentPeer = inputPeer
                    }
                    let primaryIndex = account.network.request(Api.functions.messages.getSavedHistory(flags: getSavedHistoryFlags, parentPeer: parentPeer, peer: inputSubPeer, offsetId: 0, offsetDate: timestamp, addOffset: -1, limit: 1, maxId: 0, minId: 0, hash: 0))
                    |> map { result -> MessageIndex? in
                        let messages: [Api.Message]
                        switch result {
                        case let .messages(messagesData):
                            let apiMessages = messagesData.messages
                            messages = apiMessages
                        case let .channelMessages(channelMessagesData):
                            let apiMessages = channelMessagesData.messages
                            messages = apiMessages
                        case let .messagesSlice(messagesSliceData):
                            let apiMessages = messagesSliceData.messages
                            messages = apiMessages
                        case let .messagesNotModified(messagesNotModifiedData):
                            let _ = messagesNotModifiedData.count
                            messages = []
                        }
                        for message in messages {
                            if let message = StoreMessage(apiMessage: message, accountPeerId: account.peerId, peerIsForum: peer.isForumOrMonoForum) {
                                return message.index
                            }
                        }
                        return nil
                    }
                    |> `catch` { _ -> Signal<MessageIndex?, NoError> in
                        return .single(nil)
                    }
                    return primaryIndex
                    |> map { primaryIndex -> MessageId? in
                        return primaryIndex?.id
                    }
                } else {
                    return .single(nil)
                }
            } else {
                var secondaryIndex: Signal<MessageIndex?, NoError> = .single(nil)
                if let cachedData = transaction.getPeerCachedData(peerId: peerId) as? CachedChannelData, let migrationReference = cachedData.migrationReference, let secondaryPeer = transaction.getPeer(migrationReference.maxMessageId.peerId), let inputSecondaryPeer = apiInputPeer(secondaryPeer) {
                    secondaryIndex = account.network.request(Api.functions.messages.getHistory(peer: inputSecondaryPeer, offsetId: 0, offsetDate: timestamp, addOffset: -1, limit: 1, maxId: 0, minId: 0, hash: 0))
                    |> map { result -> MessageIndex? in
                        let messages: [Api.Message]
                        switch result {
                            case let .messages(messagesData):
                                let apiMessages = messagesData.messages
                                messages = apiMessages
                            case let .channelMessages(channelMessagesData):
                                let apiMessages = channelMessagesData.messages
                                messages = apiMessages
                            case let .messagesSlice(messagesSliceData):
                                let apiMessages = messagesSliceData.messages
                                messages = apiMessages
                            case let .messagesNotModified(messagesNotModifiedData):
                                let _ = messagesNotModifiedData.count
                                messages = []
                        }
                        for message in messages {
                            if let message = StoreMessage(apiMessage: message, accountPeerId: account.peerId, peerIsForum: secondaryPeer.isForumOrMonoForum) {
                                return message.index
                            }
                        }
                        return nil
                    }
                    |> `catch` { _ -> Signal<MessageIndex?, NoError> in
                        return .single(nil)
                    }
                }
                let primaryIndex = account.network.request(Api.functions.messages.getHistory(peer: inputPeer, offsetId: 0, offsetDate: timestamp, addOffset: -1, limit: 1, maxId: 0, minId: 0, hash: 0))
                |> map { result -> MessageIndex? in
                    let messages: [Api.Message]
                    switch result {
                        case let .messages(messagesData):
                            let apiMessages = messagesData.messages
                            messages = apiMessages
                        case let .channelMessages(channelMessagesData):
                            let apiMessages = channelMessagesData.messages
                            messages = apiMessages
                        case let .messagesSlice(messagesSliceData):
                            let apiMessages = messagesSliceData.messages
                            messages = apiMessages
                        case let .messagesNotModified(messagesNotModifiedData):
                            let _ = messagesNotModifiedData.count
                            messages = []
                    }
                    for message in messages {
                        if let message = StoreMessage(apiMessage: message, accountPeerId: account.peerId, peerIsForum: peer.isForumOrMonoForum) {
                            return message.index
                        }
                    }
                    return nil
                }
                |> `catch` { _ -> Signal<MessageIndex?, NoError> in
                    return .single(nil)
                }
                return combineLatest(primaryIndex, secondaryIndex)
                |> map { primaryIndex, secondaryIndex -> MessageId? in
                    if let primaryIndex = primaryIndex, let secondaryIndex = secondaryIndex {
                        if abs(primaryIndex.timestamp - timestamp) < abs(secondaryIndex.timestamp - timestamp) {
                            return primaryIndex.id
                        } else {
                            return secondaryIndex.id
                        }
                    } else if let primaryIndex = primaryIndex {
                        return primaryIndex.id
                    } else if let secondaryIndex = secondaryIndex {
                        return secondaryIndex.id
                    } else {
                        return nil
                    }
                }
            }
        } else {
            return .single(nil)
        }
    } |> switchToLatest
}

public enum UpdatedRemotePeerError {
    case generic
}

func _internal_updatedRemotePeer(accountPeerId: PeerId, postbox: Postbox, network: Network, peer: PeerReference) -> Signal<Peer, UpdatedRemotePeerError> {
    if let inputUser = peer.inputUser {
        return network.request(Api.functions.users.getUsers(id: [inputUser]))
        |> mapError { _ -> UpdatedRemotePeerError in
            return .generic
        }
        |> mapToSignal { result -> Signal<Peer, UpdatedRemotePeerError> in
            guard let apiUser = result.first else {
                return .fail(.generic)
            }
            return postbox.transaction { transaction -> Peer? in
                let parsedPeers = AccumulatedPeers(users: [apiUser])
                updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
                
                let peer = transaction.getPeer(apiUser.peerId)
                return peer
            }
            |> castError(UpdatedRemotePeerError.self)
            |> mapToSignal { peer -> Signal<Peer, UpdatedRemotePeerError> in
                if let peer = peer {
                    return .single(peer)
                } else {
                    return .fail(.generic)
                }
            }
        }
    } else if case let .group(id) = peer {
        return network.request(Api.functions.messages.getChats(id: [id]))
        |> mapError { _ -> UpdatedRemotePeerError in
            return .generic
        }
        |> mapToSignal { result -> Signal<Peer, UpdatedRemotePeerError> in
            return postbox.transaction { transaction -> Signal<Peer, UpdatedRemotePeerError> in
                let chats: [Api.Chat]
                switch result {
                case let .chats(chatsData):
                    let c = chatsData.chats
                    chats = c
                case let .chatsSlice(chatsSliceData):
                    let c = chatsSliceData.chats
                    chats = c
                }

                let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: [])

                if let firstId = chats.first?.peerId, let updatedPeer = parsedPeers.get(firstId), updatedPeer.id == peer.id {
                    return postbox.transaction { transaction -> Peer in
                        updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
                        return updatedPeer
                    }
                    |> mapError { _ -> UpdatedRemotePeerError in
                    }
                } else {
                    return .fail(.generic)
                }
            }
            |> castError(UpdatedRemotePeerError.self)
            |> switchToLatest
        }
    } else if let inputChannel = peer.inputChannel {
        return network.request(Api.functions.channels.getChannels(id: [inputChannel]))
        |> mapError { _ -> UpdatedRemotePeerError in
            return .generic
        }
        |> mapToSignal { result -> Signal<Peer, UpdatedRemotePeerError> in
            return postbox.transaction { transaction -> Signal<Peer, UpdatedRemotePeerError> in
                let chats: [Api.Chat]
                switch result {
                case let .chats(chatsData):
                    let c = chatsData.chats
                    chats = c
                case let .chatsSlice(chatsSliceData):
                    let c = chatsSliceData.chats
                    chats = c
                }
                
                let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: [])
                
                if let firstId = chats.first?.peerId, let updatedPeer = parsedPeers.get(firstId), updatedPeer.id == peer.id {
                    return postbox.transaction { transaction -> Peer in
                        updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
                        return updatedPeer
                    }
                    |> mapError { _ -> UpdatedRemotePeerError in
                    }
                } else {
                    return .fail(.generic)
                }
            }
            |> castError(UpdatedRemotePeerError.self)
            |> switchToLatest
        }
    } else {
        return .fail(.generic)
    }
}

func _internal_refreshGlobalPostSearchState(account: Account) -> Signal<Never, NoError> {
    return account.network.request(Api.functions.channels.checkSearchPostsFlood(flags: 0, query: nil))
    |> map(Optional.init)
    |> `catch` { _ -> Signal<Api.SearchPostsFlood?, NoError> in
        return .single(nil)
    }
    |> mapToSignal { result -> Signal<Never, NoError> in
        return account.postbox.transaction { transaction -> Void in
            guard let result else {
                return
            }
            transaction.updatePreferencesEntry(key: PreferencesKeys.globalPostSearchState(), { _ in
                switch result {
                case let .searchPostsFlood(searchPostsFloodData):
                    let (_, totalDaily, remains, waitTill, starsAmount) = (searchPostsFloodData.flags, searchPostsFloodData.totalDaily, searchPostsFloodData.remains, searchPostsFloodData.waitTill, searchPostsFloodData.starsAmount)
                    return PreferencesEntry(TelegramGlobalPostSearchState(
                        totalFreeSearches: totalDaily,
                        remainingFreeSearches: remains,
                        price: StarsAmount(value: starsAmount, nanos: 0),
                        unlockTimestamp: waitTill
                    ))
                }
            })
        }
        |> ignoreValues
    }
}
