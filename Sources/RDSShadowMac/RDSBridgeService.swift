import Foundation

struct RDSCredentials: Sendable {
    let domain: String
    let username: String
    let password: String
}

enum RDSBridgeError: LocalizedError {
    case missingBridge
    case missingPython
    case bridgeFailed(String)
    case shadowRequestTimedOut(Int)
    case requestTimedOut(Int)
    case invalidResponse
    case missingFreeRDP
    case unsupportedFreeRDP(String)

    var errorDescription: String? {
        switch self {
        case .missingBridge:
            return "В приложении отсутствует встроенный модуль RDS. Переустановите приложение или пересоберите пакет."
        case .missingPython:
            return "В приложении отсутствует встроенный модуль RDS. Переустановите приложение или пересоберите пакет."
        case .bridgeFailed(let message):
            return message
        case .shadowRequestTimedOut(let seconds):
            return "RDS не ответил на теневой запрос за \(seconds) секунд. Проверьте, что активная сессия может показать запрос согласия и что соединение с сервером доступно. Для режима без запроса согласия проверьте политику RDS на сервере."
        case .requestTimedOut(let seconds):
            return "Сервер RDS не ответил за \(seconds) секунд. Проверьте доступность сервера и повторите запрос."
        case .invalidResponse:
            return "RDS-мост вернул ответ, который приложение не смогло разобрать."
        case .missingFreeRDP:
            return "В приложении отсутствует встроенный RDP-клиент. Переустановите приложение или пересоберите пакет."
        case .unsupportedFreeRDP(let version):
            return "Встроенный RDP-клиент имеет неподдерживаемую версию (\(version)). Пересоберите приложение."
        }
    }
}

private struct BridgeSession: Decodable, Sendable {
    let sessionID: Int
    let username: String
    let domain: String
    let clientName: String
    let clientAddress: String
    let collection: String
    let host: String
    let state: String
    let logonTime: Date?

    func makeModel() -> RDSSession {
        let sessionState: SessionState
        switch state.lowercased() {
        case "active": sessionState = .active
        case "disconnected": sessionState = .disconnected
        default: sessionState = .unknown
        }
        return RDSSession(
            sessionID: String(sessionID),
            username: username,
            domain: domain,
            clientName: clientName,
            clientAddress: clientAddress,
            collection: collection,
            host: host,
            state: sessionState,
            logonTime: logonTime
        )
    }
}

private struct BridgeResponse: Decodable, Sendable {
    let ok: Bool
    let error: String?
    let diagnostic: BridgeOperationDiagnostic?
    let messageResult: BridgeMessageResult?
    let sessions: [BridgeSession]?
    let invitation: String?
    let processes: [BridgeProcess]?
    let details: BridgeSessionDetails?
    let loginEvents: [BridgeLoginEvent]?
    let serverInfo: BridgeServerInfo?
    let brokerServers: [BridgeBrokerServer]?
}

private struct BridgeOperationDiagnostic: Decodable, Sendable {
    let operation: String?
    let server: String?
    let sessionID: Int?
    let rpcMethod: String?
    let stage: String?
    let errorType: String?

    var lines: [String] {
        [
            operation.map { "Операция: \($0)" },
            server.map { "Сервер: \($0)" },
            sessionID.map { "Сессия: \($0)" },
            rpcMethod.map { "RPC: \($0)" },
            stage.map { "Этап: \($0)" },
            errorType.map { "Тип ошибки: \($0)" }
        ].compactMap { $0 }
    }
}

struct BridgeMessageResult: Decodable, Sendable {
    let rpcMethod: String
    let server: String
    let sessionID: Int
    let queued: Bool
    let responseCode: Int
    let errorCode: Int
}

private struct BridgeBrokerServer: Decodable, Sendable {
    let hostname: String
    let collection: String
}

private struct BridgeServerInfo: Decodable, Sendable {
    let ipAddress: String
    let operatingSystem: String
}

private struct BridgeProcess: Decodable, Sendable {
    let processID: Int
    let name: String
}

private struct BridgeSessionDetails: Decodable, Sendable {
    let sessionName: String
    let sessionState: String
    let connectTime: Date?
    let disconnectTime: Date?
    let lastInputTime: Date?
    let protocolDataSize: Int?
}

private struct BridgeLoginEvent: Decodable, Sendable {
    let recordNumber: Int
    let eventID: Int
    let eventName: String
    let time: Date
    let username: String
    let domain: String
    let logonType: String
    let ipAddress: String
}

struct RDSSessionProcess: Identifiable, Sendable {
    let processID: Int
    let name: String

    var id: Int { processID }
}

struct RDSSessionDetails: Sendable {
    let sessionName: String
    let sessionState: String
    let connectTime: Date?
    let disconnectTime: Date?
    let lastInputTime: Date?
    let protocolDataSize: Int?
}

struct RDSLoginEvent: Identifiable, Sendable {
    let recordNumber: Int
    let eventID: Int
    let eventName: String
    let time: Date
    let username: String
    let domain: String
    let logonType: String
    let ipAddress: String

    var id: Int { recordNumber }
}

struct RDSBridgeService: Sendable {
    func loadSessions(server: RDSServer, credentials: RDSCredentials) throws -> [RDSSession] {
        let response = try runBridge([
            "operation": "sessions",
            "host": server.hostname,
            "domain": credentials.domain,
            "username": credentials.username,
            "password": credentials.password
        ])
        guard let sessions = response.sessions else { throw RDSBridgeError.invalidResponse }
        return sessions.map { $0.makeModel() }
    }

    func loadBrokerSessions(server: RDSServer, credentials: RDSCredentials) throws -> [RDSSession] {
        let response = try runBridge([
            "operation": "brokerSessions",
            "host": server.hostname,
            "domain": credentials.domain,
            "username": credentials.username,
            "password": credentials.password
        ])
        guard let sessions = response.sessions else { throw RDSBridgeError.invalidResponse }
        return sessions.map { $0.makeModel() }
    }

    func discoverBrokerServers(server: RDSServer, credentials: RDSCredentials) throws -> [RDSServer] {
        let response = try runBridge([
            "operation": "brokerServers",
            "host": server.hostname,
            "domain": credentials.domain,
            "username": credentials.username,
            "password": credentials.password
        ])
        guard let discovered = response.brokerServers else { throw RDSBridgeError.invalidResponse }
        return discovered.map {
            RDSServer(
                name: $0.hostname,
                hostname: $0.hostname,
                domain: credentials.domain,
                username: credentials.username,
                collection: $0.collection
            )
        }
    }

    func makeShadowInvitation(
        session: RDSSession,
        credentials: RDSCredentials,
        control: Bool,
        requestPermission: Bool
    ) throws -> String {
        guard let sessionID = Int(session.sessionID) else { throw RDSBridgeError.invalidResponse }
        let response = try runBridge([
            "operation": "shadow",
            "host": session.host,
            "sessionID": sessionID,
            "domain": credentials.domain,
            "username": credentials.username,
            "password": credentials.password,
            "control": control,
            "requestPermission": requestPermission
        ], timeout: requestPermission ? 120 : 30)
        guard let invitation = response.invitation, invitation.hasPrefix("<E") else {
            throw RDSBridgeError.invalidResponse
        }
        return invitation
    }

    func sendMessage(
        session: RDSSession,
        credentials: RDSCredentials,
        title: String,
        message: String
    ) throws -> BridgeMessageResult {
        let response = try runBridge(sessionRequest(
            operation: "sendMessage", session: session, credentials: credentials,
            extra: ["title": title, "message": message]
        ))
        guard let messageResult = response.messageResult else { throw RDSBridgeError.invalidResponse }
        return messageResult
    }

    func disconnectSession(session: RDSSession, credentials: RDSCredentials) throws {
        _ = try runBridge(sessionRequest(operation: "disconnect", session: session, credentials: credentials))
    }

    func logoffSession(session: RDSSession, credentials: RDSCredentials) throws {
        _ = try runBridge(sessionRequest(operation: "logoff", session: session, credentials: credentials))
    }

    func loadProcesses(session: RDSSession, credentials: RDSCredentials) throws -> [RDSSessionProcess] {
        let response = try runBridge(sessionRequest(operation: "processes", session: session, credentials: credentials))
        guard let processes = response.processes else { throw RDSBridgeError.invalidResponse }
        return processes.map { RDSSessionProcess(processID: $0.processID, name: $0.name) }
    }

    func loadSessionDetails(session: RDSSession, credentials: RDSCredentials) throws -> RDSSessionDetails {
        let response = try runBridge(sessionRequest(operation: "sessionDetails", session: session, credentials: credentials))
        guard let details = response.details else { throw RDSBridgeError.invalidResponse }
        return RDSSessionDetails(
            sessionName: details.sessionName,
            sessionState: details.sessionState,
            connectTime: details.connectTime,
            disconnectTime: details.disconnectTime,
            lastInputTime: details.lastInputTime,
            protocolDataSize: details.protocolDataSize
        )
    }

    func loadLoginHistory(session: RDSSession, credentials: RDSCredentials, limit: Int = 100) throws -> [RDSLoginEvent] {
        var request = sessionRequest(operation: "loginHistory", session: session, credentials: credentials)
        request["sessionUsername"] = session.username
        request["limit"] = min(max(limit, 10), 500)
        let response = try runBridge(request)
        guard let events = response.loginEvents else { throw RDSBridgeError.invalidResponse }
        return events.map {
            RDSLoginEvent(
                recordNumber: $0.recordNumber,
                eventID: $0.eventID,
                eventName: $0.eventName,
                time: $0.time,
                username: $0.username,
                domain: $0.domain,
                logonType: $0.logonType,
                ipAddress: $0.ipAddress
            )
        }
    }

    func loadInventory(server: RDSServer, credentials: RDSCredentials) throws -> RDSServerInventory {
        let sessions = try loadSessions(server: server, credentials: credentials)
        let response = try runBridge([
            "operation": "serverInfo",
            "host": server.hostname,
            "domain": credentials.domain,
            "username": credentials.username,
            "password": credentials.password
        ])
        guard let info = response.serverInfo else { throw RDSBridgeError.invalidResponse }
        return RDSServerInventory(
            id: server.id,
            collection: server.collection ?? "—",
            name: server.name,
            ipAddress: info.ipAddress,
            operatingSystem: info.operatingSystem,
            lastLogon: sessions.compactMap(\.logonTime).max(),
            sessionCount: sessions.count,
            state: "В работе"
        )
    }

    func unlockAccount(
        session: RDSSession,
        credentials: RDSCredentials,
        domainControllerHost: String
    ) throws {
        let controller = domainControllerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !controller.isEmpty else {
            throw RDSBridgeError.bridgeFailed("Укажите имя контроллера домена в разделе «Конфигурация».")
        }
        _ = try runBridge([
            "operation": "unlockAccount",
            "host": controller,
            "domain": credentials.domain.isEmpty ? session.domain : credentials.domain,
            "username": credentials.username,
            "password": credentials.password,
            "accountUsername": session.username
        ])
    }

    private func sessionRequest(
        operation: String,
        session: RDSSession,
        credentials: RDSCredentials,
        extra: [String: Any] = [:]
    ) -> [String: Any] {
        var request: [String: Any] = [
            "operation": operation,
            "host": session.host,
            "sessionID": Int(session.sessionID) ?? -1,
            "domain": credentials.domain,
            "username": credentials.username,
            "password": credentials.password
        ]
        extra.forEach { request[$0.key] = $0.value }
        return request
    }

    func freeRDPClientURL() throws -> URL {
        let names = ["sdl-freerdp3", "sdl-freerdp"]
        guard let toolsDirectory = Bundle.main.resourceURL?.appendingPathComponent("Tools", isDirectory: true) else {
            throw RDSBridgeError.missingFreeRDP
        }
        for name in names {
            let url = toolsDirectory.appendingPathComponent(name)
            guard FileManager.default.isExecutableFile(atPath: url.path) else { continue }
            let versionURL = toolsDirectory.appendingPathComponent("freerdp-version.txt")
            if let version = try? String(contentsOf: versionURL, encoding: .utf8) {
                let version = version.trimmingCharacters(in: .whitespacesAndNewlines)
                if !version.isEmpty, !meetsMinimumFreeRDP(version) {
                    throw RDSBridgeError.unsupportedFreeRDP(version)
                }
            }
            return url
        }
        throw RDSBridgeError.missingFreeRDP
    }

    private func meetsMinimumFreeRDP(_ version: String) -> Bool {
        let components = version.split(separator: ".").compactMap { UInt32($0) }
        guard components.count == 3 else { return false }
        let candidate = components[0] * 1_000_000 + components[1] * 1_000 + components[2]
        return candidate >= 3_032_000
    }

    private func runBridge(_ request: [String: Any], timeout: TimeInterval = 90) throws -> BridgeResponse {
        let bundledHelper = Bundle.main.resourceURL?
            .appendingPathComponent("Tools/rds_bridge/rds_bridge", isDirectory: false)
        let hasBundledHelper = bundledHelper.map { FileManager.default.isExecutableFile(atPath: $0.path) } == true
        let script = hasBundledHelper ? nil : bridgeScriptURL()
        let python = hasBundledHelper ? nil : pythonURL()
        guard hasBundledHelper || (script != nil && python != nil) else {
            throw RDSBridgeError.missingBridge
        }

        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RDSShadowBridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let stdoutURL = temporaryDirectory.appendingPathComponent("stdout.json")
        let stderrURL = temporaryDirectory.appendingPathComponent("stderr.txt")
        guard FileManager.default.createFile(atPath: stdoutURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              FileManager.default.createFile(atPath: stderrURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let stdout = try? FileHandle(forWritingTo: stdoutURL),
              let stderr = try? FileHandle(forWritingTo: stderrURL) else {
            throw RDSBridgeError.invalidResponse
        }

        let input = Pipe()
        let process = Process()
        if hasBundledHelper, let bundledHelper {
            process.executableURL = bundledHelper
            process.arguments = []
            process.currentDirectoryURL = bundledHelper.deletingLastPathComponent()
        } else if let script, let python {
            process.executableURL = python
            process.arguments = [script.path]
            process.currentDirectoryURL = script.deletingLastPathComponent()
        }
        process.standardInput = input
        process.standardOutput = stdout
        process.standardError = stderr
        let processExited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in processExited.signal() }

        do {
            try process.run()
            let requestData = try JSONSerialization.data(withJSONObject: request)
            try input.fileHandleForWriting.write(contentsOf: requestData)
            try input.fileHandleForWriting.close()
            if processExited.wait(timeout: .now() + timeout) == .timedOut {
                process.terminate()
                process.waitUntilExit()
                try stdout.close()
                try stderr.close()
                if request["operation"] as? String == "shadow" {
                    throw RDSBridgeError.shadowRequestTimedOut(Int(timeout))
                }
                throw RDSBridgeError.requestTimedOut(Int(timeout))
            }
            try stdout.close()
            try stderr.close()
        } catch {
            try? input.fileHandleForWriting.close()
            try? stdout.close()
            try? stderr.close()
            throw error
        }

        let data = try Data(contentsOf: stdoutURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let response = try? decoder.decode(BridgeResponse.self, from: data) else {
            let detail = (try? String(contentsOf: stderrURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if process.terminationStatus != 0, let detail, !detail.isEmpty {
                throw RDSBridgeError.bridgeFailed(detail)
            }
            throw RDSBridgeError.invalidResponse
        }
        guard response.ok else {
            var message = response.error ?? "RDS-сервер отклонил запрос."
            if let diagnostic = response.diagnostic, !diagnostic.lines.isEmpty {
                message += "\n\nДиагностика:\n" + diagnostic.lines.joined(separator: "\n")
            }
            throw RDSBridgeError.bridgeFailed(message)
        }
        return response
    }

    private func bridgeScriptURL() -> URL? {
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("Tools/rds_bridge.py"))
        }
        // The release app omits SwiftPM's generated resource bundle, whose accessor traps when it is absent.
        let sourceDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(sourceDirectory.appendingPathComponent("Sources/RDSShadowMac/Resources/rds_bridge.py"))
        return candidates.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    private func pythonURL() -> URL? {
        let projectDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [projectDirectory.appendingPathComponent(".tools/venv/bin/python3")]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

@MainActor
final class FreeRDPShadowLauncher {
    struct Termination: Sendable {
        let wasSignaled: Bool
        let status: Int32
        let diagnostic: String
    }

    private struct RunningClient {
        let process: Process
        let temporaryDirectory: URL
        let standardOutput: FileHandle
        let standardError: FileHandle
        let sessionIconNumber: Int?
    }

    private var runningClients: [UUID: RunningClient] = [:]

    func launch(
        invitation: String,
        credentials: RDSCredentials,
        clientURL: URL,
        displayName: String,
        onExit: @escaping @MainActor (Termination) -> Void
    ) throws {
        let id = UUID()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RDSShadow-\(id.uuidString)", isDirectory: true)
        let freerdpConfigDirectory = directory.appendingPathComponent("freerdp-config", isDirectory: true)
        let sessionTitle = Self.shortDisplayName(for: displayName)
        let occupiedNumbers = Set(runningClients.values.compactMap { client in
            client.process.isRunning ? client.sessionIconNumber : nil
        })
        let sessionIconNumber = (1...5).first { !occupiedNumbers.contains($0) }

        let invitationURL = directory.appendingPathComponent("session.msrcIncident")
        let argumentsURL = directory.appendingPathComponent("client.args")
        let stdoutURL = directory.appendingPathComponent("client.stdout")
        let stderrURL = directory.appendingPathComponent("client.stderr")
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.createDirectory(
                at: freerdpConfigDirectory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            try Data(invitation.utf8).write(to: invitationURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: invitationURL.path)

            let credentialArguments = [credentials.username, credentials.domain, credentials.password]
            guard credentialArguments.allSatisfy({ !$0.contains("\n") && !$0.contains("\r") }) else {
                throw RDSBridgeError.bridgeFailed("В полях учётных данных нельзя использовать переносы строк.")
            }
            var arguments = [invitationURL.path, "/u:\(credentials.username)"]
            if !credentials.domain.isEmpty { arguments.append("/d:\(credentials.domain)") }
            arguments.append("/p:\(credentials.password)")
            // Start windowed. Forcing fullscreen makes SDL supply an invalid 128x128 monitor
            // layout on some macOS setups before the remote desktop connection is established.
            arguments.append(contentsOf: [
                "/cert:ignore",
                "/t:\(sessionTitle)", "/size:1280x800", "+smart-sizing", "/multimon:off", "-toggle-fullscreen",
                "/auto-reconnect", "/auto-reconnect-max-retries:5",
                "/clipboard:direction-to:all,files-to:all"
            ])
            try Data((arguments.joined(separator: "\n") + "\n").utf8).write(to: argumentsURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: argumentsURL.path)

            guard FileManager.default.createFile(atPath: stdoutURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
                  FileManager.default.createFile(atPath: stderrURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw RDSBridgeError.invalidResponse
            }
            let stdout = try FileHandle(forWritingTo: stdoutURL)
            let stderr = try FileHandle(forWritingTo: stderrURL)

            let process = Process()
            // Launch the signed FreeRDP executable directly from the app bundle.
            // Copying it to a per-session temporary .app makes macOS deny the sandbox
            // process extension needed for networking, which ends in a broken pipe.
            process.executableURL = clientURL
            // FreeRDP reads the credential arguments from a mode-0600 temporary file,
            // so the password is not exposed in the process command line.
            process.arguments = ["/args-from:file:\(argumentsURL.path)"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr
            var environment = ProcessInfo.processInfo.environment
            // Do not inherit machine-specific FreeRDP settings that can silently change
            // clipboard direction or file redirection for this app.
            environment["XDG_CONFIG_HOME"] = freerdpConfigDirectory.path
            // Keep the session on Apple's accelerated renderer. The bundled FreeRDP build uses
            // a Metal-specific direct-to-drawable path while the window is resizable.
            environment["SDL_RENDER_DRIVER"] = "metal"
            if let resources = Bundle.main.resourceURL {
                let pluginPath = resources.appendingPathComponent("Tools/freerdp3", isDirectory: true).path
                environment["FREERDP_PLUGIN_PATH"] = pluginPath
                environment["FREERDP_ADDIN_PATH"] = pluginPath
                let resizeHook = resources.appendingPathComponent("Tools/SDLResizableWindow.dylib").path
                environment["DYLD_INSERT_LIBRARIES"] = resizeHook
                let sessionIcon = sessionIconNumber.map { number in
                    resources.appendingPathComponent("SessionIcons", isDirectory: true)
                        .appendingPathComponent("session-\(number).png")
                } ?? resources.appendingPathComponent("SessionIcons", isDirectory: true)
                    .appendingPathComponent("session-plus.png")
                environment["RDS_SESSION_ICON_PATH"] = sessionIcon.path
                environment["RDS_SESSION_TITLE"] = sessionTitle
            }
            process.environment = environment
            process.terminationHandler = { [weak self] process in
                try? stdout.synchronize()
                try? stderr.synchronize()
                try? stdout.close()
                try? stderr.close()
                let wasSignaled = process.terminationReason == .uncaughtSignal
                let exitStatus = process.terminationStatus
                let diagnostic = Self.readDiagnostic(stdoutURL: stdoutURL, stderrURL: stderrURL)
                    .replacingOccurrences(of: credentials.password, with: "••••")
                try? FileManager.default.removeItem(at: directory)
                Task { @MainActor in
                    self?.runningClients.removeValue(forKey: id)
                    onExit(Termination(wasSignaled: wasSignaled, status: exitStatus, diagnostic: diagnostic))
                }
            }
            try process.run()
            runningClients[id] = RunningClient(
                process: process,
                temporaryDirectory: directory,
                standardOutput: stdout,
                standardError: stderr,
                sessionIconNumber: sessionIconNumber
            )
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    nonisolated private static func readDiagnostic(stdoutURL: URL, stderrURL: URL) -> String {
        let output = [stderrURL, stdoutURL].compactMap { url -> String? in
            guard let data = try? Data(contentsOf: url), !data.isEmpty,
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }.joined(separator: "\n")
        guard !output.isEmpty else { return "" }
        var keptRenderPresentFailure = false
        let usefulLines = output.components(separatedBy: .newlines).filter { line in
            guard line.contains("SDL_Render"), line.contains("Present failed with") else {
                return true
            }
            guard !keptRenderPresentFailure else { return false }
            keptRenderPresentFailure = true
            return true
        }
        let filteredOutput = usefulLines.joined(separator: "\n")
        let tail = String(filteredOutput.suffix(6_000))
        return tail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func shortDisplayName(for host: String) -> String {
        let source = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = URLComponents(string: "rdp://\(source)")?.host
            ?? source.trimmingCharacters(in: CharacterSet(charactersIn: "[] \t\r\n"))
        guard !cleaned.isEmpty else { return "RDS" }
        let labels = cleaned.split(separator: ".", omittingEmptySubsequences: true)
        let isIPv4 = labels.count == 4 && labels.allSatisfy { label in
            guard let octet = Int(label) else { return false }
            return (0...255).contains(octet)
        }
        if isIPv4 { return String(labels[3]) }
        if cleaned.contains(":") { return cleaned }
        return labels.first.map(String.init) ?? cleaned
    }

}
