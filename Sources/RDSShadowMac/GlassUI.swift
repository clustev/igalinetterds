import AppKit

/// A system glass surface on macOS 26, with a native translucent fallback.
@MainActor
enum GlassUI {
    static func surface(content: NSView, cornerRadius: CGFloat, interactive: Bool = false) -> NSView {
        content.translatesAutoresizingMaskIntoConstraints = false
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.style = .regular
            if #available(macOS 27.0, *) { glass.effectIsInteractive = interactive }
            glass.contentView = content
            glass.translatesAutoresizingMaskIntoConstraints = false
            return glass
        }
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.masksToBounds = true
        effect.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor)
        ])
        return effect
    }

    static func button(_ button: NSButton) {
        if #available(macOS 26.0, *) { button.bezelStyle = .glass }
        else { button.bezelStyle = .rounded }
        button.controlSize = .large
        button.imageHugsTitle = true
    }

    static func serverPanel(picker: NSPopUpButton, add: NSButton, edit: NSButton, remove: NSButton) -> NSView {
        picker.controlSize = .large
        picker.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        picker.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let label = NSTextField(labelWithString: "СЕРВЕР")
        label.font = .systemFont(ofSize: 10, weight: .bold)
        label.textColor = .secondaryLabelColor
        let control = NSStackView(views: [label, picker])
        control.orientation = .vertical
        control.alignment = .leading
        control.spacing = 4
        picker.widthAnchor.constraint(equalTo: control.widthAnchor).isActive = true
        let row = NSStackView(views: [control, NSView(), add, edit, remove])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 12)
        let glass = surface(content: row, cornerRadius: 19, interactive: true)
        glass.heightAnchor.constraint(equalToConstant: 70).isActive = true
        return glass
    }
}
