import AppKit
import UniformTypeIdentifiers

private final class PlaceholderTextView: NSTextView {
    var placeholderString: String? {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let placeholderString else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? .systemFont(ofSize: 13),
            .foregroundColor: NSColor.placeholderTextColor
        ]
        placeholderString.draw(
            at: NSPoint(x: textContainerInset.width, y: textContainerInset.height),
            withAttributes: attributes
        )
    }
}

final class MainViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    private let model: AppModel
    private let credentialStore = CredentialStore()
    private let bridge = RDSBridgeService()
    private let shadowLauncher = FreeRDPShadowLauncher()
    private let serverPicker = NSPopUpButton()
    private let editServerButton = NSButton(title: "Изменить", target: nil, action: nil)
    private let tableView = NSTableView()
    private let sessionScrollView = NSScrollView()
    private var fittedTableWidth: CGFloat = 0
    private let sessionColumnWeights: [String: CGFloat] = [
        "time": 133, "domain": 100, "user": 130, "client": 120,
        "ip": 120, "collection": 105, "host": 180, "state": 100
    ]
    private let searchField = NSSearchField()
    private let statusLabel = NSTextField(labelWithString: "Добавьте RDS-сервер, чтобы начать.")
    private let countLabel = NSTextField(labelWithString: "0 сессий")
    private var displayedSessions: [RDSSession] = []
    private var displayedSource: RDSServer?
    private var sessionRequestGeneration: UInt64 = 0
    private var sessionRefreshInFlight = false
    private var refreshTimer: Timer?
    private var didRequestStartupCredentials = false
    private var startupAccessGranted = false
    private var didFitInitialRows = false

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        view = root
        buildInterface()
        refreshServerPicker()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if !didFitInitialRows {
            didFitInitialRows = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.view.layoutSubtreeIfNeeded()
                self.fitInitialSessionRows(self.model.configuration.initialVisibleSessions)
                self.fitSessionColumns()
            }
        }
        refreshServerPicker()
        guard !didRequestStartupCredentials else {
            if startupAccessGranted { scheduleAutomaticRefresh() }
            return
        }
        didRequestStartupCredentials = true
        if authenticateAndRefreshAtStartup() {
            startupAccessGranted = true
            scheduleAutomaticRefresh()
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        fitSessionColumns()
    }

    private func fitSessionColumns() {
        let width = floor(sessionScrollView.contentView.bounds.width)
        guard width > 0, abs(width - fittedTableWidth) > 0.5,
              !tableView.tableColumns.isEmpty else { return }
        fittedTableWidth = width
        let columns = tableView.tableColumns
        let totalWeight = columns.reduce(CGFloat.zero) { $0 + (sessionColumnWeights[$1.identifier.rawValue] ?? 100) }
        let available = max(0, width - CGFloat(columns.count) * tableView.intercellSpacing.width - 2)
        var remaining = available
        for (index, column) in columns.enumerated() {
            let columnWidth = index == columns.count - 1
                ? remaining
                : floor(available * (sessionColumnWeights[column.identifier.rawValue] ?? 100) / totalWeight)
            column.width = max(column.minWidth, columnWidth)
            remaining -= column.width
        }
        tableView.sizeToFit()
    }

    @objc private func sessionViewportResized(_ notification: Notification) {
        fitSessionColumns()
    }

    private func authenticateAndRefreshAtStartup() -> Bool {
        guard let server = selectedServer() else {
            statusLabel.stringValue = "Добавьте и выберите сервер RDS, чтобы загрузить сессии."
            return false
        }
        guard let credentials = requestCredentials(for: server) else {
            if statusLabel.stringValue.isEmpty || statusLabel.stringValue == "Добавьте RDS-сервер, чтобы начать." {
                statusLabel.stringValue = "Подключение отменено. Нажмите «Обновить», чтобы попробовать снова."
            }
            return false
        }
        loadSessions(server: server, credentials: credentials)
        return true
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func scheduleAutomaticRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        let interval = model.configuration.refreshIntervalSeconds
        guard interval > 0 else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(interval), repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.sessionRefreshInFlight, let server = self.selectedServer(),
                      self.credentialsAvailableWithoutPrompt(for: server) != nil else { return }
                self.refreshSessions()
            }
        }
    }

    private func buildInterface() {
        let title = NSTextField(labelWithString: "Сессии RDS")
        title.font = .systemFont(ofSize: 28, weight: .bold)
        let subtitle = NSTextField(labelWithString: "Просмотр и управление удалёнными сессиями")
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        let titleStack = NSStackView(views: [title, subtitle])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 4

        let addButton = NSButton(title: "Добавить", target: self, action: #selector(addServer))
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        addButton.imagePosition = .imageLeading
        addButton.toolTip = "Добавить сервер"
        GlassUI.button(addButton)

        editServerButton.target = self
        editServerButton.action = #selector(editSelectedServer)
        editServerButton.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
        editServerButton.imagePosition = .imageLeading
        editServerButton.toolTip = "Изменить выбранный сервер"
        GlassUI.button(editServerButton)

        let removeButton = NSButton(title: "Удалить", target: self, action: #selector(removeSelectedServer))
        removeButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        removeButton.imagePosition = .imageLeading
        GlassUI.button(removeButton)

        let exportButton = NSButton(title: "Экспорт", target: self, action: #selector(exportSessions))
        exportButton.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        exportButton.imagePosition = .imageLeading
        exportButton.toolTip = "Экспортировать сессии в CSV"
        GlassUI.button(exportButton)

        let refreshButton = NSButton(title: "Обновить", target: self, action: #selector(refreshSessions))
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        refreshButton.imagePosition = .imageLeading
        GlassUI.button(refreshButton)
        refreshButton.contentTintColor = .controlAccentColor

        let header = NSStackView(views: [titleStack, NSView(), exportButton, refreshButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10

        serverPicker.target = self
        serverPicker.action = #selector(serverChanged)
        let serverGlass = GlassUI.serverPanel(picker: serverPicker, add: addButton, edit: editServerButton, remove: removeButton)

        countLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        searchField.placeholderString = "Поиск пользователя, клиента или IP-адреса"
        searchField.controlSize = .large
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        let searchRow = NSStackView(views: [searchField, NSView(), countLabel])
        searchRow.orientation = .horizontal
        searchRow.alignment = .centerY
        searchRow.spacing = 12

        configureTable()
        let scrollView = sessionScrollView
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionViewportResized(_:)),
            name: NSView.frameDidChangeNotification, object: scrollView.contentView
        )
        let tableGlass = GlassUI.surface(content: scrollView, cornerRadius: 16)
        tableGlass.setContentHuggingPriority(.defaultLow, for: .vertical)
        tableGlass.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        tableGlass.wantsLayer = true
        tableGlass.layer?.masksToBounds = true
        tableGlass.layer?.cornerRadius = 16

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        for element in [header, serverGlass, searchRow, tableGlass, statusLabel] {
            element.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(element)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            header.heightAnchor.constraint(equalToConstant: 55),
            serverGlass.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            serverGlass.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            serverGlass.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 18),
            searchRow.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            searchRow.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            searchRow.topAnchor.constraint(equalTo: serverGlass.bottomAnchor, constant: 16),
            searchRow.heightAnchor.constraint(equalToConstant: 32),
            searchField.widthAnchor.constraint(equalToConstant: 340),
            tableGlass.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            tableGlass.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            tableGlass.topAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: 16),
            tableGlass.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
            statusLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: tableGlass.bottomAnchor, constant: 12),
            statusLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8)
        ])
    }

    var initialSessionViewportHeight: CGFloat {
        sessionScrollView.contentView.bounds.height
    }

    func fitInitialSessionRows(_ count: Int) {
        guard initialSessionViewportHeight > 0 else { return }
        // AppKit places the clip view under the table header using a negative origin.
        // That inset and the table's row padding cannot hold visible rows.
        let headerInset = max(0, -sessionScrollView.contentView.bounds.minY)
        let pitch = floor(max(0, initialSessionViewportHeight - headerInset - 6) / CGFloat(max(count, 1)))
        tableView.rowHeight = max(20, min(72, pitch - tableView.intercellSpacing.height))
    }

    private func configureTable() {
        tableView.delegate = self
        tableView.dataSource = self
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.backgroundColor = .clear
        tableView.rowHeight = 32
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.allowsColumnResizing = false
        tableView.allowsEmptySelection = true

        let columns: [(String, String, CGFloat)] = [
            ("time", "Время входа", 133),
            ("domain", "Домен", 100),
            ("user", "Пользователь", 130),
            ("client", "Клиент", 120),
            ("ip", "IP-адрес", 120),
            ("collection", "Коллекция", 105),
            ("host", "Сервер", 180),
            ("state", "Состояние", 100)
        ]
        for (identifier, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            column.minWidth = width * 0.55
            column.resizingMask = .autoresizingMask
            tableView.addTableColumn(column)
        }

        let menu = NSMenu()
        let shadowItem = NSMenuItem(title: "Теневой доступ к сессии", action: nil, keyEquivalent: "")
        shadowItem.image = NSImage(systemSymbolName: "rectangle.inset.filled.and.person.filled", accessibilityDescription: nil)
        let shadowMenu = NSMenu()
        let viewItem = NSMenuItem(title: "Просмотр с запросом согласия", action: #selector(startShadowView), keyEquivalent: "")
        viewItem.target = self
        let controlItem = NSMenuItem(title: "Управление с запросом согласия", action: #selector(startShadowControl), keyEquivalent: "")
        controlItem.target = self
        shadowMenu.addItem(viewItem)
        shadowMenu.addItem(controlItem)
        shadowMenu.addItem(.separator())
        let viewWithoutConsentItem = NSMenuItem(
            title: "Просмотр без запроса согласия",
            action: #selector(startShadowViewWithoutConsent),
            keyEquivalent: ""
        )
        viewWithoutConsentItem.target = self
        viewWithoutConsentItem.toolTip = "Сработает, только если политика RDS разрешает теневой просмотр без согласия."
        shadowMenu.addItem(viewWithoutConsentItem)
        let controlWithoutConsentItem = NSMenuItem(
            title: "Управление без запроса согласия",
            action: #selector(startShadowControlWithoutConsent),
            keyEquivalent: ""
        )
        controlWithoutConsentItem.target = self
        controlWithoutConsentItem.toolTip = "Сработает, только если политика RDS разрешает теневое управление без согласия."
        shadowMenu.addItem(controlWithoutConsentItem)
        shadowItem.submenu = shadowMenu
        menu.addItem(shadowItem)

        let profileItem = NSMenuItem(title: "Открыть папку профиля пользователя", action: #selector(openUserProfile), keyEquivalent: "")
        profileItem.target = self
        menu.addItem(profileItem)

        let messageItem = NSMenuItem(title: "Отправить сообщение", action: #selector(sendSessionMessage), keyEquivalent: "")
        messageItem.target = self
        menu.insertItem(messageItem, at: 0)
        let processItem = NSMenuItem(title: "Процессы пользователя", action: #selector(showSessionProcesses), keyEquivalent: "")
        processItem.target = self
        menu.addItem(processItem)
        let unlockItem = NSMenuItem(title: "Разблокировать учётную запись", action: #selector(unlockSelectedAccount), keyEquivalent: "")
        unlockItem.target = self
        menu.addItem(unlockItem)
        let detailsItem = NSMenuItem(title: "Подробности сессии", action: #selector(showSessionDetails), keyEquivalent: "")
        detailsItem.target = self
        menu.addItem(detailsItem)
        menu.addItem(.separator())
        let disconnectItem = NSMenuItem(title: "Отключить пользователя", action: #selector(disconnectSession), keyEquivalent: "")
        disconnectItem.target = self
        menu.addItem(disconnectItem)
        let logoffItem = NSMenuItem(title: "Выход пользователя", action: #selector(logoffSession), keyEquivalent: "")
        logoffItem.target = self
        menu.addItem(logoffItem)
        tableView.menu = menu
    }

    var selectedConnectionID: UUID? {
        serverPicker.selectedItem?.representedObject as? UUID
    }

    var serverManagementStatus: String { statusLabel.stringValue }

    func synchronizeConnectionProfiles() {
        loadViewIfNeeded()
        refreshServerPicker()
    }

    func selectConnection(id: UUID) {
        loadViewIfNeeded()
        guard selectedConnectionID != id,
              let index = serverPicker.itemArray.firstIndex(where: { ($0.representedObject as? UUID) == id }) else { return }
        serverPicker.selectItem(at: index)
        serverChanged()
    }

    func addConnection() { loadViewIfNeeded(); addServer() }
    func editConnection() { loadViewIfNeeded(); editSelectedServer() }
    func removeConnection() { loadViewIfNeeded(); removeSelectedServer() }

    private func refreshServerPicker() {
        let previouslySelectedID = serverPicker.selectedItem?.representedObject as? UUID
        let profiles = model.connectionProfiles
        serverPicker.removeAllItems()
        if profiles.isEmpty {
            serverPicker.addItem(withTitle: "Нет серверов или брокеров")
            serverPicker.isEnabled = false
            updateServerEditAvailability()
            clearObsoleteSessionsIfNeeded()
            return
        }
        serverPicker.isEnabled = true
        for server in profiles {
            let isBroker = model.configuration.brokerHosts.contains { $0.caseInsensitiveCompare(server.hostname) == .orderedSame }
            serverPicker.addItem(withTitle: "\(isBroker ? "Брокер" : "Session Host") · \(server.name)  ·  \(server.hostname)")
            serverPicker.lastItem?.representedObject = server.id
        }
        if let previouslySelectedID,
           let previousIndex = profiles.firstIndex(where: { $0.id == previouslySelectedID }) {
            serverPicker.selectItem(at: previousIndex)
        } else {
            serverPicker.selectItem(at: profiles.count - 1)
        }
        updateServerEditAvailability()
        clearObsoleteSessionsIfNeeded()
    }

    private func invalidateSessionRequests() {
        sessionRequestGeneration &+= 1
        sessionRefreshInFlight = false
    }

    private func clearObsoleteSessionsIfNeeded() {
        guard let source = displayedSource, selectedServer() != source else { return }
        invalidateSessionRequests()
        displayedSource = nil
        displayedSessions.removeAll()
        tableView.reloadData()
        updateCount()
    }

    @objc private func addServer() {
        presentServerEditor(for: nil)
    }

    @objc private func editSelectedServer() {
        guard let id = serverPicker.selectedItem?.representedObject as? UUID,
              let server = model.servers.first(where: { $0.id == id }) else {
            statusLabel.stringValue = "Выберите сервер, добавленный вручную. Параметры брокеров меняются в «Конфигурации»."
            return
        }
        presentServerEditor(for: server)
    }

    private func presentServerEditor(for existingServer: RDSServer?) {
        let isEditing = existingServer != nil
        let alert = NSAlert()
        alert.messageText = isEditing ? "Изменить сервер RDS" : "Добавить сервер RDS"
        alert.informativeText = isEditing
            ? "Измените параметры подключения. Оставьте поле пароля пустым, чтобы сохранить текущий пароль."
            : "Укажите адрес и учётную запись. Пароль можно сохранить в Связке ключей macOS."
        alert.addButton(withTitle: isEditing ? "Сохранить" : "Добавить")
        alert.addButton(withTitle: "Отмена")

        let nameField = NSTextField(string: existingServer?.name ?? "")
        nameField.placeholderString = "Например, RDS"
        let hostnameField = NSTextField(string: existingServer?.hostname ?? "")
        hostnameField.placeholderString = "server.example.com"
        let domainField = NSTextField(string: existingServer?.domain ?? "")
        domainField.placeholderString = "Домен (необязательно)"
        let usernameField = NSTextField(string: existingServer?.username ?? "")
        usernameField.placeholderString = "user.name"
        let collectionField = NSTextField(string: existingServer?.collection ?? "")
        collectionField.placeholderString = "Коллекция (необязательно)"
        let passwordField = NSSecureTextField()
        passwordField.placeholderString = isEditing ? "Пусто — оставить текущий пароль" : "Пароль"
        let savePasswordCheckbox = NSButton(
            checkboxWithTitle: "Сохранить введённый пароль в Связке ключей",
            target: nil,
            action: nil
        )
        savePasswordCheckbox.state = .on

        let rows = [
            fieldRow(label: "Имя", field: nameField),
            fieldRow(label: "Сервер", field: hostnameField),
            fieldRow(label: "Домен", field: domainField),
            fieldRow(label: "Пользователь", field: usernameField),
            fieldRow(label: "Коллекция", field: collectionField),
            fieldRow(label: "Пароль", field: passwordField),
            savePasswordCheckbox
        ]
        let fields = NSStackView(views: rows)
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 8
        fields.frame = NSRect(x: 0, y: 0, width: 440, height: 270)
        fields.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            fields.widthAnchor.constraint(equalToConstant: 440),
            rows[0].widthAnchor.constraint(equalTo: fields.widthAnchor),
            rows[1].widthAnchor.constraint(equalTo: fields.widthAnchor),
            rows[2].widthAnchor.constraint(equalTo: fields.widthAnchor),
            rows[3].widthAnchor.constraint(equalTo: fields.widthAnchor),
            rows[4].widthAnchor.constraint(equalTo: fields.widthAnchor),
            rows[5].widthAnchor.constraint(equalTo: fields.widthAnchor)
        ])
        alert.accessoryView = fields

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let server: RDSServer?
        if let existingServer {
            server = model.updateServer(
                id: existingServer.id,
                name: nameField.stringValue,
                hostname: hostnameField.stringValue,
                domain: domainField.stringValue,
                username: usernameField.stringValue,
                collection: collectionField.stringValue
            )
        } else {
            server = model.addServer(
                name: nameField.stringValue,
                hostname: hostnameField.stringValue,
                domain: domainField.stringValue,
                username: usernameField.stringValue,
                collection: collectionField.stringValue
            )
        }
        guard let server else {
            statusLabel.stringValue = "Укажите имя и адрес сервера."
            return
        }

        var credentialNotice = ""
        if !passwordField.stringValue.isEmpty {
            let credentials = RDSCredentials(
                domain: server.domain ?? "",
                username: server.username ?? "",
                password: passwordField.stringValue
            )
            model.cacheCredentialsForCurrentSession(credentials, profileID: server.id)
            if savePasswordCheckbox.state == .on {
                do {
                    try credentialStore.save(password: passwordField.stringValue, for: server.id)
                    credentialNotice = " Пароль сохранён в Связке ключей."
                } catch {
                    credentialNotice = " Новый пароль действует до закрытия приложения; сохранённый пароль не заменён: \(error.localizedDescription)"
                }
            } else {
                credentialNotice = " Новый пароль действует до закрытия приложения; пароль в Связке ключей не изменён."
            }
        }
        refreshServerPicker()
        if let index = model.connectionProfiles.firstIndex(where: { $0.id == server.id }) {
            serverPicker.selectItem(at: index)
        }
        updateServerEditAvailability()
        invalidateSessionRequests()
        displayedSource = nil
        displayedSessions.removeAll()
        tableView.reloadData()
        updateCount()
        statusLabel.stringValue = isEditing
            ? "Параметры сервера обновлены. Нажмите «Обновить», чтобы прочитать сессии.\(credentialNotice)"
            : "Подключение сохранено. Нажмите «Обновить», чтобы прочитать сессии.\(credentialNotice)"
    }

    private func updateServerEditAvailability() {
        guard let id = serverPicker.selectedItem?.representedObject as? UUID else {
            editServerButton.isEnabled = false
            return
        }
        editServerButton.isEnabled = model.servers.contains(where: { $0.id == id })
        editServerButton.toolTip = editServerButton.isEnabled
            ? "Изменить выбранный сервер"
            : "Параметры брокера изменяются в разделе «Конфигурация»"
    }

    @objc private func removeSelectedServer() {
        guard let id = serverPicker.selectedItem?.representedObject as? UUID,
              let server = model.connectionProfiles.first(where: { $0.id == id }) else {
            statusLabel.stringValue = "Выберите сервер для удаления."
            return
        }
        let alert = NSAlert()
        alert.messageText = "Удалить сервер «\(server.name)»?"
        alert.informativeText = "Сохранённый адрес будет удалён с этого Mac."
        alert.addButton(withTitle: "Удалить")
        alert.addButton(withTitle: "Отмена")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var credentialNotice = ""
        do {
            try credentialStore.deletePassword(for: id)
        } catch {
            credentialNotice = " Не удалось удалить пароль из Связки ключей: \(error.localizedDescription)"
        }
        if model.servers.contains(where: { $0.id == id }) {
            model.removeServer(id: id)
        } else {
            model.updateConfiguration { config in
                config.brokerHosts.removeAll { $0.caseInsensitiveCompare(server.hostname) == .orderedSame }
                config.brokerDomains.removeValue(forKey: server.hostname)
                config.brokerUsernames.removeValue(forKey: server.hostname)
            }
        }
        refreshServerPicker()
        invalidateSessionRequests()
        displayedSource = nil
        displayedSessions.removeAll()
        tableView.reloadData()
        updateCount()
        statusLabel.stringValue = "Сервер удалён.\(credentialNotice)"
    }

    @objc private func serverChanged() {
        invalidateSessionRequests()
        displayedSource = nil
        updateServerEditAvailability()
        displayedSessions.removeAll()
        tableView.reloadData()
        updateCount()
        statusLabel.stringValue = "Нажмите «Обновить», чтобы прочитать сессии с Session Host."
    }

    @objc private func refreshSessions() {
        guard let server = selectedServer() else {
            statusLabel.stringValue = "Сначала добавьте и выберите Session Host."
            return
        }
        guard let credentials = requestCredentials(for: server) else { return }
        startupAccessGranted = true
        scheduleAutomaticRefresh()
        loadSessions(server: server, credentials: credentials)
    }

    private func loadSessions(server: RDSServer, credentials: RDSCredentials) {
        guard let server = model.connectionProfiles.first(where: { $0.id == server.id }),
              selectedConnectionID == server.id else { return }
        sessionRequestGeneration &+= 1
        let generation = sessionRequestGeneration
        sessionRefreshInFlight = true
        let isBroker = model.configuration.brokerHosts.contains { $0.caseInsensitiveCompare(server.hostname) == .orderedSame }
        statusLabel.stringValue = isBroker
            ? "Подключаюсь к брокеру \(server.hostname) и читаю сессии RDS…"
            : "Подключаюсь к \(server.hostname) и читаю сессии…"

        let bridge = self.bridge
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    if isBroker { return try bridge.loadBrokerSessions(server: server, credentials: credentials) }
                    return try bridge.loadSessions(server: server, credentials: credentials)
                }
            }.value
            guard generation == sessionRequestGeneration,
                  selectedConnectionID == server.id,
                  model.connectionProfiles.contains(server) else {
                if generation == sessionRequestGeneration { sessionRefreshInFlight = false }
                return
            }
            sessionRefreshInFlight = false
            switch result {
            case .success(let sessions):
                displayedSource = server
                displayedSessions = sessions.map { $0.usingCredentialProfile(server.id) }.sorted { lhs, rhs in
                    if lhs.state != rhs.state { return lhs.state == .active }
                    return lhs.username.localizedCaseInsensitiveCompare(rhs.username) == .orderedAscending
                }
                tableView.reloadData()
                updateCount()
                statusLabel.stringValue = "Получено сессий: \(sessions.count). Источник: \(server.hostname)\(isBroker ? " (брокер RDS)" : "")."
            case .failure(let error):
                let previousListNote = displayedSessions.isEmpty
                    ? ""
                    : " Предыдущий список оставлен на экране."
                statusLabel.stringValue = "Не удалось обновить сессии: \(error.localizedDescription).\(previousListNote)"
            }
        }
    }

    @objc private func exportSessions() {
        let sessions = filteredSessions()
        guard !sessions.isEmpty else {
            statusLabel.stringValue = "Нет сессий для экспорта."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "RDS-сессии.csv"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let rows = [["ID сессии", "Время входа", "Домен", "Пользователь", "Клиент", "IP-адрес", "Коллекция", "Сервер", "Состояние"]]
            + sessions.map { session in
                [
                    session.sessionID,
                    session.logonTime?.formatted(date: .numeric, time: .shortened) ?? "",
                    session.domain,
                    session.username,
                    session.clientName,
                    session.clientAddress,
                    session.collection,
                    session.host,
                    session.state.rawValue
                ]
            }
        let csv = rows.map { $0.map(csvField).joined(separator: ",") }.joined(separator: "\r\n")
        do {
            try Data(("\u{FEFF}" + csv).utf8).write(to: url, options: .atomic)
            statusLabel.stringValue = "Экспортировано сессий: \(sessions.count)."
        } catch {
            statusLabel.stringValue = "Не удалось сохранить CSV: \(error.localizedDescription)"
        }
    }

    private func csvField(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    @objc private func startShadowView() {
        startShadow(control: false, requestPermission: true)
    }

    @objc private func startShadowControl() {
        startShadow(control: true, requestPermission: true)
    }

    @objc private func startShadowViewWithoutConsent() {
        startShadow(control: false, requestPermission: false)
    }

    @objc private func startShadowControlWithoutConsent() {
        startShadow(control: true, requestPermission: false)
    }

    private func startShadow(control: Bool, requestPermission: Bool) {
        guard let session = selectedSession() else {
            statusLabel.stringValue = "Выберите сессию правой кнопкой мыши."
            return
        }
        guard session.state == .active else {
            statusLabel.stringValue = "Shadow-доступ доступен только к активной сессии."
            return
        }
        guard let server = credentialProfile(for: session),
              let credentials = requestCredentials(for: server) else {
            return
        }
        do {
            _ = try bridge.freeRDPClientURL()
        } catch {
            statusLabel.stringValue = error.localizedDescription
            return
        }

        if requestPermission {
            statusLabel.stringValue = control
                ? "Запрашиваю разрешение на управление сессией \(session.sessionID)…"
                : "Запрашиваю разрешение на просмотр сессии \(session.sessionID)…"
        } else {
            statusLabel.stringValue = control
                ? "Запрашиваю у RDS управление сессией \(session.sessionID) без запроса согласия…"
                : "Запрашиваю у RDS просмотр сессии \(session.sessionID) без запроса согласия…"
        }
        let bridge = self.bridge
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try bridge.makeShadowInvitation(
                        session: session,
                        credentials: credentials,
                        control: control,
                        requestPermission: requestPermission
                    )
                }
            }.value
            switch result {
            case .success(let invitation):
                do {
                    let clientURL = try bridge.freeRDPClientURL()
                    try shadowLauncher.launch(
                        invitation: invitation,
                        credentials: credentials,
                        clientURL: clientURL,
                        displayName: session.host
                    ) { [weak self] termination in
                        guard let owner = self else { return }
                        if !termination.wasSignaled, termination.status == 0 {
                            owner.statusLabel.stringValue = "Shadow-сеанс завершён."
                        } else if !termination.wasSignaled, termination.status == 145,
                                  !termination.diagnostic.contains("[exception]"),
                                  !termination.diagnostic.contains("ERRCONNECT_CONNECT_TRANSPORT_FAILED") {
                            // FreeRDP reports CONNECT_CANCELLED when its SDL window is closed
                            // after an established shadow session. Treat the window's close
                            // button as a normal end instead of presenting a failure dialog.
                            owner.statusLabel.stringValue = "Окно теневого доступа закрыто."
                        } else {
                            let title: String
                            if termination.wasSignaled {
                                title = "Клиент FreeRDP завершился по сигналу \(termination.status)."
                            } else if termination.status == 9 {
                                title = "FreeRDP сообщил об отказе по правам пользователя (код 9)."
                            } else if termination.status == 147 {
                                title = "FreeRDP потерял транспортное соединение (код 147)."
                            } else {
                                title = "Клиент FreeRDP завершился с кодом \(termination.status)."
                            }
                            owner.statusLabel.stringValue = title
                            owner.showShadowClientFailure(title: title, diagnostic: termination.diagnostic)
                        }
                    }
                    statusLabel.stringValue = requestPermission
                        ? "Согласие получено. Клиент FreeRDP запущен в отдельном окне."
                        : "RDS разрешил теневой доступ. Клиент FreeRDP запущен в отдельном окне."
                } catch {
                    statusLabel.stringValue = "Не удалось открыть FreeRDP: \(error.localizedDescription)"
                }
            case .failure(let error):
                statusLabel.stringValue = "Shadow-запрос не выполнен: \(error.localizedDescription)"
            }
        }
    }

    @objc private func showSessionDetails() {
        guard let context = sessionContext(requireActive: false) else { return }
        let bridge = self.bridge
        let session = context.session
        let credentials = context.credentials
        statusLabel.stringValue = "Получаю подробности сессии \(session.sessionID)…"
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try bridge.loadSessionDetails(session: session, credentials: credentials) }
            }.value
            guard let self else { return }
            switch result {
            case .success(let remote):
                let user = [session.domain, session.username].filter { !$0.isEmpty }.joined(separator: "\\")
                let details = [
                    "Сервер: \(session.host)",
                    "ID сессии: \(session.sessionID)",
                    "Пользователь: \(user.isEmpty ? "—" : user)",
                    "Имя станции: \(remote.sessionName.isEmpty ? "—" : remote.sessionName)",
                    "Клиент: \(session.clientName.isEmpty ? "—" : session.clientName)",
                    "IP-адрес: \(session.clientAddress.isEmpty ? "—" : session.clientAddress)",
                    "Состояние: \(remote.sessionState)",
                    "Время входа: \(session.logonTime?.formatted(date: .numeric, time: .shortened) ?? "—")",
                    "Подключена: \(remote.connectTime?.formatted(date: .numeric, time: .shortened) ?? "—")",
                    "Отключена: \(remote.disconnectTime?.formatted(date: .numeric, time: .shortened) ?? "—")",
                    "Последняя активность: \(remote.lastInputTime?.formatted(date: .numeric, time: .shortened) ?? "—")",
                    "Данные протокола: \(remote.protocolDataSize.map { String($0) } ?? "—") байт"
                ].joined(separator: "\n")
                let alert = NSAlert()
                alert.messageText = "Подробности сессии"
                alert.informativeText = details
                alert.addButton(withTitle: "Закрыть")
                alert.runModal()
                self.statusLabel.stringValue = "Подробности сессии \(session.sessionID) получены."
            case .failure(let error):
                self.statusLabel.stringValue = "Не удалось получить подробности сессии: \(error.localizedDescription)"
            }
        }
    }

    @objc private func openUserProfile() {
        guard let session = selectedSession() else {
            statusLabel.stringValue = "Выберите сессию правой кнопкой мыши."
            return
        }
        let configuration = model.configuration
        var target = configuration.profileRedirectionPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.isEmpty { target = configuration.profilePathTemplate }
        target = target
            .replacingOccurrences(of: "{host}", with: session.host)
            .replacingOccurrences(of: "{username}", with: session.username)
            .replacingOccurrences(of: "%username%", with: session.username, options: .caseInsensitive)
            .replacingOccurrences(of: "{domain}", with: session.domain)
        if target.hasPrefix("\\\\") {
            target = "smb://" + target.dropFirst(2).replacingOccurrences(of: "\\", with: "/")
        }
        var components = URLComponents(string: target)
        if let path = components?.path {
            let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "%?#"))
            components?.percentEncodedPath = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        }
        guard let url = components?.url, url.scheme?.lowercased() == "smb", url.host != nil, !session.username.isEmpty else {
            statusLabel.stringValue = "Не удалось составить SMB-путь профиля. Проверьте раздел «Конфигурация» и имя пользователя."
            return
        }
        if NSWorkspace.shared.open(url) {
            statusLabel.stringValue = "Открыл SMB-путь профиля в Finder. macOS может запросить сетевые учётные данные."
        } else {
            statusLabel.stringValue = "Finder не смог открыть SMB-путь: \(url.absoluteString)"
        }
    }

    @objc private func unlockSelectedAccount() {
        guard let context = sessionContext(requireActive: false) else { return }
        let session = context.session
        guard !session.domain.isEmpty else {
            statusLabel.stringValue = "В выбранной сессии не определён домен. Разблокировка доступна только доменной учётной записи."
            return
        }
        let controller = model.configuration.domainControllerHost
        guard !controller.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusLabel.stringValue = "Сначала укажите контроллер домена на вкладке «Конфигурация»."
            return
        }
        let account = "\(session.domain)\\\(session.username)"
        let alert = NSAlert()
        alert.messageText = "Разблокировать учётную запись?"
        alert.informativeText = "Будет снята блокировка \(account) через контроллер домена \(controller)."
        alert.addButton(withTitle: "Разблокировать")
        alert.addButton(withTitle: "Отмена")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let bridge = self.bridge
        let credentials = context.credentials
        performSessionOperation(
            progress: "Снимаю блокировку учётной записи \(account)…",
            success: "Учётная запись \(account) разблокирована."
        ) {
            try bridge.unlockAccount(session: session, credentials: credentials, domainControllerHost: controller)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(openUserProfile) { return model.configuration.enabledFeatures.contains("profile") }
        if menuItem.action == #selector(unlockSelectedAccount) { return model.configuration.enabledFeatures.contains("unlock") }
        if menuItem.action == #selector(showSessionProcesses) { return model.configuration.enabledFeatures.contains("processes") }
        return true
    }

    @objc private func sendSessionMessage() {
        guard let context = sessionContext(requireActive: true) else { return }
        let alert = NSAlert()
        alert.messageText = "Отправить сообщение пользователю"
        alert.informativeText = "Заполните заголовок и текст сообщения. Оно появится в сессии пользователя."
        alert.addButton(withTitle: "Отправить")
        alert.addButton(withTitle: "Отмена")

        let titleField = NSTextField(string: "")
        titleField.placeholderString = "Заголовок"
        let messageView = PlaceholderTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 110))
        messageView.font = .systemFont(ofSize: 13)
        messageView.placeholderString = "Сообщение…"
        messageView.textContainerInset = NSSize(width: 8, height: 8)
        let messageScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 110))
        messageScroll.borderType = .bezelBorder
        messageScroll.hasVerticalScroller = true
        messageScroll.documentView = messageView
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 146))
        titleField.frame = NSRect(x: 0, y: 118, width: 420, height: 28)
        messageScroll.frame = NSRect(x: 0, y: 0, width: 420, height: 110)
        fields.addSubview(titleField)
        fields.addSubview(messageScroll)
        alert.accessoryView = fields

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = messageView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            statusLabel.stringValue = "Введите заголовок сообщения."
            return
        }
        guard !message.isEmpty else {
            statusLabel.stringValue = "Введите текст в поле «Сообщение…»."
            return
        }
        let bridge = self.bridge
        let session = context.session
        let credentials = context.credentials
        statusLabel.stringValue = "Отправляю сообщение пользователю…"
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try bridge.sendMessage(session: session, credentials: credentials, title: title, message: message) }
            }.value
            guard let self else { return }
            switch result {
            case .success(let receipt):
                let details = [
                    "Сервер: \(receipt.server)",
                    "Сессия: \(receipt.sessionID)",
                    "RPC: \(receipt.rpcMethod)",
                    "Код RDS: \(receipt.errorCode)",
                    "Ответ очереди: \(receipt.responseCode) (IDASYNC)",
                    "Результат: \(receipt.queued ? "RDS подтвердил постановку в очередь." : "RDS не подтвердил постановку в очередь.")",
                    "",
                    "IDASYNC подтверждает только очередь на сервере. Появление окна и реакция пользователя этим ответом не подтверждаются."
                ].joined(separator: "\n")
                self.statusLabel.stringValue = receipt.queued
                    ? "RDS подтвердил постановку сообщения в очередь для сессии \(receipt.sessionID). Доставка на экран не подтверждена."
                    : "RDS не подтвердил постановку сообщения в очередь для сессии \(receipt.sessionID)."
                self.showMessageSendReport(
                    title: receipt.queued ? "RDS принял сообщение в очередь" : "RDS не подтвердил отправку",
                    details: details
                )
            case .failure(let error):
                let details = [
                    "Сервер: \(session.host)",
                    "Сессия: \(session.sessionID)",
                    "Пользователь: \([session.domain, session.username].filter { !$0.isEmpty }.joined(separator: "\\"))",
                    "",
                    error.localizedDescription
                ].joined(separator: "\n")
                self.statusLabel.stringValue = "Не удалось отправить сообщение в сессию \(session.sessionID): \(error.localizedDescription)"
                self.showMessageSendReport(title: "Не удалось отправить сообщение", details: details)
            }
        }
    }

    private func showMessageSendReport(title: String, details: String) {
        let alert = NSAlert()
        alert.alertStyle = title == "Не удалось отправить сообщение" ? .warning : .informational
        alert.messageText = title
        alert.informativeText = details
        alert.addButton(withTitle: "Скопировать диагностику")
        alert.addButton(withTitle: "Закрыть")
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(details, forType: .string)
            statusLabel.stringValue = "Диагностика отправки скопирована в буфер обмена."
        }
    }

    @objc private func showSessionProcesses() {
        guard let context = sessionContext(requireActive: false) else { return }
        let bridge = self.bridge
        let session = context.session
        let credentials = context.credentials
        statusLabel.stringValue = "Получаю процессы сессии \(session.sessionID)…"
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try bridge.loadProcesses(session: session, credentials: credentials) }
            }.value
            guard let self else { return }
            switch result {
            case .success(let processes):
                let lines = processes.prefix(80).map { "\($0.name)  ·  PID \($0.processID)" }
                let text = lines.isEmpty ? "Процессы для этой сессии не найдены." : lines.joined(separator: "\n")
                let alert = NSAlert()
                alert.messageText = "Процессы пользователя · сессия \(session.sessionID)"
                alert.informativeText = processes.count > 80 ? "\(text)\n…ещё \(processes.count - 80) процессов" : text
                alert.addButton(withTitle: "Закрыть")
                alert.runModal()
                statusLabel.stringValue = "Получено процессов: \(processes.count)."
            case .failure(let error):
                statusLabel.stringValue = "Не удалось получить процессы: \(error.localizedDescription)"
            }
        }
    }

    @objc private func disconnectSession() {
        guard let context = sessionContext(requireActive: true) else { return }
        let session = context.session
        let alert = NSAlert()
        alert.messageText = "Отключить пользователя?"
        alert.informativeText = "Сессия \(session.sessionID) будет отключена. Приложения останутся запущенными."
        alert.addButton(withTitle: "Отключить")
        alert.addButton(withTitle: "Отмена")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let bridge = self.bridge
        let credentials = context.credentials
        performSessionOperation(
            progress: "Отключаю сессию \(session.sessionID)…",
            success: "Пользователь отключён от сессии \(session.sessionID)."
        ) {
            try bridge.disconnectSession(session: session, credentials: credentials)
        } onSuccess: { [weak self] in
            self?.markSessionDisconnected(session)
        }
    }

    @objc private func logoffSession() {
        guard let context = sessionContext(requireActive: false) else { return }
        let session = context.session
        let alert = NSAlert()
        alert.messageText = "Завершить сеанс пользователя?"
        alert.informativeText = "Сессия \(session.sessionID) будет закрыта. Несохранённые данные пользователя могут быть потеряны."
        alert.addButton(withTitle: "Завершить сеанс")
        alert.addButton(withTitle: "Отмена")
        alert.alertStyle = .critical
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let bridge = self.bridge
        let credentials = context.credentials
        performSessionOperation(
            progress: "Завершаю сессию \(session.sessionID)…",
            success: "Сессия \(session.sessionID) завершена."
        ) {
            try bridge.logoffSession(session: session, credentials: credentials)
        } onSuccess: { [weak self] in
            self?.removeSession(session)
        }
    }

    private func markSessionDisconnected(_ session: RDSSession) {
        guard let index = displayedSessions.firstIndex(where: { $0.id == session.id }) else { return }
        let current = displayedSessions[index]
        displayedSessions[index] = RDSSession(
            credentialProfileID: current.credentialProfileID,
            sessionID: current.sessionID,
            username: current.username,
            domain: current.domain,
            clientName: current.clientName,
            clientAddress: current.clientAddress,
            collection: current.collection,
            host: current.host,
            state: .disconnected,
            logonTime: current.logonTime
        )
        tableView.reloadData()
        updateCount()
    }

    private func removeSession(_ session: RDSSession) {
        displayedSessions.removeAll { $0.id == session.id }
        tableView.reloadData()
        updateCount()
    }

    private func sessionContext(requireActive: Bool) -> (session: RDSSession, credentials: RDSCredentials)? {
        guard let session = selectedSession() else {
            statusLabel.stringValue = "Выберите сессию правой кнопкой мыши."
            return nil
        }
        if requireActive, session.state != .active {
            statusLabel.stringValue = "Это действие доступно только для активной сессии."
            return nil
        }
        let server = credentialProfile(for: session)
        guard let server else { statusLabel.stringValue = "Не найден профиль учётных данных для сессии."; return nil }
        guard let credentials = requestCredentials(for: server) else { return nil }
        return (session, credentials)
    }

    private func performSessionOperation(
        progress: String,
        success: String,
        operation: @escaping @Sendable () throws -> Void,
        onSuccess: @escaping @MainActor () -> Void = {}
    ) {
        statusLabel.stringValue = progress
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try operation() }
            }.value
            guard let self else { return }
            switch result {
            case .success:
                self.statusLabel.stringValue = success
                onSuccess()
            case .failure(let error):
                self.statusLabel.stringValue = "Операция не выполнена: \(error.localizedDescription)"
            }
        }
    }

    private func selectedServer() -> RDSServer? {
        guard let id = serverPicker.selectedItem?.representedObject as? UUID else { return nil }
        return model.connectionProfiles.first(where: { $0.id == id })
    }

    private func credentialProfile(for session: RDSSession) -> RDSServer? {
        if let sourceID = session.credentialProfileID,
           let sourceProfile = model.connectionProfiles.first(where: { $0.id == sourceID }) {
            return sourceProfile
        }
        return model.connectionProfiles.first(where: {
            $0.hostname.caseInsensitiveCompare(session.host) == .orderedSame
        }) ?? selectedServer()
    }

    private func selectedSession() -> RDSSession? {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        let sessions = filteredSessions()
        guard sessions.indices.contains(row) else { return nil }
        return sessions[row]
    }

    private func requestCredentials(for server: RDSServer) -> RDSCredentials? {
        if let cached = model.credentialsForCurrentSession(profileID: server.id) {
            return cached
        }
        let domain = server.domain ?? ""
        let username = server.username ?? ""
        var savedPassword: String?
        do {
            savedPassword = try credentialStore.password(for: server.id)
        } catch {
            statusLabel.stringValue = "Не удалось прочитать сохранённый пароль; можно ввести его заново."
            savedPassword = nil
        }
        if let savedPassword, !savedPassword.isEmpty, !username.isEmpty {
            let credentials = RDSCredentials(domain: domain, username: username, password: savedPassword)
            model.cacheCredentialsForCurrentSession(credentials, profileID: server.id)
            return credentials
        }

        let alert = NSAlert()
        alert.messageText = "Доступ к серверу RDS"
        alert.informativeText = "Введите учётные данные для \(server.hostname). Пароль сохранится в Связке ключей и будет использоваться автоматически при следующих запусках."
        alert.addButton(withTitle: "Сохранить и подключить")
        alert.addButton(withTitle: "Отмена")
        let domainField = NSTextField(string: domain)
        domainField.placeholderString = "Домен (необязательно)"
        let usernameField = NSTextField(string: username)
        usernameField.placeholderString = "Пользователь"
        let passwordField = NSSecureTextField(string: savedPassword ?? "")
        passwordField.placeholderString = "Пароль"
        let rows: [NSView] = [
            fieldRow(label: "Домен", field: domainField),
            fieldRow(label: "Пользователь", field: usernameField),
            fieldRow(label: "Пароль", field: passwordField)
        ]
        let fields = NSStackView(views: rows)
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 8
        fields.translatesAutoresizingMaskIntoConstraints = false
        for row in rows { row.widthAnchor.constraint(equalToConstant: 440).isActive = true }
        NSLayoutConstraint.activate([
            fields.widthAnchor.constraint(equalToConstant: 440),
            domainField.widthAnchor.constraint(equalToConstant: 326),
            usernameField.widthAnchor.constraint(equalToConstant: 326),
            passwordField.widthAnchor.constraint(equalToConstant: 326)
        ])
        alert.accessoryView = fields
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let enteredDomain = domainField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredUsername = usernameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = passwordField.stringValue
        let effectivePassword = password.isEmpty ? (savedPassword ?? "") : password
        guard !enteredUsername.isEmpty, !effectivePassword.isEmpty else {
            statusLabel.stringValue = "Укажите пользователя и пароль."
            return nil
        }
        model.updateIdentity(id: server.id, domain: enteredDomain, username: enteredUsername)
        let credentials = RDSCredentials(domain: enteredDomain, username: enteredUsername, password: effectivePassword)
        model.cacheCredentialsForCurrentSession(credentials, profileID: server.id)
        if !effectivePassword.isEmpty {
            do {
                try credentialStore.save(password: effectivePassword, for: server.id)
            } catch {
                statusLabel.stringValue = "Пароль не сохранён в Связку ключей: \(error.localizedDescription)"
                let saveError = NSAlert()
                saveError.messageText = "Не удалось сохранить пароль"
                saveError.informativeText = error.localizedDescription
                saveError.addButton(withTitle: "Закрыть")
                saveError.runModal()
            }
        }
        return credentials
    }

    private func credentialsAvailableWithoutPrompt(for server: RDSServer) -> RDSCredentials? {
        if let cached = model.credentialsForCurrentSession(profileID: server.id) { return cached }
        guard let username = server.username, !username.isEmpty,
              let password = try? credentialStore.password(for: server.id),
              !password.isEmpty else { return nil }
        let credentials = RDSCredentials(domain: server.domain ?? "", username: username, password: password)
        model.cacheCredentialsForCurrentSession(credentials, profileID: server.id)
        return credentials
    }

    private func showShadowClientFailure(title: String, diagnostic: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = diagnostic.isEmpty
            ? "FreeRDP не вернул подробностей. Проверьте права пользователя на подключение и теневое управление RDS."
            : diagnostic
        alert.addButton(withTitle: "Закрыть")
        alert.runModal()
    }

    func controlTextDidChange(_ notification: Notification) {
        tableView.reloadData()
        updateCount()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredSessions().count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let sessions = filteredSessions()
        guard sessions.indices.contains(row), let key = tableColumn?.identifier.rawValue else { return nil }
        let session = sessions[row]
        let value: String
        switch key {
        case "time": value = session.logonTime?.formatted(date: .numeric, time: .shortened) ?? "—"
        case "domain": value = session.domain
        case "user": value = session.username
        case "client": value = session.clientName
        case "ip": value = session.clientAddress
        case "collection": value = session.collection.isEmpty ? "—" : session.collection
        case "host": value = session.host
        case "state": value = session.state.rawValue
        default: value = ""
        }

        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: value)
        label.toolTip = value
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        if key == "state", session.state == .active {
            label.textColor = .systemGreen
        }
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    private func filteredSessions() -> [RDSSession] {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return displayedSessions }
        return displayedSessions.filter { session in
            [session.username, session.domain, session.clientName, session.clientAddress, session.collection, session.host]
                .joined(separator: " ")
                .localizedCaseInsensitiveContains(query)
        }
    }

    private func updateCount() {
        countLabel.stringValue = "\(filteredSessions().count) сессий"
    }

    private func fieldRow(label: String, field: NSView) -> NSView {
        let labelField = NSTextField(labelWithString: label)
        labelField.alignment = .right
        labelField.textColor = .secondaryLabelColor
        labelField.widthAnchor.constraint(equalToConstant: 104).isActive = true
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 25).isActive = true
        let row = NSStackView(views: [labelField, field])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        field.widthAnchor.constraint(equalToConstant: 326).isActive = true
        return row
    }
}
