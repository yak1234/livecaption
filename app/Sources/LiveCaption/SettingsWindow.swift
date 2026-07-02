import AppKit

/// A small AppKit settings window: ASR engine, language, caption style/size, and
/// bilingual translation. Changes are reported immediately via callbacks.
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow!
    private let backendPopup = NSPopUpButton()
    private let languagePopup = NSPopUpButton()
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

    init(backendLabels: [String], currentBackend: String,
         languageLabels: [String], currentLanguage: String,
         styleLabels: [String], currentStyle: String,
         currentFont: CGFloat,
         bilingual: Bool, targetLabels: [String], currentTarget: String) {
        super.init()

        backendPopup.addItems(withTitles: backendLabels)
        backendPopup.selectItem(withTitle: currentBackend)
        backendPopup.target = self
        backendPopup.action = #selector(backendChanged)

        languagePopup.addItems(withTitles: languageLabels)
        languagePopup.selectItem(withTitle: currentLanguage)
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

        targetPopup.addItems(withTitles: targetLabels)
        targetPopup.selectItem(withTitle: currentTarget)
        targetPopup.target = self
        targetPopup.action = #selector(targetChanged)
        targetPopup.isEnabled = bilingual

        let grid = NSGridView(views: [
            [label("Engine"), backendPopup],
            [label("Language"), languagePopup],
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
        if let t = backendPopup.titleOfSelectedItem { onBackend?(t) }
    }

    @objc private func languageChanged() {
        if let t = languagePopup.titleOfSelectedItem { onLanguage?(t) }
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
