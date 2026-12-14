//
//  NallyApp.swift
//  Nally
//
//  Created by Yung-Luen Lan on 2026/07/18.
//  Copyright 2026 yllan.org. All rights reserved.
//

import SwiftUI
import Cocoa
import SwiftData
import UniformTypeIdentifiers

extension NSTabViewItem {
    @MainActor
    public var connection: YLConnection? {
        get { identifier as? YLConnection }
        set { identifier = newValue }
    }

    @MainActor
    public var terminal: YLTerminal? {
        connection?.terminal
    }
}

public struct TabInfo: Hashable, Identifiable {
    public var id: ObjectIdentifier {
        ObjectIdentifier(tabItem)
    }
    public let label: String
    public let icon: NSImage?
    public let isSelected: Bool
    public let tabItem: NSTabViewItem

    @MainActor
    public var connection: YLConnection? {
        tabItem.connection
    }

    @MainActor
    public var terminal: YLTerminal? {
        tabItem.terminal
    }

    public static func == (lhs: TabInfo, rhs: TabInfo) -> Bool {
        return lhs.tabItem == rhs.tabItem &&
               lhs.label == rhs.label &&
               lhs.icon == rhs.icon &&
               lhs.isSelected == rhs.isSelected
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(tabItem)
        hasher.combine(label)
        hasher.combine(icon)
        hasher.combine(isSelected)
    }
}

private struct TabDragPayload: Codable, Transferable, Sendable {
    static let processToken = UUID()

    let token: UUID
    let tabIndex: Int

    init(tabIndex: Int) {
        self.token = Self.processToken
        self.tabIndex = tabIndex
    }

    var isFromCurrentProcess: Bool {
        token == Self.processToken
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}

@MainActor
@Observable
public final class AppState {
    public static let shared = AppState()

    @ObservationIgnored public let controller: YLController
    @ObservationIgnored public let exifController: YLExifController

    public var addressText: String = ""
    public var focusAddressBar: Bool = false
    @ObservationIgnored public var openSitesWindowAction: (() -> Void)?
    @ObservationIgnored public var openMainWindowAction: (() -> Void)?

    // SwiftUI Tab Bar & Command state
    public var tabs: [TabInfo] = []
    public var isMainWindowKey: Bool = false
    public var isActiveTabConnected: Bool = false
    public var hasActiveTerminal: Bool = false
    public var activeTabEncoding: YLEncoding = .YLBig5Encoding

    // External ssh:// URL confirmation gate
    public var pendingExternalSSHURL: URL?

    public var hasTabs: Bool {
        !tabs.isEmpty
    }

    public var tabCount: Int {
        tabs.count
    }

    public var shouldShowCloseTabMenuItem: Bool {
        isMainWindowKey && hasTabs
    }

    @ObservationIgnored private var lastSelectedTabID: ObjectIdentifier?
    @ObservationIgnored nonisolated(unsafe) private var stateObserver: NSObjectProtocol?
    @ObservationIgnored internal var keyWindowProvider: @MainActor () -> NSWindow? = { NSApp.keyWindow }

    public convenience init() {
        self.init(modelConfiguration: nil, wireProgrammatically: true)
    }

    internal init(
        modelConfiguration: ModelConfiguration?,
        wireProgrammatically: Bool = true
    ) {
        let exif = YLExifController()
        let ctrl = YLController(modelConfiguration: modelConfiguration)

        ctrl._exifController = exif

        self.exifController = exif
        self.controller = ctrl
        ctrl.appState = self

        // 1. Setup controllers programmatically
        if wireProgrammatically {
            ctrl.setupProgrammatically()
        }

        // 2. Precreate YLView & YLMarkedTextView (YLView.init already configures itself)
        let telnetView = YLView(frame: .zero)
        let markedTextView = YLMarkedTextView(frame: .zero)
        telnetView._textField = markedTextView
        telnetView.addSubview(markedTextView)
        ctrl._telnetView = telnetView
        telnetView.delegate = ctrl

        stateObserver = NotificationCenter.default.addObserver(
            forName: YLConnection.stateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let tv = self.controller.telnetView() as? YLView else { return }
                self.syncTabs(from: tv, updateAddressText: false)
                self.controller.updateAntiIdleTimerState()
                self.controller.updateBlinkTimerState()
            }
        }
    }

    deinit {
        if let stateObserver {
            NotificationCenter.default.removeObserver(stateObserver)
        }
    }

    public func handleURL(_ url: URL) {
        guard let scheme = url.scheme?.lowercased() else { return }
        switch scheme {
        case "ssh":
            pendingExternalSSHURL = url
        case "telnet", "bbs":
            var address = url.absoluteString
            if scheme == "bbs", address.lowercased().hasPrefix("bbs://") {
                address = String(address.dropFirst(6))
            }
            let finalAddress = controller.connect(toAddressString: address)
            if !finalAddress.isEmpty {
                self.addressText = finalAddress
            }
        default:
            break
        }
    }

    public func confirmPendingExternalSSHURL() {
        guard let url = pendingExternalSSHURL else { return }
        pendingExternalSSHURL = nil
        let finalAddress = controller.connect(toAddressString: url.absoluteString)
        if !finalAddress.isEmpty {
            self.addressText = finalAddress
        }
    }

    public func cancelPendingExternalSSHURL() {
        pendingExternalSSHURL = nil
    }

    /// Authoritative live check for whether Cmd+W should close the active tab
    /// rather than closing the key window.
    public func shouldCloseTabOnCloseCommand(keyWindow: NSWindow?) -> Bool {
        guard let mainWindow = controller._mainWindow,
              let keyWindow,
              keyWindow === mainWindow,
              mainWindow.attachedSheet == nil else {
            return false
        }
        let liveTabCount = controller._telnetView?.numberOfTabViewItems ?? tabs.count
        return liveTabCount > 0
    }

    public func shouldCloseTabOnCloseCommand() -> Bool {
        shouldCloseTabOnCloseCommand(keyWindow: keyWindowProvider())
    }

    /// Handles File > Close Tab / Close Window (Cmd+W).
    /// Returns true if a tab close was initiated, or false if forwarded to window close (or no-op).
    @discardableResult
    public func performCloseCommand(keyWindow: NSWindow?) -> Bool {
        if shouldCloseTabOnCloseCommand(keyWindow: keyWindow) {
            controller.closeTab(nil)
            return true
        }
        guard keyWindow?.attachedSheet == nil else {
            return false
        }
        keyWindow?.performClose(nil)
        return false
    }

    @discardableResult
    public func performCloseCommand() -> Bool {
        performCloseCommand(keyWindow: keyWindowProvider())
    }

    /// Handles File > Close Window (Cmd+Shift+W).
    public func performCloseWindowCommand(keyWindow: NSWindow?) {
        keyWindow?.performClose(nil)
    }

    public func performCloseWindowCommand() {
        performCloseWindowCommand(keyWindow: keyWindowProvider())
    }

    public func syncTabs(from telnetView: YLView, updateAddressText: Bool = false) {
        let items = telnetView.tabViewItems
        let selected = telnetView.selectedTabViewItem

        self.tabs = items.map { item in
            let conn = item.connection
            return TabInfo(
                label: item.label,
                icon: conn?.icon,
                isSelected: item == selected,
                tabItem: item
            )
        }

        let selectedConn = selected?.connection
        let selectedTerminal = selectedConn?.terminal
        self.isActiveTabConnected = selectedConn?.connected ?? false
        self.hasActiveTerminal = selectedTerminal != nil
        if let encoding = selectedTerminal?.encoding {
            self.activeTabEncoding = encoding
        }

        let newSelectedID = selected.map(ObjectIdentifier.init)
        let selectionChanged = newSelectedID != lastSelectedTabID
        lastSelectedTabID = newSelectedID

        if updateAddressText || selectionChanged {
            if let conn = selectedConn {
                self.addressText = conn.connectionAddress ?? ""
            } else if selectionChanged {
                self.addressText = ""
            }
        }
    }
}

@main
struct NallyApp: App {
    @NSApplicationDelegateAdaptor(NallyAppDelegate.self) var appDelegate
    @State private var appState = AppState.shared
    @AppStorage("ShowMenuBarExtra") var showMenuBarExtra: Bool = true

    var body: some Scene {
        Window("Nally", id: "main") {
            MainSwiftUIWindowView(appState: appState)
                .modelContainer(appState.controller.modelContainer)
        }
        .windowToolbarStyle(.expanded)
        .commands {
            NallyCommands()
        }

        Window("Bookmarks", id: "sites") {
            SitesView(
                controller: appState.controller,
                onConnect: { site in
                    appState.openMainWindowAction?()
                    appState.controller.newConnection(with: site)
                }
            )
            .modelContainer(appState.controller.modelContainer)
        }
        .defaultSize(width: 680, height: 480)

        Settings {
            PreferencesView()
        }

        MenuBarExtra("Nally", systemImage: "terminal.fill", isInserted: $showMenuBarExtra) {
            MenuBarQuickConnectView(appState: appState)
                .modelContainer(appState.controller.modelContainer)
        }
    }
}

struct MenuBarQuickConnectView: View {
    var appState: AppState
    @Query(sort: \YLSite.name) private var sites: [YLSite]
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section("Quick Connect") {
            ForEach(sites) { site in
                Button {
                    NSApp.activate()
                    openWindow(id: "main")
                    appState.controller._mainWindow?.makeKeyAndOrderFront(nil)
                    appState.controller.newConnection(with: site)
                } label: {
                    Label(
                        site.name.isEmpty ? site.address : site.name,
                        systemImage: site.address.lowercased().hasPrefix("ssh://") ? "lock.shield.fill" : "network"
                    )
                }
            }
        }

        Divider()

        Button {
            NSApp.activate()
            openWindow(id: "main")
            appState.controller._mainWindow?.makeKeyAndOrderFront(nil)
        } label: {
            Label("Open Main Window", systemImage: "macwindow")
        }

        Button {
            NSApp.activate()
            openWindow(id: "sites")
        } label: {
            Label("Bookmarks...", systemImage: "bookmark")
        }

        SettingsLink {
            Label("Settings...", systemImage: "gearshape")
        }

        Divider()

        Button {
            NSApp.terminate(nil)
        } label: {
            Label("Quit Nally", systemImage: "power")
        }
    }
}

struct NallyTabBarView: View {
    var appState: AppState

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(appState.tabs) { tab in
                        let tabIndex = appState.tabs.firstIndex(where: { $0.id == tab.id }) ?? 0
                        SingleTabItemView(tab: tab, appState: appState)
                            .draggable(TabDragPayload(tabIndex: tabIndex))
                            .dropDestination(for: TabDragPayload.self) { payloads, _ in
                                guard let payload = payloads.first,
                                      payload.isFromCurrentProcess,
                                      let targetIndex = appState.tabs.firstIndex(where: { $0.id == tab.id }),
                                      payload.tabIndex != targetIndex else {
                                    return false
                                }
                                withAnimation(.default) {
                                    appState.controller.moveTab(fromIndex: payload.tabIndex, toIndex: targetIndex)
                                }
                                return true
                            }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
            }

            Spacer(minLength: 4)

            Button {
                appState.controller.newTab(nil)
            } label: {
                Image(systemName: "plus")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 6)
            .help("New Connection (Cmd+T)")
            .accessibilityLabel("New Connection Tab")
        }
        .frame(minHeight: YLController.tabBarHeight)
        .modifier(TabBarChromeModifier())
    }
}

private struct TabBarChromeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .background(.ultraThinMaterial)
        } else {
            content
                .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

struct SingleTabItemView: View {
    let tab: TabInfo
    var appState: AppState
    @State private var isHovered = false

    private var connectionStatusDescription: String {
        if tab.connection?.terminal?.hasMessage == true {
            return NSLocalizedString("Unread message", comment: "Accessibility status")
        }
        return tab.connection?.connected == true
            ? NSLocalizedString("Connected", comment: "Accessibility status")
            : NSLocalizedString("Disconnected", comment: "Accessibility status")
    }

    var body: some View {
        let isSelected = tab.isSelected
        let conn = tab.connection
        let hasMessage = conn?.terminal?.hasMessage ?? false

        HStack(spacing: 4) {
            Button {
                if let telnetView = appState.controller.telnetView() as? YLView {
                    telnetView.selectTabViewItem(tab.tabItem)
                }
            } label: {
                HStack(spacing: 5) {
                    if hasMessage {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    } else if let icon = tab.icon {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 13, height: 13)
                            .accessibilityHidden(true)
                    }

                    Text(tab.label)
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(isHovered ? .primary : .secondary))
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tab.label)
            .accessibilityValue(connectionStatusDescription)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Button {
                appState.controller.closeTabViewItem(tab.tabItem)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(isHovered ? .primary : .secondary))
                    .padding(3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close \(tab.label)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .modifier(TabPillBackgroundModifier(isSelected: isSelected, isHovered: isHovered))
        .onHover { hover in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hover
            }
        }
        .contextMenu {
            Button {
                conn?.reconnect()
            } label: {
                Label("Reconnect", systemImage: "arrow.clockwise")
            }

            Button {
                appState.controller.closeTabViewItem(tab.tabItem)
            } label: {
                Label("Close Tab", systemImage: "xmark.circle")
            }

            Button {
                appState.controller.closeOtherTabs(except: tab.tabItem)
            } label: {
                Label("Close Other Tabs", systemImage: "xmark.circle.fill")
            }

            Divider()

            if let addr = conn?.connectionAddress, !addr.isEmpty {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(addr, forType: .string)
                } label: {
                    Label("Copy Address", systemImage: "doc.on.doc")
                }
            }
        }
    }
}

private struct TabPillBackgroundModifier: ViewModifier {
    let isSelected: Bool
    let isHovered: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .background(
                    Capsule()
                        .fill(isSelected ? Color.accentColor.opacity(0.85) : (isHovered ? Color.primary.opacity(0.10) : Color.clear))
                )
        } else {
            content
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? Color.accentColor.opacity(0.85) : (isHovered ? Color.primary.opacity(0.12) : Color.primary.opacity(0.04)))
                )
        }
    }
}

final class FocusableAddressTextField: NSTextField {
    var onMoveToWindow: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        onMoveToWindow?(window)
    }
}

struct AddressBarTextField: NSViewRepresentable {
    @Binding var text: String
    var shouldFocus: Bool = false
    var controller: YLController
    var onSubmit: () -> Void
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusableAddressTextField(string: text)
        field.placeholderString = NSLocalizedString("Go to this address", comment: "Address bar placeholder")
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.setAccessibilityLabel(NSLocalizedString("Address bar", comment: "Accessibility label"))
        Self.attachWindowFocusHandler(to: field, controller: controller)
        controller.addressTextField = field
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if controller.addressTextField !== nsView {
            controller.addressTextField = nsView
        }
        if let focusable = nsView as? FocusableAddressTextField {
            Self.attachWindowFocusHandler(to: focusable, controller: controller)
        }
        let isComposing = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if nsView.stringValue != text, !isComposing {
            nsView.stringValue = text
        }
        if shouldFocus, nsView.window != nil {
            DispatchQueue.main.async { [weak controller] in
                controller?.focusAddressFieldIfPending()
            }
        }
    }

    static func attachWindowFocusHandler(to field: FocusableAddressTextField, controller: YLController) {
        field.onMoveToWindow = { [weak controller, weak field] _ in
            guard let controller, let field else { return }
            controller.addressTextField = field
            guard AppState.shared.focusAddressBar else { return }
            DispatchQueue.main.async { [weak controller] in
                controller?.focusAddressFieldIfPending()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AddressBarTextField

        init(parent: AddressBarTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if let field = control as? NSTextField, parent.text != field.stringValue {
                    parent.text = field.stringValue
                }
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            return false
        }
    }
}

struct MainSwiftUIWindowView: View {
    var appState: AppState
    @Bindable var config = YLLGlobalConfig.sharedInstance()
    @Environment(\.openWindow) private var openWindow

    private var addressBarView: some View {
        AddressBarTextField(
            text: Bindable(appState).addressText,
            shouldFocus: appState.focusAddressBar,
            controller: appState.controller,
            onSubmit: {
                let finalAddress = appState.controller.connect(toAddressString: appState.addressText)
                if !finalAddress.isEmpty {
                    appState.addressText = finalAddress
                }
            },
            onEscape: {
                appState.controller.focusTerminalView()
            }
        )
        .frame(width: 280)
        .padding(.horizontal, 8)
    }

    var body: some View {
        VStack(spacing: 0) {
            NallyTabBarView(appState: appState)

            MainContentView(controller: appState.controller)
        }
        .background(Color.black)
        .toolbar(id: "main") {
            ToolbarItem(id: "sites", placement: .navigation) {
                Button {
                    appState.controller.editSites(nil)
                } label: {
                    Label("Sites", systemImage: "bookmark")
                }
                .help("Manage Sites")
            }

            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                ToolbarItem(id: "address", placement: .navigation) {
                    addressBarView
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(id: "address", placement: .navigation) {
                    addressBarView
                }
            }
            #else
            ToolbarItem(id: "address", placement: .navigation) {
                addressBarView
            }
            #endif

            ToolbarItem(id: "doubleByte", placement: .navigation) {
                Toggle(isOn: $config.detectDoubleByte) {
                    Label("Double Byte", systemImage: "character.textbox")
                }
                .toggleStyle(.button)
                .help("Toggle Double Byte Detection")
            }

            ToolbarItem(id: "showHiddenText", placement: .navigation) {
                Toggle(isOn: $config.showHiddenText) {
                    Label("Hidden Text", systemImage: config.showHiddenText ? "eye" : "eye.slash")
                }
                .toggleStyle(.button)
                .help("Toggle Show Hidden Text")
            }

            ToolbarItem(id: "login", placement: .navigation) {
                Button {
                    appState.controller.autoLogin(nil)
                } label: {
                    Label("Auto Login", systemImage: "key.fill")
                }
                .help("Auto Login")
                .disabled(!appState.isActiveTabConnected)
            }
        }
        .background(WindowAccessor { window in
            appState.controller.setupWindow(window)
        })
        .onOpenURL { url in
            appState.handleURL(url)
        }
        .alert(
            "Open External SSH Connection?",
            isPresented: Binding(
                get: { appState.pendingExternalSSHURL != nil },
                set: { isPresented in
                    if !isPresented {
                        appState.cancelPendingExternalSSHURL()
                    }
                }
            ),
            presenting: appState.pendingExternalSSHURL
        ) { _ in
            Button("Connect") {
                appState.confirmPendingExternalSSHURL()
            }
            Button("Cancel", role: .cancel) {
                appState.cancelPendingExternalSSHURL()
            }
        } message: { url in
            Text("Nally received an external request to open an SSH session to:\n\(url.absoluteString)\n\nOnly connect if you trust this destination.")
        }
        .onAppear {
            appState.openSitesWindowAction = { [openWindow] in
                openWindow(id: "sites")
            }
            appState.openMainWindowAction = { [openWindow] in
                openWindow(id: "main")
            }
        }
    }
}

private final class WindowObserverView: NSView {
    var onWindowChange: ((NSWindow) -> Void)?
    private weak var lastReportedWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window !== lastReportedWindow else { return }
        lastReportedWindow = window
        onWindowChange?(window)
    }
}

struct WindowAccessor: NSViewRepresentable {
    var callback: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowObserverView()
        view.onWindowChange = callback
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let observer = nsView as? WindowObserverView {
            observer.onWindowChange = callback
        }
    }
}
