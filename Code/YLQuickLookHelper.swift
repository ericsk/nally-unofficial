//
//  YLQuickLookHelper.swift
//  Nally
//
//  Created by Antigravity on 2026/7/26.
//

import Cocoa
import QuickLookUI

@MainActor
public final class YLQuickLookHelper: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = YLQuickLookHelper()

    public private(set) var previewURL: URL?
    private var ownedTempFileURL: URL?
    private var visibilityObservation: NSKeyValueObservation?
    private var willCloseObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var pendingCleanupTask: Task<Void, Never>?

    private override init() {
        super.init()
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.removeOwnedFileSynchronously()
            }
        }
    }

    public func preview(fileURL: URL, deleteOnClose: Bool = false) {
        pendingCleanupTask?.cancel()
        pendingCleanupTask = nil

        if let previousOwned = ownedTempFileURL, previousOwned != fileURL {
            ownedTempFileURL = nil
            Self.deleteFileAsync(previousOwned)
        }

        self.previewURL = fileURL
        self.ownedTempFileURL = deleteOnClose ? fileURL : nil

        if let panel = QLPreviewPanel.shared() {
            installPanelObserversIfNeeded(for: panel)
            panel.dataSource = self
            panel.delegate = self
            panel.makeKeyAndOrderFront(nil)
            panel.reloadData()
        }
    }

    public func closePreview() {
        if let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        scheduleCleanupIfHidden()
    }

    private func installPanelObserversIfNeeded(for panel: QLPreviewPanel) {
        if visibilityObservation == nil {
            visibilityObservation = panel.observe(\.isVisible, options: [.old, .new]) { [weak self] _, change in
                let wasVisible = change.oldValue ?? false
                let isVisible = change.newValue ?? false
                if wasVisible && !isVisible {
                    Task { @MainActor [weak self] in
                        self?.scheduleCleanupIfHidden()
                    }
                }
            }
        }

        if willCloseObserver == nil {
            willCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleCleanupIfHidden()
                }
            }
        }
    }

    private func scheduleCleanupIfHidden() {
        guard let ownedURL = ownedTempFileURL else { return }
        pendingCleanupTask?.cancel()
        pendingCleanupTask = Task { @MainActor [weak self] in
            // Short grace delay lets QuickLook finish closing its file descriptor cleanly.
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            let panelVisible = QLPreviewPanel.shared()?.isVisible ?? false
            guard !panelVisible, self.ownedTempFileURL == ownedURL else { return }
            self.ownedTempFileURL = nil
            if self.previewURL == ownedURL {
                self.previewURL = nil
            }
            Self.deleteFileAsync(ownedURL)
        }
    }

    private func removeOwnedFileSynchronously() {
        pendingCleanupTask?.cancel()
        pendingCleanupTask = nil
        if let ownedURL = ownedTempFileURL {
            ownedTempFileURL = nil
            previewURL = nil
            try? FileManager.default.removeItem(at: ownedURL)
        }
    }

    private static func deleteFileAsync(_ url: URL) {
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - QLPreviewPanelDataSource

    public nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            previewURL != nil ? 1 : 0
        }
    }

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let url: URL? = MainActor.assumeIsolated {
            previewURL
        }
        return url as QLPreviewItem?
    }

    // MARK: - QLPreviewPanelDelegate

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        let isDismissKey = event?.type == .keyDown && (event?.keyCode == 53 || event?.keyCode == 49) // ESC or Space
        guard isDismissKey else { return false }
        MainActor.assumeIsolated {
            closePreview()
        }
        return true
    }
}
