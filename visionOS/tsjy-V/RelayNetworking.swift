import Foundation
import Security

/// Public WSS respects the device's configured proxy; LAN WS keeps its direct session.
func makeRelayWebSocketSession() -> URLSession {
    let configuration = URLSessionConfiguration.default
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.urlCache = nil
    return URLSession(configuration: configuration)
}

/// Shared with the visionOS target. Credentials travel in a header, never in a URL.
struct RelayConnectionConfiguration {
    var baseURL: String
    var roomID: String
    var token: String

    var displayEndpoint: String {
        guard let url = try? endpoint(channel: "control", role: "provider") else { return "未配置或配置无效" }
        return url.absoluteString
    }

    func endpoint(channel: String, role: String) throws -> URL {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = base.contains("://") ? base : "wss://" + base
        guard var parts = URLComponents(string: text),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.port == nil || (1...65535).contains(parts.port!) else {
            throw RelayConfigurationError.invalidAddress
        }
        switch parts.scheme?.lowercased() {
        case "wss", "https": parts.scheme = "wss"
        case "ws", "http":
            guard ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) else {
                throw RelayConfigurationError.requiresEncryption
            }
            parts.scheme = "ws"
        default: throw RelayConfigurationError.invalidAddress
        }
        guard !roomID.isEmpty, roomID.utf8.count <= 64,
              roomID.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              ["video", "control"].contains(channel), ["provider", "consumer"].contains(role) else {
            throw RelayConfigurationError.invalidRoom
        }
        let prefix = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        parts.path = (prefix.isEmpty ? "" : "/" + prefix) + "/v1/relay/\(roomID)/\(channel)/\(role)"
        guard let result = parts.url else { throw RelayConfigurationError.invalidAddress }
        return result
    }

    func request(channel: String, role: String) throws -> URLRequest {
        guard token.utf8.count >= 43, token.utf8.count <= 256,
              token.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw RelayConfigurationError.invalidToken
        }
        var result = URLRequest(url: try endpoint(channel: channel, role: role))
        result.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        result.timeoutInterval = 12
        result.cachePolicy = .reloadIgnoringLocalCacheData
        return result
    }
}

enum RelayConfigurationError: LocalizedError {
    case invalidAddress, requiresEncryption, invalidRoom, invalidToken

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "请填写有效的中继地址，例如 wss://relay.example.com；不要在地址中附加密钥。"
        case .requiresEncryption: return "公网中继必须使用 wss:// 加密连接；ws:// 仅用于本机回环测试。"
        case .invalidRoom: return "现场编号应为 1–64 个字母、数字、下划线或短横线。"
        case .invalidToken: return "请填写服务器分配的 43–256 位密钥，仅包含字母、数字、下划线或短横线。"
        }
    }
}

enum RelayCredentialStore {
    private static let service = "com.tsjy.remote-relay"

    static func load(account: String) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法读取已保存的中继密钥"])
        }
        return value
    }

    static func save(_ value: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
            return
        }
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(attributes) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "中继密钥未能保存到钥匙串，请重新输入后再试"])
        }
    }
}

/// The gateway issues expiring leases using its own monotonic clock, avoiding clock-skew checks.
final class RemoteControlFreshnessGuard {
    private var sessionID: String?
    private var leases: [String: TimeInterval] = [:]
    private var commands: Set<String> = []
    private let now: () -> TimeInterval
    let leaseLifetime: TimeInterval
    private let commandLimit: Int
    var requiresNewSession: Bool { commands.count >= commandLimit }

    init(leaseLifetime: TimeInterval = 2, commandLimit: Int = 65536, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.leaseLifetime = leaseLifetime
        self.commandLimit = commandLimit
        self.now = now
    }

    func reset(sessionID: String? = nil) {
        self.sessionID = sessionID
        leases.removeAll()
        commands.removeAll()
    }

    func issueLease(sessionID: String) -> String? {
        guard self.sessionID == sessionID else { return nil }
        prune()
        // Heartbeats normally create four live leases; this also bounds a misbehaving peer.
        guard leases.count < 32 else { return nil }
        let value = UUID().uuidString
        leases[value] = now() + leaseLifetime
        return value
    }

    func validate(sessionID: String?, leaseID: String?, commandID: String?) -> (accepted: Bool, message: String) {
        prune()
        guard let sessionID, self.sessionID == sessionID else { return (false, "远程会话已失效，请重新连接") }
        guard let leaseID, let deadline = leases[leaseID], deadline > now() else {
            return (false, "指令已过期，请等待连接恢复后重新操作")
        }
        guard let commandID, !commandID.isEmpty, commandID.utf8.count <= 128 else { return (false, "指令编号无效") }
        guard !commands.contains(commandID) else { return (false, "重复指令已拒绝") }
        guard !requiresNewSession else { return (false, "本次会话已达到指令上限，请重新连接后解锁控制") }
        commands.insert(commandID)
        return (true, "指令有效")
    }

    private func prune() {
        let time = now()
        leases = leases.filter { $0.value > time }
    }
}
