//
//  YLController.swift
//  Nally
//
//  Created by Yung-Luen Lan on 9/11/07.
//  Copyright 2007-2026 yllan.org. All rights reserved.
//

import Foundation
import Cocoa
import Observation
import SwiftData
import os

private let controllerLogger = Logger(subsystem: "org.yllan.Nally", category: "Controller")

@MainActor
@Observable
@objc(YLController)
@objcMembers
public class YLController: NSObject, NSWindowDelegate {
    public static let encodingDidChangeNotification = Notification.Name("YLEncodingDidChangeNotification")
    public static let tabBarHeight: CGFloat = 28

    @ObservationIgnored public weak var _mainWindow: NSWindow?
    @ObservationIgnored public var _telnetView: YLView?
    @ObservationIgnored public weak var _exifController: YLExifController?
    @ObservationIgnored public weak var addressTextField: NSTextField?
    @ObservationIgnored public weak var appState: AppState?

    public var sitesList: [YLSite] = []
    public var storageErrorMessage: String?

    @ObservationIgnored public private(set) var modelContainer: ModelContainer

    @ObservationIgnored private var lastConnectionTime = Date.distantPast
    @ObservationIgnored private var lastConnectionAddress = ""
    @ObservationIgnored private var hasRestoredConnections = false
    @ObservationIgnored internal var isClosingAllTabs = false
    @ObservationIgnored private weak var configuredWindow: NSWindow?
    @ObservationIgnored private var blinkTimer: Timer?
    @ObservationIgnored private var blinkTimerInterval: TimeInterval = 0
    @ObservationIgnored private var antiIdleTimer: Timer?
    @ObservationIgnored private var credentialHydrationTask: Task<Void, Never>?

    // Serial queue ensuring Keychain reads, writes, and deletes execute strictly in FIFO order
    private static let keychainQueue = DispatchQueue(label: "org.yllan.Nally.keychain", qos: .userInitiated)

    // MARK: - Initializer & Lifecycle

    public init(modelConfiguration: ModelConfiguration? = nil) {
        let result = Self.makeModelContainer(configuration: modelConfiguration)
        self.modelContainer = result.container
        self.storageErrorMessage = result.errorMessage
        super.init()
    }

    public override convenience init() {
        self.init(modelConfiguration: nil)
    }

    public static func makeModelContainer(
        configuration: ModelConfiguration? = nil
    ) -> (container: ModelContainer, errorMessage: String?) {
        let schema = Schema(versionedSchema: YLSiteSchemaV1.self)
        let targetConfig = configuration ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            let container = try ModelContainer(
                for: schema,
                migrationPlan: YLSiteMigrationPlan.self,
                configurations: [targetConfig]
            )
            return (container, nil)
        } catch {
            controllerLogger.error("Failed to open SwiftData ModelContainer: \(error.localizedDescription, privacy: .public). Falling back to in-memory store.")
            let fallbackConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            do {
                let fallback = try ModelContainer(
                    for: schema,
                    migrationPlan: YLSiteMigrationPlan.self,
                    configurations: [fallbackConfig]
                )
                return (
                    fallback,
                    NSLocalizedString(
                        "Bookmarks storage could not be opened on disk. Changes are temporarily stored in memory for this session.",
                        comment: "SwiftData fallback banner"
                    )
                )
            } catch {
                fatalError("Unable to create in-memory SwiftData fallback ModelContainer: \(error)")
            }
        }
    }

    @MainActor
    @objc public func setupProgrammatically() {
        UserDefaults.standard.register(defaults: [
            "ConfirmOnClose": true,
            "RestoreConnection": false,
            "EnableCmdHoverPreview": true
        ])

        let globalConfig = YLLGlobalConfig.sharedInstance()

        globalConfig.onMessageCountChange = { count in
            let dockTile = NSApp.dockTile
            if count == 0 {
                dockTile.badgeLabel = nil
            } else {
                dockTile.badgeLabel = "\(count)"
            }
            dockTile.display()
        }

        globalConfig.onAppearanceChange = { [weak self] in
            self?.refreshTerminalState()
        }

        globalConfig.onLayoutChange = { [weak self] in
            self?.updateWindowAndTerminalLayout()
        }

        globalConfig.onHiddenTextChange = { [weak self] in
            guard let self = self else { return }
            self._telnetView?.refreshHiddenRegion()
            self._telnetView?.updateBackedImage()
            self._telnetView?.needsDisplay = true
        }

        globalConfig.onDetectDoubleByteChange = { [weak self] newValue in
            self?._telnetView?.frontMostConnection()?.site?.detectDoubleByte = newValue
        }

        globalConfig.onAntiIdleChange = { [weak self] _ in
            self?.updateAntiIdleTimerState()
        }

        syncSitesWithSwiftData()
        updateBlinkTimerState()
        updateAntiIdleTimerState()
    }

    public func stopTimers() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        blinkTimerInterval = 0

        antiIdleTimer?.invalidate()
        antiIdleTimer = nil

        credentialHydrationTask?.cancel()
        credentialHydrationTask = nil
    }

    public func windowChromeHeight(for window: NSWindow) -> CGFloat {
        let contentHeight = window.contentLayoutRect.height > 0
            ? window.contentLayoutRect.height
            : (window.contentView?.frame.height ?? window.frame.height)
        let titlebarHeight = window.frame.height - contentHeight
        return max(0, titlebarHeight) + Self.tabBarHeight
    }

    private func applyWindowFrame(for window: NSWindow) {
        let globalConfig = YLLGlobalConfig.sharedInstance()
        let chromeHeight = windowChromeHeight(for: window)
        var frame = window.frame
        let topLeftY = frame.origin.y + frame.size.height
        frame.size.width = globalConfig.cellWidth * CGFloat(globalConfig.column)
        frame.size.height = globalConfig.cellHeight * CGFloat(globalConfig.row) + chromeHeight
        frame.origin.y = topLeftY - frame.size.height
        window.setFrame(frame, display: true, animate: false)
    }

    internal func syncMainWindowKeyState(_ isKey: Bool) {
        if let appState {
            appState.isMainWindowKey = isKey
        } else if self === AppState.shared.controller {
            AppState.shared.isMainWindowKey = isKey
        }
    }

    @objc(setupWindow:)
    public func setupWindow(_ window: NSWindow) {
        self._mainWindow = window
        if window.delegate !== self {
            window.delegate = self
        }
        syncMainWindowKeyState(window.isKeyWindow)
        guard configuredWindow !== window else { return }
        configuredWindow = window

        window.hasShadow = true
        window.isOpaque = true
        window.toolbarStyle = .expanded
        window.layoutIfNeeded()
        window.setFrameAutosaveName("nallyMainWindowFrame")

        applyWindowFrame(for: window)
        _telnetView?.configure()
        setupAfterSwiftUI()
        updateBlinkTimerState()
        updateAntiIdleTimerState()
        if AppState.shared.focusAddressBar {
            DispatchQueue.main.async { [weak self] in
                self?.focusAddressFieldIfPending()
            }
        }
    }

    @objc public func setupAfterSwiftUI() {
        if !hasRestoredConnections && UserDefaults.standard.bool(forKey: "RestoreConnection") {
            hasRestoredConnections = true
            loadLastConnections()
        }
    }

    // MARK: - App Nap Friendly Timers & Anti-Idle

    public var isBlinkTimerActive: Bool {
        blinkTimer != nil
    }

    public var isAntiIdleTimerActive: Bool {
        antiIdleTimer != nil
    }

    public func updateBlinkTimerState() {
        guard let window = _mainWindow,
              window.occlusionState.contains(.visible),
              let tv = _telnetView,
              tv.frontMostTerminal() != nil else {
            blinkTimer?.invalidate()
            blinkTimer = nil
            blinkTimerInterval = 0
            return
        }

        let desiredInterval: TimeInterval
        let tolerance: TimeInterval
        if tv.hasBlinkCell() {
            desiredInterval = 1.0
            tolerance = 0.2
        } else if tv.frontMostConnection()?.connected == true {
            // Low-power probe while visible and connected so newly received blinking cells start promptly
            desiredInterval = 5.0
            tolerance = 2.0
        } else {
            blinkTimer?.invalidate()
            blinkTimer = nil
            blinkTimerInterval = 0
            return
        }

        if blinkTimer != nil && blinkTimerInterval == desiredInterval {
            return
        }

        blinkTimer?.invalidate()
        blinkTimerInterval = desiredInterval
        let timer = Timer.scheduledTimer(withTimeInterval: desiredInterval, repeats: true) { [weak self] timer in
            guard self != nil else {
                timer.invalidate()
                return
            }
            Task { @MainActor [weak self] in
                self?.handleBlinkTick()
            }
        }
        timer.tolerance = tolerance
        blinkTimer = timer
    }

    private func handleBlinkTick() {
        guard let window = _mainWindow,
              window.occlusionState.contains(.visible),
              let tv = _telnetView,
              tv.frontMostTerminal() != nil else {
            updateBlinkTimerState()
            return
        }

        if tv.hasBlinkCell() {
            if blinkTimerInterval != 1.0 {
                updateBlinkTimerState()
            }
            YLLGlobalConfig.sharedInstance().updateBlinkTicker()
            tv.needsDisplay = true
        } else {
            updateBlinkTimerState()
        }
    }

    public func updateAntiIdleTimerState() {
        let config = YLLGlobalConfig.sharedInstance()
        let hasConnectedTab = _telnetView?.tabViewItems.contains { $0.connection?.connected == true } ?? false
        guard config.antiIdleEnabled && hasConnectedTab else {
            antiIdleTimer?.invalidate()
            antiIdleTimer = nil
            return
        }

        if antiIdleTimer != nil {
            return
        }

        let timer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] timer in
            guard self != nil else {
                timer.invalidate()
                return
            }
            Task { @MainActor [weak self] in
                self?.performAntiIdleCheck()
            }
        }
        timer.tolerance = 5.0
        antiIdleTimer = timer
    }

    private static func iconBaseName(of image: NSImage?) -> String? {
        guard let raw = image?.name() else { return nil }
        return raw.hasSuffix(".pdf") ? String(raw.dropLast(4)) : raw
    }

    public func performAntiIdleCheck(now: Date = Date()) {
        let config = YLLGlobalConfig.sharedInstance()
        guard config.antiIdleEnabled, let tv = _telnetView else { return }
        let threshold = TimeInterval(max(30, config.antiIdleInterval))
        for item in tv.tabViewItems {
            guard let conn = item.connection, conn.connected else { continue }
            let lastTouch = conn.lastTouchDate() ?? now
            let currentIconName = Self.iconBaseName(of: conn.icon)
            if now.timeIntervalSince(lastTouch) >= threshold {
                conn.sendAntiIdlePulse()
                if currentIconName != "sleep" {
                    conn.icon = NSImage(named: "sleep.pdf")
                }
            } else if currentIconName != "message"
                        && currentIconName != "connect"
                        && currentIconName != "sleep" {
                conn.icon = NSImage(named: "connect.pdf")
            }
        }
    }

    // MARK: - Connection Management

    public func newConnection(with site: YLSite, bypassDebounce: Bool = false) {
        let now = Date()
        if !bypassDebounce && site.address == lastConnectionAddress && now.timeIntervalSince(lastConnectionTime) < 0.5 {
            controllerLogger.debug("Ignored duplicate connection request to site")
            return
        }
        lastConnectionTime = now
        lastConnectionAddress = site.address

        autoreleasepool {
            let terminal = YLTerminal()
            let connection = YLConnection.connection(withAddress: site.address)

            let emptyTab = _telnetView?.frontMostConnection() != nil && _telnetView?.frontMostTerminal() == nil

            terminal.encoding = site.encoding
            terminal.setAllDirty()
            connection.terminal = terminal
            connection.connectionName = site.name
            connection.connectionAddress = site.address
            terminal.delegate = _telnetView

            let tabItem: NSTabViewItem

            if emptyTab, let selectedItem = _telnetView?.selectedTabViewItem {
                tabItem = selectedItem
                tabItem.identifier = connection
            } else {
                tabItem = NSTabViewItem(identifier: connection)
                _telnetView?.addTabViewItem(tabItem)
            }

            tabItem.label = site.name

            _ = connection.connect(to: site)
            _telnetView?.selectTabViewItem(tabItem)

            if emptyTab, let tv = _telnetView {
                refreshTabLabelNumber(tv)
                AppState.shared.syncTabs(from: tv, updateAddressText: true)
            }

            updateBlinkTimerState()
            updateAntiIdleTimerState()
            saveLastConnectionsIfNeeded()

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let tv = self._telnetView, let window = self._mainWindow {
                    window.makeFirstResponder(tv)
                }
            }
        }
    }

    // MARK: - Appearance & Layout Refresh Helpers

    private func refreshTerminalState() {
        let config = YLLGlobalConfig.sharedInstance()
        _telnetView?._textField?.updateFontSize(config.chineseFontSize)
        _telnetView?.selectedTabViewItem?.terminal?.setAllDirty()
        _telnetView?.updateBackedImage()
        _telnetView?.needsDisplay = true
    }

    private func updateWindowAndTerminalLayout() {
        guard let window = _mainWindow else { return }
        applyWindowFrame(for: window)
        let didRedraw = _telnetView?.configure() ?? false
        if !didRedraw, let terminal = _telnetView?.selectedTabViewItem?.terminal {
            terminal.setAllDirty()
            _telnetView?.updateBackedImage()
        }
        _telnetView?.needsDisplay = true
    }

    // MARK: - Serialization (SwiftData & Keychain)

    @MainActor
    public func initSwiftData(configuration: ModelConfiguration? = nil) {
        if let configuration {
            let result = Self.makeModelContainer(configuration: configuration)
            self.modelContainer = result.container
            self.storageErrorMessage = result.errorMessage
        }
        syncSitesWithSwiftData()
    }

    private struct KeychainLookupRequest: Sendable {
        let id: UUID
        let address: String
        let account: String
    }

    private struct KeychainLookupResult: Sendable {
        let id: UUID
        let account: String?
        let password: String?
    }

    @MainActor
    private func hydrateCredentialsFromKeychain(for sites: [YLSite]) {
        let requests = sites.compactMap { site -> KeychainLookupRequest? in
            guard !site.address.isEmpty, site.password.isEmpty else { return nil }
            return KeychainLookupRequest(id: site.id, address: site.address, account: site.account)
        }
        guard !requests.isEmpty else { return }

        credentialHydrationTask?.cancel()
        credentialHydrationTask = Task { @MainActor [weak self] in
            let results: [KeychainLookupResult] = await withCheckedContinuation { continuation in
                Self.keychainQueue.async {
                    let loaded = requests.map { req -> KeychainLookupResult in
                        if !req.account.isEmpty {
                            let pw = YLKeychain.password(forService: req.address, account: req.account)
                            return KeychainLookupResult(id: req.id, account: nil, password: pw)
                        } else if let accounts = YLKeychain.accounts(forService: req.address),
                                  let acct = accounts.last?["acct"] as? String,
                                  let pw = YLKeychain.password(forService: req.address, account: acct) {
                            return KeychainLookupResult(id: req.id, account: acct, password: pw)
                        }
                        return KeychainLookupResult(id: req.id, account: nil, password: nil)
                    }
                    continuation.resume(returning: loaded)
                }
            }

            guard let self, !Task.isCancelled else { return }
            let sitesByID = Dictionary(uniqueKeysWithValues: self.sitesList.map { ($0.id, $0) })
            for res in results {
                guard let site = sitesByID[res.id], site.password.isEmpty else { continue }
                if let acct = res.account, site.account.isEmpty {
                    site.account = acct
                }
                if let pw = res.password {
                    site.password = pw
                }
            }
        }
    }

    @MainActor
    private func populateCredentialsSynchronously(for site: YLSite) {
        guard !site.address.isEmpty else { return }
        if !site.account.isEmpty {
            if let password = YLKeychain.password(forService: site.address, account: site.account) {
                site.password = password
            }
        } else if let accounts = YLKeychain.accounts(forService: site.address),
                  let account = accounts.last?["acct"] as? String,
                  let password = YLKeychain.password(forService: site.address, account: account) {
            site.account = account
            site.password = password
        }
    }

    @MainActor
    @discardableResult
    public func saveSiteCredentials(
        for site: YLSite,
        oldAddress: String,
        oldAccount: String
    ) -> Bool {
        guard !site.isDeleted, site.modelContext != nil else { return false }
        updateKeychainCredentials(
            oldAddress: oldAddress,
            oldAccount: oldAccount,
            newAddress: site.address,
            newAccount: site.account,
            newPassword: site.password
        )
        return true
    }

    @MainActor
    public func updateKeychainCredentials(
        oldAddress: String,
        oldAccount: String,
        newAddress: String,
        newAccount: String,
        newPassword: String
    ) {
        let trimmedOldAddr = oldAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOldAcct = oldAccount.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNewAddr = newAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNewAcct = newAccount.trimmingCharacters(in: .whitespacesAndNewlines)

        Self.keychainQueue.async {
            let credentialsMoved = trimmedOldAddr != trimmedNewAddr || trimmedOldAcct != trimmedNewAcct
            if !trimmedOldAddr.isEmpty && !trimmedOldAcct.isEmpty && (credentialsMoved || newPassword.isEmpty) {
                YLKeychain.deletePassword(forService: trimmedOldAddr, account: trimmedOldAcct)
            }

            guard !trimmedNewAddr.isEmpty && !trimmedNewAcct.isEmpty else { return }
            if newPassword.isEmpty {
                YLKeychain.deletePassword(forService: trimmedNewAddr, account: trimmedNewAcct)
            } else {
                do {
                    try YLKeychain.setPassword(newPassword, forService: trimmedNewAddr, account: trimmedNewAcct)
                } catch {
                    controllerLogger.error("Failed to save Keychain credential: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    @MainActor
    public func deleteKeychainCredentials(address: String, account: String) {
        let trimmedAddr = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAcct = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddr.isEmpty && !trimmedAcct.isEmpty else { return }
        Self.keychainQueue.async {
            YLKeychain.deletePassword(forService: trimmedAddr, account: trimmedAcct)
        }
    }

    internal func waitForPendingKeychainOperations() async {
        await withCheckedContinuation { continuation in
            Self.keychainQueue.async {
                continuation.resume()
            }
        }
    }

    @MainActor
    public func refreshSitesList() {
        let context = modelContainer.mainContext
        do {
            let descriptor = FetchDescriptor<YLSite>()
            let fetched = try context.fetch(descriptor).sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            self.sitesList = fetched
        } catch {
            controllerLogger.error("Failed to fetch sites from SwiftData: \(error.localizedDescription, privacy: .public)")
        }
    }

    @MainActor
    public func syncSitesWithSwiftData() {
        let context = modelContainer.mainContext
        do {
            let descriptor = FetchDescriptor<YLSite>()
            var fetched = try context.fetch(descriptor).sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }

            if fetched.isEmpty {
                let legacySites = loadLegacyUserDefaultsSites()
                if !legacySites.isEmpty {
                    for site in legacySites {
                        context.insert(site)
                    }
                    try context.save()
                    fetched = try context.fetch(descriptor).sorted {
                        $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    }
                } else {
                    let defaultSite = YLSite(
                        name: "PTT 批踢踢實業坊",
                        address: "ptt.cc",
                        encoding: .YLBig5Encoding,
                        ansiColorKey: .YLCtrlUANSIColorKey,
                        detectDoubleByte: true
                    )
                    context.insert(defaultSite)
                    try context.save()
                    fetched = [defaultSite]
                }
            }

            self.sitesList = fetched
            hydrateCredentialsFromKeychain(for: fetched)
        } catch {
            controllerLogger.error("SwiftData sync error: \(error.localizedDescription, privacy: .public)")
            self.sitesList = loadLegacyUserDefaultsSites()
        }
    }

    @MainActor
    private func loadLegacyUserDefaultsSites() -> [YLSite] {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "SitesCodable") {
            do {
                return try JSONDecoder().decode([YLSite].self, from: data)
            } catch {
                controllerLogger.error("Failed to decode legacy SitesCodable: \(error.localizedDescription, privacy: .public)")
            }
        } else if let dictionaries = defaults.array(forKey: "Sites") as? [[String: Any]] {
            return dictionaries.map { YLSite.site(withDictionary: $0) }
        }
        return []
    }

    @MainActor
    @objc public func loadSites() {
        syncSitesWithSwiftData()
    }

    @MainActor
    @objc public func saveSites() {
        let context = modelContainer.mainContext
        do {
            try context.save()
        } catch {
            controllerLogger.error("Failed to save SwiftData context: \(error.localizedDescription, privacy: .public)")
        }
        refreshSitesList()
    }

    @objc public func loadLastConnections() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "LastConnectionsCodable") {
            do {
                let decodedSites = try JSONDecoder().decode([YLSite].self, from: data)
                for site in decodedSites {
                    populateCredentialsSynchronously(for: site)
                    newConnection(with: site, bypassDebounce: true)
                }
            } catch {
                controllerLogger.error("Failed to decode LastConnectionsCodable: \(error.localizedDescription, privacy: .public)")
            }
        } else if let dictionaries = defaults.array(forKey: "LastConnections") as? [[String: Any]] {
            for siteDict in dictionaries {
                let site = YLSite.site(withDictionary: siteDict)
                populateCredentialsSynchronously(for: site)
                newConnection(with: site, bypassDebounce: true)
            }
        }
    }

    public func saveLastConnectionsIfNeeded() {
        guard !isClosingAllTabs, UserDefaults.standard.bool(forKey: "RestoreConnection") else { return }
        saveLastConnections()
    }

    @objc public func saveLastConnections() {
        guard let tv = _telnetView else { return }
        let tabNumber = tv.numberOfTabViewItems
        var lastConnectedSites: [YLSite] = []
        for i in 0..<tabNumber {
            if let connection = tv.tabViewItem(at: i).connection, connection.terminal != nil {
                if let site = connection.site {
                    lastConnectedSites.append(site)
                }
            }
        }
        do {
            let encodedData = try JSONEncoder().encode(lastConnectedSites)
            UserDefaults.standard.set(encodedData, forKey: "LastConnectionsCodable")
        } catch {
            controllerLogger.error("Failed to encode LastConnectionsCodable: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Accessors

    @objc public func exifController() -> YLExifController? {
        return _exifController
    }

    @objc public func telnetView() -> Any? {
        return _telnetView
    }
}
