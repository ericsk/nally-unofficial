import Testing
import Foundation
import SwiftUI
import SwiftData
@testable import Nally

@Suite("App UI State & MenuBar Integration Tests", .serialized)
@MainActor
struct AppUIStateTests {

    @Test("AppState Initialization and Focus Flags")
    @MainActor
    func testAppStateDefaults() {
        let appState = AppState.shared
        #expect(appState.focusAddressBar == false)
        #expect(appState.hasTabs == !appState.tabs.isEmpty)
    }

    @Test("AppTheme Preferred ColorScheme Mapping")
    func testAppThemeColorSchemeMapping() {
        #expect(AppTheme.system.colorScheme == nil)
        #expect(AppTheme.light.colorScheme == .light)
        #expect(AppTheme.dark.colorScheme == .dark)
    }

    @Test("Quick Connect Sites Protocol Detection")
    func testProtocolBadgeDetection() {
        let telnetSite = YLSite(name: "PTT", address: "ptt.cc")
        let sshSite = YLSite(name: "BS2 SSH", address: "ssh://bs2.to")

        #expect(!telnetSite.address.lowercased().hasPrefix("ssh://"))
        #expect(sshSite.address.lowercased().hasPrefix("ssh://"))
    }

    @Test("ShowMenuBarExtra Preference Key Persistence")
    func testShowMenuBarExtraPreference() {
        let key = "TestShowMenuBarExtra"
        UserDefaults.standard.set(false, forKey: key)
        #expect(UserDefaults.standard.bool(forKey: key) == false)

        UserDefaults.standard.set(true, forKey: key)
        #expect(UserDefaults.standard.bool(forKey: key) == true)

        UserDefaults.standard.removeObject(forKey: key)
    }

    @Test("Controller setEncoding and Notification Synchronization")
    func testControllerSetEncoding() {
        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        controller._telnetView = view
        view.delegate = controller

        let conn = YLConnection()
        let term = YLTerminal()
        term.encoding = .YLBig5Encoding
        conn.terminal = term

        let tabItem = NSTabViewItem(identifier: conn)
        view.addTabViewItem(tabItem)
        view.selectTabViewItem(tabItem)

        var notifiedEncoding: YLEncoding?
        let cancellable = NotificationCenter.default.publisher(for: YLController.encodingDidChangeNotification, object: term)
            .sink { notification in
                if let t = notification.object as? YLTerminal {
                    notifiedEncoding = t.encoding
                }
            }

        // 1. Change via direct Swift API
        controller.setEncoding(.YLGBKEncoding)
        #expect(term.encoding == .YLGBKEncoding)
        #expect(notifiedEncoding == .YLGBKEncoding)
        #expect(AppState.shared.activeTabEncoding == .YLGBKEncoding)

        // 2. Change via NSMenuItem tag
        let menuItem = NSMenuItem()
        menuItem.tag = Int(YLEncoding.YLBig5Encoding.rawValue)
        controller.setEncodingAction(menuItem)
        #expect(term.encoding == .YLBig5Encoding)
        #expect(notifiedEncoding == .YLBig5Encoding)

        cancellable.cancel()
    }

    @Test("Controller DetectDoubleByte and ShowHiddenText Modern Actions")
    func testControllerFlagsActions() {
        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        controller._telnetView = view

        let conn = YLConnection()
        let site = YLSite()
        site.detectDoubleByte = false
        conn.site = site

        let tabItem = NSTabViewItem(identifier: conn)
        view.addTabViewItem(tabItem)
        view.selectTabViewItem(tabItem)

        // Test setDetectDoubleByte
        controller.setDetectDoubleByte(true)
        #expect(site.detectDoubleByte == true)
        controller.setDetectDoubleByte(false)
        #expect(site.detectDoubleByte == false)

        // Test setShowHiddenText
        let globalConfig = YLLGlobalConfig.sharedInstance()
        let savedHidden = globalConfig.showHiddenText
        defer { globalConfig.showHiddenText = savedHidden }
        controller.setShowHiddenText(true)
        #expect(globalConfig.showHiddenText == true)
        controller.setShowHiddenText(false)
        #expect(globalConfig.showHiddenText == false)
    }

    @Test("YLView Tab Selection Change Notification Posting")
    func testTabSelectionDidChangeNotification() {
        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let item1 = NSTabViewItem(identifier: YLConnection())
        let item2 = NSTabViewItem(identifier: YLConnection())
        view.addTabViewItem(item1)
        view.addTabViewItem(item2)

        var notificationCount = 0
        let cancellable = NotificationCenter.default.publisher(for: YLView.tabSelectionDidChangeNotification)
            .sink { _ in
                notificationCount += 1
            }

        view.selectTabViewItem(item2)
        #expect(view.selectedTabViewItem == item2)
        #expect(notificationCount >= 1)

        view.selectTabViewItem(item1)
        #expect(view.selectedTabViewItem == item1)
        #expect(notificationCount >= 2)

        cancellable.cancel()
    }

    @Test("YLView Non-Blocking Paste Streaming and Cancellation")
    func testNonBlockingPasteStreaming() async {
        class MockChunkedConnection: YLConnection {
            var sentChunks: [Data] = []
            override func sendData(_ msg: Data) {
                sentChunks.append(msg)
            }
        }

        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let mockConn = MockChunkedConnection()
        mockConn.connected = true
        let tabItem = NSTabViewItem(identifier: mockConn)
        view.addTabViewItem(tabItem)
        view.selectTabViewItem(tabItem)

        // 1. Small payload sent immediately
        let smallData = "Hello".data(using: .utf8)!
        view.sendDataChunked(smallData, to: mockConn, microsecondDelay: 100)
        #expect(mockConn.sentChunks.count == 1)
        #expect(view.activePasteTask == nil)

        // 2. Large payload creates asynchronous task without blocking
        mockConn.sentChunks.removeAll()
        let largeData = Data(repeating: 0x41, count: 256)
        view.sendDataChunked(largeData, to: mockConn, microsecondDelay: 50)
        #expect(view.activePasteTask != nil)

        // 3. Cancel paste terminates the task
        view.cancelCurrentPaste()
        #expect(view.activePasteTask == nil)

        // 4. Esc key cancelOperation aborts ongoing paste
        view.sendDataChunked(largeData, to: mockConn, microsecondDelay: 50)
        #expect(view.activePasteTask != nil)
        view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(view.activePasteTask == nil)
    }

    @Test("YLView Backing Properties Change & Disconnection Preserve Screen Content")
    func testBackingPropertiesAndDisconnectRedrawPreservesContent() {
        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let conn = YLConnection()
        let term = YLTerminal()
        conn.terminal = term
        conn.connected = true

        let tabItem = NSTabViewItem(identifier: conn)
        view.addTabViewItem(tabItem)
        view.selectTabViewItem(tabItem)

        let sample = "Hello Nally Terminal".data(using: .ascii)!
        term.feedData(sample, connection: conn)
        view.updateBackedImage()

        #expect(term.isRowDirty(0) == false)
        #expect(view._backedImageCG != nil)

        view.viewDidChangeBackingProperties()

        #expect(view._backedImageCG != nil)
        #expect(term.isRowDirty(0) == false)

        conn.connected = false
        view.selectAll(nil)
        #expect(view._selectionLength > 0)
        #expect(view.selectedPlainString()?.contains("Hello Nally Terminal") == true)
    }

    @Test("Address Bar Focus Triggered by OpenLocation and NewTab")
    func testAddressBarFocusFromControllerActions() {
        let appState = AppState.shared
        let savedAddress = appState.addressText
        defer {
            appState.addressText = savedAddress
            appState.focusAddressBar = false
        }

        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        controller._telnetView = view

        appState.focusAddressBar = false
        controller.openLocation(nil)
        #expect(appState.focusAddressBar == true)

        appState.focusAddressBar = false
        appState.addressText = "ptt.cc"
        controller.newTab(nil)
        #expect(appState.focusAddressBar == true)
        #expect(appState.addressText == "")
    }

    @Test("Address Bar Direct Weak Reference Focus & Escape Return to Terminal")
    func testAddressFieldDirectFocusAndTerminalReturn() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
        let addressField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
        addressField.placeholderString = "Go to this address"
        let terminalView = YLView(frame: NSRect(x: 0, y: 30, width: 800, height: 570))
        container.addSubview(addressField)
        container.addSubview(terminalView)
        window.contentView = container

        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        controller._mainWindow = window
        controller._telnetView = terminalView
        controller.addressTextField = addressField

        #expect(controller.focusAddressField() == true)
        let responder = window.firstResponder
        #expect(responder === addressField || (responder as? NSText)?.delegate === addressField)

        // Escape helper returns focus cleanly back to terminal view
        controller.focusTerminalView()
        #expect(window.firstResponder === terminalView)
    }

    @Test("Background Tab State Sync Does Not Overwrite User Address Bar Input")
    func testBackgroundSyncPreservesAddressBarInput() {
        let appState = AppState.shared
        let savedAddress = appState.addressText
        defer { appState.addressText = savedAddress }

        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let conn = YLConnection()
        conn.connectionAddress = "ptt.cc"
        conn.terminal = YLTerminal()
        let item = NSTabViewItem(identifier: conn)
        view.addTabViewItem(item)
        view.selectTabViewItem(item)

        // Initial selection sync sets addressText
        appState.syncTabs(from: view, updateAddressText: true)
        #expect(appState.addressText == "ptt.cc")

        // User starts typing a new address in the toolbar
        appState.addressText = "ssh://bbsu@ptt.cc"

        // Background notification triggers syncTabs(from:updateAddressText: false) on same selected tab
        appState.syncTabs(from: view, updateAddressText: false)
        #expect(appState.addressText == "ssh://bbsu@ptt.cc")
    }

    @Test("Empty Address Guard & Exact Normalized Site Matching Without Credential Leaks")
    func testEmptyAddressGuardAndExactSiteMatching() {
        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        let savedTelnetSite = YLSite(
            name: "PTT",
            address: "ptt.cc",
            account: "alice",
            password: "secret-password",
            encoding: .YLBig5Encoding
        )
        let savedSSHSite = YLSite(
            name: "PTT SSH",
            address: "ssh://bbsu@ptt.cc",
            account: "bob",
            password: "ssh-password",
            encoding: .YLUTF8Encoding
        )
        controller.sitesList = [savedTelnetSite, savedSSHSite]

        // 1. Empty / whitespace input must NOT create a site or tab
        #expect(controller.resolveSite(forAddressString: "") == nil)
        #expect(controller.resolveSite(forAddressString: "   \t\n  ") == nil)
        #expect(controller.connect(toAddressString: "   ") == "")

        // 2. Exact case-insensitive host & scheme match works
        let exactUpper = controller.resolveSite(forAddressString: "PTT.CC")
        #expect(exactUpper?.account == "alice")
        #expect(exactUpper?.password == "secret-password")

        let exactTelnetScheme = controller.resolveSite(forAddressString: "telnet://ptt.cc/")
        #expect(exactTelnetScheme?.account == "alice")

        // 3. Exact case-insensitive bookmark name match works
        let exactBookmarkName = controller.resolveSite(forAddressString: "ptt")
        #expect(exactBookmarkName?.address == "ptt.cc")
        #expect(exactBookmarkName?.account == "alice")

        // 4. Substring-spoofed host MUST NOT inherit saved credentials
        let spoofedHost = controller.resolveSite(forAddressString: "evil-ptt.cc")
        #expect(spoofedHost?.address == "evil-ptt.cc")
        #expect(spoofedHost?.account == "")
        #expect(spoofedHost?.password == "")

        // 5. Scheme mismatch (ssh://ptt.cc vs saved telnet ptt.cc) MUST NOT inherit telnet credentials
        let schemeMismatch = controller.resolveSite(forAddressString: "ssh://ptt.cc")
        #expect(schemeMismatch?.address == "ssh://ptt.cc")
        #expect(schemeMismatch?.account == "")
        #expect(schemeMismatch?.password == "")
    }

    @Test("External ssh:// URL Requires Explicit Confirmation Before Connecting")
    func testExternalSSHURLRequiresConfirmation() {
        let appState = AppState.shared
        defer { appState.cancelPendingExternalSSHURL() }

        let sshURL = URL(string: "ssh://bbsu@ptt.cc")!
        appState.handleURL(sshURL)
        #expect(appState.pendingExternalSSHURL == sshURL)

        appState.cancelPendingExternalSSHURL()
        #expect(appState.pendingExternalSSHURL == nil)
    }

    @Test("NallyAppDelegate Forwards Termination and Reopen Lifecycle to Controller")
    func testAppDelegateLifecycleForwarding() {
        let savedConfirm = UserDefaults.standard.object(forKey: "ConfirmOnClose")
        let savedRestore = UserDefaults.standard.object(forKey: "RestoreConnection")
        let savedLastConn = UserDefaults.standard.object(forKey: "LastConnectionsCodable")
        defer {
            if let savedConfirm { UserDefaults.standard.set(savedConfirm, forKey: "ConfirmOnClose") }
            else { UserDefaults.standard.removeObject(forKey: "ConfirmOnClose") }
            if let savedRestore { UserDefaults.standard.set(savedRestore, forKey: "RestoreConnection") }
            else { UserDefaults.standard.removeObject(forKey: "RestoreConnection") }
            if let savedLastConn { UserDefaults.standard.set(savedLastConn, forKey: "LastConnectionsCodable") }
            else { UserDefaults.standard.removeObject(forKey: "LastConnectionsCodable") }
        }

        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        controller._telnetView = view

        let conn = YLConnection()
        conn.terminal = YLTerminal()
        conn.site = YLSite(name: "SavedPTT", address: "ptt.cc")
        conn.connected = false
        view.addTabViewItem(NSTabViewItem(identifier: conn))

        let delegate = NallyAppDelegate()
        delegate.controller = controller

        // Enable RestoreConnection and test termination forwarding saves sessions
        UserDefaults.standard.set(true, forKey: "RestoreConnection")
        UserDefaults.standard.set(false, forKey: "ConfirmOnClose")
        UserDefaults.standard.removeObject(forKey: "LastConnectionsCodable")

        let reply = delegate.applicationShouldTerminate(NSApp)
        #expect(reply == .terminateNow)

        let savedData = UserDefaults.standard.data(forKey: "LastConnectionsCodable")
        #expect(savedData != nil)
        let decoded = try? JSONDecoder().decode([YLSite].self, from: savedData ?? Data())
        #expect(decoded?.first?.address == "ptt.cc")

        // Test reopen forwarding brings main window forward
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        controller._mainWindow = window
        let shouldReopenDefault = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        #expect(shouldReopenDefault == false)
    }

    @Test("Type-Safe NSTabViewItem and TabInfo Connection Accessors")
    func testTypeSafeTabViewItemConnectionAndTerminal() {
        let conn = YLConnection()
        let term = YLTerminal()
        conn.terminal = term

        let item = NSTabViewItem()
        item.connection = conn
        #expect(item.connection === conn)
        #expect(item.terminal === term)

        let tabInfo = TabInfo(label: "1. PTT", icon: nil, isSelected: true, tabItem: item)
        #expect(tabInfo.connection === conn)
        #expect(tabInfo.terminal === term)
    }

    @Test("YLLGlobalConfig Color Change Refreshes CoreText Attributes and Appearance Callback")
    func testGlobalConfigColorChangeRefreshesCoreTextAttributes() {
        let config = YLLGlobalConfig.sharedInstance()
        let originalRed = config.colorRed
        defer {
            config.colorRed = originalRed
            config.flushPendingColorSaves()
        }

        var appearanceCallbackCount = 0
        let prevCallback = config.onAppearanceChange
        config.onAppearanceChange = {
            appearanceCallbackCount += 1
            prevCallback?()
        }
        defer { config.onAppearanceChange = prevCallback }

        let customRed = NSColor(calibratedRed: 0.91, green: 0.12, blue: 0.23, alpha: 1.0)
        config.colorRed = customRed
        #expect(appearanceCallbackCount == 1)

        let dict = config.chineseAttribute(withHilite: 0, index: 1) as? [String: Any]
        let attrColor = dict?[kCTForegroundColorAttributeName as String]
        #expect(attrColor != nil)
        let cgColor = attrColor as! CGColor
        #expect(cgColor == config.colorAtIndex(1, hilite: false).cgColor)
    }

    @Test("Controller Disconnect Keeps Tab Open While Closing Active Connection")
    func testControllerDisconnectKeepsTab() {
        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        controller._telnetView = view

        class DisconnectMockConnection: YLConnection {
            var closeCalled = false
            override func close() {
                closeCalled = true
                connected = false
            }
        }

        let conn = DisconnectMockConnection()
        conn.terminal = YLTerminal()
        conn.connected = true
        let item = NSTabViewItem(identifier: conn)
        view.addTabViewItem(item)
        view.selectTabViewItem(item)

        controller.disconnect(nil)
        #expect(conn.closeCalled == true)
        #expect(conn.connected == false)
        #expect(view.numberOfTabViewItems == 1)
    }

    @Test("YLLGlobalConfig Dynamic Zoom and Reset")
    func testGlobalConfigZoomAndReset() {
        let config = YLLGlobalConfig.sharedInstance()
        let savedWidth = config.cellWidth
        let savedHeight = config.cellHeight
        defer { config.applyCellSize(width: savedWidth, height: savedHeight) }

        config.resetZoom()
        #expect(config.cellWidth == 12.0)
        #expect(config.cellHeight == 24.0)
        #expect(config.chineseFontSize == 22.0)
        #expect(config.englishFontSize == 18.0)

        config.zoomIn()
        #expect(config.cellWidth == 13.0)
        #expect(config.cellHeight == 26.0)
        #expect(config.chineseFontSize > 22.0)
        #expect(config.englishFontSize > 18.0)

        config.zoomOut()
        #expect(config.cellWidth == 12.0)
        #expect(config.cellHeight == 24.0)

        config.resetZoom()
    }

    @Test("Anti-Idle Keep-Alive Pulse Dispatch and Sleep Icon Stability")
    func testAntiIdlePulseDispatchAndSleepIconStability() {
        class AntiIdleMockConnection: YLConnection {
            var sentBytesLog: [[UInt8]] = []
            override func sendBytes(_ msg: UnsafePointer<UInt8>, length: Int) {
                let slice = Array(UnsafeBufferPointer(start: msg, count: length))
                sentBytesLog.append(slice)
                lastTouchDateValue = Date()
            }
        }

        let config = YLLGlobalConfig.sharedInstance()
        let savedEnabled = config.antiIdleEnabled
        let savedInterval = config.antiIdleInterval
        defer {
            config.antiIdleEnabled = savedEnabled
            config.antiIdleInterval = savedInterval
        }

        config.antiIdleEnabled = true
        config.antiIdleInterval = 120

        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        controller._telnetView = view

        let conn = AntiIdleMockConnection()
        conn.terminal = YLTerminal()
        conn.connected = true
        let baseDate = Date()
        conn.lastTouchDateValue = baseDate

        let tabItem = NSTabViewItem(identifier: conn)
        view.addTabViewItem(tabItem)

        // 60s elapsed (< 120s): should NOT send keep-alive
        controller.performAntiIdleCheck(now: baseDate.addingTimeInterval(60))
        #expect(conn.sentBytesLog.isEmpty)

        // 125s elapsed (>= 120s): should send single NUL (0x00) keep-alive pulse and set sleep icon
        controller.performAntiIdleCheck(now: baseDate.addingTimeInterval(125))
        #expect(conn.sentBytesLog == [[0x00]])
        let iconAfterPulse = conn.icon?.name()
        #expect(iconAfterPulse == "sleep" || iconAfterPulse == "sleep.pdf")

        // Immediate subsequent check (1s later, while lastTouchDateValue was just updated by pulse):
        // MUST preserve sleep icon without flickering back to connect icon
        controller.performAntiIdleCheck(now: Date().addingTimeInterval(1))
        let iconAfterNextTick = conn.icon?.name()
        #expect(iconAfterNextTick == "sleep" || iconAfterNextTick == "sleep.pdf")
    }

    @Test("Blink and Anti-Idle Timers Stay Inactive When No Tabs Exist")
    func testTimersIdleWhenNoTabs() {
        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        controller._telnetView = view

        controller.updateBlinkTimerState()
        controller.updateAntiIdleTimerState()
        #expect(controller.isBlinkTimerActive == false)
        #expect(controller.isAntiIdleTimerActive == false)
        controller.stopTimers()
    }

    @Test("Trackpad/Mouse Wheel Scroll Steps and UTF-8 Single-Step Forward Delete")
    func testScrollStepsAndUTF8DeleteBehavior() {
        class InputMockConnection: YLConnection {
            var sentPayloads: [[UInt8]] = []
            override func sendBytes(_ msg: UnsafePointer<UInt8>, length: Int) {
                sentPayloads.append(Array(UnsafeBufferPointer(start: msg, count: length)))
            }
        }

        let view = YLView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let conn = InputMockConnection()
        let term = YLTerminal()
        term.encoding = .YLUTF8Encoding
        let site = YLSite()
        site.encoding = .YLUTF8Encoding
        site.detectDoubleByte = true
        conn.site = site
        conn.terminal = term
        conn.connected = true

        let item = NSTabViewItem(identifier: conn)
        view.addTabViewItem(item)
        view.selectTabViewItem(item)

        // 1. Scroll up 2 steps -> two Up-Arrow sequences (\eOA\eOA)
        view.handleScrollSteps(2, on: conn)
        #expect(conn.sentPayloads.last == [0x1B, 0x4F, 0x41, 0x1B, 0x4F, 0x41])

        // 2. Scroll down 1 step -> one Down-Arrow sequence (\eOB)
        view.handleScrollSteps(-1, on: conn)
        #expect(conn.sentPayloads.last == [0x1B, 0x4F, 0x42])

        // 3. UTF-8 forward delete over a 2-column CJK char sends 1 delete sequence (4 bytes), NOT 2 (8 bytes)
        conn.sentPayloads.removeAll()
        term.feedData(Data("批".utf8), connection: conn)
        term.cursorColumn = 0
        view.doCommand(by: #selector(NSResponder.deleteForward(_:)))
        #expect(conn.sentPayloads.last == [0x1B, 0x5B, 0x33, 0x7E])
    }

    @Test("Reopened Window Honors Pending focusAddressBar When AddressBarTextField Attaches")
    func testReopenedWindowHonorsPendingAddressBarFocus() async throws {
        let appState = AppState.shared
        defer { appState.focusAddressBar = false }

        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        controller.addressTextField = nil
        appState.focusAddressBar = false

        // Trigger focus request while no window/address field is mounted (closed main window)
        controller.openLocation(nil)
        #expect(appState.focusAddressBar == true)
        #expect(controller.focusAddressField() == false)

        // Simulate a newly reopened window mounting FocusableAddressTextField with production handler
        let field = FocusableAddressTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
        AddressBarTextField.attachWindowFocusHandler(to: field, controller: controller)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = container
        container.addSubview(field)

        // Allow the dispatched main-queue focus call to run
        try await Task.sleep(for: .milliseconds(50))

        #expect(appState.focusAddressBar == false)
        let responder = window.firstResponder
        #expect(responder === field || (responder as? NSText)?.delegate === field)
    }

    @Test("Font Panel Appearance Change Syncs MarkedTextView Font Size & Layout Resize Renders Once")
    func testMarkedTextFontSyncAndConfigureRedrawFlag() {
        let config = YLLGlobalConfig.sharedInstance()
        let savedChineseFontName = config.chineseFontName
        let savedChineseFontSize = config.chineseFontSize
        let savedWidth = config.cellWidth
        let savedHeight = config.cellHeight
        let prevMessageCount = config.onMessageCountChange
        let prevAppearance = config.onAppearanceChange
        let prevLayout = config.onLayoutChange
        let prevHidden = config.onHiddenTextChange
        let prevDoubleByte = config.onDetectDoubleByteChange
        let prevAntiIdle = config.onAntiIdleChange

        let controller = YLController(modelConfiguration: ModelConfiguration(isStoredInMemoryOnly: true))
        defer {
            controller.stopTimers()
            config.onMessageCountChange = prevMessageCount
            config.onAppearanceChange = prevAppearance
            config.onLayoutChange = prevLayout
            config.onHiddenTextChange = prevHidden
            config.onDetectDoubleByteChange = prevDoubleByte
            config.onAntiIdleChange = prevAntiIdle
            config.applyCellSize(width: savedWidth, height: savedHeight)
            config.setFont(chinese: true, name: savedChineseFontName, size: savedChineseFontSize)
        }

        let view = YLView(frame: NSRect(x: 0, y: 0, width: 960, height: 576))
        let marked = YLMarkedTextView(frame: .zero)
        view._textField = marked
        view.addSubview(marked)
        controller._telnetView = view
        controller.setupProgrammatically()

        let conn = YLConnection()
        let term = YLTerminal()
        conn.terminal = term
        term.delegate = view
        let tabItem = NSTabViewItem(identifier: conn)
        view.addTabViewItem(tabItem)
        view.selectTabViewItem(tabItem)
        view.updateBackedImage()

        // 1. Font Panel / chineseFontSize update via onAppearanceChange syncs YLMarkedTextView
        let targetFontSize: CGFloat = 28.0
        config.setFont(chinese: true, name: savedChineseFontName, size: targetFontSize)
        #expect(abs(marked.defaultFont.pointSize - targetFontSize) < 0.25)

        // 2. configure() reports true when cell geometry changed (recreated backing stores) and false when unchanged
        config.applyCellSize(width: 14.0, height: 28.0)
        // Since controller._mainWindow is nil, onLayoutChange didn't configure yet: calling configure() now recreates & redraws
        let didRedrawOnResize = view.configure()
        #expect(didRedrawOnResize == true)
        #expect(term.hasAnyDirtyRow == false)

        // Second configure() with unchanged dimensions and clean terminal must NOT redraw again
        let didRedrawWhenUnchanged = view.configure()
        #expect(didRedrawWhenUnchanged == false)
    }
}
