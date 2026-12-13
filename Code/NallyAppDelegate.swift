import Cocoa
import SwiftUI

@MainActor
@objc(NallyAppDelegate)
public class NallyAppDelegate: NSObject, NSApplicationDelegate {
    @objc public weak var controller: YLController?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let savedTheme = UserDefaults.standard.string(forKey: "AppTheme") ?? AppTheme.system.rawValue
        AppTheme.applyTheme(rawValue: savedTheme)

        self.controller = AppState.shared.controller
        NSApp.activate()
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        YLLGlobalConfig.sharedInstance().flushPendingColorSaves()
        let activeController = controller ?? AppState.shared.controller
        return activeController.applicationShouldTerminate(sender)
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let activeController = controller ?? AppState.shared.controller
        return activeController.applicationShouldHandleReopen(sender, hasVisibleWindows: flag)
    }
}
