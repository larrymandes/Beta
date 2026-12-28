import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit

public enum GetMessagesResult {
    case progress
    case result([Message])
}

public enum GetMessagesStrategy  {
    case local
    case cloud(skipLocal: Bool)
}

public enum GetMessagesError {
    case privateChannel
}

func _internal_getMessagesLoadIfNecessary(_ messageIds: [MessageId], postbox: Postbox, network: Network, accountPeerId: PeerId, strategy: GetMessagesStrategy = .cloud(skipLocal: false), requireServerResult: Bool = false) -> Signal<GetMessagesResult, GetMessagesError> {
    let postboxSignal = postbox.transaction { transaction -> ([Message], Set<MessageId>, SimpleDictionary<PeerId, Peer>) in
        var ids = messageIds
        
        // Indexed posts must be verified by Telegram, including after a channel history reset.
        // Never narrow that request to locally cached ids below the old history cutoff.
        if !requireServerResult, let first = ids.first, let cachedData = transaction.getPeerCachedData(peerId: first.peerId) as? CachedChannelData {
            if let minAvailableMessageId = cachedData.minAvailableMessageId {
                ids = ids.filter({$0 < minAvailableMessageId})
            }
        }
        
        var messages:[Message] = []
        var missingMessageIds:Set<MessageId> = Set()
        var supportPeers: SimpleDictionary<PeerId, Peer> = SimpleDictionary()
        for messageId in ids {
            if case let .cloud(skipLocal) = strategy, skipLocal {
                missingMessageIds.insert(messageId)
                if let peer = transaction.getPeer(messageId.peerId) {
                    supportPeers[messageId.peerId] = peer
                }
            } else {
                if let message = transaction.getMessage(messageId) {
                    messages.append(message)
                    
                } else {
                    missingMessageIds.insert(messageId)
                    if let peer = transaction.getPeer(messageId.peerId) {
                        supportPeers[messageId.peerId] = peer
                    }
                }
            }
        }
        return (messages, missingMessageIds, supportPeers)
    }
    
    if case .cloud = strategy {
        return postboxSignal
        |> castError(GetMessagesError.self)
        |> mapToSignal { (existMessages, missingMessageIds, supportPeers) in
            var signals: [Signal<(Peer, [Api.Message], [Api.Chat], [Api.User]), GetMessagesError>] = []
            for (peerId, messageIds) in messagesIdsGroupedByPeerId(missingMessageIds) {
                if let peer = supportPeers[peerId] {
                    var signal: Signal<Api.messages.Messages, MTRpcError>?
                    if peerId.namespace == Namespaces.Peer.CloudUser || peerId.namespace == Namespaces.Peer.CloudGroup {
                        signal = network.request(Api.functions.messages.getMessages(id: messageIds.map({ Api.InputMessage.inputMessageID(.init(id: $0.id)) })))
                    } else if peerId.namespace == Namespaces.Peer.CloudChannel {
                        if let inputChannel = apiInputChannel(peer) {
                            signal = network.request(Api.functions.channels.getMessages(channel: inputChannel, id: messageIds.map({ Api.InputMessage.inputMessageID(.init(id: $0.id)) })))
                        }
                    }
                    if let signal = signal {
                        signals.append(signal |> map { result in
                            switch result {
                                case let .messages(messagesData):
                                    let (messages, _, chats, users) = (messagesData.messages, messagesData.topics, messagesData.chats, messagesData.users)
                                    return (peer, messages, chats, users)
                                case let .messagesSlice(messagesSliceData):
                                    let (_, _, _, _, _, messages, _, chats, users) = (messagesSliceData.flags, messagesSliceData.count, messagesSliceData.nextRate, messagesSliceData.offsetIdOffset, messagesSliceData.searchFlood, messagesSliceData.messages, messagesSliceData.topics, messagesSliceData.chats, messagesSliceData.users)
                                    return (peer, messages, chats, users)
                                case let .channelMessages(channelMessagesData):
                                    let (_, _, _, _, messages, apiTopics, chats, users) = (channelMessagesData.flags, channelMessagesData.pts, channelMessagesData.count, channelMessagesData.offsetIdOffset, channelMessagesData.messages, channelMessagesData.topics, channelMessagesData.chats, channelMessagesData.users)
                                    let _ = apiTopics
                                    return (peer, messages, chats, users)
                                case .messagesNotModified:
                                    return (peer, [], [], [])
                            }
                            } |> `catch` { error in
                                if error.errorDescription == "CHANNEL_PRIVATE" {
                                    return .fail(.privateChannel)
                                } else {
                                    return Signal<(Peer, [Api.Message], [Api.Chat], [Api.User]), GetMessagesError>.single((peer, [], [], []))
                                }
                            })
                    }
                }
            }
            
            return .single(.progress) 
            |> castError(GetMessagesError.self)
            |> then(combineLatest(signals) |> mapToSignal { results -> Signal<GetMessagesResult, GetMessagesError> in
                return postbox.transaction { transaction -> GetMessagesResult in
                    var confirmed = Set<MessageId>()
                    var remote = [MessageId: Message]()
                    for (peer, messages, chats, users) in results {
                        if !messages.isEmpty {
                            var storeMessages: [StoreMessage] = []
                            // Match Telegram's public-channel search. A guest has no durable
                            // history here, so do not depend on re-reading a random insertion.
                            var peers: [PeerId: Peer] = [peer.id: peer]
                            if requireServerResult {
                                for user in users {
                                    if let user = TelegramUser.merge(transaction.getPeer(user.peerId) as? TelegramUser, rhs: user) {
                                        peers[user.id] = user
                                    }
                                }
                                for chat in chats {
                                    if let channel = mergeGroupOrChannel(lhs: transaction.getPeer(chat.peerId), rhs: chat) {
                                        peers[channel.id] = channel
                                    }
                                }
                            }
                            
                            for message in messages {
                                if let message = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: peer.isForumOrMonoForum) {
                                    if requireServerResult {
                                        guard case let .Id(receivedId) = message.id, missingMessageIds.contains(receivedId),
                                              receivedId.peerId == peer.id, confirmed.insert(receivedId).inserted else { continue }
                                        remote[receivedId] = locallyRenderedMessage(message: message, peers: peers)
                                        if transaction.getMessage(receivedId) != nil {
                                            transaction.updateMessage(receivedId, update: { _ in
                                                return .update(message)
                                            })
                                            continue
                                        }
                                    }
                                    storeMessages.append(message)
                                }
                            }
                            _ = transaction.addMessages(storeMessages, location: .Random)
                        }
                        
                        let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: users)
                        updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
                    }
                    var loadedMessages:[Message] = []
                    // A deleted post or an empty RPC response must not resurrect stale Postbox data.
                    for messageId in missingMessageIds where !requireServerResult || confirmed.contains(messageId) {
                        if let message = remote[messageId] ?? transaction.getMessage(messageId) {
                            loadedMessages.append(message)
                        }
                    }
                    
                    return .result(existMessages + loadedMessages)
                }
                |> castError(GetMessagesError.self)
            })
        }
    } else {
        return postboxSignal
        |> castError(GetMessagesError.self)
        |> map {
            return .result($0.0)
        }
    }
}
