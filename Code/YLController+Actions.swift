import Cocoa
import SwiftUI

extension YLController {
    // MARK: - Actions

    public func setDetectDoubleByte(_ ddb: Bool) {
        _telnetView?.frontMostConnection()?.site?.detectDoubleByte = ddb
    }

    @objc(setEncodingWithEncoding:)
    public func setEncoding(_ encoding: YLEncoding) {
        guard let term = _telnetView?.frontMostTerminal() else { return }
        guard term.encoding != encoding else { return }
        term.encoding = encoding
        term.setAllDirty()
        _telnetView?.updateBackedImage()
        _telnetView?.needsDisplay = true
        AppState.shared.activeTabEncoding = encoding
        NotificationCenter.default.post(name: YLController.encodingDidChangeNotification, object: term)
    }

    @IBAction
    @objc(setEncoding:)
    public func setEncodingAction(_ sender: Any?) {
        if let enc = sender as? YLEncoding {
            setEncoding(enc)
            return
        }
        if let menuItem = sender as? NSMenuItem {
            if let enc = YLEncoding(rawValue: UInt16(menuItem.tag)) {
                setEncoding(enc)
                return
            }
        }
    }

    @IBAction public func newTab(_ sender: Any?) {
        let connection = YLConnection()
        connection.connectionAddress = ""
        connection.connectionName = ""
        let tabItem = NSTabViewItem(identifier: connection)
        _telnetView?.addTabViewItem(tabItem)
        _telnetView?.selectTabViewItem(tabItem)

        let s = YLSite()
        s.encoding = YLLGlobalConfig.sharedInstance().defaultEncoding
        s.detectDoubleByte = YLLGlobalConfig.sharedInstance().detectDoubleByte
        connection.site = s

        if let window = _mainWindow {
            window.makeKeyAndOrderFront(self)
        }
        _telnetView?.resignFirstResponder()
        AppState.shared.addressText = ""
        requestAddressFieldFocus()
    }

    /// Normalizes a BBS address string into protocol + lowercase host/path for exact site matching.
    public static func normalizedAddress(_ raw: String) -> (isSSH: Bool, normalizedTarget: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let isSSH: Bool
        var remainder: String

        if lower.hasPrefix("ssh://") {
            isSSH = true
            remainder = String(lower.dropFirst(6))
        } else if lower.hasPrefix("telnet://") {
            isSSH = false
            remainder = String(lower.dropFirst(9))
        } else if lower.hasPrefix("bbs://") {
            isSSH = false
            remainder = String(lower.dropFirst(6))
        } else {
            isSSH = false
            remainder = lower
        }

        while remainder.hasSuffix("/") {
            remainder.removeLast()
        }
        return (isSSH, remainder)
    }

    /// Resolves an input address or bookmark name against saved sites using exact normalized
    /// host/scheme matching or exact case-insensitive bookmark name matching (never substring match,
    /// preventing credential leaks across similar domains).
    public func resolveSite(forAddressString addressString: String) -> YLSite? {
        let trimmed = addressString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let target = Self.normalizedAddress(trimmed)
        guard !target.normalizedTarget.isEmpty else { return nil }

        // 1. Exact normalized protocol + address match (case-insensitive)
        if let exactAddressMatch = sitesList.first(where: { site in
            let saved = Self.normalizedAddress(site.address)
            return saved.isSSH == target.isSSH && saved.normalizedTarget == target.normalizedTarget
        }) {
            return exactAddressMatch.copySite()
        }

        // 2. Exact case-insensitive bookmark name match
        if let exactNameMatch = sitesList.first(where: {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return exactNameMatch.copySite()
        }

        // 3. Unmatched address: construct fresh site without copying saved credentials
        let displayName: String
        let lower = trimmed.lowercased()
        if lower.hasPrefix("telnet://") {
            displayName = String(trimmed.dropFirst(9))
        } else if lower.hasPrefix("bbs://") {
            displayName = String(trimmed.dropFirst(6))
        } else {
            displayName = trimmed
        }

        let isUTF8SSH = lower.hasPrefix("ssh://bbsu@")
        let globalConfig = YLLGlobalConfig.sharedInstance()
        return YLSite(
            name: displayName,
            address: trimmed,
            encoding: isUTF8SSH ? .YLUTF8Encoding : globalConfig.defaultEncoding,
            ansiColorKey: globalConfig.defaultANSIColorKey,
            detectDoubleByte: globalConfig.detectDoubleByte
        )
    }

    @objc(connectToAddressString:)
    public func connect(toAddressString addressString: String) -> String {
        guard let connectSite = resolveSite(forAddressString: addressString) else {
            return ""
        }
        newConnection(with: connectSite)
        return connectSite.address
    }

    @IBAction public func openLocation(_ sender: Any?) {
        if let window = _mainWindow {
            window.makeKeyAndOrderFront(self)
        }
        requestAddressFieldFocus()
    }

    // MARK: - Address Bar Focus

    public func requestAddressFieldFocus() {
        AppState.shared.focusAddressBar = true
        DispatchQueue.main.async { [weak self] in
            self?.focusAddressFieldIfPending()
        }
    }

    @discardableResult
    public func focusAddressFieldIfPending() -> Bool {
        guard AppState.shared.focusAddressBar else { return false }
        guard focusAddressField() else { return false }
        AppState.shared.focusAddressBar = false
        return true
    }

    @discardableResult
    public func focusAddressField() -> Bool {
        guard let field = addressTextField,
              let window = field.window else {
            return false
        }
        guard window.makeFirstResponder(field) else { return false }
        field.selectText(nil)
        return true
    }

    public func focusTerminalView() {
        guard let tv = _telnetView, let window = tv.window ?? _mainWindow else { return }
        window.makeFirstResponder(tv)
    }

    @IBAction public func selectNextTab(_ sender: Any?) {
        guard let tv = _telnetView, let selected = tv.selectedTabViewItem else { return }
        if tv.indexOfTabViewItem(selected) == tv.numberOfTabViewItems - 1 {
            tv.selectFirstTabViewItem(self)
        } else {
            tv.selectNextTabViewItem(self)
        }
    }

    @IBAction public func selectPrevTab(_ sender: Any?) {
        guard let tv = _telnetView, let selected = tv.selectedTabViewItem else { return }
        if tv.indexOfTabViewItem(selected) == 0 {
            tv.selectLastTabViewItem(self)
        } else {
            tv.selectPreviousTabViewItem(self)
        }
    }

    @IBAction public func selectTabNumber(_ index: Int32) {
        if let tv = _telnetView, index >= 1, index <= tv.numberOfTabViewItems {
            tv.selectTabViewItem(at: Int(index - 1))
        }
    }

    @IBAction public func closeTab(_ sender: Any?) {
        guard let tv = _telnetView, tv.numberOfTabViewItems > 0 else { return }
        guard let tabItem = tv.selectedTabViewItem ?? tv.tabViewItems.last else { return }
        closeTabViewItem(tabItem)
    }

    @IBAction public func disconnect(_ sender: Any?) {
        guard let conn = _telnetView?.frontMostConnection(), conn.connected else { return }
        conn.terminal?.hasMessage = false
        conn.close()
        updateAntiIdleTimerState()
        updateBlinkTimerState()
    }

    @objc public func closeTabViewItem(_ tabItem: NSTabViewItem) {
        guard _telnetView != nil else { return }
        guard let connection = tabItem.connection else {
            performCloseTabViewItem(tabItem)
            return
        }

        let confirm = (UserDefaults.standard.object(forKey: "ConfirmOnClose") as? Bool) ?? true
        if connection.connected && confirm, let window = _mainWindow {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Are you sure you want to close this tab?", comment: "Sheet Title")
            alert.informativeText = NSLocalizedString("The connection is still alive. If you close this tab, the connection will be lost. Do you want to close this tab anyway?", comment: "Sheet Message")
            alert.addButton(withTitle: NSLocalizedString("Close", comment: "Default Button"))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Cancel Button"))

            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.performCloseTabViewItem(tabItem)
                }
            }
        } else {
            performCloseTabViewItem(tabItem)
        }
    }

    private func performCloseTabViewItem(_ tabItem: NSTabViewItem) {
        guard let tv = _telnetView else { return }
        tabItem.connection?.terminal?.hasMessage = false
        // YLView.removeTabViewItem already dispatches willClose, didClose (which closes connection once),
        // and tabViewDidChangeNumberOfTabViewItems.
        tv.removeTabViewItem(tabItem)
    }

    @MainActor
    @objc public func closeOtherTabs(except keepItem: NSTabViewItem) {
        guard let tv = _telnetView else { return }
        let otherItems = tv.tabViewItems.filter { $0 != keepItem }
        guard !otherItems.isEmpty else { return }

        let connectedCount = otherItems.filter { $0.connection?.connected == true }.count
        let confirm = (UserDefaults.standard.object(forKey: "ConfirmOnClose") as? Bool) ?? true

        if confirm && connectedCount > 0, let window = _mainWindow {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Are you sure you want to close the other tabs?", comment: "Sheet Title")
            alert.informativeText = String(
                format: NSLocalizedString("There are %d active connections in the other tabs. Closing them will disconnect those sessions.", comment: "Sheet Message"),
                connectedCount
            )
            alert.addButton(withTitle: NSLocalizedString("Close Other Tabs", comment: "Default Button"))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Cancel Button"))

            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.performCloseOtherTabs(otherItems, keeping: keepItem)
                }
            }
        } else {
            performCloseOtherTabs(otherItems, keeping: keepItem)
        }
    }

    private func performCloseOtherTabs(_ itemsToClose: [NSTabViewItem], keeping keepItem: NSTabViewItem) {
        guard let tv = _telnetView else { return }
        for item in itemsToClose {
            performCloseTabViewItem(item)
        }
        if tv.tabViewItems.contains(keepItem) {
            tv.selectTabViewItem(keepItem)
        }
    }

    @MainActor
    @objc public func moveTab(fromIndex: Int, toIndex: Int) {
        guard let tv = _telnetView else { return }
        // YLView.moveTab invokes tabViewDidChangeNumberOfTabViewItems, which refreshes labels, syncs tabs, and persists sessions.
        tv.moveTab(fromIndex: fromIndex, toIndex: toIndex)
    }

    @IBAction public func editSites(_ sender: Any?) {
        AppState.shared.openSitesWindowAction?()
    }

    @IBAction public func autoLogin(_ sender: Any?) {
        guard let conn = _telnetView?.frontMostConnection() else { return }
        guard let site = conn.site?.copySite() else { return }

        if conn.connected {
            let account = site.account
            let password = site.password
            if !account.isEmpty && !password.isEmpty {
                _telnetView?.insertText("\(account)\n\(password)\n", withDelay: 0)
            }
        }
    }

    public func setShowHiddenText(_ show: Bool) {
        let config = YLLGlobalConfig.sharedInstance()
        if config.showHiddenText != show {
            config.showHiddenText = show
        } else {
            _telnetView?.refreshHiddenRegion()
            _telnetView?.updateBackedImage()
            _telnetView?.needsDisplay = true
        }
    }
}
