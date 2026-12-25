import Cocoa
import Carbon
import ServiceManagement
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Settings window that intercepts Cmd+Q to close itself instead of quitting the app.
private class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if KeyboardShortcutMatcher.matches(event, character: "q", modifiers: .command) {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

class SettingsWindowController: NSWindowController, NSWindowDelegate {

    // MARK: - Pages

    private struct Page {
        let id: String
        let title: String
        let symbols: [String]
        let color: NSColor
        let make: (SettingsWindowController) -> NSView
    }

    private static let pages: [Page] = {
        var pages: [Page] = [
            Page(id: "general", title: "General", symbols: ["gearshape"], color: .systemGray) { $0.makeGeneralPage() },
            Page(id: "appearance", title: "Appearance", symbols: ["paintpalette"], color: .systemPurple) { $0.makeAppearancePage() },
            Page(id: "shortcuts", title: "Shortcuts", symbols: ["command"], color: .systemIndigo) { $0.makeShortcutsPage() },
            Page(id: "capture", title: "Capture", symbols: ["camera.viewfinder"], color: .systemBlue) { $0.makeCapturePage() },
            Page(id: "output", title: "Output", symbols: ["square.and.arrow.down"], color: .systemGreen) { $0.makeOutputPage() },
            Page(id: "thumbnail", title: "Thumbnail", symbols: ["pip", "rectangle.inset.bottomright.filled"], color: .systemTeal) { $0.makeThumbnailPage() },
            Page(id: "tools", title: "Tools", symbols: ["pencil.tip", "paintbrush"], color: .systemPink) { $0.makeToolsPage() },
            Page(id: "recording", title: "Recording", symbols: ["record.circle"], color: .systemRed) { $0.makeRecordingPage() },
            Page(id: "scroll", title: "Scroll Capture", symbols: ["arrow.up.and.down.text.horizontal", "arrow.up.and.down"], color: .systemOrange) { $0.makeScrollCapturePage() },
        ]
        #if !OFFLINE
        pages.append(Page(id: "uploads", title: "Uploads", symbols: ["icloud.and.arrow.up"], color: .systemBlue) { $0.makeUploadsPage() })
        #endif
        pages.append(Page(id: "about", title: "About", symbols: ["info"], color: .systemGray) { $0.makeAboutPage() })
        return pages
    }()

    static var pageIDs: [String] { pages.map(\.id) }

    private static let windowWidth: CGFloat = 780
    private let sidebar = SettingsSidebar(items: pages.map {
        .init(id: $0.id, title: L($0.title), symbols: $0.symbols, color: $0.color)
    })
    private let pageContainer = NSView()
    private var pageViews: [String: NSView] = [:]
    private(set) var currentPageID = "general"

    private var hotkeyRecorders: [HotkeyManager.Binding: ShortcutRecorderView] = [:]
    private var recordingBinding: HotkeyManager.Binding?
    private var commandRecorders: [EditorCommandShortcutManager.Action: ShortcutRecorderView] = [:]
    private var recordingCommandAction: EditorCommandShortcutManager.Action?
    private var toolRecorders: [ToolShortcutManager.Action: ShortcutRecorderView] = [:]
    private var showToolShortcutsInTooltipsSwitch: NSSwitch!
    private var recordingToolAction: ToolShortcutManager.Action?
    private var savePathField: NSTextField!
    private var saveActionPopup: NSPopUpButton!
    private var copyPathAfterSaveSwitch: NSSwitch!
    private var ocrActionPopup: NSPopUpButton!
    private var copySoundSwitch: NSSwitch!
    private var finderClipboardSwitch: NSSwitch!
    // rememberSelectionCheckbox removed — selection is always saved for "Capture Last Area"
    private var rememberToolSwitch: NSSwitch!
    private var thumbnailSwitch: NSSwitch!
    private var thumbnailAutoDismissStepper: NSStepper!
    private var thumbnailAutoDismissField: NSTextField!
    private var thumbnailStackingPopup: NSPopUpButton!
    private var thumbnailCornerPopup: NSPopUpButton!
    private var thumbnailLetterboxSwitch: NSSwitch!
    private var historyUnlimitedSwitch: NSSwitch!
    private var historyOrderByLastEditSwitch: NSSwitch!
    private var thumbnailScaleLabel: NSTextField!
    private var launchAtLoginSwitch: NSSwitch!
    private var hideMenuBarIconSwitch: NSSwitch!
    private var menuBarIconModePopup: NSPopUpButton!
    private var menuBarIconPresetPopup: NSPopUpButton!
    private var menuBarIconSymbolField: NSTextField!

    /// Curated SF Symbol quick-picks for the menu bar icon. Free text is still allowed.
    private static let menuBarIconPresetSymbols = [
        "camera.viewfinder", "camera", "camera.fill", "camera.aperture",
        "viewfinder", "crop", "crop.rotate", "scissors",
        "rectangle.dashed", "square.dashed", "photo", "record.circle",
    ]
    private var historySizeField: NSTextField!
    private var historySizeStepper: NSStepper!
    private var snapGuidesSwitch: NSSwitch!
    private var boundarySnapSwitch: NSSwitch!
    private var browserElementSnapSwitch: NSSwitch!
    private var captureCursorSwitch: NSSwitch!
    private var doubleClickToCopySwitch: NSSwitch!
    private var hideCaptureInstructionsSwitch: NSSwitch!
    private var disableSelectionShadowSwitch: NSSwitch!
    private var filenameTemplateField: NSTextField!
    private var filenameTemplatePreview: NSTextField!
    private var recordingFilenameTemplateField: NSTextField!
    private var recordingFilenameTemplatePreview: NSTextField!
    private var autoUpdateSwitch: NSSwitch!
    private var betaUpdateSwitch: NSSwitch!
    private var accentColorWell: NSColorWell!
    private var iconColorWell: NSColorWell!
    private var bgColorWell: NSColorWell!
    private var themePresetPopup: NSPopUpButton!
    private var quickModePopup: NSPopUpButton!
    private var quickCaptureOpenEditorSwitch: NSSwitch!
    private var closeEditorAfterCopySwitch: NSSwitch!
    private var imageFormatPopup: NSPopUpButton!
    private var clipboardFormatSwitch: NSSwitch!
    private var qualitySlider: NSSlider!
    private var qualityLabel: NSTextField!
    private var qualityRow: SettingsRow!
    private var downscaleRetinaSwitch: NSSwitch!
    private var captureMenuOrder: [CaptureMenuItemID] = []
    private var captureMenuOrderCard: SettingsCard?
    private var captureExclusionCard: SettingsCard?
    // embedColorProfileCheckbox removed — native color profile is always embedded
    private var localMonitor: Any?
    #if !OFFLINE
    private var imgbbKeyField: NSTextField!
    private weak var uploadHistoryCard: SettingsCard?
    /// Settings of each provider; only the chosen one shows.
    private var uploadProviderSections: [String: [NSView]] = [:]
    private var providerPopup: NSPopUpButton!
    private var gdriveSignInBtn: NSButton!
    private var gdriveStatusLabel: NSTextField!
    private var gdriveFolderField: NSTextField!
    // S3 tab controls
    private var s3EndpointField: NSTextField!
    private var s3RegionField: NSTextField!
    private var s3BucketField: NSTextField!
    private var s3AccessKeyField: NSTextField!
    private var s3SecretKeyField: NSSecureTextField!
    private var s3PublicURLField: NSTextField!
    private var s3PathPrefixField: NSTextField!
    private var s3PublicReadSwitch: NSSwitch!
    private var s3TestBtn: NSButton!
    private var s3StatusLabel: NSTextField!
    #endif
    // Recording tab controls
    private var recordingFPSPopup: NSPopUpButton!
    private var recordingOnStopPopup: NSPopUpButton!
    private var recSavePathField: NSTextField!
    // Webcam controls
    private var webcamPositionPopup: NSPopUpButton!
    private var webcamSizeSlider: NSSlider!
    private var webcamSizeLabel: NSTextField!
    private var webcamShapePopup: NSPopUpButton!
    // Scroll capture controls
    private var scrollAutoScrollSwitch: NSSwitch!
    private var scrollSpeedPopup: NSPopUpButton!
    private var scrollMaxHeightField: NSTextField!
    private var scrollMaxHeightStepper: NSStepper!
    private var scrollFrozenDetectionSwitch: NSSwitch!
    private var languagePopup: NSPopUpButton!

    var onHotkeyChanged: (() -> Void)?
    var onEditorCommandShortcutChanged: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?

    init() {
        let window = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // Taller is useful, wider is not.
        window.contentMinSize = NSSize(width: Self.windowWidth, height: 420)
        window.contentMaxSize = NSSize(width: Self.windowWidth, height: 10_000)
        window.collectionBehavior.insert(.fullScreenNone)
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        setupUI()
        loadSettings()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layout

    private func setupUI() {
        guard let content = window?.contentView else { return }
        for view in [sidebar, pageContainer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: content.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: SettingsSidebar.width),
            pageContainer.topAnchor.constraint(equalTo: content.topAnchor),
            pageContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            pageContainer.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            pageContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        buildPages()
        showPage(currentPageID)
        sidebar.select(currentPageID)
        sidebar.onSelect = { [weak self] in self?.showPage($0) }
    }

    /// Built up front: `loadSettings` fills in every page's controls.
    private func buildPages() {
        for page in Self.pages { pageViews[page.id] = page.make(self) }
    }

    /// Open a page, as choosing it in the sidebar does.
    func selectPage(_ id: String) {
        sidebar.select(id)
        if currentPageID != id { showPage(id) }
    }

    private func showPage(_ id: String) {
        guard let view = pageViews[id], let page = Self.pages.first(where: { $0.id == id }) else { return }
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
        // Commits a text field that is still being edited before its page goes away.
        window?.makeFirstResponder(nil)
        pageContainer.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        pageContainer.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: pageContainer.topAnchor),
            view.leadingAnchor.constraint(equalTo: pageContainer.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: pageContainer.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: pageContainer.bottomAnchor),
        ])
        currentPageID = id
        // Not drawn, but named in Mission Control, the Window menu and by VoiceOver.
        window?.title = "\(BuildVariant.displayName) \(L("Settings")) — \(L(page.title))"
        #if !OFFLINE
        if id == "uploads" { reloadUploadHistory() }
        #endif
    }

    // MARK: - General

    private func makeGeneralPage() -> NSView {
        let page = SettingsPageView(title: L("General"))

        languagePopup = makePopup(LanguageManager.availableLanguages.map(\.name), #selector(languageChanged(_:)))
        let currentLang = LanguageManager.shared.currentLanguage
        if let idx = LanguageManager.availableLanguages.firstIndex(where: { $0.code == currentLang }) {
            languagePopup.selectItem(at: idx)
        }
        page.addSection().addRow(L("Language:"), note: L("Restart the app to fully apply the new language."), controls: [languagePopup])

        let application = page.addSection(L("Application"))
        launchAtLoginSwitch = makeSwitch(#selector(launchAtLoginChanged(_:)))
        application.addRow(L("Launch at login"), controls: [launchAtLoginSwitch])
        autoUpdateSwitch = makeSwitch(#selector(autoUpdateChanged(_:)))
        application.addRow(L("Check for updates automatically"), controls: [autoUpdateSwitch])
        betaUpdateSwitch = makeSwitch(#selector(betaUpdateChanged(_:)))
        application.addRow(L("Check for beta updates"), controls: [betaUpdateSwitch])
        let urlSchemeSwitch = makeSwitch(#selector(urlSchemeChanged(_:)))
        urlSchemeSwitch.state = (UserDefaults.standard.object(forKey: "urlSchemeEnabled") as? Bool ?? true) ? .on : .off
        let schemeInfo = makeInfoButton(L("Show supported URL scheme commands"), #selector(showURLSchemeInfo(_:)))
        application.addRow(L("Enable macshot:// URL scheme"), controls: [schemeInfo, urlSchemeSwitch])

        let backup = page.addSection(L("Settings Backup"), footer: L("Export your preferences to a file to move them to another Mac or a clean install. Upload credentials, your save folder, and screenshot history are not included. Settings are stored inside macshot's app container."))
        backup.add(makeButtonRow([
            makeButton(L("Export Settings…"), #selector(exportSettingsClicked(_:))),
            makeButton(L("Import Settings…"), #selector(importSettingsClicked(_:))),
            makeButton(L("Reveal Settings File in Finder"), #selector(revealSettingsFileClicked(_:))),
        ]))
        return page
    }

    @objc private func showURLSchemeInfo(_ sender: NSButton) { showURLSchemeInfoPopover(near: sender) }
    @objc private func showFilenameTemplateInfo(_ sender: NSButton) { showFilenameTemplateInfoPopover(near: sender) }

    // MARK: - Appearance

    private func makeAppearancePage() -> NSView {
        let page = SettingsPageView(title: L("Appearance"))

        let icon = page.addSection()
        hideMenuBarIconSwitch = makeSwitch(#selector(hideMenuBarIconChanged(_:)))
        icon.addRow(L("Hide menu bar icon"), note: L("Hotkeys still work. To show the icon again, re-launch macshot."), controls: [hideMenuBarIconSwitch])
        // Keep the bundled icon or pick any SF Symbol.
        menuBarIconModePopup = makePopup([L("Default"), L("Custom symbol")], #selector(menuBarIconModeChanged(_:)))
        icon.addRow(L("Menu bar icon:"), controls: [menuBarIconModePopup])

        menuBarIconSymbolField = NSTextField()
        menuBarIconSymbolField.placeholderString = "camera.viewfinder"
        menuBarIconSymbolField.widthAnchor.constraint(equalToConstant: 170).isActive = true
        menuBarIconSymbolField.target = self
        menuBarIconSymbolField.action = #selector(menuBarIconSymbolChanged(_:))
        menuBarIconSymbolField.delegate = self
        // Pull-down quick-picker: index 0 is the "Presets" label, symbols follow.
        menuBarIconPresetPopup = NSPopUpButton(frame: .zero, pullsDown: true)
        menuBarIconPresetPopup.addItem(withTitle: L("Presets"))
        for symbol in Self.menuBarIconPresetSymbols {
            menuBarIconPresetPopup.addItem(withTitle: symbol)
            menuBarIconPresetPopup.lastItem?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menuBarIconPresetPopup.lastItem?.keepImageVisible()
        }
        menuBarIconPresetPopup.target = self
        menuBarIconPresetPopup.action = #selector(menuBarIconPresetChanged(_:))
        icon.addRow(L("Custom symbol"), note: L("Enter any SF Symbol name (e.g. camera.fill) or pick a preset. Browse names in Apple's SF Symbols app. Invalid names fall back to the default icon."),
                    controls: [menuBarIconSymbolField, menuBarIconPresetPopup])

        let theme = page.addSection()
        themePresetPopup = makePopup(ThemePreset.all.map { L($0.name) } + [L("Custom")], #selector(themePresetChanged(_:)))
        theme.addRow(L("Theme:"), controls: [themePresetPopup])
        accentColorWell = makeColorWell(ToolbarLayout.accentColor, #selector(accentColorChanged(_:)))
        theme.addRow(L("Accent"), controls: [accentColorWell])
        iconColorWell = makeColorWell(ToolbarLayout.iconColor, #selector(iconColorChanged(_:)))
        theme.addRow(L("Icon"), controls: [iconColorWell])
        bgColorWell = makeColorWell(ToolbarLayout.bgColor, #selector(bgColorChanged(_:)))
        theme.addRow(L("Background"), controls: [bgColorWell])
        updateThemePresetSelection()

        captureMenuOrder = CaptureMenuItemID.orderedItems()
        captureMenuOrderCard = page.addSection(L("Menu Bar Order"), note: L("Choose the order of capture actions in the macshot menu bar menu."))
        rebuildCaptureMenuOrderRows()
        page.add(makeButtonRow([makeButton(L("Reset to default"), #selector(resetCaptureMenuOrder(_:)))], inset: 0))
        return page
    }

    // MARK: - Settings Backup actions

    @objc private func exportSettingsClicked(_ sender: NSButton) {
        guard let window = window else { return }
        let result: SettingsPortability.ExportResult
        do {
            result = try SettingsPortability.exportData()
        } catch {
            presentBackupError(error, title: L("Export failed"))
            return
        }

        let panel = NSSavePanel()
        panel.title = L("Export Settings")
        panel.nameFieldStringValue = SettingsPortability.suggestedExportFilename()
        panel.allowedContentTypes = [.json]
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try result.data.write(to: url)
                if !result.skippedLargeKeys.isEmpty {
                    let message: String
                    if result.skippedLargeKeys == ["beautifyCustomBgImageData"] {
                        message = L("Your custom Beautify background image was too large to include. Everything else was saved.")
                    } else {
                        message = L("A few large items were too big to include. Everything else was saved.")
                    }
                    self?.presentBackupInfo(title: L("Settings exported"), message: message)
                }
            } catch {
                self?.presentBackupError(error, title: L("Export failed"))
            }
        }
    }

    @objc private func importSettingsClicked(_ sender: NSButton) {
        guard let window = window else { return }
        let panel = NSOpenPanel()
        panel.title = L("Import Settings")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.confirmAndImport(from: url)
        }
    }

    private func confirmAndImport(from url: URL) {
        guard let window = window else { return }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            presentBackupError(error, title: L("Import failed"))
            return
        }

        let confirm = NSAlert()
        confirm.messageText = L("Replace your current settings?")
        confirm.informativeText = L("Importing will replace your current preferences with the ones in this file. Your save folder, upload credentials, and screenshot history are kept. This cannot be undone.")
        confirm.addButton(withTitle: L("Import"))
        confirm.addButton(withTitle: L("Cancel"))
        confirm.alertStyle = .warning
        confirm.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            self?.performImport(data)
        }
    }

    private func performImport(_ data: Data) {
        let result: SettingsPortability.ImportResult
        do {
            result = try SettingsPortability.importData(data)
        } catch {
            presentBackupError(error, title: L("Import failed"))
            return
        }

        // Re-apply the cheap live side-effects immediately; everything else takes effect on relaunch.
        (NSApp.delegate as? AppDelegate)?.reapplySettingsAfterImport()

        // Rebuild this window's controls so the visible tabs reflect the imported values.
        rebuildPagesAfterImport()

        let alert = NSAlert()
        alert.messageText = L("Settings imported")
        alert.informativeText = String(format: L("%d settings were applied. Relaunch macshot to apply all changes."), result.appliedCount)
        alert.addButton(withTitle: L("Relaunch Now"))
        alert.addButton(withTitle: L("Later"))
        guard let window = window else { return }
        alert.beginSheetModal(for: window) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            AppDelegate.relaunchApp()
        }
    }

    private func rebuildPagesAfterImport() {
        pageViews.removeAll()
        buildPages()
        showPage(currentPageID)
    }

    @objc private func revealSettingsFileClicked(_ sender: NSButton) {
        let prefsDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Preferences", isDirectory: true)
        let bundleID = Bundle.main.bundleIdentifier ?? "com.itvx.macshot"
        let plist = prefsDir.appendingPathComponent("\(bundleID).plist")
        if FileManager.default.fileExists(atPath: plist.path) {
            NSWorkspace.shared.activateFileViewerSelecting([plist])
        } else {
            NSWorkspace.shared.open(prefsDir)
        }
    }

    private func presentBackupError(_ error: Error, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("OK"))
        if let window = window { alert.beginSheetModal(for: window, completionHandler: nil) }
        else { alert.runModal() }
    }

    private func presentBackupInfo(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L("OK"))
        if let window = window { alert.beginSheetModal(for: window, completionHandler: nil) }
        else { alert.runModal() }
    }

    // MARK: - Capture

    private func makeCapturePage() -> NSView {
        let page = SettingsPageView(title: L("Capture"))

        let actions = page.addSection()
        quickModePopup = makePopup([], #selector(quickModeChanged(_:)))
        for mode in QuickCaptureMode.settingsOrder {
            quickModePopup.addItem(withTitle: mode.title)
            quickModePopup.lastItem?.representedObject = mode.rawValue
        }
        actions.addRow(L("Enter / Quick Capture:"), controls: [quickModePopup])
        quickCaptureOpenEditorSwitch = makeSwitch(#selector(quickCaptureOpenEditorChanged(_:)))
        actions.addRow(L("Also open in Editor"), controls: [quickCaptureOpenEditorSwitch])
        doubleClickToCopySwitch = makeSwitch(#selector(doubleClickToCopyChanged(_:)))
        actions.addRow(L("Double-click selection to copy"), controls: [doubleClickToCopySwitch])
        ocrActionPopup = makePopup([L("Show window + copy to clipboard"), L("Show window only"), L("Copy to clipboard only")],
                                   #selector(ocrActionChanged(_:)))
        actions.addRow(L("OCR & QR Capture:"), controls: [ocrActionPopup])

        let behavior = page.addSection(L("Behavior"))
        copySoundSwitch = makeSwitch(#selector(copySoundChanged(_:)))
        behavior.addRow(L("Play sound on capture"), controls: [copySoundSwitch])
        captureCursorSwitch = makeSwitch(#selector(captureCursorChanged(_:)))
        behavior.addRow(L("Capture mouse cursor in screenshot"), controls: [captureCursorSwitch])
        rememberToolSwitch = makeSwitch(#selector(rememberToolChanged(_:)))
        behavior.addRow(L("Remember last selected tool"), controls: [rememberToolSwitch])
        hideCaptureInstructionsSwitch = makeSwitch(#selector(hideCaptureInstructionsChanged(_:)))
        behavior.addRow(L("Hide capture instructions"), controls: [hideCaptureInstructionsSwitch])
        disableSelectionShadowSwitch = makeSwitch(#selector(disableSelectionShadowChanged(_:)))
        behavior.addRow(L("Disable shadow outside selection"), controls: [disableSelectionShadowSwitch])

        let snapping = page.addSection()
        snapGuidesSwitch = makeSwitch(#selector(snapGuidesChanged(_:)))
        snapping.addRow(L("Show snap alignment guides"), controls: [snapGuidesSwitch])
        boundarySnapSwitch = makeSwitch(#selector(boundarySnapChanged(_:)))
        snapping.addRow(L("Snap selection edges to image boundaries"), controls: [boundarySnapSwitch])
        browserElementSnapSwitch = makeSwitch(#selector(browserElementSnapChanged(_:)))
        snapping.addRow(L("Enhance browser and Electron element snapping"),
                        note: L("Builds the target app's accessibility tree in Element mode. Disable this if a browser or Electron app becomes slow or has input issues."),
                        controls: [browserElementSnapSwitch])

        if TranslationService.appleTranslationAvailable {
            let translation = page.addSection(L("Translation"))
            let engine = makePopup([L("Apple (on-device)"), L("Google Translate")], #selector(translationProviderChanged(_:)))
            engine.selectItem(at: TranslationService.provider == .apple ? 0 : 1)
            translation.addRow(L("Engine:"), note: L("Apple translation is faster and works offline. Google Translate supports more languages."), controls: [engine])
            translation.add(makeButtonRow([makeButton(L("Download language packs in System Settings…"), #selector(openTranslationSettings))]))
        }

        captureExclusionCard = page.addSection(L("Capture Exclusions"), note: L(
            "Excluded application windows are removed from screenshots and recordings. The menu bar, Dock, desktop icons, and wallpaper remain visible."))
        rebuildCaptureExclusionRows()
        let addApplication = makeButton(L("Add Application…"), #selector(addCaptureExcludedApplication(_:)))
        if #unavailable(macOS 14.0) {
            addApplication.isEnabled = false
            addApplication.toolTip = L("Application exclusion requires macOS 14 or later.")
        }
        page.add(makeButtonRow([addApplication], inset: 0))
        return page
    }

    // MARK: - Output

    private func makeOutputPage() -> NSView {
        let page = SettingsPageView(title: L("Output"))

        let saving = page.addSection()
        saveActionPopup = makePopup([], #selector(saveActionChanged(_:)))
        for action in SaveActionPreference.allCases {
            saveActionPopup.addItem(withTitle: action.title)
            saveActionPopup.lastItem?.representedObject = action.rawValue
        }
        saving.addRow(L("Save action:"), controls: [saveActionPopup])
        savePathField = makePathLabel()
        saving.add(SettingsRow(title: L("Save folder:"), noteView: savePathField,
                               controls: [makeButton(L("Browse…"), #selector(browseSavePath(_:)))]))
        copyPathAfterSaveSwitch = makeSwitch(#selector(copyPathAfterSaveChanged(_:)))
        saving.addRow(L("Copy Path"), controls: [copyPathAfterSaveSwitch])
        filenameTemplateField = makeTemplateField(FilenameFormatter.userDefaultsKey, FilenameFormatter.defaultTemplate, #selector(filenameTemplateCommitted(_:)))
        filenameTemplatePreview = makePathLabel()
        saving.add(SettingsRow(title: L("Filename:"),
                               controls: [makeInfoButton(L("Show available filename tokens"), #selector(showFilenameTemplateInfo(_:))),
                                          makeButton(L("Reset"), #selector(filenameTemplateReset(_:)))],
                               below: [filenameTemplateField, filenameTemplatePreview]))
        updateFilenamePreview()

        let image = page.addSection()
        imageFormatPopup = makePopup([], #selector(imageFormatChanged(_:)))
        for format in ImageEncoder.availableFormats {
            imageFormatPopup.addItem(withTitle: format.displayName)
            imageFormatPopup.lastItem?.representedObject = format.rawValue
        }
        image.addRow(L("Image format:"), controls: [imageFormatPopup])
        // Quality applies to the lossy formats: JPEG, HEIC, WebP, AVIF.
        qualitySlider = makeSlider(10, 100, width: 180, #selector(qualityChanged(_:)))
        qualityLabel = makeValueLabel(String(format: L("%d%%"), 85), width: 44)
        qualityRow = image.addRow(L("Quality:"), controls: [qualitySlider, qualityLabel])
        downscaleRetinaSwitch = makeSwitch(#selector(downscaleRetinaChanged(_:)))
        image.addRow(L("Save at standard resolution (1x)"), note: L("Halves dimensions on Retina displays, ~4x smaller files"), controls: [downscaleRetinaSwitch])

        let copying = page.addSection(L("Copy"))
        clipboardFormatSwitch = makeSwitch(#selector(clipboardFormatChanged(_:)))
        copying.addRow(L("Also copy to the clipboard in this format"), note: L("PNG is always included so every app can paste"), controls: [clipboardFormatSwitch])
        finderClipboardSwitch = makeSwitch(#selector(finderClipboardChanged(_:)))
        copying.addRow(L("Enable Finder clipboard compatibility"),
                       note: L("Enable to paste screenshots as files in Finder on macOS 26 or earlier. Leave off for image pasting in Teams, websites, and remote desktops."),
                       controls: [finderClipboardSwitch])
        closeEditorAfterCopySwitch = makeSwitch(#selector(closeEditorAfterCopyChanged(_:)))
        copying.addRow(L("Close editor after copying"), controls: [closeEditorAfterCopySwitch])

        let history = page.addSection(L("Screenshot History"))
        historySizeField = makeValueLabel("", width: 30)
        historySizeStepper = makeStepper(0...50, step: 1, #selector(historySizeChanged(_:)))
        history.addRow(L("History size:"), note: L("(0 = off)"), controls: [historySizeField, historySizeStepper])
        historyUnlimitedSwitch = makeSwitch(#selector(historyUnlimitedChanged(_:)))
        history.addRow(L("Unlimited"), controls: [historyUnlimitedSwitch])
        historyOrderByLastEditSwitch = makeSwitch(#selector(historyOrderByLastEditChanged(_:)))
        historyOrderByLastEditSwitch.state = ScreenshotHistory.orderByLastEdit ? .on : .off
        history.addRow(L("Order history by last edit"), note: L("Edited screenshots move to the top. Off keeps them in capture order."), controls: [historyOrderByLastEditSwitch])
        return page
    }

    // MARK: - Thumbnail

    private func makeThumbnailPage() -> NSView {
        let page = SettingsPageView(title: L("Thumbnail"))
        let card = page.addSection()
        thumbnailSwitch = makeSwitch(#selector(thumbnailChanged(_:)))
        card.addRow(L("Show floating thumbnail after capture"), controls: [thumbnailSwitch])

        let options = page.addSection()
        thumbnailCornerPopup = makePopup([L("Bottom Right"), L("Bottom Left"), L("Top Right"), L("Top Left")], #selector(thumbnailCornerChanged(_:)))
        options.addRow(L("  Position:"), controls: [thumbnailCornerPopup])
        thumbnailAutoDismissField = makeValueLabel("", width: 30)
        thumbnailAutoDismissStepper = makeStepper(0...60, step: 1, #selector(thumbnailAutoDismissChanged(_:)))
        options.addRow(L("  Dismiss after:"), note: L("sec (0 = never)"), controls: [thumbnailAutoDismissField, thumbnailAutoDismissStepper])
        thumbnailStackingPopup = makePopup([L("Stack (keep all)"), L("Replace (show only latest)")], #selector(thumbnailStackingChanged(_:)))
        options.addRow(L("  Multiple previews:"), controls: [thumbnailStackingPopup])
        let size = makeSlider(0.5, 2.0, width: 180, #selector(thumbnailScaleChanged(_:)))
        size.doubleValue = UserDefaults.standard.object(forKey: "thumbnailScale") as? Double ?? 1.0
        thumbnailScaleLabel = makeValueLabel(scalePercentString(size.doubleValue), width: 44)
        options.addRow(L("  Preview size:"), controls: [size, thumbnailScaleLabel])
        thumbnailLetterboxSwitch = makeSwitch(#selector(thumbnailLetterboxChanged(_:)))
        options.addRow(L("Fit image in preview (letterbox)"), controls: [thumbnailLetterboxSwitch])
        return page
    }

    private func rebuildCaptureExclusionRows() {
        guard let card = captureExclusionCard else { return }
        card.removeAllRows()
        let applications = CaptureExclusionStore.applications
        if applications.isEmpty {
            card.addRow(L("No applications excluded"), controls: []).titleLabel.textColor = .tertiaryLabelColor
            return
        }
        for application in applications {
            let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: application.bundleIdentifier)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
                ?? NSImage(systemSymbolName: "app", accessibilityDescription: application.displayName) ?? NSImage()
            icon.size = NSSize(width: 26, height: 26)
            let remove = makeIconButton("minus.circle", L("Remove"), #selector(removeCaptureExcludedApplication(_:)))
            remove.identifier = NSUserInterfaceItemIdentifier(application.bundleIdentifier)
            card.addRow(application.displayName, note: application.bundleIdentifier, icon: icon, controls: [remove])
        }
    }

    @objc private func addCaptureExcludedApplication(_ sender: NSButton) {
        guard #available(macOS 14.0, *) else { return }
        let panel = NSOpenPanel()
        panel.title = L("Choose Applications to Exclude")
        panel.message = L("Selected applications will not appear in screenshots or recordings.")
        panel.prompt = L("Exclude")
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            var invalidNames: [String] = []
            for url in panel.urls {
                guard let application = CaptureExcludedApplication(bundleURL: url),
                      application.bundleIdentifier != Bundle.main.bundleIdentifier else {
                    invalidNames.append(url.lastPathComponent)
                    continue
                }
                CaptureExclusionStore.add(application)
            }
            self?.rebuildCaptureExclusionRows()

            guard !invalidNames.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = L("Some applications could not be added")
            alert.informativeText = invalidNames.joined(separator: "\n")
            alert.alertStyle = .warning
            alert.addButton(withTitle: L("OK"))
            alert.beginSheetModal(for: window, completionHandler: nil)
        }
    }

    @objc private func removeCaptureExcludedApplication(_ sender: NSButton) {
        guard let bundleIdentifier = sender.identifier?.rawValue else { return }
        CaptureExclusionStore.remove(bundleIdentifier: bundleIdentifier)
        rebuildCaptureExclusionRows()
    }

    private func rebuildCaptureMenuOrderRows() {
        guard let card = captureMenuOrderCard else { return }
        card.removeAllRows()
        for (index, itemID) in captureMenuOrder.enumerated() {
            let icon = itemID.symbolNames.lazy.compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }.first
            let up = makeIconButton("chevron.up", L("Move up"), #selector(moveCaptureMenuItemUp(_:)))
            up.tag = index
            up.isEnabled = index > 0
            let down = makeIconButton("chevron.down", L("Move down"), #selector(moveCaptureMenuItemDown(_:)))
            down.tag = index
            down.isEnabled = index < captureMenuOrder.count - 1
            card.addRow(itemID.title, icon: icon, controls: [up, down])
        }
    }

    private func saveCaptureMenuOrderAndRefreshMenu() {
        CaptureMenuItemID.saveOrder(captureMenuOrder)
        onHotkeyChanged?()
    }

    @objc private func moveCaptureMenuItemUp(_ sender: NSButton) {
        let index = sender.tag
        guard index > 0, index < captureMenuOrder.count else { return }
        captureMenuOrder.swapAt(index, index - 1)
        rebuildCaptureMenuOrderRows()
        saveCaptureMenuOrderAndRefreshMenu()
    }

    @objc private func moveCaptureMenuItemDown(_ sender: NSButton) {
        let index = sender.tag
        guard index >= 0, index < captureMenuOrder.count - 1 else { return }
        captureMenuOrder.swapAt(index, index + 1)
        rebuildCaptureMenuOrderRows()
        saveCaptureMenuOrderAndRefreshMenu()
    }

    @objc private func resetCaptureMenuOrder(_ sender: NSButton) {
        CaptureMenuItemID.resetOrder()
        captureMenuOrder = CaptureMenuItemID.defaultOrder
        rebuildCaptureMenuOrderRows()
        onHotkeyChanged?()
    }

    // MARK: - Shortcuts

    private func makeShortcutsPage() -> NSView {
        let page = SettingsPageView(title: L("Shortcuts"))
        let recorderWidth: CGFloat = 132

        let global = page.addSection(note: L("Each action can have a primary and an alternative shortcut. Both trigger the same action; either can be cleared independently."),
                                     footer: L("Click Set and press a key with a modifier (⌘, ⌥, ⌃, ⇧), or an F1–F20 key. Press Esc to cancel."))
        let headings = [L("Primary"), L("Alternative")].map { title -> NSTextField in
            let label = NSTextField(labelWithString: title)
            label.font = Theme.Font.section
            label.textColor = .secondaryLabelColor
            label.widthAnchor.constraint(equalToConstant: recorderWidth).isActive = true
            return label
        }
        global.addRow("", controls: headings)
        for slot in HotkeyManager.HotkeySlot.allCases {
            let recorders = HotkeyManager.ShortcutKind.allCases.map { kind -> ShortcutRecorderView in
                let binding = HotkeyManager.Binding(slot: slot, kind: kind)
                let recorder = ShortcutRecorderView(
                    name: binding.label, tag: binding.id, width: recorderWidth, target: self,
                    record: #selector(recordShortcut(_:)), clear: #selector(clearShortcut(_:)), reset: #selector(resetShortcut(_:)))
                recorder.text = HotkeyManager.displayString(for: slot, kind: kind)
                recorder.field.identifier = NSUserInterfaceItemIdentifier("hotkey.\(binding.id)")
                hotkeyRecorders[binding] = recorder
                return recorder
            }
            global.addRow(slot.label, controls: recorders)
        }

        let commands = page.addSection("\(L("Undo")) / \(L("Redo"))")
        for (index, action) in EditorCommandShortcutManager.Action.allCases.enumerated() {
            let recorder = ShortcutRecorderView(
                name: action.label, tag: index, width: recorderWidth, target: self,
                record: #selector(recordCommandShortcut(_:)), clear: #selector(clearCommandShortcut(_:)), reset: #selector(resetCommandShortcut(_:)))
            recorder.text = EditorCommandShortcutManager.displayString(for: action)
            commandRecorders[action] = recorder
            commands.addRow(action.label, controls: [recorder])
        }

        let tools = page.addSection(L("Overlay / Editor Shortcuts"), note: L("Press a single key to assign it as the shortcut for that tool. These work when the overlay or editor is active."))
        showToolShortcutsInTooltipsSwitch = makeSwitch(#selector(showToolShortcutsInTooltipsChanged(_:)))
        tools.addRow(L("Show shortcuts in tooltips"), controls: [showToolShortcutsInTooltipsSwitch])
        tools.addGrid(ToolShortcutManager.Action.allCases.enumerated().map { index, action in
            let recorder = ShortcutRecorderView(
                name: action.label, tag: index, width: 96, target: self,
                record: #selector(recordToolShortcut(_:)), clear: #selector(clearToolShortcut(_:)), reset: #selector(resetToolShortcut(_:)))
            recorder.text = ToolShortcutManager.displayString(for: action)
            toolRecorders[action] = recorder
            return SettingsRow(title: action.label, controls: [recorder])
        })
        return page
    }

    @objc private func recordShortcut(_ sender: NSButton) {
        guard let binding = HotkeyManager.Binding(id: sender.tag) else { return }

        // If already recording this slot, stop
        if recordingBinding == binding {
            stopShortcutRecording()
            return
        }
        // Stop any previous recording.
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()

        recordingBinding = binding
        HotkeyManager.shared.beginShortcutRecording()
        hotkeyRecorders[binding]?.isRecording = true
        hotkeyRecorders[binding]?.text = L("Waiting...")

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, event.window === self.window else { return event }
            let modifiers = event.modifierFlags
            var carbonMods: UInt32 = 0
            if modifiers.contains(.command) { carbonMods |= UInt32(cmdKey) }
            if modifiers.contains(.shift)   { carbonMods |= UInt32(shiftKey) }
            if modifiers.contains(.option)  { carbonMods |= UInt32(optionKey) }
            if modifiers.contains(.control) { carbonMods |= UInt32(controlKey) }
            let keyCode = UInt32(event.keyCode)
            if keyCode == UInt32(kVK_Escape), carbonMods == 0 {
                self.stopShortcutRecording()
                return nil
            }
            if carbonMods == 0 && !HotkeyManager.isFunctionKey(keyCode) { return nil }
            if let error = HotkeyManager.shared.validateShortcut(for: binding, keyCode: keyCode, modifiers: carbonMods) {
                self.stopShortcutRecording()
                self.showShortcutError(error)
                return nil
            }
            HotkeyManager.saveHotkey(for: binding.slot, kind: binding.kind, keyCode: keyCode, modifiers: carbonMods)
            self.stopShortcutRecording()
            self.onHotkeyChanged?()
            self.refreshHotkeyFields()
            return nil
        }
    }

    @objc private func clearShortcut(_ sender: NSButton) {
        guard let binding = HotkeyManager.Binding(id: sender.tag) else { return }
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
        HotkeyManager.disableHotkey(for: binding.slot, kind: binding.kind)
        onHotkeyChanged?()
        refreshHotkeyFields()
    }

    @objc private func resetShortcut(_ sender: NSButton) {
        guard let binding = HotkeyManager.Binding(id: sender.tag) else { return }
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
        let (keyCode, modifiers) = FactorySettings.hotkey(for: binding)
        if modifiers != 0 || HotkeyManager.isFunctionKey(keyCode) {
            HotkeyManager.shared.beginShortcutRecording()
            let error = HotkeyManager.shared.validateShortcut(for: binding, keyCode: keyCode, modifiers: modifiers)
            HotkeyManager.shared.endShortcutRecording()
            if let error = error {
                showShortcutError(error)
                return
            }
        }
        HotkeyManager.saveHotkey(for: binding.slot, kind: binding.kind, keyCode: keyCode, modifiers: modifiers)
        // Zero values alone fall back to legacy primary shortcuts. A factory-unassigned
        // action must stay explicitly disabled instead of reviving that old binding.
        if keyCode == 0 && modifiers == 0 {
            HotkeyManager.disableHotkey(for: binding.slot, kind: binding.kind)
        }
        onHotkeyChanged?()
        refreshHotkeyFields()
    }

    private func showShortcutError(_ message: String) {
        guard let window = window else { return }
        let alert = NSAlert()
        alert.messageText = L("Shortcut unavailable")
        alert.informativeText = message
        alert.addButton(withTitle: L("OK"))
        alert.beginSheetModal(for: window)
    }

    private func stopShortcutRecording() {
        guard let binding = recordingBinding else { return }
        hotkeyRecorders[binding]?.isRecording = false
        recordingBinding = nil
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        HotkeyManager.shared.endShortcutRecording()
        refreshHotkeyFields()
    }

    private func refreshHotkeyFields() {
        for binding in HotkeyManager.Binding.all where binding != recordingBinding {
            guard let recorder = hotkeyRecorders[binding] else { continue }
            recorder.text = HotkeyManager.displayString(for: binding.slot, kind: binding.kind)
            let failed = HotkeyManager.shared.registrationErrors[binding] != nil
            recorder.isUnavailable = failed
            recorder.toolTip = failed ? L("This shortcut is unavailable. It may be used by macOS or another application.") : nil
        }
    }

    // MARK: - Editor Command Shortcuts

    @objc private func recordCommandShortcut(_ sender: NSButton) {
        let actions = EditorCommandShortcutManager.Action.allCases
        guard sender.tag >= 0, sender.tag < actions.count else { return }
        let action = actions[sender.tag]
        if recordingCommandAction == action {
            stopCommandShortcutRecording()
            return
        }

        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
        recordingCommandAction = action
        HotkeyManager.shared.beginShortcutRecording()
        commandRecorders[action]?.isRecording = true
        commandRecorders[action]?.text = L("Press keys...")

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.keyCode == 53 {
                self.stopCommandShortcutRecording()
                return nil
            }
            let modifiers = KeyboardShortcutMatcher.modifiers(in: event)
            // Editor commands are menu key equivalents, so require Command;
            // Shift/Option/Control may be added to distinguish the chord.
            guard modifiers.contains(.command),
                  let character = KeyboardShortcutMatcher.semanticCharacter(for: event) else {
                return nil
            }
            let shortcut = EditorCommandShortcutManager.Shortcut(
                character: character,
                modifiers: modifiers)
            EditorCommandShortcutManager.setShortcut(shortcut, for: action)
            self.stopCommandShortcutRecording()
            self.refreshShortcutDisplaysForKeyboardLayout()
            self.onEditorCommandShortcutChanged?()
            return nil
        }
    }

    @objc private func clearCommandShortcut(_ sender: NSButton) {
        let actions = EditorCommandShortcutManager.Action.allCases
        guard sender.tag >= 0, sender.tag < actions.count else { return }
        let action = actions[sender.tag]
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
        EditorCommandShortcutManager.disable(action)
        refreshShortcutDisplaysForKeyboardLayout()
        onEditorCommandShortcutChanged?()
    }

    @objc private func resetCommandShortcut(_ sender: NSButton) {
        let actions = EditorCommandShortcutManager.Action.allCases
        guard sender.tag >= 0, sender.tag < actions.count else { return }
        let action = actions[sender.tag]
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
        EditorCommandShortcutManager.reset(action)
        refreshShortcutDisplaysForKeyboardLayout()
        onEditorCommandShortcutChanged?()
    }

    private func stopCommandShortcutRecording() {
        guard recordingCommandAction != nil else { return }
        if let action = recordingCommandAction {
            commandRecorders[action]?.isRecording = false
            commandRecorders[action]?.text = EditorCommandShortcutManager.displayString(for: action)
        }
        recordingCommandAction = nil
        if let monitor = localMonitor { NSEvent.removeMonitor(monitor); localMonitor = nil }
        HotkeyManager.shared.endShortcutRecording()
    }

    // MARK: - Overlay Tool Shortcuts

    @objc private func recordToolShortcut(_ sender: NSButton) {
        let allActions = ToolShortcutManager.Action.allCases
        guard sender.tag >= 0, sender.tag < allActions.count else { return }
        let action = allActions[sender.tag]

        // If already recording this action, stop
        if recordingToolAction == action {
            stopToolShortcutRecording()
            return
        }
        // Stop any other recording.
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()

        recordingToolAction = action
        HotkeyManager.shared.beginShortcutRecording()
        toolRecorders[action]?.isRecording = true
        toolRecorders[action]?.text = L("Press...")

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, event.window === self.window else { return event }
            // Only accept single keys without modifiers (or allow Escape to cancel)
            if event.keyCode == 53 { // Escape — cancel
                self.stopToolShortcutRecording()
                return nil
            }
            guard !event.modifierFlags.contains(.command),
                  !event.modifierFlags.contains(.option),
                  !event.modifierFlags.contains(.control),
                  let char = KeyboardShortcutMatcher.semanticCharacter(for: event) else { return nil }

            ToolShortcutManager.setKey(char, for: action)
            self.toolRecorders[action]?.text = ToolShortcutManager.displayString(for: action)
            self.stopToolShortcutRecording()
            return nil
        }
    }

    @objc private func clearToolShortcut(_ sender: NSButton) {
        let allActions = ToolShortcutManager.Action.allCases
        guard sender.tag >= 0, sender.tag < allActions.count else { return }
        let action = allActions[sender.tag]
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
        ToolShortcutManager.setKey("", for: action)
        toolRecorders[action]?.text = L("None")
    }

    @objc private func resetToolShortcut(_ sender: NSButton) {
        let allActions = ToolShortcutManager.Action.allCases
        guard sender.tag >= 0, sender.tag < allActions.count else { return }
        let action = allActions[sender.tag]
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
        ToolShortcutManager.setKey(action.defaultKey, for: action)
        toolRecorders[action]?.text = ToolShortcutManager.displayString(for: action)
    }

    @objc private func showToolShortcutsInTooltipsChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "showToolShortcutsInTooltips")
    }

    private func stopToolShortcutRecording() {
        guard recordingToolAction != nil else { return }
        if let action = recordingToolAction {
            toolRecorders[action]?.text = ToolShortcutManager.displayString(for: action)
            toolRecorders[action]?.isRecording = false
        }
        recordingToolAction = nil
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        HotkeyManager.shared.endShortcutRecording()
    }

    // MARK: - Tools

    private func makeToolsPage() -> NSView {
        let page = SettingsPageView(title: L("Tools"))
        let hiddenActionsNote = L("Hidden actions are removed from the toolbar and its More menu.")
        page.addSection(L("Annotation Tools"), note: L("Hidden tools are removed from the toolbar and its More menu."))
            .addGrid(ToolbarLayout.allTools.map {
                makeVisibilityRow($0.tooltip, symbol: $0.symbol, tag: $0.tool.rawValue, key: "enabledTools")
            })
        for (title, actions) in [(L("Image Actions"), ToolbarCustomAction.imageSettingsActions),
                                 (L("Output Actions"), ToolbarCustomAction.outputSettingsActions)] {
            page.addSection(title, note: hiddenActionsNote).addGrid(actions.map {
                makeVisibilityRow($0.settingsLabel, symbol: $0.makeToolbarButton()?.sfSymbol, tag: $0.rawValue, key: "enabledActions")
            })
        }
        return page
    }

    /// A tool or action with its toolbar icon and a switch that hides it.
    private func makeVisibilityRow(_ title: String, symbol: String?, tag: Int, key: String) -> SettingsRow {
        let toggle = makeSwitch(#selector(toggleItemChanged(_:)))
        let enabled = UserDefaults.standard.array(forKey: key) as? [Int]
        toggle.state = enabled?.contains(tag) ?? true ? .on : .off
        toggle.tag = tag
        toggle.identifier = NSUserInterfaceItemIdentifier(key)
        let icon = symbol.flatMap { name in
            ToolbarButtonView.customIcon(named: name, pointSize: 14, color: .black)
                ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        }
        icon?.isTemplate = true
        return SettingsRow(title: title, icon: icon, controls: [toggle])
    }

    // MARK: - Recording

    private func makeRecordingPage() -> NSView {
        let page = SettingsPageView(title: L("Recording"))

        let output = page.addSection()
        recordingFPSPopup = makePopup([L("15 fps"), L("24 fps"), L("30 fps"), L("60 fps"), L("120 fps")], #selector(recordingFPSChanged(_:)))
        output.addRow(L("Frame rate:"), controls: [recordingFPSPopup])
        recordingOnStopPopup = makePopup([L("Open editor"), L("Show in Finder"), L("Copy to clipboard")], #selector(recordingOnStopChanged(_:)))
        output.addRow(L("When done:"), controls: [recordingOnStopPopup])
        let hideHUDSwitch = makeSwitch(#selector(hideRecordingHUDChanged(_:)))
        hideHUDSwitch.state = UserDefaults.standard.bool(forKey: "hideRecordingHUD") ? .on : .off
        output.addRow(L("Hide recording controls"), note: L("Stop recording from the menu bar icon instead."), controls: [hideHUDSwitch])

        let files = page.addSection(L("Output"))
        recSavePathField = makePathLabel()
        files.add(SettingsRow(title: L("Save folder:"), noteView: recSavePathField,
                              controls: [makeButton(L("Browse…"), #selector(browseRecSavePath(_:))),
                                         makeButton(L("Clear"), #selector(clearRecSavePath(_:)))]))
        recordingFilenameTemplateField = makeTemplateField(FilenameFormatter.recordingUserDefaultsKey, FilenameFormatter.defaultRecordingTemplate, #selector(recordingFilenameTemplateCommitted(_:)))
        recordingFilenameTemplatePreview = makePathLabel()
        files.add(SettingsRow(title: L("Filename:"),
                              controls: [makeInfoButton(L("Show available filename tokens"), #selector(showFilenameTemplateInfo(_:))),
                                         makeButton(L("Reset"), #selector(recordingFilenameTemplateReset(_:)))],
                              below: [recordingFilenameTemplateField, recordingFilenameTemplatePreview]))
        updateRecordingFilenamePreview()

        let webcam = page.addSection(L("Webcam"))
        webcamPositionPopup = makePopup([L("Bottom Right"), L("Bottom Left"), L("Top Right"), L("Top Left")], #selector(webcamPositionChanged(_:)))
        webcam.addRow(L("Position:"), controls: [webcamPositionPopup])
        webcamSizeSlider = makeSlider(Double(WebcamSize.minPoints), Double(WebcamSize.maxPoints), width: 180, #selector(webcamSizeChanged(_:)))
        webcamSizeSlider.doubleValue = Double(WebcamSize.savedPoints)
        webcamSizeLabel = makeValueLabel("", width: 52)
        updateWebcamSizeLabel()
        webcam.addRow(L("Size:"), controls: [webcamSizeSlider, webcamSizeLabel])
        webcamShapePopup = makePopup([L("Circle"), L("Rounded Rectangle")], #selector(webcamShapeChanged(_:)))
        webcam.addRow(L("Shape:"), controls: [webcamShapePopup])
        return page
    }

    // MARK: - Scroll Capture

    private func makeScrollCapturePage() -> NSView {
        let page = SettingsPageView(title: L("Scroll Capture"))
        let scrolling = page.addSection()
        scrollAutoScrollSwitch = makeSwitch(#selector(scrollAutoScrollChanged(_:)))
        scrolling.addRow(L("Auto-scroll (sends synthetic scroll events)"), controls: [scrollAutoScrollSwitch])
        scrollSpeedPopup = makePopup([L("Slow"), L("Medium"), L("Fast"), L("Very fast")], #selector(scrollSpeedChanged(_:)))
        scrolling.addRow(L("Scroll speed:"), controls: [scrollSpeedPopup])

        let stitching = page.addSection()
        scrollMaxHeightField = makeValueLabel("", width: 60)
        scrollMaxHeightStepper = makeStepper(0...100_000, step: 5000, #selector(scrollMaxHeightChanged(_:)))
        stitching.addRow(L("Max height:"), note: L("px (0 = unlimited)"), controls: [scrollMaxHeightField, scrollMaxHeightStepper])
        scrollFrozenDetectionSwitch = makeSwitch(#selector(scrollFrozenDetectionChanged(_:)))
        stitching.addRow(L("Detect fixed/sticky headers"), controls: [scrollFrozenDetectionSwitch])
        return page
    }

    #if !OFFLINE
    // MARK: - Uploads

    private func makeUploadsPage() -> NSView {
        let page = SettingsPageView(title: L("Uploads"))

        providerPopup = makePopup([L("imgbb (images only)"), L("Google Drive (images + videos)"), L("S3-Compatible (images + videos)")],
                                  #selector(uploadProviderChanged(_:)))
        switch UserDefaults.standard.string(forKey: "uploadProvider") ?? "imgbb" {
        case "gdrive": providerPopup.selectItem(at: 1)
        case "s3": providerPopup.selectItem(at: 2)
        default: providerPopup.selectItem(at: 0)
        }
        page.addSection().addRow(L("Provider:"), controls: [providerPopup])

        let drive = page.addSection(L("Google Drive"), footer: L("Files are uploaded to this folder in your Google Drive. Leave empty to use \"macshot\". macshot can only use folders it created itself, so a folder you made in Drive with the same name won't be reused — a new one is created instead. Everything stays private — nothing is shared publicly."))
        gdriveStatusLabel = makePathLabel()
        updateGDriveStatus()
        gdriveSignInBtn = makeButton(L("Sign In with Google"), #selector(gdriveSignInTapped(_:)))
        updateGDriveButton()
        drive.add(SettingsRow(title: L("Account:"), noteView: gdriveStatusLabel, controls: [gdriveSignInBtn]))
        gdriveFolderField = makeValueField("gdriveFolderName", placeholder: "macshot", #selector(gdriveFolderChanged(_:)))
        drive.addRow(L("Folder:"), controls: [gdriveFolderField])

        let s3 = page.addSection(L("S3-Compatible Storage"), footer: L("Works with AWS S3, Cloudflare R2, MinIO, DigitalOcean Spaces, Backblaze B2, and other S3-compatible services. Supports images and videos."))
        let changed = #selector(s3FieldChanged(_:))
        s3EndpointField = makeValueField("s3Endpoint", placeholder: "https://abc123.r2.cloudflarestorage.com", changed)
        s3.addRow(L("Endpoint:"), controls: [s3EndpointField])
        s3RegionField = makeValueField("s3Region", placeholder: "auto", fallback: "auto", changed)
        s3.addRow(L("Region:"), controls: [s3RegionField])
        s3BucketField = makeValueField("s3Bucket", placeholder: "my-bucket", changed)
        s3.addRow(L("Bucket:"), controls: [s3BucketField])
        s3AccessKeyField = makeValueField("s3AccessKeyID", placeholder: "AKIAIOSFODNN7EXAMPLE", changed)
        s3.addRow(L("Access Key:"), controls: [s3AccessKeyField])
        s3SecretKeyField = NSSecureTextField()
        configureValueField(s3SecretKeyField, "s3SecretAccessKey", placeholder: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", changed)
        s3.addRow(L("Secret Key:"), controls: [s3SecretKeyField])
        s3PathPrefixField = makeValueField("s3PathPrefix", placeholder: "screenshots/", changed)
        s3.addRow(L("Path Prefix:"), controls: [s3PathPrefixField])
        s3PublicURLField = makeValueField("s3PublicURLBase", placeholder: "https://cdn.example.com", changed)
        s3.addRow(L("Public URL:"), note: L("Base URL for public access. If empty, the S3 endpoint URL is used (may not be publicly accessible)."), controls: [s3PublicURLField])
        s3PublicReadSwitch = makeSwitch(#selector(s3PublicReadChanged(_:)))
        s3PublicReadSwitch.state = UserDefaults.standard.bool(forKey: "s3PublicRead") ? .on : .off
        s3.addRow(L("Make uploads publicly readable"), note: L("Sends the public-read ACL so uploaded files are viewable by anyone with the link. Needed for AWS S3, DigitalOcean Spaces, MinIO and Backblaze B2, which store objects privately by default. Leave off for Cloudflare R2, which has no ACLs and rejects the header."), controls: [s3PublicReadSwitch])
        s3TestBtn = makeButton(L("Test Connection"), #selector(s3TestTapped(_:)))
        s3StatusLabel = makePathLabel()
        s3StatusLabel.lineBreakMode = .byTruncatingTail
        s3.add(makeButtonRow([s3TestBtn, s3StatusLabel]))

        let imgbb = page.addSection("imgbb", footer: L("A shared key is included — get your own free key at imgbb.com/api if you hit rate limits. Images only (no video support)."))
        imgbbKeyField = makeValueField("imgbbAPIKey", placeholder: L("Leave empty to use default"), #selector(imgbbKeyChanged(_:)))
        imgbb.addRow(L("API key:"), controls: [imgbbKeyField])

        uploadProviderSections = ["gdrive": [drive], "s3": [s3], "imgbb": [imgbb]].mapValues { $0.compactMap(\.section) }
        showSettingsOfSelectedUploadProvider()

        uploadHistoryCard = page.addSection(L("Upload History"))
        reloadUploadHistory()
        return page
    }

    private func showSettingsOfSelectedUploadProvider() {
        let selected = ["imgbb", "gdrive", "s3"][max(0, providerPopup.indexOfSelectedItem)]
        for (provider, sections) in uploadProviderSections { sections.forEach { $0.isHidden = provider != selected } }
    }
    #endif

    // MARK: - About

    private func makeAboutPage() -> NSView {
        let page = SettingsPageView(title: L("About"))

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 88).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 88).isActive = true
        let name = NSTextField(labelWithString: BuildVariant.displayName)
        name.font = NSFont.systemFont(ofSize: 22, weight: .bold)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let versionLabel = NSTextField(labelWithString: String(format: L("Version %@ (%@)"), version, build))
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.isSelectable = true
        let description = NSTextField(wrappingLabelWithString: L("A free, open-source screenshot & screen recording tool for macOS.\nFully native — built with Swift and AppKit."))
        description.alignment = .center
        description.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let update = makeButton(L("Check for Updates..."), #selector(checkForUpdates))
        var intro: [NSView] = [icon, name, versionLabel, update, description]
        #if OFFLINE
        let offline = SettingsPageView.noteLabel(L("Offline build: upload and cloud storage integrations are removed. Update checks may still connect to MacShot's update server. Screenshots and recordings stay local unless you share or save them yourself."))
        offline.alignment = .center
        intro.append(offline)
        #endif
        let header = NSStackView(views: intro)
        header.orientation = .vertical
        header.alignment = .centerX
        header.spacing = 6
        for view in [versionLabel, update] { header.setCustomSpacing(12, after: view) }
        page.add(header)

        let links = page.addSection()
        links.addRow("\(L("Maintained by")) iTvX", note: L("Based on macshot by sw33tLie and contributors."),
                     controls: [makeButton("GitHub", #selector(openGitHub))])
        links.addRow(L("Copy Screen Info"), note: L("Copies display and capture diagnostics to clipboard"),
                     controls: [makeScreenInfoButton()])

        let license = SettingsPageView.noteLabel(L("Licensed under the GPLv3"))
        license.alignment = .center
        page.add(license)
        return page
    }

    private func makeScreenInfoButton() -> NSButton {
        let button = makeButton(L("Copy"), #selector(copyScreenInfo))
        button.tag = 9999  // looked up by the action to confirm the copy
        return button
    }

    @objc private func checkForUpdates() {
        onCheckForUpdates?()
    }

    @objc private func copyScreenInfo() {
        if #available(macOS 14.0, *) {
            Task { @MainActor in
                var lines: [String] = []
                let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
                let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
                lines.append("macshot \(version) (\(build))")
                lines.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
                lines.append("")
                lines.append("=== NSScreen Info ===")
                for (i, screen) in NSScreen.screens.enumerated() {
                    let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 ?? 0
                    let cs = screen.colorSpace?.cgColorSpace
                    // CGDisplayCopyColorSpace reads the display ICC profile directly,
                    // bypassing NSScreen — helps diagnose DisplayLink/driver issues.
                    let cgCS = CGDisplayCopyColorSpace(id)
                    lines.append("Screen \(i): \(screen.localizedName) (ID: \(id))")
                    lines.append("  frame: \(screen.frame)")
                    lines.append("  backingScale: \(screen.backingScaleFactor)")
                    lines.append("  NSScreen.colorSpace: \(cs?.name as String? ?? "nil")")
                    lines.append("  CGDisplayCopyColorSpace: \(cgCS.name as String? ?? "nil")")
                    lines.append("  cs model: \(cs?.model.rawValue ?? -1)")
                    lines.append("")
                }
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    lines.append("=== ScreenCaptureKit Capture Info ===")
                    for display in content.displays {
                        let filter = CaptureExclusionStore.contentFilter(
                            display: display,
                            content: content)
                        let config = SCStreamConfiguration()
                        config.width = display.width
                        config.height = display.height
                        config.captureResolution = .best
                        config.colorSpaceName = CGColorSpace.sRGB as CFString
                        if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                            lines.append("Display \(display.displayID) (\(display.width)x\(display.height)):")
                            lines.append("  CGImage size: \(img.width)x\(img.height)")
                            lines.append("  bitsPerComponent: \(img.bitsPerComponent)")
                            lines.append("  bitsPerPixel: \(img.bitsPerPixel)")
                            lines.append("  bytesPerRow: \(img.bytesPerRow)")
                            lines.append("  bitmapInfo: \(img.bitmapInfo.rawValue)")
                            lines.append("  alphaInfo: \(img.alphaInfo.rawValue)")
                            lines.append("  colorSpace: \(img.colorSpace?.name as String? ?? "nil")")
                            lines.append("  cs model: \(img.colorSpace?.model.rawValue ?? -1)")
                            lines.append("")
                        }
                    }
                } catch {
                    lines.append("Capture error: \(error.localizedDescription)")
                }
                let result = lines.joined(separator: "\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result, forType: .string)
                // Flash the button title to confirm
                if let btn = self.window?.contentView?.viewWithTag(9999) as? NSButton {
                    btn.title = L("Copied!")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { btn.title = L("Copy Screen Info") }
                }
            }
        }
    }

    #if !OFFLINE
    private func updateGDriveStatus() {
        if GoogleDriveUploader.shared.isSignedIn {
            gdriveStatusLabel?.stringValue = GoogleDriveUploader.shared.userEmail ?? L("Signed in")
            gdriveStatusLabel?.textColor = .labelColor
        } else {
            gdriveStatusLabel?.stringValue = L("Not signed in")
            gdriveStatusLabel?.textColor = .secondaryLabelColor
        }
    }

    private func updateGDriveButton() {
        if GoogleDriveUploader.shared.isSignedIn {
            gdriveSignInBtn?.title = L("Sign Out")
        } else {
            gdriveSignInBtn?.title = L("Sign In with Google")
        }
    }

    @objc private func uploadProviderChanged(_ sender: NSPopUpButton) {
        let provider: String
        switch sender.indexOfSelectedItem {
        case 1: provider = "gdrive"
        case 2: provider = "s3"
        default: provider = "imgbb"
        }
        UserDefaults.standard.set(provider, forKey: "uploadProvider")
        showSettingsOfSelectedUploadProvider()
    }

    @objc private func gdriveSignInTapped(_ sender: NSButton) {
        if GoogleDriveUploader.shared.isSignedIn {
            GoogleDriveUploader.shared.signOut()
            updateGDriveStatus()
            updateGDriveButton()
        } else {
            GoogleDriveUploader.shared.signIn(from: window) { [weak self] success in
                guard let self = self, success else {
                    self?.updateGDriveStatus()
                    self?.updateGDriveButton()
                    return
                }
                self.window?.makeKeyAndOrderFront(nil)
                self.updateGDriveButton()
                // Fetch email then update status label
                GoogleDriveUploader.shared.fetchUserEmail { [weak self] in
                    self?.updateGDriveStatus()
                }
            }
        }
    }

    @objc private func gdriveFolderChanged(_ sender: NSTextField) {
        UserDefaults.standard.set(gdriveFolderField.stringValue, forKey: "gdriveFolderName")
    }

    @objc private func s3FieldChanged(_ sender: NSTextField) {
        UserDefaults.standard.set(s3EndpointField.stringValue, forKey: "s3Endpoint")
        UserDefaults.standard.set(s3RegionField.stringValue, forKey: "s3Region")
        UserDefaults.standard.set(s3BucketField.stringValue, forKey: "s3Bucket")
        UserDefaults.standard.set(s3AccessKeyField.stringValue, forKey: "s3AccessKeyID")
        UserDefaults.standard.set(s3SecretKeyField.stringValue, forKey: "s3SecretAccessKey")
        UserDefaults.standard.set(s3PublicURLField.stringValue, forKey: "s3PublicURLBase")
        UserDefaults.standard.set(s3PathPrefixField.stringValue, forKey: "s3PathPrefix")
    }

    @objc private func s3PublicReadChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "s3PublicRead")
    }

    @objc private func s3TestTapped(_ sender: NSButton) {
        // Save current field values first
        s3FieldChanged(s3EndpointField)

        guard S3Uploader.shared.isConfigured else {
            s3StatusLabel.stringValue = L("Fill in endpoint, bucket, and credentials first")
            s3StatusLabel.textColor = .systemOrange
            return
        }

        s3TestBtn.isEnabled = false
        s3StatusLabel.stringValue = L("Testing...")
        s3StatusLabel.textColor = .secondaryLabelColor

        // Upload a tiny test file
        let testData = Data("macshot connection test".utf8)
        let testKey = ".macshot_test_\(UUID().uuidString.prefix(8)).txt"
        S3Uploader.shared.upload(data: testData, filename: testKey, contentType: "text/plain") { [weak self] result in
            guard let self = self else { return }
            self.s3TestBtn.isEnabled = true
            switch result {
            case .success:
                self.s3StatusLabel.stringValue = L("Connection successful!")
                self.s3StatusLabel.textColor = .systemGreen
            case .failure(let error):
                self.s3StatusLabel.stringValue = error.localizedDescription
                self.s3StatusLabel.textColor = .systemRed
            }
        }
    }

    private func reloadUploadHistory() {
        guard let card = uploadHistoryCard else { return }
        card.removeAllRows()
        let uploads = ((UserDefaults.standard.array(forKey: "imgbbUploads") as? [[String: String]]) ?? []).reversed()
        if uploads.isEmpty {
            card.addRow(L("No uploads yet."), controls: []).titleLabel.textColor = .tertiaryLabelColor
        }
        for upload in uploads {
            card.add(makeUploadURLRow(tag: "URL", value: upload["link"] ?? ""))
            card.add(makeUploadURLRow(tag: "DEL", value: upload["deleteURL"] ?? ""))
        }
    }

    private func makeUploadURLRow(tag: String, value: String) -> NSView {
        let tagLabel = NSTextField(labelWithString: tag)
        tagLabel.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        tagLabel.textColor = .secondaryLabelColor
        tagLabel.widthAnchor.constraint(equalToConstant: 30).isActive = true
        let url = makePathLabel()
        url.stringValue = value
        url.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        url.textColor = tag == "URL" ? .labelColor : .secondaryLabelColor
        url.isSelectable = true
        url.setContentHuggingPriority(.init(1), for: .horizontal)
        let copy = makeButton(L("Copy"), #selector(copyUploadURL(_:)))
        copy.identifier = NSUserInterfaceItemIdentifier("link::\(value)")
        return makeButtonRow([tagLabel, url, copy])
    }
    #endif

    // MARK: - Controls

    private func makeSwitch(_ action: Selector) -> NSSwitch {
        let toggle = NSSwitch()
        toggle.controlSize = .small
        toggle.target = self
        toggle.action = action
        return toggle
    }

    private func makePopup(_ titles: [String], _ action: Selector) -> NSPopUpButton {
        let popup = NSPopUpButton()
        popup.addItems(withTitles: titles)
        popup.target = self
        popup.action = action
        popup.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
        return popup
    }

    private func makeButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func makeIconButton(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(), target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    private func makeInfoButton(_ title: String, _ action: Selector) -> NSButton {
        makeIconButton("info.circle", title, action)
    }

    private func makeSlider(_ minimum: Double, _ maximum: Double, width: CGFloat, _ action: Selector) -> NSSlider {
        let slider = NSSlider(value: minimum, minValue: minimum, maxValue: maximum, target: self, action: action)
        slider.widthAnchor.constraint(equalToConstant: width).isActive = true
        return slider
    }

    private func makeStepper(_ range: ClosedRange<Double>, step: Double, _ action: Selector) -> NSStepper {
        let stepper = NSStepper()
        stepper.minValue = range.lowerBound
        stepper.maxValue = range.upperBound
        stepper.increment = step
        stepper.valueWraps = false
        stepper.target = self
        stepper.action = action
        return stepper
    }

    private func makeValueLabel(_ text: String, width: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        return label
    }

    /// Paths and previews: one line, cut in the middle.
    private func makePathLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = Theme.Font.note
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func makeColorWell(_ color: NSColor, _ action: Selector) -> NSColorWell {
        let well = NSColorWell()
        if #available(macOS 13.0, *) { well.colorWellStyle = .minimal }
        well.color = color
        well.target = self
        well.action = action
        well.widthAnchor.constraint(equalToConstant: 44).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return well
    }

    private func makeTemplateField(_ key: String, _ defaultTemplate: String, _ action: Selector) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = defaultTemplate
        field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        field.stringValue = UserDefaults.standard.string(forKey: key) ?? defaultTemplate
        field.target = self
        field.action = action
        field.delegate = self
        return field
    }

    private func makeValueField(_ key: String, placeholder: String, fallback: String = "", _ action: Selector) -> NSTextField {
        let field = NSTextField()
        configureValueField(field, key, placeholder: placeholder, fallback: fallback, action)
        return field
    }

    private func configureValueField(_ field: NSTextField, _ key: String, placeholder: String, fallback: String = "", _ action: Selector) {
        field.placeholderString = placeholder
        field.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        field.stringValue = UserDefaults.standard.string(forKey: key) ?? fallback
        field.cell?.isScrollable = true
        field.target = self
        field.action = action
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
    }

    /// Controls lined up from the left, wrapping nothing.
    private func makeButtonRow(_ views: [NSView], inset: CGFloat = SettingsRow.inset) -> NSView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: inset > 0 ? 9 : 0, left: inset, bottom: inset > 0 ? 9 : 0, right: inset)
        if inset == 0 { row.translatesAutoresizingMaskIntoConstraints = false }
        row.addView(NSView(), in: .trailing)
        return row
    }

    // MARK: - Load settings

    func refreshShortcutDisplaysForKeyboardLayout() {
        refreshHotkeyFields()
        for action in EditorCommandShortcutManager.Action.allCases where action != recordingCommandAction {
            commandRecorders[action]?.text = EditorCommandShortcutManager.displayString(for: action)
        }
    }

    private func loadSettings() {
        refreshShortcutDisplaysForKeyboardLayout()

        savePathField.stringValue = SaveDirectoryAccess.displayPath
        selectSaveAction(SaveActionPreference.current)
        copyPathAfterSaveSwitch.state = ImageSaveService.copyPathAfterSave ? .on : .off

        // Migrate legacy bool to new int setting
        if UserDefaults.standard.object(forKey: "ocrAction") == nil {
            let legacyAutoCopy = UserDefaults.standard.object(forKey: "autoCopyOCRText") as? Bool ?? true
            UserDefaults.standard.set(legacyAutoCopy ? 0 : 1, forKey: "ocrAction")
        }
        ocrActionPopup.selectItem(at: UserDefaults.standard.integer(forKey: "ocrAction"))
        captureMenuOrder = CaptureMenuItemID.orderedItems()
        rebuildCaptureMenuOrderRows()

        let copySound = UserDefaults.standard.object(forKey: "playCopySound") as? Bool ?? true
        copySoundSwitch.state = copySound ? .on : .off

        // rememberSelectionCheckbox removed

        let rememberTool = UserDefaults.standard.object(forKey: "rememberLastTool") as? Bool ?? true
        rememberToolSwitch.state = rememberTool ? .on : .off

        let thumbnail = UserDefaults.standard.object(forKey: "showFloatingThumbnail") as? Bool ?? true
        thumbnailSwitch.state = thumbnail ? .on : .off
        thumbnailLetterboxSwitch.state = UserDefaults.standard.bool(forKey: "thumbnailLetterbox") ? .on : .off

        let autoDismiss = UserDefaults.standard.object(forKey: "thumbnailAutoDismiss") as? Int ?? 5
        thumbnailAutoDismissField.integerValue = autoDismiss
        thumbnailAutoDismissStepper.integerValue = autoDismiss

        let stacking = UserDefaults.standard.object(forKey: "thumbnailStacking") as? Bool ?? true
        thumbnailStackingPopup.selectItem(at: stacking ? 0 : 1)

        let thumbnailCorner = UserDefaults.standard.string(forKey: "thumbnailCorner") ?? "bottomRight"
        switch thumbnailCorner {
        case "bottomLeft": thumbnailCornerPopup.selectItem(at: 1)
        case "topRight": thumbnailCornerPopup.selectItem(at: 2)
        case "topLeft": thumbnailCornerPopup.selectItem(at: 3)
        default: thumbnailCornerPopup.selectItem(at: 0)
        }

        let launchAtLogin = UserDefaults.standard.bool(forKey: "launchAtLogin")
        launchAtLoginSwitch.state = launchAtLogin ? .on : .off

        hideMenuBarIconSwitch.state = UserDefaults.standard.bool(forKey: "hideMenuBarIcon") ? .on : .off

        let iconMode = UserDefaults.standard.string(forKey: AppDelegate.statusBarIconModeKey) ?? "default"
        menuBarIconModePopup.selectItem(at: iconMode == "symbol" ? 1 : 0)
        menuBarIconSymbolField.stringValue = UserDefaults.standard.string(forKey: AppDelegate.statusBarIconSymbolNameKey) ?? ""
        updateMenuBarIconControlsEnabled()

        let snapGuides = UserDefaults.standard.object(forKey: "snapGuidesEnabled") as? Bool ?? true
        snapGuidesSwitch.state = snapGuides ? .on : .off
        let boundarySnap = UserDefaults.standard.object(forKey: "boundarySnapEnabled") as? Bool ?? true
        boundarySnapSwitch.state = boundarySnap ? .on : .off
        let browserElementSnap = UserDefaults.standard.object(
            forKey: OverlayView.browserElementSnapEnabledKey) as? Bool ?? true
        browserElementSnapSwitch.state = browserElementSnap ? .on : .off
        showToolShortcutsInTooltipsSwitch.state = UserDefaults.standard.bool(forKey: "showToolShortcutsInTooltips") ? .on : .off

        captureCursorSwitch.state = UserDefaults.standard.bool(forKey: "captureCursor") ? .on : .off
        doubleClickToCopySwitch.state = (UserDefaults.standard.object(forKey: "doubleClickToCopy") as? Bool ?? true) ? .on : .off
        hideCaptureInstructionsSwitch.state = UserDefaults.standard.bool(forKey: "hideCaptureInstructions") ? .on : .off
        disableSelectionShadowSwitch.state = UserDefaults.standard.bool(forKey: "disableSelectionOutsideShadow") ? .on : .off
        filenameTemplateField.stringValue = UserDefaults.standard.string(forKey: FilenameFormatter.userDefaultsKey) ?? FilenameFormatter.defaultTemplate
        updateFilenamePreview()
        recordingFilenameTemplateField.stringValue = UserDefaults.standard.string(forKey: FilenameFormatter.recordingUserDefaultsKey) ?? FilenameFormatter.defaultRecordingTemplate
        updateRecordingFilenamePreview()

        let autoUpdate = UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") as? Bool ?? true
        autoUpdateSwitch.state = autoUpdate ? .on : .off

        betaUpdateSwitch.state = UserDefaults.standard.bool(forKey: "betaUpdatesEnabled") ? .on : .off

        accentColorWell.color = ToolbarLayout.accentColor
        iconColorWell.color = ToolbarLayout.iconColor
        bgColorWell.color = ToolbarLayout.bgColor

        let historySize = UserDefaults.standard.object(forKey: "historySize") as? Int ?? 10
        historySizeField.integerValue = historySize
        historySizeStepper.integerValue = historySize
        historyUnlimitedSwitch.state = UserDefaults.standard.bool(forKey: "historyUnlimited") ? .on : .off
        updateHistoryControlsEnabled()

        // Migrate old bool setting to new int: 0=save, 1=copy, 2=both
        if let oldBool = UserDefaults.standard.object(forKey: "quickModeCopyToClipboard") as? Bool {
            let mode = oldBool ? 1 : 0
            // If old autoCopy was on + save mode, migrate to "both"
            let hadAutoCopy = UserDefaults.standard.object(forKey: "autoCopyToClipboard") as? Bool ?? true
            let migratedMode = (!oldBool && hadAutoCopy) ? 2 : mode
            UserDefaults.standard.set(migratedMode, forKey: QuickCaptureMode.userDefaultsKey)
            UserDefaults.standard.removeObject(forKey: "quickModeCopyToClipboard")
            UserDefaults.standard.removeObject(forKey: "autoCopyToClipboard")
        }
        let quickMode = QuickCaptureMode.current
        quickModePopup.select(
            quickModePopup.itemArray.first { $0.representedObject as? Int == quickMode.rawValue })
        quickCaptureOpenEditorSwitch.state = UserDefaults.standard.bool(forKey: "quickCaptureOpenEditor") ? .on : .off
        closeEditorAfterCopySwitch.state = UserDefaults.standard.bool(forKey: "closeEditorAfterCopy") ? .on : .off
        finderClipboardSwitch.state = UserDefaults.standard.bool(forKey: ImageEncoder.finderClipboardCompatibilityKey) ? .on : .off

        selectImageFormat(ImageEncoder.format)
        clipboardFormatSwitch.state = ImageEncoder.clipboardIncludesImageFormat ? .on : .off

        let quality = Int(ImageEncoder.quality * 100)
        qualitySlider.integerValue = quality
        qualityLabel.stringValue = String(format: L("%d%%"), quality)

        downscaleRetinaSwitch.state = ImageEncoder.downscaleRetina ? .on : .off
        updateQualityVisibility()

        #if !OFFLINE
        imgbbKeyField.stringValue = UserDefaults.standard.string(forKey: "imgbbAPIKey") ?? ""
        #endif

        // Recording
        let recFPS = UserDefaults.standard.integer(forKey: "recordingFPS")
        let mp4Options = [15, 24, 30, 60, 120]
        let fpsIdx = mp4Options.firstIndex(of: recFPS) ?? 2
        recordingFPSPopup.selectItem(at: fpsIdx)

        let onStop = UserDefaults.standard.string(forKey: "recordingOnStop") ?? "editor"
        switch onStop {
        case "finder": recordingOnStopPopup.selectItem(at: 1)
        case "clipboard": recordingOnStopPopup.selectItem(at: 2)
        default: recordingOnStopPopup.selectItem(at: 0)
        }

        recSavePathField.stringValue = SaveDirectoryAccess.recordingDisplayPath

        // Webcam
        let webcamPos = UserDefaults.standard.string(forKey: "webcamPosition") ?? "bottomRight"
        switch webcamPos {
        case "bottomRight": webcamPositionPopup.selectItem(at: 0)
        case "bottomLeft": webcamPositionPopup.selectItem(at: 1)
        case "topRight": webcamPositionPopup.selectItem(at: 2)
        case "topLeft": webcamPositionPopup.selectItem(at: 3)
        default: webcamPositionPopup.selectItem(at: 0)
        }

        webcamSizeSlider.doubleValue = Double(WebcamSize.savedPoints)
        updateWebcamSizeLabel()

        webcamShapePopup.selectItem(at: (UserDefaults.standard.string(forKey: "webcamShape") ?? "circle") == "roundedRect" ? 1 : 0)

        // Scroll Capture
        let autoScroll = UserDefaults.standard.object(forKey: "scrollAutoScrollEnabled") as? Bool ?? false
        scrollAutoScrollSwitch.state = autoScroll ? .on : .off
        let speed = UserDefaults.standard.object(forKey: "scrollAutoScrollSpeed") as? Int ?? 3
        scrollSpeedPopup.selectItem(at: max(0, min(3, speed - 1)))
        scrollSpeedPopup.isEnabled = autoScroll
        let maxH = UserDefaults.standard.object(forKey: "scrollMaxHeight") as? Int ?? 30000
        scrollMaxHeightField.integerValue = maxH
        scrollMaxHeightStepper.integerValue = maxH
        let frozenDetect = UserDefaults.standard.object(forKey: "scrollFrozenDetection") as? Bool ?? true
        scrollFrozenDetectionSwitch.state = frozenDetect ? .on : .off
    }

    private func updateQualityVisibility() {
        let raw = imageFormatPopup.selectedItem?.representedObject as? String
        let hasQuality = raw.flatMap(ImageEncoder.Format.init(rawValue:))?.hasQuality ?? false
        qualitySlider.isEnabled = hasQuality
        qualityLabel.textColor = hasQuality ? .labelColor : .tertiaryLabelColor
        qualityRow.titleLabel.textColor = hasQuality ? .labelColor : .tertiaryLabelColor
        // PNG is already on the clipboard, so the option only matters for other formats.
        clipboardFormatSwitch.isEnabled = raw.flatMap(ImageEncoder.Format.init(rawValue:)).map { $0 != .png } ?? false
    }

    private func selectImageFormat(_ format: ImageEncoder.Format) {
        for item in imageFormatPopup.itemArray {
            if item.representedObject as? String == format.rawValue {
                imageFormatPopup.select(item)
                return
            }
        }
        imageFormatPopup.selectItem(at: 0)
    }

    private func selectSaveAction(_ action: SaveActionPreference) {
        for item in saveActionPopup.itemArray {
            if item.representedObject as? Int == action.rawValue {
                saveActionPopup.select(item)
                return
            }
        }
        saveActionPopup.selectItem(at: 0)
    }

    // MARK: - Actions

    @objc private func browseSavePath(_ sender: NSButton) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = SaveDirectoryAccess.directoryHint()
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            SaveDirectoryAccess.save(url: url)
            self?.savePathField.stringValue = url.path
        }
    }

    @objc private func ocrActionChanged(_ sender: NSPopUpButton) {
        UserDefaults.standard.set(sender.indexOfSelectedItem, forKey: "ocrAction")
    }
    @objc private func saveActionChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? Int,
              let action = SaveActionPreference(rawValue: raw) else { return }
        SaveActionPreference.current = action
    }
    @objc private func copyPathAfterSaveChanged(_ sender: NSSwitch) {
        ImageSaveService.copyPathAfterSave = sender.state == .on
    }
    @objc private func copySoundChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "playCopySound")
    }
    @objc private func rememberToolChanged(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        UserDefaults.standard.set(enabled, forKey: "rememberLastTool")
        if !enabled {
            OverlayView.resetRememberedTool()
        }
    }
    @objc private func thumbnailChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "showFloatingThumbnail")
    }
    @objc private func thumbnailAutoDismissChanged(_ sender: NSStepper) {
        thumbnailAutoDismissField.integerValue = sender.integerValue
        UserDefaults.standard.set(sender.integerValue, forKey: "thumbnailAutoDismiss")
    }
    @objc private func thumbnailScaleChanged(_ sender: NSSlider) {
        UserDefaults.standard.set(sender.doubleValue, forKey: "thumbnailScale")
        thumbnailScaleLabel?.stringValue = scalePercentString(sender.doubleValue)
    }
    @objc private func thumbnailLetterboxChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "thumbnailLetterbox")
    }

    private func scalePercentString(_ scale: Double) -> String {
        "\(Int(round(scale * 100)))%"
    }

    @objc private func thumbnailStackingChanged(_ sender: NSPopUpButton) {
        UserDefaults.standard.set(sender.indexOfSelectedItem == 0, forKey: "thumbnailStacking")
    }
    @objc private func thumbnailCornerChanged(_ sender: NSPopUpButton) {
        let values = ["bottomRight", "bottomLeft", "topRight", "topLeft"]
        UserDefaults.standard.set(values[sender.indexOfSelectedItem], forKey: "thumbnailCorner")
    }
    @objc private func quickModeChanged(_ sender: NSPopUpButton) {
        guard let rawValue = sender.selectedItem?.representedObject as? Int,
              QuickCaptureMode(rawValue: rawValue) != nil else { return }
        UserDefaults.standard.set(rawValue, forKey: QuickCaptureMode.userDefaultsKey)
    }
    @objc private func quickCaptureOpenEditorChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "quickCaptureOpenEditor")
    }
    @objc private func closeEditorAfterCopyChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "closeEditorAfterCopy")
    }

    @objc private func finderClipboardChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: ImageEncoder.finderClipboardCompatibilityKey)
    }
    @objc private func languageChanged(_ sender: NSPopUpButton) {
        let languages = LanguageManager.availableLanguages
        let idx = sender.indexOfSelectedItem
        guard idx >= 0, idx < languages.count else { return }
        LanguageManager.shared.currentLanguage = languages[idx].code
    }
    @objc private func openGitHub() {
        if let url = URL(string: "https://github.com/iTvX/macshot") { NSWorkspace.shared.open(url) }
    }
    @objc private func imageFormatChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let format = ImageEncoder.Format(rawValue: raw),
              ImageEncoder.isFormatAvailable(format)
        else { return }
        UserDefaults.standard.set(raw, forKey: "imageFormat")
        updateQualityVisibility()
    }
    @objc private func qualityChanged(_ sender: NSSlider) {
        qualityLabel.stringValue = String(format: L("%d%%"), sender.integerValue)
        UserDefaults.standard.set(Double(sender.integerValue) / 100.0, forKey: "imageQuality")
    }
    @objc private func clipboardFormatChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "clipboardIncludesImageFormat")
    }
    @objc private func downscaleRetinaChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "downscaleRetina")
    }
    #if !OFFLINE
    @objc private func imgbbKeyChanged(_ sender: NSTextField) {
        let key = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { UserDefaults.standard.removeObject(forKey: "imgbbAPIKey") }
        else { UserDefaults.standard.set(key, forKey: "imgbbAPIKey") }
    }
    #endif
    @objc private func historySizeChanged(_ sender: NSStepper) {
        historySizeField.integerValue = sender.integerValue
        UserDefaults.standard.set(sender.integerValue, forKey: "historySize")
        UserDefaults.standard.set(false, forKey: "historyUnlimited")
        historyUnlimitedSwitch.state = .off
        updateHistoryControlsEnabled()
        ScreenshotHistory.shared.pruneToMax()
    }

    @objc private func historyUnlimitedChanged(_ sender: NSSwitch) {
        let unlimited = sender.state == .on
        UserDefaults.standard.set(unlimited, forKey: "historyUnlimited")
        updateHistoryControlsEnabled()
    }

    @objc private func historyOrderByLastEditChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "historyOrderByLastEdit")
        // Re-sort existing entries to reflect the new preference immediately and
        // persist the new order so it survives a restart.
        ScreenshotHistory.shared.applyHistoryOrderPreference(persist: true)
    }

    private func updateHistoryControlsEnabled() {
        let unlimited = UserDefaults.standard.bool(forKey: "historyUnlimited")
        historySizeField.alphaValue = unlimited ? 0.35 : 1.0
        historySizeStepper.isEnabled = !unlimited
    }
    @objc private func recordingFPSChanged(_ sender: NSPopUpButton) {
        let fpsOptions = [15, 24, 30, 60, 120]
        let fps = fpsOptions[min(sender.indexOfSelectedItem, fpsOptions.count - 1)]
        UserDefaults.standard.set(fps, forKey: "recordingFPS")
    }
    @objc private func recordingOnStopChanged(_ sender: NSPopUpButton) {
        let values = ["editor", "finder", "clipboard"]
        UserDefaults.standard.set(values[sender.indexOfSelectedItem], forKey: "recordingOnStop")
    }
    @objc private func hideRecordingHUDChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "hideRecordingHUD")
    }

    @objc private func webcamPositionChanged(_ sender: NSPopUpButton) {
        let values = ["bottomRight", "bottomLeft", "topRight", "topLeft"]
        UserDefaults.standard.set(values[sender.indexOfSelectedItem], forKey: "webcamPosition")
    }

    @objc private func webcamSizeChanged(_ sender: NSSlider) {
        WebcamSize.save(points: CGFloat(sender.doubleValue))
        sender.doubleValue = Double(WebcamSize.savedPoints)
        updateWebcamSizeLabel()
    }

    private func updateWebcamSizeLabel() {
        webcamSizeLabel?.stringValue = "\(Int(WebcamSize.savedPoints)) px"
    }

    @objc private func webcamShapeChanged(_ sender: NSPopUpButton) {
        let values = ["circle", "roundedRect"]
        UserDefaults.standard.set(values[sender.indexOfSelectedItem], forKey: "webcamShape")
    }

    @objc private func browseRecSavePath(_ sender: NSButton) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = SaveDirectoryAccess.recordingDirectoryHint()
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            SaveDirectoryAccess.saveRecordingDirectory(url: url)
            self?.recSavePathField.stringValue = url.path
        }
    }
    @objc private func clearRecSavePath(_ sender: NSButton) {
        SaveDirectoryAccess.clearRecordingDirectory()
        recSavePathField.stringValue = SaveDirectoryAccess.recordingDisplayPath
    }
    // MARK: - Scroll Capture actions
    @objc private func scrollAutoScrollChanged(_ sender: NSSwitch) {
        let on = sender.state == .on
        UserDefaults.standard.set(on, forKey: "scrollAutoScrollEnabled")
        scrollSpeedPopup.isEnabled = on
    }
    @objc private func scrollSpeedChanged(_ sender: NSPopUpButton) {
        // 0=Slow(1), 1=Medium(2), 2=Fast(3), 3=VeryFast(4)
        UserDefaults.standard.set(sender.indexOfSelectedItem + 1, forKey: "scrollAutoScrollSpeed")
    }
    @objc private func scrollMaxHeightChanged(_ sender: NSStepper) {
        scrollMaxHeightField.integerValue = sender.integerValue
        UserDefaults.standard.set(sender.integerValue, forKey: "scrollMaxHeight")
    }
    @objc private func scrollFrozenDetectionChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "scrollFrozenDetection")
    }
    @objc private func toggleItemChanged(_ sender: NSSwitch) {
        let key = sender.identifier?.rawValue ?? "enabledTools"
        let defaultValues = key == "enabledTools" ? ToolbarLayout.allTools.map(\.tool.rawValue) : ToolbarActionPreferences.defaultEnabledRawValues
        var enabled = UserDefaults.standard.array(forKey: key) as? [Int] ?? defaultValues
        if sender.state == .on { if !enabled.contains(sender.tag) { enabled.append(sender.tag) } }
        else { enabled.removeAll { $0 == sender.tag } }
        UserDefaults.standard.set(enabled, forKey: key)
    }
    @objc private func accentColorChanged(_ sender: NSColorWell) {
        ToolbarLayout.saveAccentColor(sender.color)
        notifyToolbarColorChange()
        updateThemePresetSelection()
    }
    @objc private func iconColorChanged(_ sender: NSColorWell) {
        ToolbarLayout.saveIconColor(sender.color)
        notifyToolbarColorChange()
        updateThemePresetSelection()
    }
    @objc private func bgColorChanged(_ sender: NSColorWell) {
        ToolbarLayout.saveBgColor(sender.color)
        notifyToolbarColorChange()
        updateThemePresetSelection()
    }
    // MARK: - Theme presets

    private struct ThemePreset {
        let name: String
        let accent: NSColor
        let icon: NSColor
        let bg: NSColor

        static let all: [ThemePreset] = [
            ThemePreset(name: "Default",
                        accent: ToolbarLayout.defaultAccentColor,
                        icon:   ToolbarLayout.defaultIconColor,
                        bg:     ToolbarLayout.defaultBgColor),
            ThemePreset(name: "Classic",
                        accent: NSColor(calibratedRed: 0.00, green: 0.48, blue: 1.00, alpha: 1.0),
                        icon:   .white,
                        bg:     NSColor(white: 0.12, alpha: 1.0)),
            ThemePreset(name: "Ocean",
                        accent: NSColor(calibratedRed: 0.20, green: 0.70, blue: 0.75, alpha: 1.0),
                        icon:   .white,
                        bg:     NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.18, alpha: 1.0)),
            ThemePreset(name: "Sunset",
                        accent: NSColor(calibratedRed: 1.00, green: 0.55, blue: 0.20, alpha: 1.0),
                        icon:   .white,
                        bg:     NSColor(calibratedRed: 0.15, green: 0.10, blue: 0.12, alpha: 1.0)),
            ThemePreset(name: "Forest",
                        accent: NSColor(calibratedRed: 0.30, green: 0.75, blue: 0.45, alpha: 1.0),
                        icon:   .white,
                        bg:     NSColor(calibratedRed: 0.08, green: 0.14, blue: 0.10, alpha: 1.0)),
            ThemePreset(name: "Mono",
                        accent: NSColor(white: 0.30, alpha: 1.0),
                        icon:   .white,
                        bg:     NSColor(white: 0.10, alpha: 1.0)),
        ]
    }

    @objc private func themePresetChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        // indexOfSelectedItem is -1 with no selection, which passes "< count".
        guard idx >= 0, idx < ThemePreset.all.count else { return } // "Custom" — no-op
        applyThemePreset(ThemePreset.all[idx])
    }

    private func applyThemePreset(_ preset: ThemePreset) {
        if preset.name == "Default" {
            ToolbarLayout.resetColors()
        } else {
            ToolbarLayout.saveAccentColor(preset.accent)
            ToolbarLayout.saveIconColor(preset.icon)
            ToolbarLayout.saveBgColor(preset.bg)
        }
        accentColorWell.color = preset.accent
        iconColorWell.color = preset.icon
        bgColorWell.color = preset.bg
        notifyToolbarColorChange()
        updateThemePresetSelection()
    }

    private func updateThemePresetSelection() {
        guard let popup = themePresetPopup else { return }
        let current = (ToolbarLayout.accentColor, ToolbarLayout.iconColor, ToolbarLayout.bgColor)
        for (i, preset) in ThemePreset.all.enumerated() {
            if colorsClose(current.0, preset.accent) &&
               colorsClose(current.1, preset.icon) &&
               colorsClose(current.2, preset.bg) {
                popup.selectItem(at: i)
                return
            }
        }
        // No match — select "Custom" (the last item)
        popup.selectItem(at: ThemePreset.all.count)
    }

    /// Compare two NSColors in sRGB with a small tolerance (color picker rounding).
    private func colorsClose(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return false }
        let tol: CGFloat = 0.01
        return abs(x.redComponent - y.redComponent) < tol
            && abs(x.greenComponent - y.greenComponent) < tol
            && abs(x.blueComponent - y.blueComponent) < tol
            && abs(x.alphaComponent - y.alphaComponent) < tol
    }
    private func notifyToolbarColorChange() {
        NotificationCenter.default.post(name: .toolbarColorsDidChange, object: nil)
    }
    @objc private func copyUploadURL(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, id.hasPrefix("link::") else { return }
        let url = String(id.dropFirst(6))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        let orig = sender.title
        sender.title = "✓"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { sender.title = orig }
    }
    @objc private func snapGuidesChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "snapGuidesEnabled")
    }
    @objc private func boundarySnapChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "boundarySnapEnabled")
    }
    @objc private func browserElementSnapChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(
            sender.state == .on,
            forKey: OverlayView.browserElementSnapEnabledKey)
    }
    @objc private func captureCursorChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "captureCursor")
    }
    @objc private func doubleClickToCopyChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "doubleClickToCopy")
    }
    @objc private func hideCaptureInstructionsChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "hideCaptureInstructions")
    }
    @objc private func disableSelectionShadowChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "disableSelectionOutsideShadow")
    }
    @objc private func filenameTemplateCommitted(_ sender: NSTextField) {
        let trimmed = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? FilenameFormatter.defaultTemplate : sender.stringValue
        if trimmed.isEmpty {
            sender.stringValue = FilenameFormatter.defaultTemplate
        }
        UserDefaults.standard.set(value, forKey: FilenameFormatter.userDefaultsKey)
        updateFilenamePreview()
    }

    @objc private func filenameTemplateReset(_ sender: NSButton) {
        filenameTemplateField.stringValue = FilenameFormatter.defaultTemplate
        UserDefaults.standard.set(FilenameFormatter.defaultTemplate, forKey: FilenameFormatter.userDefaultsKey)
        updateFilenamePreview()
    }

    fileprivate func updateFilenamePreview() {
        guard let field = filenameTemplateField, let preview = filenameTemplatePreview else { return }
        let raw = field.stringValue
        let template = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? FilenameFormatter.defaultTemplate : raw
        let sampleDate = sampleFilenameDate()
        let sampleWindow = template.contains("{window}") ? "Example Window" : nil
        let sampleIndex = template.contains("{index}") ? 1 : nil
        let base = FilenameFormatter.formatRelativePath(
            template: template, windowTitle: sampleWindow, appName: "Safari", index: sampleIndex, date: sampleDate
        ).joined(separator: "/")
        preview.stringValue = "\(L("Preview:")) \(base).\(ImageEncoder.fileExtension)"
    }

    @objc private func recordingFilenameTemplateCommitted(_ sender: NSTextField) {
        let trimmed = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? FilenameFormatter.defaultRecordingTemplate : sender.stringValue
        if trimmed.isEmpty {
            sender.stringValue = FilenameFormatter.defaultRecordingTemplate
        }
        UserDefaults.standard.set(value, forKey: FilenameFormatter.recordingUserDefaultsKey)
        updateRecordingFilenamePreview()
    }

    @objc private func recordingFilenameTemplateReset(_ sender: NSButton) {
        recordingFilenameTemplateField.stringValue = FilenameFormatter.defaultRecordingTemplate
        UserDefaults.standard.set(FilenameFormatter.defaultRecordingTemplate, forKey: FilenameFormatter.recordingUserDefaultsKey)
        updateRecordingFilenamePreview()
    }

    fileprivate func updateRecordingFilenamePreview() {
        guard let field = recordingFilenameTemplateField, let preview = recordingFilenameTemplatePreview else { return }
        let raw = field.stringValue
        let template = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? FilenameFormatter.defaultRecordingTemplate : raw
        let sampleDate = sampleFilenameDate()
        let sampleIndex = template.contains("{index}") ? 1 : nil
        let base = FilenameFormatter.format(template: template, windowTitle: nil, index: sampleIndex, date: sampleDate, fallback: FilenameFormatter.defaultRecordingTemplate)
        preview.stringValue = "\(L("Preview:")) \(base).mp4"
    }

    private func sampleFilenameDate() -> Date {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 4; comps.day = 17
        comps.hour = 14; comps.minute = 22; comps.second = 5
        return Calendar(identifier: .gregorian).date(from: comps) ?? Date()
    }
    @objc private func launchAtLoginChanged(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        UserDefaults.standard.set(enabled, forKey: "launchAtLogin")
        if #available(macOS 13.0, *) {
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch {
                #if DEBUG
                print("Failed to update login item: \(error)")
                #endif
            }
        }
    }

    @objc private func urlSchemeChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "urlSchemeEnabled")
    }

    fileprivate var urlSchemeInfoPopover: NSPopover?
    fileprivate var filenameTemplateInfoPopover: NSPopover?

    fileprivate func showURLSchemeInfoPopover(near sourceView: NSView) {
        if let existing = urlSchemeInfoPopover, existing.isShown { return }

        let commands: [(String, String)] = [
            ("macshot://capture",             L("Start area capture")),
            ("macshot://capture-fullscreen",  L("Capture the full screen")),
            ("macshot://capture-last",        L("Re-capture the last selected area")),
            ("macshot://quick-capture",       L("Quick capture (uses your Enter action)")),
            ("macshot://ocr",                 L("Capture area and read text/QR codes")),
            ("macshot://ocr-translate?target=zh-CN", L("Capture, translate, and overlay the text on the image")),
            ("macshot://record",              L("Start area recording")),
            ("macshot://record-fullscreen",   L("Start full-screen recording")),
            ("macshot://stop-recording",      L("Stop the current recording")),
            ("macshot://scroll-capture",      L("Start scroll capture")),
            ("macshot://history",             L("Open the recent captures overlay")),
            ("macshot://settings",            L("Open this settings window")),
            ("macshot://open?file=/path.png", L("Open an image file in the editor")),
            ("macshot://edit?id=<id>",        L("Open a history entry in the editor (keeps annotations editable)")),
        ]

        let title = NSTextField(labelWithString: L("Supported URL Scheme Commands"))
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(wrappingLabelWithString: L("Trigger macshot from Raycast, Alfred, Shortcuts, or any tool that opens URLs."))
        subtitle.font = NSFont.systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.preferredMaxLayoutWidth = 440
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        // NSGridView for perfect column alignment — each row's cmd column and
        // desc column line up precisely regardless of text width.
        let grid = NSGridView(numberOfColumns: 2, rows: commands.count)
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 4
        grid.columnSpacing = 16
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .leading

        for (i, entry) in commands.enumerated() {
            let cmdLabel = NSTextField(labelWithString: entry.0)
            cmdLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            cmdLabel.textColor = .labelColor
            cmdLabel.isSelectable = true

            let descLabel = NSTextField(labelWithString: entry.1)
            descLabel.font = NSFont.systemFont(ofSize: 11)
            descLabel.textColor = .secondaryLabelColor

            grid.cell(atColumnIndex: 0, rowIndex: i).contentView = cmdLabel
            grid.cell(atColumnIndex: 1, rowIndex: i).contentView = descLabel
        }

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(title)
        container.addSubview(subtitle)
        container.addSubview(grid)

        let pad: CGFloat = 14
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: container.topAnchor, constant: pad),
            title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: pad),
            title.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -pad),

            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            subtitle.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: pad),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -pad),

            grid.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 12),
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: pad),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -pad),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -pad),
        ])

        let vc = NSViewController()
        vc.view = container

        // Compute fitting size for the popover
        container.layoutSubtreeIfNeeded()
        let fitting = container.fittingSize

        let popover = NSPopover()
        popover.contentViewController = vc
        popover.behavior = .transient
        popover.contentSize = fitting
        popover.show(relativeTo: sourceView.bounds, of: sourceView, preferredEdge: .maxY)
        urlSchemeInfoPopover = popover
    }

    @objc private func hideMenuBarIconChanged(_ sender: NSSwitch) {
        let hidden = sender.state == .on
        UserDefaults.standard.set(hidden, forKey: "hideMenuBarIcon")
        (NSApp.delegate as? AppDelegate)?.setMenuBarIconVisible(!hidden)
    }

    @objc private func menuBarIconModeChanged(_ sender: NSPopUpButton) {
        let mode = sender.indexOfSelectedItem == 1 ? "symbol" : "default"
        UserDefaults.standard.set(mode, forKey: AppDelegate.statusBarIconModeKey)
        updateMenuBarIconControlsEnabled()
        (NSApp.delegate as? AppDelegate)?.refreshStatusBarIcon()
    }

    @objc private func menuBarIconPresetChanged(_ sender: NSPopUpButton) {
        // Pull-down: index 0 is the "Presets" label; real symbols start at 1.
        guard sender.indexOfSelectedItem >= 1,
              let symbol = sender.titleOfSelectedItem, !symbol.isEmpty else { return }
        menuBarIconSymbolField.stringValue = symbol
        applyMenuBarIconSymbol(symbol)
    }

    @objc private func menuBarIconSymbolChanged(_ sender: NSTextField) {
        applyMenuBarIconSymbol(sender.stringValue)
    }

    private func applyMenuBarIconSymbol(_ rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            UserDefaults.standard.removeObject(forKey: AppDelegate.statusBarIconSymbolNameKey)
        } else {
            UserDefaults.standard.set(name, forKey: AppDelegate.statusBarIconSymbolNameKey)
        }
        (NSApp.delegate as? AppDelegate)?.refreshStatusBarIcon()
    }

    /// Enables the symbol field + preset picker only in "Custom symbol" mode.
    private func updateMenuBarIconControlsEnabled() {
        let custom = menuBarIconModePopup.indexOfSelectedItem == 1
        menuBarIconSymbolField.isEnabled = custom
        menuBarIconPresetPopup.isEnabled = custom
    }

    @objc private func autoUpdateChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "SUEnableAutomaticChecks")
    }

    @objc private func betaUpdateChanged(_ sender: NSSwitch) {
        UserDefaults.standard.set(sender.state == .on, forKey: "betaUpdatesEnabled")
    }

    @objc private func translationProviderChanged(_ sender: NSPopUpButton) {
        TranslationService.provider = sender.indexOfSelectedItem == 0 ? .apple : .google
    }

    @objc private func openTranslationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Localization.Settings.extension?Translation") {
            NSWorkspace.shared.open(url)
        }
    }

    func showWindow() {
        loadSettings()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func selectAboutTab() { selectPage("about") }

    func windowWillClose(_ notification: Notification) {
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
        (NSApp.delegate as? AppDelegate)?.returnFocusIfNeeded()
    }

    func windowDidResignKey(_ notification: Notification) {
        stopShortcutRecording()
        stopCommandShortcutRecording()
        stopToolShortcutRecording()
    }
}

// MARK: - NSTextFieldDelegate (live filename preview)

extension SettingsWindowController: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === filenameTemplateField {
            // Save on every keystroke so closing the window without pressing
            // Enter doesn't silently lose the edit. Empty value resets to
            // the default template at commit time (see controlTextDidEndEditing).
            UserDefaults.standard.set(field.stringValue, forKey: FilenameFormatter.userDefaultsKey)
            updateFilenamePreview()
        } else if field === recordingFilenameTemplateField {
            UserDefaults.standard.set(field.stringValue, forKey: FilenameFormatter.recordingUserDefaultsKey)
            updateRecordingFilenamePreview()
        } else if field === menuBarIconSymbolField {
            applyMenuBarIconSymbol(field.stringValue)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // On commit, replace empty/whitespace-only values with the default so
        // the user never ends up with a blank template saved.
        guard let field = obj.object as? NSTextField else { return }
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if field === filenameTemplateField, trimmed.isEmpty {
            field.stringValue = FilenameFormatter.defaultTemplate
            UserDefaults.standard.set(FilenameFormatter.defaultTemplate, forKey: FilenameFormatter.userDefaultsKey)
            updateFilenamePreview()
        } else if field === recordingFilenameTemplateField, trimmed.isEmpty {
            field.stringValue = FilenameFormatter.defaultRecordingTemplate
            UserDefaults.standard.set(FilenameFormatter.defaultRecordingTemplate, forKey: FilenameFormatter.recordingUserDefaultsKey)
            updateRecordingFilenamePreview()
        }
    }
}

// MARK: - Filename template info popover

extension SettingsWindowController {
    fileprivate func showFilenameTemplateInfoPopover(near sourceView: NSView) {
        if let existing = filenameTemplateInfoPopover, existing.isShown { return }

        let tokens: [(String, String)] = [
            ("{date}",      "2026-04-17"),
            ("{time}",      "14-22-05"),
            ("{timestamp}", "2026-04-17_14-22-05"),
            ("{unix}",      "1745592125"),
            ("{window}",    L("Screenshots only — captured window title (blank otherwise)")),
            ("{index}",     L("Counter for multi-screen captures")),
            ("{random}",    L("8-character random string (e.g. k3j7x9q2)")),
            ("{app}",       "Safari"),
            ("{yyyy}/{MM}/{dd}", "2026/04/17"),
            ("{HH}.{mm}.{ss}",   "14.22.05"),
            ("{ms}",        "042"),
        ]

        let title = NSTextField(labelWithString: L("Filename Template Tokens"))
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(wrappingLabelWithString: L("The file extension is appended automatically. Slashes and colons in {window} become dashes."))
        subtitle.font = NSFont.systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.preferredMaxLayoutWidth = 380
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        let grid = NSGridView(numberOfColumns: 2, rows: tokens.count)
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 4
        grid.columnSpacing = 16
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .leading

        for (i, entry) in tokens.enumerated() {
            let tok = NSTextField(labelWithString: entry.0)
            tok.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            tok.textColor = .labelColor
            tok.isSelectable = true

            let desc = NSTextField(labelWithString: entry.1)
            desc.font = NSFont.systemFont(ofSize: 11)
            desc.textColor = .secondaryLabelColor

            grid.cell(atColumnIndex: 0, rowIndex: i).contentView = tok
            grid.cell(atColumnIndex: 1, rowIndex: i).contentView = desc
        }

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(title)
        container.addSubview(subtitle)
        container.addSubview(grid)

        let pad: CGFloat = 14
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: container.topAnchor, constant: pad),
            title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: pad),
            title.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -pad),

            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            subtitle.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: pad),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -pad),

            grid.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 12),
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: pad),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -pad),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -pad),
        ])

        let vc = NSViewController()
        vc.view = container
        container.layoutSubtreeIfNeeded()
        vc.preferredContentSize = container.fittingSize

        let popover = NSPopover()
        popover.contentViewController = vc
        popover.behavior = .transient
        popover.show(relativeTo: sourceView.bounds, of: sourceView, preferredEdge: .maxY)
        filenameTemplateInfoPopover = popover
    }
}
