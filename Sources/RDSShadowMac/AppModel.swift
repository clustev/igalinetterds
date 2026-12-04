import Foundation
import CryptoKit

final class AppModel {
    private(set) var servers: [RDSServer]
    private let defaults: UserDefaults
    private let storageKey = "rds-shadow-mac.servers.v1"
    private let configurationKey = "rds-shadow-mac.configuration.v1"
    private(set) var configuration: RDSAppConfiguration
    private var sessionCredentials: [UUID: RDSCredentials] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([RDSServer].self, from: data) {
            servers = decoded
        } else {
            servers = []
        }
        if let data = defaults.data(forKey: configurationKey),
           let decoded = try? JSONDecoder().decode(RDSAppConfiguration.self, from: data) {
            configuration = decoded
        } else {
            configuration = RDSAppConfiguration()
        }
    }

    @discardableResult
    func addServer(name: String, hostname: String, domain: String, username: String, collection: String = "") -> RDSServer? {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedCollection = collection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedName.isEmpty, !cleanedHost.isEmpty else { return nil }
        let server = RDSServer(
            name: cleanedName,
            hostname: cleanedHost,
            domain: cleanedDomain.isEmpty ? nil : cleanedDomain,
            username: cleanedUsername.isEmpty ? nil : cleanedUsername,
            collection: cleanedCollection.isEmpty ? nil : cleanedCollection
        )
        servers.append(server)
        saveServers()
        return server
    }

    @discardableResult
    func updateServer(id: UUID, name: String, hostname: String, domain: String, username: String, collection: String) -> RDSServer? {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedCollection = collection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedName.isEmpty, !cleanedHost.isEmpty,
              let index = servers.firstIndex(where: { $0.id == id }) else { return nil }

        let current = servers[index]
        if (current.domain ?? "") != cleanedDomain || (current.username ?? "") != cleanedUsername {
            sessionCredentials.removeValue(forKey: id)
        }
        let updated = RDSServer(
            id: current.id,
            name: cleanedName,
            hostname: cleanedHost,
            domain: cleanedDomain.isEmpty ? nil : cleanedDomain,
            username: cleanedUsername.isEmpty ? nil : cleanedUsername,
            collection: cleanedCollection.isEmpty ? nil : cleanedCollection
        )
        servers[index] = updated
        saveServers()
        return updated
    }

    func removeServer(id: UUID) {
        sessionCredentials.removeAll()
        servers.removeAll { $0.id == id }
        saveServers()
    }

    func updateIdentity(id: UUID, domain: String, username: String) {
        let cleanedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = servers.firstIndex(where: { $0.id == id }) {
            let currentDomain = servers[index].domain ?? ""
            let currentUsername = servers[index].username ?? ""
            if currentDomain != cleanedDomain || currentUsername != cleanedUsername {
                sessionCredentials.removeAll()
            }
            servers[index].domain = cleanedDomain.isEmpty ? nil : cleanedDomain
            servers[index].username = cleanedUsername.isEmpty ? nil : cleanedUsername
            saveServers()
            return
        }
        guard let host = configuration.brokerHosts.first(where: { Self.brokerIdentifier(for: $0) == id }) else { return }
        let currentDomain = configuration.brokerDomains[host] ?? servers.first?.domain ?? ""
        let currentUsername = configuration.brokerUsernames[host] ?? servers.first?.username ?? ""
        if currentDomain != cleanedDomain || currentUsername != cleanedUsername {
            sessionCredentials.removeAll()
        }
        configuration.brokerDomains[host] = cleanedDomain
        configuration.brokerUsernames[host] = cleanedUsername
        saveConfiguration()
    }

    func credentialsForCurrentSession(profileID: UUID) -> RDSCredentials? {
        sessionCredentials[profileID]
    }

    func cacheCredentialsForCurrentSession(_ credentials: RDSCredentials, profileID: UUID) {
        sessionCredentials[profileID] = credentials
    }

    var connectionProfiles: [RDSServer] {
        var configuredHosts = Set(servers.map { $0.hostname.lowercased() })
        let defaultIdentity = servers.first
        let brokerProfiles = configuration.brokerHosts.compactMap { rawHost -> RDSServer? in
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, configuredHosts.insert(host.lowercased()).inserted else { return nil }
            return RDSServer(
                id: Self.brokerIdentifier(for: host),
                name: host,
                hostname: host,
                domain: configuration.brokerDomains[host] ?? defaultIdentity?.domain,
                username: configuration.brokerUsernames[host] ?? defaultIdentity?.username
            )
        }
        return servers + brokerProfiles
    }

    static func brokerIdentifier(for host: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(host.lowercased().utf8)).prefix(16))
        return UUID(uuid: (
            digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
        ))
    }

    func updateConfiguration(_ update: (inout RDSAppConfiguration) -> Void) {
        update(&configuration)
        let validProfileIDs = Set(connectionProfiles.map(\.id))
        sessionCredentials = sessionCredentials.filter { validProfileIDs.contains($0.key) }
        saveConfiguration()
    }

    func replace(from archive: RDSConfigurationArchive) throws {
        guard archive.formatVersion == 1 else {
            throw AppModelError.unsupportedConfigurationVersion(archive.formatVersion)
        }
        guard archive.servers.allSatisfy({ !$0.hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw AppModelError.invalidConfiguration
        }
        servers = archive.servers
        configuration = archive.configuration
        sessionCredentials.removeAll()
        saveServers()
        saveConfiguration()
    }

    func makeArchive() -> RDSConfigurationArchive {
        RDSConfigurationArchive(formatVersion: 1, servers: servers, configuration: configuration)
    }

    private func saveServers() {
        guard let data = try? JSONEncoder().encode(servers) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private func saveConfiguration() {
        guard let data = try? JSONEncoder().encode(configuration) else { return }
        defaults.set(data, forKey: configurationKey)
    }
}

enum AppModelError: LocalizedError {
    case unsupportedConfigurationVersion(Int)
    case invalidConfiguration

    var errorDescription: String? {
        switch self {
        case .unsupportedConfigurationVersion(let version):
            return "Версия файла конфигурации не поддерживается: \(version)."
        case .invalidConfiguration:
            return "Файл конфигурации содержит некорректный адрес сервера."
        }
    }
}
