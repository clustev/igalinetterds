import AppKit
import QuartzCore

private final class NavigationButton: NSButton {
    enum PointerPhase { case began, moved, ended }
    var onPointer: ((NSEvent, PointerPhase) -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard let window, let onPointer else { super.mouseDown(with: event); return }
        onPointer(event, .began)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                onPointer(next, .ended)
                break
            }
            onPointer(next, .moved)
        }
    }
}

@available(macOS 26.0, *)
private final class NavigationLens: NSGlassEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class NavigationLensFallback: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class MainNavigationController: NSViewController {
    private let tabs = NSTabViewController()
    private var navigationButtons: [NavigationButton] = []
    private var navigationContent: NSView?
    private var selectionLens: NSView?
    private var trackingPointer = false
    private let entries: [(String, String)] = [
        ("Сессии", "person.2"),
        ("Серверы", "server.rack"),
        ("Конфигурация", "slider.horizontal.3")
    ]

    init(model: AppModel, sessions: MainViewController) {
        super.init(nibName: nil, bundle: nil)
        tabs.tabStyle = .unspecified
        tabs.tabView.tabViewType = .noTabsNoBorder
        tabs.transitionOptions = []
        for (controller, identifier) in [
            (sessions as NSViewController, "sessions"),
            (ServerInventoryViewController(model: model, sessions: sessions) as NSViewController, "servers"),
            (ConfigurationViewController(model: model) as NSViewController, "configuration")
        ] {
            let item = NSTabViewItem(viewController: controller)
            item.identifier = identifier
            tabs.addTabViewItem(item)
        }
        addChild(tabs)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        view = root

        let content = tabs.view
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fillEqually
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
        let navigationContent = NSView()
        navigationContent.translatesAutoresizingMaskIntoConstraints = false
        self.navigationContent = navigationContent
        let lens: NSView
        if #available(macOS 26.0, *) {
            let glass = NavigationLens()
            glass.style = .clear
            glass.cornerRadius = 24
            glass.contentView = NSView()
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            lens = glass
        } else {
            let glass = NavigationLensFallback()
            glass.material = .popover
            glass.blendingMode = .withinWindow
            glass.state = .active
            glass.wantsLayer = true
            glass.layer?.cornerRadius = 24
            glass.layer?.masksToBounds = true
            lens = glass
        }
        lens.setAccessibilityElement(false)
        lens.isHidden = true
        self.selectionLens = lens
        navigationContent.addSubview(lens)
        stack.translatesAutoresizingMaskIntoConstraints = false
        navigationContent.addSubview(stack, positioned: .above, relativeTo: lens)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: navigationContent.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: navigationContent.trailingAnchor),
            stack.topAnchor.constraint(equalTo: navigationContent.topAnchor),
            stack.bottomAnchor.constraint(equalTo: navigationContent.bottomAnchor)
        ])
        for (index, entry) in entries.enumerated() {
            let button = NavigationButton(title: entry.0, target: self, action: #selector(selectTab(_:)))
            button.onPointer = { [weak self] event, phase in self?.trackNavigation(event, phase: phase) }
            button.tag = index
            button.isBordered = false
            button.image = NSImage(systemSymbolName: entry.1, accessibilityDescription: entry.0)
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.font = .systemFont(ofSize: 13, weight: .semibold)
            button.setButtonType(.momentaryPushIn)
            button.wantsLayer = true
            button.layer?.cornerRadius = 21
            button.heightAnchor.constraint(equalToConstant: 42).isActive = true
            button.setAccessibilityLabel(entry.0)
            stack.addArrangedSubview(button)
            navigationButtons.append(button)
        }
        let navigation = GlassUI.surface(content: navigationContent, cornerRadius: 28, interactive: true)
        root.addSubview(navigation)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: navigation.topAnchor, constant: -12),
            navigation.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            navigation.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            navigation.widthAnchor.constraint(equalToConstant: 510),
            navigation.heightAnchor.constraint(equalToConstant: 52),
            navigation.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 20),
            navigation.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20)
        ])
        updateSelection()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if !trackingPointer { moveLens(to: tabs.selectedTabViewItemIndex, animated: false) }
    }

    @objc private func selectTab(_ sender: NSButton) {
        selectTab(at: sender.tag)
    }

    private func selectTab(at index: Int) {
        guard entries.indices.contains(index) else { return }
        tabs.selectedTabViewItemIndex = index
        updateSelection()
        moveLens(to: index, animated: true)
    }

    private func trackNavigation(_ event: NSEvent, phase: NavigationButton.PointerPhase) {
        guard let navigationContent, let selectionLens, !navigationButtons.isEmpty else { return }
        let point = navigationContent.convert(event.locationInWindow, from: nil)
        switch phase {
        case .began:
            trackingPointer = true
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    selectionLens.animator().frame = selectionLens.frame.insetBy(dx: -3, dy: -3)
                }
            }
        case .moved:
            let target = navigationContent.convert(navigationButtons[0].bounds, from: navigationButtons[0])
            let width = target.width
            let x = min(max(point.x - width / 2, 5), navigationContent.bounds.width - width - 5)
            selectionLens.frame = NSRect(x: x, y: 3, width: width, height: navigationContent.bounds.height - 6)
        case .ended:
            trackingPointer = false
            let expandedBounds = navigationContent.bounds.insetBy(dx: 0, dy: -12)
            if expandedBounds.contains(point),
               let index = navigationButtons.indices.min(by: { left, right in
                   let leftFrame = navigationContent.convert(navigationButtons[left].bounds, from: navigationButtons[left])
                   let rightFrame = navigationContent.convert(navigationButtons[right].bounds, from: navigationButtons[right])
                   return abs(point.x - leftFrame.midX) < abs(point.x - rightFrame.midX)
               }) {
                selectTab(at: index)
            } else {
                moveLens(to: tabs.selectedTabViewItemIndex, animated: true)
            }
        }
    }

    private func moveLens(to index: Int, animated: Bool) {
        guard let navigationContent, let lens = selectionLens,
              navigationButtons.indices.contains(index) else { return }
        let button = navigationButtons[index]
        var frame = navigationContent.convert(button.bounds, from: button)
        guard frame.width > 0, frame.height > 0 else { return }
        frame = frame.insetBy(dx: -1, dy: -2)
        lens.isHidden = false
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.26
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                lens.animator().frame = frame
            }
        } else {
            lens.frame = frame
        }
    }

    private func updateSelection() {
        for (index, button) in navigationButtons.enumerated() {
            let selected = index == tabs.selectedTabViewItemIndex
            button.contentTintColor = selected ? .labelColor : .secondaryLabelColor
            button.setAccessibilityValue(selected ? "Выбрано" : "")
        }
    }
}

final class MainWindowController: NSWindowController {
    init() {
        let model = AppModel()
        let sessions = MainViewController(model: model)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "iGalinette RDS"
        window.minSize = NSSize(width: 1040, height: 680)
        window.contentViewController = MainNavigationController(model: model, sessions: sessions)
        window.contentView?.layoutSubtreeIfNeeded()
        let visibleRows = min(max(model.configuration.initialVisibleSessions, 5), 20)
        let viewport = sessions.initialSessionViewportHeight
        if viewport > 0 {
            let nonTableHeight = window.frame.height - viewport
            let availableHeight = NSScreen.main?.visibleFrame.height ?? window.frame.height
            let preferredHeight = nonTableHeight + CGFloat(visibleRows) * 34
            let height = min(availableHeight, max(window.minSize.height, preferredHeight))
            window.setFrame(NSRect(x: window.frame.minX, y: window.frame.minY,
                                   width: window.frame.width, height: height), display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            sessions.fitInitialSessionRows(visibleRows)
        }
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
