import AppKit
import UniformTypeIdentifiers

final class ServerInventoryViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let model: AppModel
    private let sessions: MainViewController
    private let credentialStore = CredentialStore()
    private let bridge = RDSBridgeService()
    private let tableView = NSTableView()
    private let serverPicker = NSPopUpButton()
    private let editServerButton = NSButton(title: "Изменить", target: nil, action: nil)
    private let inventoryScrollView = NSScrollView()
    private var fittedTableWidth: CGFloat = 0
    private var inventoryGeneration = 0
    private let columnWeights: [String: CGFloat] = [
        "collection": 110, "name": 140, "ip": 120, "os": 220,
        "logon": 145, "count": 135, "state": 100
    ]
    private let statusLabel = NSTextField(labelWithString: "Список обновляется автоматически при открытии вкладки.")
    private var inventory: [RDSServerInventory] = []
    private var isRefreshingInventory = false

    init(model: AppModel, sessions: MainViewController) {
        self.model = model
        self.sessions = sessions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidAppear() {
        super.viewDidAppear()
        sessions.synchronizeConnectionProfiles()
        refreshProfilePicker()
        refreshInventory()
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        view = root

        let title = NSTextField(labelWithString: "Управление серверами")
        title.font = .systemFont(ofSize: 28, weight: .bold)
        let refresh = NSButton(title: "Обновить", target: self, action: #selector(refreshInventory))
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        refresh.imagePosition = .imageLeading
        GlassUI.button(refresh)
        refresh.contentTintColor = .controlAccentColor
        let export = NSButton(title: "Экспорт", target: self, action: #selector(exportInventory))
        export.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        export.imagePosition = .imageLeading
        export.toolTip = "Экспортировать серверы в CSV"
        GlassUI.button(export)
        let header = NSStackView(views: [title, NSView(), export, refresh])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10

        serverPicker.target = self
        serverPicker.action = #selector(profileChanged)
        let add = NSButton(title: "Добавить", target: self, action: #selector(addProfile))
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        add.imagePosition = .imageLeading
        add.toolTip = "Добавить сервер"
        GlassUI.button(add)
        editServerButton.target = self
        editServerButton.action = #selector(editProfile)
        editServerButton.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
        editServerButton.imagePosition = .imageLeading
        GlassUI.button(editServerButton)
        let remove = NSButton(title: "Удалить", target: self, action: #selector(removeProfile))
        remove.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        remove.imagePosition = .imageLeading
        GlassUI.button(remove)
        let serverGlass = GlassUI.serverPanel(picker: serverPicker, add: add, edit: editServerButton, remove: remove)

        tableView.delegate = self
        tableView.dataSource = self
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.backgroundColor = .clear
        tableView.rowHeight = 32
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.allowsColumnResizing = false
        let columns: [(String, String, CGFloat)] = [
            ("collection", "Коллекция", 110), ("name", "Имя", 140),
            ("ip", "IP-адрес", 120), ("os", "Операционная система", 220),
            ("logon", "Время входа", 145), ("count", "Количество сессий", 135),
            ("state", "Состояние", 100)
        ]
        for (identifier, name, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = name
            column.width = width
            column.minWidth = width * 0.55
            tableView.addTableColumn(column)
        }
        inventoryScrollView.documentView = tableView
        inventoryScrollView.hasVerticalScroller = true
        inventoryScrollView.hasHorizontalScroller = false
        inventoryScrollView.borderType = .noBorder
        inventoryScrollView.drawsBackground = false
        inventoryScrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(inventoryViewportResized(_:)),
            name: NSView.frameDidChangeNotification, object: inventoryScrollView.contentView
        )
        let tableGlass = GlassUI.surface(content: inventoryScrollView, cornerRadius: 16)
        tableGlass.wantsLayer = true
        tableGlass.layer?.masksToBounds = true
        tableGlass.layer?.cornerRadius = 16
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        for element in [header, serverGlass, tableGlass, statusLabel] {
            element.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(element)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            header.heightAnchor.constraint(equalToConstant: 55),
            serverGlass.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            serverGlass.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            serverGlass.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 18),
            tableGlass.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            tableGlass.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            tableGlass.topAnchor.constraint(equalTo: serverGlass.bottomAnchor, constant: 16),
            tableGlass.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
            statusLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: tableGlass.bottomAnchor, constant: 12),
            statusLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8)
        ])
        refreshProfilePicker()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        fitInventoryColumns()
    }

    @objc private func inventoryViewportResized(_ notification: Notification) {
        fitInventoryColumns()
    }

    private func fitInventoryColumns() {
        let width = floor(inventoryScrollView.contentView.bounds.width)
        guard width > 0, abs(width - fittedTableWidth) > 0.5,
              !tableView.tableColumns.isEmpty else { return }
        fittedTableWidth = width
        let columns = tableView.tableColumns
        let totalWeight = columns.reduce(CGFloat.zero) { $0 + (columnWeights[$1.identifier.rawValue] ?? 100) }
        let available = max(0, width - CGFloat(columns.count) * tableView.intercellSpacing.width - 2)
        var remaining = available
        for (index, column) in columns.enumerated() {
            let columnWidth = index == columns.count - 1
                ? remaining
                : floor(available * (columnWeights[column.identifier.rawValue] ?? 100) / totalWeight)
            column.width = max(column.minWidth, columnWidth)
            remaining -= column.width
        }
        tableView.sizeToFit()
    }

    private func refreshProfilePicker() {
        let profiles = model.connectionProfiles
        let selectedID = sessions.selectedConnectionID
        serverPicker.removeAllItems()
        if profiles.isEmpty {
            serverPicker.addItem(withTitle: "Нет серверов или брокеров")
            serverPicker.isEnabled = false
            updateProfileEditAvailability()
            return
        }
        serverPicker.isEnabled = true
        for server in profiles {
            let isBroker = model.configuration.brokerHosts.contains { $0.caseInsensitiveCompare(server.hostname) == .orderedSame }
            serverPicker.addItem(withTitle: "\(isBroker ? "Брокер" : "Session Host") · \(server.name)  ·  \(server.hostname)")
            serverPicker.lastItem?.representedObject = server.id
        }
        if let selectedID, let index = profiles.firstIndex(where: { $0.id == selectedID }) {
            serverPicker.selectItem(at: index)
        } else {
            serverPicker.selectItem(at: profiles.count - 1)
        }
        updateProfileEditAvailability()
    }

    private func updateProfileEditAvailability() {
        let id = serverPicker.selectedItem?.representedObject as? UUID
        editServerButton.isEnabled = id.map { selected in model.servers.contains { $0.id == selected } } ?? false
        editServerButton.toolTip = editServerButton.isEnabled
            ? "Изменить выбранный сервер"
            : "Параметры брокера изменяются в разделе «Конфигурация»"
    }

    @objc private func profileChanged() {
        if let id = serverPicker.selectedItem?.representedObject as? UUID {
            sessions.selectConnection(id: id)
        }
        updateProfileEditAvailability()
    }

    private func manageProfile(_ action: () -> Void) {
        let before = model.connectionProfiles
        action()
        refreshProfilePicker()
        if before != model.connectionProfiles {
            inventoryGeneration += 1
            isRefreshingInventory = false
            inventory.removeAll()
            tableView.reloadData()
            statusLabel.stringValue = sessions.serverManagementStatus
        }
    }

    @objc private func addProfile() { manageProfile { sessions.addConnection() } }
    @objc private func editProfile() { manageProfile { sessions.editConnection() } }
    @objc private func removeProfile() { manageProfile { sessions.removeConnection() } }

    @objc private func refreshInventory() {
        guard !isRefreshingInventory else { return }
        let configuredServers = model.connectionProfiles
        guard !configuredServers.isEmpty else {
            inventory = []
            tableView.reloadData()
            statusLabel.stringValue = "Добавьте Session Host или укажите брокер RDS в «Конфигурации»."
            return
        }
        var jobs: [(server: RDSServer, credentials: RDSCredentials, isBroker: Bool)] = []
        for server in configuredServers {
            if let credentials = requestCredentials(for: server) {
                let isBroker = model.configuration.brokerHosts.contains { $0.caseInsensitiveCompare(server.hostname) == .orderedSame }
                jobs.append((server, credentials, isBroker))
            }
        }
        guard !jobs.isEmpty else {
            statusLabel.stringValue = "Обновление не запущено: учётные данные не введены."
            return
        }
        let jobsSnapshot = jobs
        let generation = inventoryGeneration
        isRefreshingInventory = true
        statusLabel.stringValue = "Читаю сведения о \(jobs.count) подключениях…"
        let bridge = self.bridge
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                jobsSnapshot.flatMap { job -> [(RDSServerInventory?, String)] in
                    if job.isBroker {
                        do {
                            let discovered = try bridge.discoverBrokerServers(server: job.server, credentials: job.credentials)
                            return discovered.map { host in
                                do { return (try bridge.loadInventory(server: host, credentials: job.credentials), "") }
                                catch {
                                    return (
                                        RDSServerInventory(
                                            id: host.id,
                                            collection: host.collection ?? "—",
                                            name: host.name,
                                            ipAddress: "",
                                            operatingSystem: "—",
                                            lastLogon: nil,
                                            sessionCount: 0,
                                            state: "Недоступен"
                                        ),
                                        "\(host.hostname): \(error.localizedDescription)"
                                    )
                                }
                            }
                        } catch {
                            return [(nil, "\(job.server.name): \(error.localizedDescription)")]
                        }
                    }
                    do { return [(try bridge.loadInventory(server: job.server, credentials: job.credentials), "")] }
                    catch {
                        return [(
                            RDSServerInventory(
                                id: job.server.id,
                                collection: job.server.collection ?? "—",
                                name: job.server.name,
                                ipAddress: "",
                                operatingSystem: "—",
                                lastLogon: nil,
                                sessionCount: 0,
                                state: "Недоступен"
                            ),
                            "\(job.server.name): \(error.localizedDescription)"
                        )]
                    }
                }
            }.value
            guard let self, self.inventoryGeneration == generation else { return }
            self.isRefreshingInventory = false
            var unique: [String: RDSServerInventory] = [:]
            for item in result.compactMap(\.0) {
                let key = item.name.lowercased()
                if unique[key] == nil || unique[key]?.collection == "—" {
                    unique[key] = item
                }
            }
            self.inventory = unique.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            self.tableView.reloadData()
            let failures = result.compactMap { $0.1.isEmpty ? nil : $0.1 }
            if failures.isEmpty {
                self.statusLabel.stringValue = self.inventory.isEmpty
                    ? "Серверы не найдены. Проверьте конфигурацию брокера и назначение Session Host."
                    : "Получены данные: серверов \(self.inventory.count)."
            } else {
                self.statusLabel.stringValue = "Доступны \(self.inventory.count) из \(jobs.count). Ошибки: \(failures.joined(separator: "; "))"
            }
        }
    }

    @objc private func exportInventory() {
        guard !inventory.isEmpty else { statusLabel.stringValue = "Нет данных для экспорта."; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "RDS-серверы.csv"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let rows = [["Коллекция", "Имя", "IP-адрес", "Операционная система", "Время входа", "Количество сессий", "Состояние"]] + inventory.map {
            [$0.collection, $0.name, $0.ipAddress, $0.operatingSystem,
             $0.lastLogon?.formatted(date: .numeric, time: .shortened) ?? "", String($0.sessionCount), $0.state]
        }
        let csv = rows.map { $0.map(Self.csvField).joined(separator: ",") }.joined(separator: "\r\n")
        do { try Data(("\u{FEFF}" + csv).utf8).write(to: url, options: .atomic); statusLabel.stringValue = "Экспортировано серверов: \(inventory.count)." }
        catch { statusLabel.stringValue = "Не удалось сохранить CSV: \(error.localizedDescription)" }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { inventory.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard inventory.indices.contains(row), let key = tableColumn?.identifier.rawValue else { return nil }
        let item = inventory[row]
        let value: String
        switch key {
        case "collection": value = item.collection
        case "name": value = item.name
        case "ip": value = item.ipAddress.isEmpty ? "—" : item.ipAddress
        case "os": value = item.operatingSystem
        case "logon": value = item.lastLogon?.formatted(date: .numeric, time: .shortened) ?? "—"
        case "count": value = String(item.sessionCount)
        case "state": value = item.state
        default: value = ""
        }
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: value)
        label.toolTip = value
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        if key == "state" { label.textColor = item.state == "В работе" ? .systemGreen : .systemRed }
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    private func requestCredentials(for server: RDSServer) -> RDSCredentials? {
        if let cached = model.credentialsForCurrentSession(profileID: server.id) {
            return cached
        }
        var savedPassword: String?
        do { savedPassword = try credentialStore.password(for: server.id) }
        catch { statusLabel.stringValue = "Не удалось прочитать Связку ключей: \(error.localizedDescription)"; return nil }
        if let savedPassword, !savedPassword.isEmpty, let username = server.username, !username.isEmpty {
            let credentials = RDSCredentials(domain: server.domain ?? "", username: username, password: savedPassword)
            model.cacheCredentialsForCurrentSession(credentials, profileID: server.id)
            return credentials
        }
        let alert = NSAlert()
        alert.messageText = "Учётные данные · \(server.hostname)"
        alert.informativeText = "После первого ввода пароль будет храниться в памяти до закрытия приложения. Отметьте сохранение, чтобы использовать его и при следующем запуске."
        alert.addButton(withTitle: "Подключить")
        alert.addButton(withTitle: "Отмена")
        let domain = NSTextField(string: server.domain ?? "")
        domain.placeholderString = "Домен (необязательно)"
        let username = NSTextField(string: server.username ?? "")
        username.placeholderString = "Пользователь"
        let password = NSSecureTextField()
        password.placeholderString = "Пароль"
        let save = NSButton(checkboxWithTitle: "Сохранить пароль в Связке ключей", target: nil, action: nil)
        save.state = .on
        let stack = NSStackView(views: [domain, username, password, save])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for field in [domain, username, password] { field.widthAnchor.constraint(equalToConstant: 420).isActive = true }
        stack.frame = NSRect(x: 0, y: 0, width: 420, height: 125)
        alert.accessoryView = stack
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        guard !username.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !password.stringValue.isEmpty else {
            statusLabel.stringValue = "Укажите пользователя и пароль для \(server.hostname)."
            return nil
        }
        model.updateIdentity(id: server.id, domain: domain.stringValue, username: username.stringValue)
        let credentials = RDSCredentials(
            domain: domain.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password.stringValue
        )
        model.cacheCredentialsForCurrentSession(credentials, profileID: server.id)
        if save.state == .on {
            do { try credentialStore.save(password: password.stringValue, for: server.id) }
            catch { statusLabel.stringValue = "Пароль не сохранён в Связку ключей: \(error.localizedDescription)" }
        }
        return credentials
    }

    private static func csvField(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
}

@available(macOS 26.0, *)
private final class SettingsSelectionGlass: NSGlassEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class SettingsSelectionFallback: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class SettingsTabContentView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ConfigurationViewController: NSViewController {
    private enum Section: Int, CaseIterable {
        case rds, general, advanced, extensions, security, about
        var title: String {
            switch self {
            case .rds: "RDS"
            case .general: "Основные"
            case .advanced: "Дополнительно"
            case .extensions: "Функции"
            case .security: "Безопасность"
            case .about: "О программе"
            }
        }
        var symbol: String {
            switch self {
            case .rds: "server.rack"
            case .general: "gearshape"
            case .advanced: "slider.horizontal.3"
            case .extensions: "puzzlepiece.extension"
            case .security: "lock.shield"
            case .about: "info.circle"
            }
        }
    }

    private let model: AppModel
    private var sectionButtons: [NSButton] = []
    private var sectionContent: [Int: (NSImageView, NSTextField)] = [:]
    private let sectionNavigation = NSView()
    private var selectionGlass: NSView?
    private let contentHost = NSView()
    private var selectedSection: Section = .rds
    private var brokerEditor: NSTextView?
    private var profilePathField: NSTextField?
    private var domainControllerField: NSTextField?
    private var profileTemplateField: NSTextField?
    private var refreshPicker: NSPopUpButton?
    private var initialSessionsPicker: NSPopUpButton?
    private var featureChecks: [String: NSButton] = [:]

    init(model: AppModel) { self.model = model; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        view = root
        let heading = NSTextField(labelWithString: "Конфигурация")
        heading.font = .systemFont(ofSize: 28, weight: .bold)
        heading.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(heading)

        let lens: NSView
        if #available(macOS 26.0, *) {
            let glass = SettingsSelectionGlass()
            glass.style = .clear
            glass.cornerRadius = 16
            glass.contentView = NSView()
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            lens = glass
        } else {
            let glass = SettingsSelectionFallback()
            glass.material = .popover
            glass.blendingMode = .withinWindow
            glass.state = .active
            glass.wantsLayer = true
            glass.layer?.cornerRadius = 16
            glass.layer?.masksToBounds = true
            lens = glass
        }
        lens.setAccessibilityElement(false)
        lens.isHidden = true
        selectionGlass = lens
        sectionNavigation.addSubview(lens)
        let tabs = NSStackView()
        tabs.orientation = .horizontal
        tabs.distribution = .fillEqually
        tabs.alignment = .centerY
        tabs.spacing = 4
        tabs.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
        tabs.translatesAutoresizingMaskIntoConstraints = false
        sectionNavigation.addSubview(tabs, positioned: .above, relativeTo: lens)
        for section in Section.allCases {
            let button = NSButton(title: section.title, target: self, action: #selector(selectSection(_:)))
            button.tag = section.rawValue
            button.isBordered = false
            button.title = ""
            let symbol = NSImageView(image: NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil) ?? NSImage())
            symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .medium)
            symbol.contentTintColor = .secondaryLabelColor
            symbol.setAccessibilityElement(false)
            let title = NSTextField(labelWithString: section.title)
            title.font = .systemFont(ofSize: 11, weight: .semibold)
            title.textColor = .secondaryLabelColor
            title.alignment = .center
            title.setAccessibilityElement(false)
            let content = NSStackView(views: [symbol, title])
            content.orientation = .vertical
            content.alignment = .centerX
            content.spacing = 5
            content.translatesAutoresizingMaskIntoConstraints = false
            let contentView = SettingsTabContentView()
            contentView.translatesAutoresizingMaskIntoConstraints = false
            contentView.setAccessibilityElement(false)
            contentView.addSubview(content)
            button.addSubview(contentView)
            NSLayoutConstraint.activate([
                contentView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                contentView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                contentView.topAnchor.constraint(equalTo: button.topAnchor),
                contentView.bottomAnchor.constraint(equalTo: button.bottomAnchor),
                content.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
                content.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                content.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 3),
                content.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -3)
            ])
            button.heightAnchor.constraint(equalToConstant: 56).isActive = true
            button.setAccessibilityLabel(section.title)
            tabs.addArrangedSubview(button)
            sectionButtons.append(button)
            sectionContent[section.rawValue] = (symbol, title)
        }
        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo: sectionNavigation.leadingAnchor),
            tabs.trailingAnchor.constraint(equalTo: sectionNavigation.trailingAnchor),
            tabs.topAnchor.constraint(equalTo: sectionNavigation.topAnchor),
            tabs.bottomAnchor.constraint(equalTo: sectionNavigation.bottomAnchor)
        ])
        let navigation = GlassUI.surface(content: sectionNavigation, cornerRadius: 22, interactive: true)
        root.addSubview(navigation)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = contentHost
        root.addSubview(scroll)
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 23),
            navigation.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 17),
            navigation.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            navigation.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            navigation.heightAnchor.constraint(equalToConstant: 66),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            scroll.topAnchor.constraint(equalTo: navigation.bottomAnchor, constant: 16),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
            contentHost.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            contentHost.heightAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.heightAnchor)
        ])
        showSection(.rds)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        moveSelection(animated: false)
    }

    private func moveSelection(animated: Bool) {
        guard let lens = selectionGlass, sectionButtons.indices.contains(selectedSection.rawValue) else { return }
        let button = sectionButtons[selectedSection.rawValue]
        let frame = sectionNavigation.convert(button.bounds, from: button).insetBy(dx: -1, dy: -1)
        guard frame.width > 0, frame.height > 0 else { return }
        lens.isHidden = false
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                lens.animator().frame = frame
            }
        } else { lens.frame = frame }
    }

    @objc private func selectSection(_ sender: NSButton) {
        guard let section = Section(rawValue: sender.tag) else { return }
        showSection(section)
        moveSelection(animated: true)
    }

    private func showSection(_ section: Section) {
        if !contentHost.subviews.isEmpty { persistCurrentForm() }
        selectedSection = section
        contentHost.subviews.forEach { $0.removeFromSuperview() }
        brokerEditor = nil; profilePathField = nil
        domainControllerField = nil; profileTemplateField = nil; refreshPicker = nil; initialSessionsPicker = nil
        featureChecks.removeAll()

        for button in sectionButtons {
            let selected = button.tag == section.rawValue
            let color: NSColor = selected ? .labelColor : .secondaryLabelColor
            sectionContent[button.tag]?.0.contentTintColor = color
            sectionContent[button.tag]?.1.textColor = color
            button.setAccessibilityValue(selected ? "Выбрано" : "")
        }
        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .width
        body.spacing = 10
        body.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)
        switch section {
        case .rds: buildRDSSettings(into: body)
        case .general: buildGeneralSettings(into: body)
        case .advanced: buildAdvancedSettings(into: body)
        case .extensions: buildExtensions(into: body)
        case .security: buildSecurity(into: body)
        case .about: buildAbout(into: body)
        }
        let panel = GlassUI.surface(content: body, cornerRadius: 20)
        contentHost.addSubview(panel)
        let preferredWidth = panel.widthAnchor.constraint(equalToConstant: 860)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: contentHost.centerXAnchor),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: contentHost.leadingAnchor),
            panel.trailingAnchor.constraint(lessThanOrEqualTo: contentHost.trailingAnchor),
            panel.topAnchor.constraint(equalTo: contentHost.topAnchor),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: contentHost.bottomAnchor),
            panel.heightAnchor.constraint(equalTo: body.heightAnchor),
            preferredWidth
        ])
    }

    private func buildRDSSettings(into body: NSStackView) {
        let brokers = makeTextView(text: model.configuration.brokerHosts.joined(separator: "\n"), height: 58)
        brokerEditor = brokers
        let brokerScroll = scrollView(for: brokers, height: 58)
        brokerScroll.toolTip = "FQDN брокеров, по одному на строку"
        addLabeledControl("Серверы-брокеры", control: brokerScroll, to: body)

        let redirection = NSTextField(string: model.configuration.profileRedirectionPath)
        redirection.placeholderString = "\\\\fileserver\\profiles\\{username}"
        profilePathField = redirection
        addLabeledControl("Путь перенаправления профиля", control: redirection, to: body)
        let dc = NSTextField(string: model.configuration.domainControllerHost)
        dc.placeholderString = "dc.example.com"
        domainControllerField = dc
        addLabeledControl("Контроллер домена для разблокировки", control: dc, to: body)
        let template = NSTextField(string: model.configuration.profilePathTemplate)
        template.placeholderString = "smb://{host}/C$/Users/{username}"
        profileTemplateField = template
        addLabeledControl("Шаблон папки профиля для Finder", control: template, to: body)

        let save = NSButton(title: "Сохранить", target: self, action: #selector(saveConfiguration))
        let export = NSButton(title: "Экспорт…", target: self, action: #selector(exportConfiguration))
        export.toolTip = "Экспортировать зашифрованную конфигурацию"
        let importButton = NSButton(title: "Импорт…", target: self, action: #selector(importConfiguration))
        [save, importButton, export].forEach { GlassUI.button($0) }
        let buttons = NSStackView(views: [save, importButton, export])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        addLabeledControl("", control: buttons, to: body)
    }

    private func buildGeneralSettings(into body: NSStackView) {
        let picker = NSPopUpButton()
        [(0, "Вручную"), (30, "Каждые 30 секунд"), (60, "Каждую минуту"), (300, "Каждые 5 минут")].forEach { value, title in
            picker.addItem(withTitle: title)
            picker.lastItem?.tag = value
        }
        _ = picker.selectItem(withTag: model.configuration.refreshIntervalSeconds)
        refreshPicker = picker
        addLabeledControl("Обновление сессий", control: picker, to: body)
        let visibleSessions = NSPopUpButton()
        for count in 5...20 {
            visibleSessions.addItem(withTitle: String(count))
            visibleSessions.lastItem?.tag = count
        }
        _ = visibleSessions.selectItem(withTag: model.configuration.initialVisibleSessions)
        initialSessionsPicker = visibleSessions
        addLabeledControl("Сессий в окне при запуске", control: visibleSessions, to: body)
        visibleSessions.toolTip = "Применяется при следующем запуске; остальные сессии доступны прокруткой."
        let save = NSButton(title: "Сохранить", target: self, action: #selector(saveConfiguration))
        GlassUI.button(save)
        addLabeledControl("", control: save, to: body)
    }

    private func buildAdvancedSettings(into body: NSStackView) {
        let emptyState = NSView()
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        let symbol = NSImageView(image: NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil) ?? NSImage())
        symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 24, weight: .regular)
        symbol.contentTintColor = .tertiaryLabelColor
        let message = NSTextField(labelWithString: "Нет дополнительных настроек")
        message.font = .systemFont(ofSize: 13, weight: .medium)
        message.textColor = .secondaryLabelColor
        let content = NSStackView(views: [symbol, message])
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 9
        content.translatesAutoresizingMaskIntoConstraints = false
        emptyState.addSubview(content)
        NSLayoutConstraint.activate([
            emptyState.heightAnchor.constraint(equalToConstant: 120),
            content.centerXAnchor.constraint(equalTo: emptyState.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: emptyState.centerYAnchor)
        ])
        body.addArrangedSubview(emptyState)
    }

    private func buildExtensions(into body: NSStackView) {
        for feature in RDSAppConfiguration.featureNames {
            let checkbox = NSButton(checkboxWithTitle: feature.title, target: self, action: nil)
            checkbox.state = model.configuration.enabledFeatures.contains(feature.id) ? .on : .off
            featureChecks[feature.id] = checkbox
            checkbox.toolTip = feature.detail
            addLabeledControl("", control: checkbox, to: body)
        }
        let save = NSButton(title: "Сохранить", target: self, action: #selector(saveConfiguration))
        GlassUI.button(save)
        addLabeledControl("", control: save, to: body)
    }

    private func buildSecurity(into body: NSStackView) {
        addLabeledControl("Пароли", control: NSTextField(labelWithString: "Связка ключей macOS"), to: body)
        addLabeledControl("Экспорт конфигурации", control: NSTextField(labelWithString: "Шифрование AES-GCM"), to: body)
        addLabeledControl("Действия с сеансом", control: NSTextField(labelWithString: "С подтверждением"), to: body)
        let consent = NSTextField(labelWithString: "Определяется политикой RDS")
        consent.toolTip = "Приложение не обходит серверный запрет на подключение без согласия."
        addLabeledControl("Согласие на подключение", control: consent, to: body)
    }

    private func buildAbout(into body: NSStackView) {
        addLabeledControl("Приложение", control: NSTextField(labelWithString: "iGalinette RDS"), to: body)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        addLabeledControl("Версия", control: NSTextField(labelWithString: version), to: body)
        addLabeledControl("Платформа", control: NSTextField(labelWithString: "macOS 14 или новее · Apple silicon"), to: body)
    }

    @objc private func saveConfiguration() {
        persistCurrentForm()
        let alert = NSAlert()
        alert.messageText = "Настройки сохранены"
        alert.addButton(withTitle: "Закрыть")
        alert.runModal()
    }

    private func persistCurrentForm() {
        model.updateConfiguration { config in
            if let brokerEditor { config.brokerHosts = Self.lines(from: brokerEditor.string) }
            if let profilePathField { config.profileRedirectionPath = profilePathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let domainControllerField { config.domainControllerHost = domainControllerField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let profileTemplateField, !profileTemplateField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                config.profilePathTemplate = profileTemplateField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let refreshPicker { config.refreshIntervalSeconds = refreshPicker.selectedTag() }
            if let initialSessionsPicker { config.initialVisibleSessions = initialSessionsPicker.selectedTag() }
            for (id, checkbox) in featureChecks {
                if checkbox.state == .on { config.enabledFeatures.insert(id) }
                else { config.enabledFeatures.remove(id) }
            }
        }
    }

    @objc private func exportConfiguration() {
        persistCurrentForm()
        let alert = NSAlert()
        alert.messageText = "Зашифровать файл конфигурации"
        alert.informativeText = "Задайте парольную фразу из 8 или более символов. Без неё файл нельзя импортировать. Пароли учётных записей в файл не включаются."
        alert.addButton(withTitle: "Продолжить")
        alert.addButton(withTitle: "Отмена")
        let password = NSSecureTextField()
        password.placeholderString = "Парольная фраза"
        let confirmation = NSSecureTextField()
        confirmation.placeholderString = "Повторите парольную фразу"
        let fields = NSStackView(views: [password, confirmation])
        fields.orientation = .vertical
        fields.spacing = 8
        password.widthAnchor.constraint(equalToConstant: 360).isActive = true
        confirmation.widthAnchor.constraint(equalToConstant: 360).isActive = true
        fields.frame = NSRect(x: 0, y: 0, width: 360, height: 60)
        alert.accessoryView = fields
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard password.stringValue.count >= 8, password.stringValue == confirmation.stringValue else {
            showMessage(
                "Не удалось создать файл",
                detail: password.stringValue.count < 8
                    ? ConfigurationCryptoError.weakPassphrase.localizedDescription
                    : "Введённые парольные фразы не совпадают."
            )
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "rdsmconfig") ?? .data]
        panel.nameFieldStringValue = "iGalinette RDS Configuration.rdsmconfig"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let json = try JSONEncoder.pretty.encode(model.makeArchive())
            let encrypted = try ConfigurationCrypto.encrypt(json, passphrase: password.stringValue)
            try encrypted.write(to: url, options: .atomic)
            showMessage("Конфигурация экспортирована", detail: "Файл зашифрован. Пароли в него не включены.")
        } catch { showError(error) }
    }

    @objc private func importConfiguration() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "rdsmconfig") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let alert = NSAlert()
        alert.messageText = "Импорт конфигурации"
        alert.informativeText = "Введите парольную фразу файла. Импорт заменит список серверов и настройки этого Mac."
        alert.addButton(withTitle: "Импортировать")
        alert.addButton(withTitle: "Отмена")
        let password = NSSecureTextField()
        password.placeholderString = "Парольная фраза"
        password.widthAnchor.constraint(equalToConstant: 360).isActive = true
        password.frame = NSRect(x: 0, y: 0, width: 360, height: 25)
        alert.accessoryView = password
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            let plaintext = try ConfigurationCrypto.decrypt(Data(contentsOf: url), passphrase: password.stringValue)
            let archive = try JSONDecoder().decode(RDSConfigurationArchive.self, from: plaintext)
            try model.replace(from: archive)
            contentHost.subviews.forEach { $0.removeFromSuperview() }
            showSection(.rds)
            showMessage("Конфигурация импортирована", detail: "Серверов: \(archive.servers.count). Для профилей без сохранённого пароля введите учётные данные при подключении.")
        } catch { showError(error) }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Операция с конфигурацией не выполнена"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Закрыть")
        alert.runModal()
    }

    private func showMessage(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Закрыть")
        alert.runModal()
    }

    private func addLabeledControl(_ title: String, control: NSView, to stack: NSStackView) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 275).isActive = true
        control.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(control)
        let row = NSStackView(views: [label, container])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        let fillsWidth = control is NSTextField && (control as? NSTextField)?.isEditable == true || control is NSScrollView
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            control.topAnchor.constraint(equalTo: container.topAnchor),
            control.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            fillsWidth ? control.trailingAnchor.constraint(equalTo: container.trailingAnchor)
                       : control.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor)
        ])
        container.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let group = row
        stack.addArrangedSubview(group)
    }

    private func makeTextView(text: String, height: CGFloat) -> NSTextView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 710, height: height))
        view.font = .systemFont(ofSize: 13)
        view.string = text
        return view
    }

    private func scrollView(for textView: NSTextView, height: CGFloat) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 730, height: height))
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        return scroll
    }

    private static func lines(from text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

