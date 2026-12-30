import Display
import TelegramCore

public extension PawlyGramSupportBadge {
    @discardableResult func configure(_ peer: EnginePeer.Id?, russian: Bool, style: Style = .plain) -> Bool {
        let userId = peer.flatMap { $0.namespace == Namespaces.Peer.CloudUser ? $0.id._internalGetInt64Value() : nil }
        return configureUser(userId, russian: russian, style: style)
    }
}
