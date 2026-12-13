import SwiftUI

struct MainWindowFocusActions {
    let closeCurrentTab: @MainActor () -> Void
    let hasTabs: Bool
}

private struct MainWindowFocusActionsKey: FocusedValueKey {
    typealias Value = MainWindowFocusActions
}

extension FocusedValues {
    var mainWindowActions: MainWindowFocusActions? {
        get { self[MainWindowFocusActionsKey.self] }
        set { self[MainWindowFocusActionsKey.self] = newValue }
    }
}

struct NallyCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.mainWindowActions) private var mainWindowActions
    private var appState: AppState { AppState.shared }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Connection...") {
                openWindow(id: "sites")
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("New Tab") {
                openWindow(id: "main")
                appState.controller.newTab(nil)
            }
            .keyboardShortcut("t", modifiers: .command)

            Button("Open Location...") {
                openWindow(id: "main")
                appState.controller.openLocation(nil)
            }
            .keyboardShortcut("l", modifiers: .command)

            Divider()

            Button(mainWindowActions?.hasTabs == true ? "Close Tab" : "Close Window") {
                if let actions = mainWindowActions, actions.hasTabs {
                    actions.closeCurrentTab()
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w", modifiers: .command)
        }

        CommandMenu("Connection") {
            ConnectionMenuCommands(appState: appState)
        }

        CommandGroup(after: .pasteboard) {
            PasteCommands(appState: appState)
        }

        CommandGroup(before: .sidebar) {
            ViewMenuCommands()

            EncodingPicker(appState: appState)

            Divider()
        }

        CommandMenu("Sites") {
            Button("Edit Sites...") {
                openWindow(id: "sites")
            }
            .keyboardShortcut("b", modifiers: .command)

            Divider()

            DynamicSitesMenu(appState: appState)
        }

        CommandGroup(after: .windowList) {
            TabNavigationCommands(appState: appState)
        }
    }
}

private struct ConnectionMenuCommands: View {
    var appState: AppState

    var body: some View {
        Button("Reconnect") {
            if let telnetView = appState.controller.telnetView() as? YLView,
               let conn = telnetView.frontMostConnection() {
                conn.reconnect()
            }
        }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(!appState.hasTabs)

        Button("Disconnect") {
            appState.controller.disconnect(nil)
        }
        .keyboardShortcut("d", modifiers: .command)
        .disabled(!appState.isActiveTabConnected)

        Divider()

        Button("Auto Login") {
            appState.controller.autoLogin(nil)
        }
        .disabled(!appState.isActiveTabConnected)
    }
}

private struct PasteCommands: View {
    var appState: AppState

    var body: some View {
        Button("Paste Wrap") {
            NSApp.sendAction(#selector(YLView.pasteWrap(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("v", modifiers: [.command, .shift])
        .disabled(!appState.isActiveTabConnected)

        Button("Paste Color") {
            NSApp.sendAction(#selector(YLView.pasteColor(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("v", modifiers: [.command, .option])
        .disabled(!appState.isActiveTabConnected)
    }
}

struct ViewMenuCommands: View {
    @Bindable var config = YLLGlobalConfig.sharedInstance()

    var body: some View {
        Toggle("Show Hidden Text", isOn: $config.showHiddenText)
        Toggle("Detect Double Byte", isOn: $config.detectDoubleByte)

        Divider()

        Button("Zoom In") {
            config.zoomIn()
        }
        .keyboardShortcut("=", modifiers: .command)

        Button("Zoom Out") {
            config.zoomOut()
        }
        .keyboardShortcut("-", modifiers: .command)

        Button("Actual Size") {
            config.resetZoom()
        }
        .keyboardShortcut("0", modifiers: .command)
    }
}

struct EncodingPicker: View {
    var appState: AppState

    var body: some View {
        Picker(
            "Encoding",
            selection: Binding<YLEncoding>(
                get: { appState.activeTabEncoding },
                set: { appState.controller.setEncoding($0) }
            )
        ) {
            Text("Big5").tag(YLEncoding.YLBig5Encoding)
            Text("GBK").tag(YLEncoding.YLGBKEncoding)
            Text("UTF-8").tag(YLEncoding.YLUTF8Encoding)
        }
        .disabled(!appState.hasActiveTerminal)
    }
}

private struct TabNavigationCommands: View {
    var appState: AppState

    var body: some View {
        Button("Select Next Tab") {
            appState.controller.selectNextTab(nil)
        }
        .keyboardShortcut("}", modifiers: .command)
        .disabled(appState.tabCount < 2)

        Button("Select Previous Tab") {
            appState.controller.selectPrevTab(nil)
        }
        .keyboardShortcut("{", modifiers: .command)
        .disabled(appState.tabCount < 2)

        Divider()

        ForEach(1...9, id: \.self) { index in
            Button("Select Tab \(index)") {
                appState.controller.selectTabNumber(Int32(index))
            }
            .keyboardShortcut(KeyEquivalent(Character(String(index))), modifiers: .command)
            .disabled(index > appState.tabCount)
        }
    }
}

struct DynamicSitesMenu: View {
    var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(appState.controller.sitesList) { site in
            Button {
                openWindow(id: "main")
                appState.controller.newConnection(with: site)
            } label: {
                Label(
                    site.name.isEmpty ? site.address : site.name,
                    systemImage: site.address.lowercased().hasPrefix("ssh://") ? "lock.shield.fill" : "network"
                )
            }
        }
    }
}
