import AppKit

/// A small AppKit settings window: ASR engine, language, caption style/size, and
/// bilingual translation. Changes are reported immediately via callbacks.
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow!
    private let backendPopup = NSPopUpButton()
    private let languagePopup = NSPopUpButton()
    private let languageMessage = NSTextField(wrappingLabelWithString: "")
    private let stylePopup = NSPopUpButton()
    private let fontSlider = NSSlider()
    private let fontValue = NSTextField(labelWithString: "")
    private let bilingualCheck = NSButton(checkboxWithTitle: "Show translation line", target: nil, action: nil)
    private let targetPopup = NSPopUpButton()

    var onBackend: ((String) -> Void)?
    var onLanguage: ((String) -> Void)?
    var onStyle: ((String) -> Void)?
    var onFontSize: ((CGFloat) -> Void)?
    var onBilingual: ((Bool) -> Void)?
    var onTargetLanguage: ((String) -> Void)?

    init(backendOptions: [ASRBackendOption], currentBackendID: String,
         languageState: ASRLanguageState,
         styleLabels: [String], currentStyle: String,
         currentFont: CGFloat,
         bilingual: Bool, translationAvailable: Bool,
         targetLabels: [String], currentTarget: String) {
        super.init()

        configureBackends(backendOptions, selectedID: currentBackendID)
        backendPopup.target = self
        backendPopup.action = #selector(backendChanged)

        configureLanguages(languageState)
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)

        stylePopup.addItems(withTitles: styleLabels)
        stylePopup.selectItem(withTitle: currentStyle)
        stylePopup.target = self
        stylePopup.action = #selector(styleChanged)

        fontSlider.minValue = 16
        fontSlider.maxValue = 48
        fontSlider.doubleValue = Double(currentFont)
        fontSlider.target = self
        fontSlider.action = #selector(fontChanged)
        fontValue.stringValue = "\(Int(currentFont)) pt"

        bilingualCheck.state = bilingual ? .on : .off
        bilingualCheck.target = self
        bilingualCheck.action = #selector(bilingualChanged)
        bilingualCheck.isEnabled = translationAvailable
        if !translationAvailable {
            bilingualCheck.toolTip = "Translation runtime is not included in this build"
        }

        targetPopup.addItems(withTitles: targetLabels)
        targetPopup.selectItem(withTitle: currentTarget)
        targetPopup.target = self
        targetPopup.action = #selector(targetChanged)
        targetPopup.isEnabled = bilingual && translationAvailable

        let grid = NSGridView(views: [
            [label("Engine"), backendPopup],
            [label("Language"), languagePopup],
            [label(""), languageMessage],
            [label("Caption style"), stylePopup],
            [label("Caption size"), fontRow()],
            [label("Bilingual"), bilingualCheck],
            [label("Translate to"), targetPopup],
        ])
        grid.rowSpacing = 16
        grid.columnSpacing = 14
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
            grid.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -24),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -24),
        ])

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.title = "LiveCaption Settings"
        window.contentView = container
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func updateBackends(_ options: [ASRBackendOption], selectedID: String) {
        configureBackends(options, selectedID: selectedID)
    }

    func updateLanguages(_ state: ASRLanguageState) {
        configureLanguages(state)
    }

    private func configureBackends(_ options: [ASRBackendOption], selectedID: String) {
        backendPopup.removeAllItems()
        for option in options {
            let title = option.available ? option.label : "\(option.label) — unavailable"
            backendPopup.addItem(withTitle: title)
            guard let item = backendPopup.lastItem else { continue }
            item.representedObject = option.id
            item.isEnabled = option.available || option.id == selectedID
            item.toolTip = option.unavailableReason
        }
        if let index = backendPopup.itemArray.firstIndex(where: {
            ($0.representedObject as? String) == selectedID
        }) {
            backendPopup.selectItem(at: index)
        }
    }

    private func configureLanguages(_ state: ASRLanguageState) {
        languagePopup.removeAllItems()
        for language in state.options {
            languagePopup.addItem(withTitle: language.label)
            languagePopup.lastItem?.representedObject = language.code
        }
        if let index = languagePopup.itemArray.firstIndex(where: {
            ($0.representedObject as? String) == state.selectedCode
        }) {
            languagePopup.selectItem(at: index)
        }
        languagePopup.isEnabled = state.selectionEnabled
        languageMessage.stringValue = state.message ?? ""
        languageMessage.textColor = .secondaryLabelColor
        languageMessage.maximumNumberOfLines = 2
    }

    private func label(_ s: String) -> NSTextField {
        NSTextField(labelWithString: s)
    }

    private func fontRow() -> NSView {
        let row = NSStackView(views: [fontSlider, fontValue])
        row.orientation = .horizontal
        row.spacing = 10
        fontSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        fontValue.widthAnchor.constraint(equalToConstant: 48).isActive = true
        return row
    }

    @objc private func backendChanged() {
        if let id = backendPopup.selectedItem?.representedObject as? String { onBackend?(id) }
    }

    @objc private func languageChanged() {
        if let code = languagePopup.selectedItem?.representedObject as? String { onLanguage?(code) }
    }

    @objc private func styleChanged() {
        if let t = stylePopup.titleOfSelectedItem { onStyle?(t) }
    }

    @objc private func fontChanged() {
        let v = CGFloat(fontSlider.doubleValue)
        fontValue.stringValue = "\(Int(v)) pt"
        onFontSize?(v)
    }

    @objc private func bilingualChanged() {
        let on = bilingualCheck.state == .on
        targetPopup.isEnabled = on
        onBilingual?(on)
    }

    @objc private func targetChanged() {
        if let t = targetPopup.titleOfSelectedItem { onTargetLanguage?(t) }
    }
}
