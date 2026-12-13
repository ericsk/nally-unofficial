import SwiftUI
import AppKit
import os

private let preferencesLogger = Logger(subsystem: "org.yllan.Nally", category: "Preferences")

struct PreferencesView: View {
    @Bindable var config = YLLGlobalConfig.sharedInstance()

    @AppStorage("ConfirmOnClose") var confirmOnClose: Bool = true
    @AppStorage("RestoreConnection") var restoreConnection: Bool = false

    var body: some View {
        Group {
            if #available(macOS 15.0, *) {
                TabView {
                    Tab("General", systemImage: "gearshape") {
                        GeneralPreferencesView(
                            config: config,
                            confirmOnClose: $confirmOnClose,
                            restoreConnection: $restoreConnection
                        )
                    }

                    Tab("Connection", systemImage: "network") {
                        ConnectionPreferencesView(config: config)
                    }

                    Tab("Fonts", systemImage: "textformat") {
                        FontPreferencesView(config: config)
                    }

                    Tab("Colors", systemImage: "paintpalette") {
                        ColorPreferencesView(config: config)
                    }
                }
            } else {
                TabView {
                    GeneralPreferencesView(
                        config: config,
                        confirmOnClose: $confirmOnClose,
                        restoreConnection: $restoreConnection
                    )
                    .tabItem {
                        Label("General", systemImage: "gearshape")
                    }

                    ConnectionPreferencesView(config: config)
                        .tabItem {
                            Label("Connection", systemImage: "network")
                        }

                    FontPreferencesView(config: config)
                        .tabItem {
                            Label("Fonts", systemImage: "textformat")
                        }

                    ColorPreferencesView(config: config)
                        .tabItem {
                            Label("Colors", systemImage: "paintpalette")
                        }
                }
            }
        }
        .frame(width: 620, height: 480)
        .padding(8)
    }
}

// MARK: - Tab Views

struct GeneralPreferencesView: View {
    @Bindable var config: YLLGlobalConfig
    @Binding var confirmOnClose: Bool
    @Binding var restoreConnection: Bool
    @AppStorage("AppTheme") var appThemeRaw: String = AppTheme.system.rawValue
    @AppStorage("ShowMenuBarExtra") var showMenuBarExtra: Bool = true
    @AppStorage("ImagePreviewStyle") var imagePreviewStyle: String = "popover"
    @AppStorage("EnableCmdHoverPreview") var enableCmdHoverPreview: Bool = true

    var body: some View {
        Form {
            Section(header: Label("Appearance", systemImage: "paintbrush")) {
                Picker("Theme Mode:", selection: $appThemeRaw) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.localizedName).tag(theme.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: appThemeRaw) { _, newValue in
                    AppTheme.applyTheme(rawValue: newValue)
                }
            }

            Section(header: Label("Window & Sessions", systemImage: "macwindow")) {
                Toggle("Confirm when closing windows", isOn: $confirmOnClose)
                Toggle("Restore last connections on startup", isOn: $restoreConnection)
                Toggle("Show menu bar status icon", isOn: $showMenuBarExtra)
            }

            Section(header: Label("Terminal Behavior & Image Preview", systemImage: "display")) {
                Toggle("Prefer internal image previewer", isOn: $config.shouldPreferImagePreviewer)
                if config.shouldPreferImagePreviewer {
                    Picker("Preview Style:", selection: $imagePreviewStyle) {
                        Text("Popover (Floating Overlay)").tag("popover")
                        Text("Floating Window").tag("window")
                    }
                    .pickerStyle(.segmented)
                    Toggle("Enable Cmd + Hover quick URL preview", isOn: $enableCmdHoverPreview)
                }
                Toggle("Enable trackpad / mouse wheel scrolling", isOn: $config.enableMouseWheelScroll)
                Toggle("Repeat dock icon bounce animation", isOn: $config.repeatBounce)
            }
        }
        .formStyle(.grouped)
    }
}

struct ConnectionPreferencesView: View {
    @Bindable var config: YLLGlobalConfig

    var body: some View {
        Form {
            Section(header: Label("Protocol Defaults", systemImage: "network")) {
                Picker("Default Encoding:", selection: $config.defaultEncoding) {
                    Text("Big5 (Traditional Chinese)").tag(YLEncoding.YLBig5Encoding)
                    Text("GBK (Simplified Chinese)").tag(YLEncoding.YLGBKEncoding)
                    Text("UTF-8 (Unicode)").tag(YLEncoding.YLUTF8Encoding)
                }

                Picker("ANSI Color Key:", selection: $config.defaultANSIColorKey) {
                    Text("Ctrl-U").tag(YLANSIColorKey.YLCtrlUANSIColorKey)
                    Text("Esc + Esc").tag(YLANSIColorKey.YLEscEscEscANSIColorKey)
                }

                Toggle("Enable Double-Byte Character Detection", isOn: $config.detectDoubleByte)
            }

            Section(header: Label("Anti-Idle Keep-Alive", systemImage: "moon.zzz")) {
                Toggle("Enable Anti-Idle keep-alive", isOn: $config.antiIdleEnabled)
                if config.antiIdleEnabled {
                    Stepper(value: $config.antiIdleInterval, in: 30...600, step: 30) {
                        HStack {
                            Text("Keep-alive interval:")
                            Spacer()
                            Text("\(config.antiIdleInterval) s")
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section(header: Label("Default URL Scheme Handlers", systemImage: "arrow.triangle.branch")) {
                AppPicker(scheme: "telnet")
                AppPicker(scheme: "ssh")
            }
        }
        .formStyle(.grouped)
    }
}

struct FontPreferencesView: View {
    @Bindable var config: YLLGlobalConfig
    @State private var draftCellWidth: CGFloat
    @State private var draftCellHeight: CGFloat

    init(config: YLLGlobalConfig) {
        self.config = config
        self._draftCellWidth = State(initialValue: config.cellWidth)
        self._draftCellHeight = State(initialValue: config.cellHeight)
    }

    var body: some View {
        Form {
            Section(header: Label("Chinese Font Settings", systemImage: "character")) {
                FontSettingsRow(
                    isChinese: true,
                    fontName: config.chineseFontName,
                    fontSize: config.chineseFontSize,
                    paddingLeft: $config.chineseFontPaddingLeft,
                    paddingBottom: $config.chineseFontPaddingBottom,
                    sampleText: NSLocalizedString("Sample Traditional Chinese Text", comment: "Sample Chinese Text"),
                    onSelectFont: { name, size in
                        config.setFont(chinese: true, name: name, size: size)
                    }
                )
            }

            Section(header: Label("English Font Settings", systemImage: "textformat")) {
                FontSettingsRow(
                    isChinese: false,
                    fontName: config.englishFontName,
                    fontSize: config.englishFontSize,
                    paddingLeft: $config.englishFontPaddingLeft,
                    paddingBottom: $config.englishFontPaddingBottom,
                    sampleText: "Monaco 123 ABC",
                    onSelectFont: { name, size in
                        config.setFont(chinese: false, name: name, size: size)
                    }
                )
            }

            Section(header: Label("Grid Layout & Font Rendering", systemImage: "square.grid.2x2")) {
                VStack(spacing: 8) {
                    HStack {
                        Text("Cell Width:")
                            .frame(width: 100, alignment: .leading)
                        Slider(value: $draftCellWidth, in: 6...30, step: 0.5) { editing in
                            if !editing && config.cellWidth != draftCellWidth {
                                config.cellWidth = draftCellWidth
                            }
                        }
                        .accessibilityLabel("Cell Width")
                        .accessibilityValue(String(format: "%.1f pixels", draftCellWidth))
                        Text(String(format: "%.1f px", draftCellWidth))
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 60, alignment: .trailing)
                    }

                    HStack {
                        Text("Cell Height:")
                            .frame(width: 100, alignment: .leading)
                        Slider(value: $draftCellHeight, in: 12...60, step: 0.5) { editing in
                            if !editing && config.cellHeight != draftCellHeight {
                                config.cellHeight = draftCellHeight
                            }
                        }
                        .accessibilityLabel("Cell Height")
                        .accessibilityValue(String(format: "%.1f pixels", draftCellHeight))
                        Text(String(format: "%.1f px", draftCellHeight))
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                .padding(.vertical, 2)
                .onChange(of: config.cellWidth) { _, newValue in
                    draftCellWidth = newValue
                }
                .onChange(of: config.cellHeight) { _, newValue in
                    draftCellHeight = newValue
                }

                Toggle("Enable Font Anti-Aliasing & Smoothing", isOn: $config.shouldSmoothFonts)
            }
        }
        .formStyle(.grouped)
    }
}

struct ColorPreferencesView: View {
    @Bindable var config: YLLGlobalConfig

    var body: some View {
        Form {
            Section(header: Label("ANSI Color Palette", systemImage: "paintpalette.fill")) {
                ColorPickerGrid(config: config)
            }

            Section(header: Label("Canvas Background", systemImage: "square.fill")) {
                ColorPickerRow(labelKey: "Terminal Background:", nsColor: $config.colorBG)
            }
        }
        .formStyle(.grouped)
        .onDisappear {
            config.flushPendingColorSaves()
        }
    }
}

// MARK: - Helper Subviews

private struct HandlerAppOption: Identifiable, Sendable, Equatable {
    let id: String
    let bundleID: String
    let name: String
    let url: URL
}

struct AppPicker: View {
    let scheme: String
    @State private var apps: [HandlerAppOption] = []
    @State private var selectedAppId: String = ""
    @State private var isLoading: Bool = true

    private var pickerSelection: Binding<String> {
        Binding(
            get: { selectedAppId },
            set: { newValue in
                guard newValue != selectedAppId else { return }
                selectedAppId = newValue
                guard let appURL = apps.first(where: { $0.id == newValue })?.url else { return }
                let targetScheme = scheme
                NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: targetScheme) { error in
                    if let error = error {
                        preferencesLogger.error("Failed to set default handler for \(targetScheme, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        )
    }

    var body: some View {
        Picker(selection: pickerSelection) {
            ForEach(apps) { app in
                Text(app.name).tag(app.id)
            }
        } label: {
            Text("\(scheme.uppercased()) Client:")
        }
        .disabled(isLoading || apps.isEmpty)
        .task(id: scheme) {
            isLoading = true
            let result = await Self.discoverApps(forScheme: scheme)
            guard !Task.isCancelled else { return }
            self.apps = result.options
            self.selectedAppId = result.defaultID
            self.isLoading = false
        }
    }

    private static func discoverApps(forScheme scheme: String) async -> (options: [HandlerAppOption], defaultID: String) {
        let nallyBundleID = Bundle.main.bundleIdentifier ?? "org.yllan.Nally"
        let nallyURL = Bundle.main.bundleURL

        return await Task.detached(priority: .userInitiated) {
            let ws = NSWorkspace.shared
            var byBundleID: [String: HandlerAppOption] = [:]

            if let dummyURL = URL(string: "\(scheme)://") {
                let appURLs = ws.urlsForApplications(toOpen: dummyURL)
                for appURL in appURLs {
                    let standardized = appURL.standardizedFileURL
                    guard let bundleId = Bundle(url: standardized)?.bundleIdentifier, !bundleId.isEmpty else {
                        continue
                    }
                    let key = bundleId.lowercased()
                    let name = (try? standardized.resourceValues(forKeys: [.localizedNameKey]).localizedName)
                        ?? standardized.deletingPathExtension().lastPathComponent
                    let candidate = HandlerAppOption(id: key, bundleID: bundleId, name: name, url: standardized)

                    if let existing = byBundleID[key] {
                        if Self.appLocationPriority(standardized) < Self.appLocationPriority(existing.url) {
                            byBundleID[key] = candidate
                        }
                    } else {
                        byBundleID[key] = candidate
                    }
                }
            }

            let nallyKey = nallyBundleID.lowercased()
            if byBundleID[nallyKey] == nil {
                byBundleID[nallyKey] = HandlerAppOption(
                    id: nallyKey,
                    bundleID: nallyBundleID,
                    name: "Nally",
                    url: nallyURL.standardizedFileURL
                )
            }

            let sorted = byBundleID.values.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }

            var defaultKey = nallyKey
            if let dummyURL = URL(string: "\(scheme)://"),
               let defaultAppURL = ws.urlForApplication(toOpen: dummyURL),
               let handlerBundleID = Bundle(url: defaultAppURL)?.bundleIdentifier?.lowercased(),
               byBundleID[handlerBundleID] != nil {
                defaultKey = handlerBundleID
            }

            return (sorted, defaultKey)
        }.value
    }

    private nonisolated static func appLocationPriority(_ url: URL) -> Int {
        let path = url.path
        if path.hasPrefix("/Applications/") { return 0 }
        if path.hasPrefix("/System/Applications/") { return 1 }
        if path.hasPrefix("/System/Library/") { return 2 }
        return 3
    }
}

struct FontSettingsRow: View {
    let isChinese: Bool
    let fontName: String
    let fontSize: CGFloat
    @Binding var paddingLeft: CGFloat
    @Binding var paddingBottom: CGFloat
    let sampleText: String
    let onSelectFont: (String, CGFloat) -> Void

    @State private var draftPaddingLeft: CGFloat
    @State private var draftPaddingBottom: CGFloat
    @State private var ownerID = UUID()

    init(
        isChinese: Bool,
        fontName: String,
        fontSize: CGFloat,
        paddingLeft: Binding<CGFloat>,
        paddingBottom: Binding<CGFloat>,
        sampleText: String,
        onSelectFont: @escaping (String, CGFloat) -> Void
    ) {
        self.isChinese = isChinese
        self.fontName = fontName
        self.fontSize = fontSize
        self._paddingLeft = paddingLeft
        self._paddingBottom = paddingBottom
        self.sampleText = sampleText
        self.onSelectFont = onSelectFont
        self._draftPaddingLeft = State(initialValue: paddingLeft.wrappedValue)
        self._draftPaddingBottom = State(initialValue: paddingBottom.wrappedValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(fontName) - \(Int(fontSize))pt")
                        .font(.subheadline.weight(.semibold))

                    Text(sampleText)
                        .font(.custom(fontName, size: max(10, fontSize)))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.85))
                        .foregroundStyle(.green)
                        .clipShape(.rect(cornerRadius: 4))
                }

                Spacer()

                Button("Choose Font...") {
                    openFontPanel()
                }
                .buttonStyle(.bordered)
            }

            VStack(spacing: 6) {
                HStack {
                    Text("Left Offset:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .leading)
                    Slider(value: $draftPaddingLeft, in: -10...10, step: 0.5) { editing in
                        if !editing && paddingLeft != draftPaddingLeft {
                            paddingLeft = draftPaddingLeft
                        }
                    }
                    .accessibilityLabel(isChinese ? "Chinese Font Left Offset" : "English Font Left Offset")
                    .accessibilityValue(String(format: "%.1f", draftPaddingLeft))
                    Text(String(format: "%.1f", draftPaddingLeft))
                        .font(.system(.caption, design: .monospaced))
                        .frame(width: 40, alignment: .trailing)
                }

                HStack {
                    Text("Bottom Offset:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .leading)
                    Slider(value: $draftPaddingBottom, in: -10...10, step: 0.5) { editing in
                        if !editing && paddingBottom != draftPaddingBottom {
                            paddingBottom = draftPaddingBottom
                        }
                    }
                    .accessibilityLabel(isChinese ? "Chinese Font Bottom Offset" : "English Font Bottom Offset")
                    .accessibilityValue(String(format: "%.1f", draftPaddingBottom))
                    Text(String(format: "%.1f", draftPaddingBottom))
                        .font(.system(.caption, design: .monospaced))
                        .frame(width: 40, alignment: .trailing)
                }
            }
            .onChange(of: paddingLeft) { _, newValue in
                draftPaddingLeft = newValue
            }
            .onChange(of: paddingBottom) { _, newValue in
                draftPaddingBottom = newValue
            }
        }
        .padding(.vertical, 4)
        .onDisappear {
            FontPanelBridge.shared.clear(ownerID: ownerID)
        }
    }

    private func openFontPanel() {
        let fontManager = NSFontManager.shared
        fontManager.target = FontPanelBridge.shared
        fontManager.action = #selector(FontPanelBridge.changeFont(_:))
        FontPanelBridge.shared.activate(ownerID: ownerID, handler: onSelectFont)

        if let font = NSFont(name: fontName, size: fontSize) {
            fontManager.setSelectedFont(font, isMultiple: false)
        }
        NSFontPanel.shared.makeKeyAndOrderFront(nil)
    }
}

struct ColorPickerRow: View {
    let labelKey: LocalizedStringKey
    @Binding var nsColor: NSColor?

    var body: some View {
        ColorPicker(selection: Binding<Color>(
            get: {
                if let c = nsColor {
                    return Color(nsColor: c)
                }
                return Color.black
            },
            set: { newColor in
                nsColor = NSColor(newColor)
            }
        )) {
            HStack(spacing: 6) {
                Circle()
                    .fill(nsColor.map { Color(nsColor: $0) } ?? Color.black)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1))
                    .accessibilityHidden(true)

                Text(labelKey)
                    .font(.callout)
            }
        }
    }
}

struct ColorPickerGrid: View {
    @Bindable var config: YLLGlobalConfig

    let columns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16)
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            Group {
                ColorPickerRow(labelKey: "Black", nsColor: $config.colorBlack)
                ColorPickerRow(labelKey: "Black (Bright)", nsColor: $config.colorBlackHilite)

                ColorPickerRow(labelKey: "Red", nsColor: $config.colorRed)
                ColorPickerRow(labelKey: "Red (Bright)", nsColor: $config.colorRedHilite)

                ColorPickerRow(labelKey: "Green", nsColor: $config.colorGreen)
                ColorPickerRow(labelKey: "Green (Bright)", nsColor: $config.colorGreenHilite)

                ColorPickerRow(labelKey: "Yellow", nsColor: $config.colorYellow)
                ColorPickerRow(labelKey: "Yellow (Bright)", nsColor: $config.colorYellowHilite)
            }

            Group {
                ColorPickerRow(labelKey: "Blue", nsColor: $config.colorBlue)
                ColorPickerRow(labelKey: "Blue (Bright)", nsColor: $config.colorBlueHilite)

                ColorPickerRow(labelKey: "Magenta", nsColor: $config.colorMagenta)
                ColorPickerRow(labelKey: "Magenta (Bright)", nsColor: $config.colorMagentaHilite)

                ColorPickerRow(labelKey: "Cyan", nsColor: $config.colorCyan)
                ColorPickerRow(labelKey: "Cyan (Bright)", nsColor: $config.colorCyanHilite)

                ColorPickerRow(labelKey: "White", nsColor: $config.colorWhite)
                ColorPickerRow(labelKey: "White (Bright)", nsColor: $config.colorWhiteHilite)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Font Panel Bridge Implementation

@MainActor
@objcMembers
class FontPanelBridge: NSObject {
    static let shared = FontPanelBridge()

    private var activeOwnerID: UUID?
    private var onSelectFont: ((String, CGFloat) -> Void)?

    func activate(ownerID: UUID, handler: @escaping (String, CGFloat) -> Void) {
        self.activeOwnerID = ownerID
        self.onSelectFont = handler
    }

    func clear(ownerID: UUID) {
        guard activeOwnerID == ownerID else { return }
        activeOwnerID = nil
        onSelectFont = nil
        if NSFontManager.shared.target === self {
            NSFontManager.shared.target = nil
        }
    }

    @objc func changeFont(_ sender: Any?) {
        guard let fontManager = sender as? NSFontManager,
              let onSelectFont else { return }
        let selectedFont = fontManager.selectedFont ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let converted = fontManager.convert(selectedFont)
        onSelectFont(converted.fontName, converted.pointSize)
    }
}
