import AppKit

/// A small AppKit settings window: language, caption style/size, bilingual
/// translation, and window attachment options. Changes are reported immediately.
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow!
    private let languagePopup = NSPopUpButton()
    private let stylePopup = NSPopUpButton()
    private let fontSlider = NSSlider()
    private let fontValue = NSTextField(labelWithString: "")
    private let bilingualCheck = NSButton(checkboxWithTitle: "Show translation line", target: nil, action: nil)
    private let targetPopup = NSPopUpButton()
    private let autoAttachCheck = NSButton(checkboxWithTitle: "Auto-attach to remembered apps", target: nil, action: nil)
    private let autoClickThroughCheck = NSButton(checkboxWithTitle: "Click-through when attached (⌘⇧L to unlock)", target: nil, action: nil)
    private let isolateAudioCheck = NSButton(checkboxWithTitle: "Capture only attached app’s audio", target: nil, action: nil)
    private let forgetButton = NSButton(title: "Forget Saved Positions", target: nil, action: nil)

    var onLanguage: ((String) -> Void)?
    var onStyle: ((String) -> Void)?
    var onFontSize: ((CGFloat) -> Void)?
    var onBilingual: ((Bool) -> Void)?
    var onTargetLanguage: ((String) -> Void)?
    var onAutoAttach: ((Bool) -> Void)?
    var onAutoClickThrough: ((Bool) -> Void)?
    var onIsolateAudio: ((Bool) -> Void)?
    var onForgetSavedApps: (() -> Void)?

    init(languageLabels: [String], currentLanguage: String,
         styleLabels: [String], currentStyle: String,
         currentFont: CGFloat,
         bilingual: Bool, targetLabels: [String], currentTarget: String,
         autoAttach: Bool, autoClickThrough: Bool, isolateAudio: Bool,
         savedAppsCount: Int) {
        super.init()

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

        autoAttachCheck.state = autoAttach ? .on : .off
        autoAttachCheck.target = self
        autoAttachCheck.action = #selector(autoAttachChanged)

        autoClickThroughCheck.state = autoClickThrough ? .on : .off
        autoClickThroughCheck.target = self
        autoClickThroughCheck.action = #selector(autoClickThroughChanged)

        isolateAudioCheck.state = isolateAudio ? .on : .off
        isolateAudioCheck.target = self
        isolateAudioCheck.action = #selector(isolateAudioChanged)

        forgetButton.bezelStyle = .rounded
        forgetButton.target = self
        forgetButton.action = #selector(forgetClicked)
        updateSavedAppsCount(savedAppsCount)

        let attachmentStack = NSStackView(views: [
            autoAttachCheck,
            autoClickThroughCheck,
            isolateAudioCheck,
            forgetButton,
        ])
        attachmentStack.orientation = .vertical
        attachmentStack.alignment = .leading
        attachmentStack.spacing = 8

        let grid = NSGridView(views: [
            [label("Language"), languagePopup],
            [label("Caption style"), stylePopup],
            [label("Caption size"), fontRow()],
            [label("Bilingual"), bilingualCheck],
            [label("Translate to"), targetPopup],
            [label("Window snap"), attachmentStack],
        ])
        grid.rowSpacing = 16
        grid.columnSpacing = 14
        grid.column(at: 0).xPlacement = .trailing
        grid.row(at: 5).yPlacement = .top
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
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 420),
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

    func updateSavedAppsCount(_ count: Int) {
        forgetButton.title = count > 0
            ? "Forget Saved Positions (\(count))"
            : "Forget Saved Positions"
        forgetButton.isEnabled = count > 0
    }

    func updateIsolateAudio(_ on: Bool) {
        isolateAudioCheck.state = on ? .on : .off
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

    @objc private func autoAttachChanged() {
        onAutoAttach?(autoAttachCheck.state == .on)
    }

    @objc private func autoClickThroughChanged() {
        onAutoClickThrough?(autoClickThroughCheck.state == .on)
    }

    @objc private func isolateAudioChanged() {
        onIsolateAudio?(isolateAudioCheck.state == .on)
    }

    @objc private func forgetClicked() {
        onForgetSavedApps?()
    }
}
