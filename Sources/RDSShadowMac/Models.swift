import Foundation

struct RDSServer: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var hostname: String
    var domain: String?
    var username: String?
    var collection: String?

    init(id: UUID = UUID(), name: String, hostname: String, domain: String? = nil, username: String? = nil, collection: String? = nil) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.domain = domain
        self.username = username
        self.collection = collection
    }
}

struct RDSAppConfiguration: Codable, Sendable {
    var brokerHosts: [String] = []
    var brokerDomains: [String: String] = [:]
    var brokerUsernames: [String: String] = [:]
    var updPaths: [String] = []
    var profileRedirectionPath = ""
    var domainControllerHost = ""
    var profilePathTemplate = "smb://{host}/C$/Users/{username}"
    var refreshIntervalSeconds = 0
    var initialVisibleSessions = 10
    var loginHistoryLimit = 100
    var enabledFeatures: Set<String> = ["profile", "unlock", "processes"]

    static let featureNames: [(id: String, title: String, detail: String)] = [
        ("profile", "Открытие папки профиля", "Открывает профиль по SMB в Finder."),
        ("unlock", "Разблокировка доменной учётной записи", "Сбрасывает lockoutTime через LDAP на контроллере домена."),
        ("processes", "Процессы пользователя", "Запрашивает список процессов выбранной сессии.")
    ]

    private enum CodingKeys: String, CodingKey {
        case brokerHosts, brokerDomains, brokerUsernames, updPaths, profileRedirectionPath, domainControllerHost
        case profilePathTemplate, refreshIntervalSeconds, initialVisibleSessions, loginHistoryLimit, enabledFeatures
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        brokerHosts = try container.decodeIfPresent([String].self, forKey: .brokerHosts) ?? []
        brokerDomains = try container.decodeIfPresent([String: String].self, forKey: .brokerDomains) ?? [:]
        brokerUsernames = try container.decodeIfPresent([String: String].self, forKey: .brokerUsernames) ?? [:]
        updPaths = try container.decodeIfPresent([String].self, forKey: .updPaths) ?? []
        profileRedirectionPath = try container.decodeIfPresent(String.self, forKey: .profileRedirectionPath) ?? ""
        domainControllerHost = try container.decodeIfPresent(String.self, forKey: .domainControllerHost) ?? ""
        profilePathTemplate = try container.decodeIfPresent(String.self, forKey: .profilePathTemplate) ?? "smb://{host}/C$/Users/{username}"
        refreshIntervalSeconds = try container.decodeIfPresent(Int.self, forKey: .refreshIntervalSeconds) ?? 0
        initialVisibleSessions = min(max(try container.decodeIfPresent(Int.self, forKey: .initialVisibleSessions) ?? 10, 5), 20)
        loginHistoryLimit = try container.decodeIfPresent(Int.self, forKey: .loginHistoryLimit) ?? 100
        enabledFeatures = try container.decodeIfPresent(Set<String>.self, forKey: .enabledFeatures) ?? Set(Self.featureNames.map(\.id))
    }
}

struct RDSConfigurationArchive: Codable, Sendable {
    let formatVersion: Int
    let servers: [RDSServer]
    let configuration: RDSAppConfiguration
}

struct RDSSession: Identifiable, Hashable, Sendable {
    var id: String { "\(host):\(sessionID)" }
    var credentialProfileID: UUID? = nil
    let sessionID: String
    let username: String
    let domain: String
    let clientName: String
    let clientAddress: String
    let collection: String
    let host: String
    let state: SessionState
    let logonTime: Date?

    func usingCredentialProfile(_ profileID: UUID) -> RDSSession {
        var copy = self
        copy.credentialProfileID = profileID
        return copy
    }
}

struct RDSServerInventory: Identifiable, Sendable {
    let id: UUID
    let collection: String
    let name: String
    let ipAddress: String
    let operatingSystem: String
    let lastLogon: Date?
    let sessionCount: Int
    let state: String
}

enum SessionState: String, Hashable, Sendable {
    case active = "Активна"
    case disconnected = "Отключена"
    case unknown = "Неизвестно"
}
