//
//  YLImagePreviewer.swift
//  Nally
//
//  Created by Antigravity on 2026/7/26.
//

import Cocoa
import SwiftUI
import Observation
import ImageIO
import UniformTypeIdentifiers
import os

private let previewerLogger = Logger(subsystem: "org.yllan.Nally", category: "ImagePreviewer")

public struct DecodedImagePayload: Sendable {
    public let data: Data
    public let cgImage: CGImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let formatName: String
    public let filename: String
    public let imageSizeText: String
    public let exifSummary: ExifSummary?

    public var estimatedMemoryCost: Int {
        data.count + (cgImage.bytesPerRow * cgImage.height)
    }
}

private final class CachedImageEntry: NSObject, Sendable {
    let payload: DecodedImagePayload

    init(payload: DecodedImagePayload) {
        self.payload = payload
    }
}

/// Shared ephemeral URLSession + bounded NSCache + non-main decoding pipeline.
private final class ImagePreviewDownloadManager: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = ImagePreviewDownloadManager()

    private struct TaskEntry {
        weak var previewer: YLImagePreviewer?
        let url: URL
        let fallbackFilename: String
        let maxDownloadBytes: Int64
        var lastReportedProgress: Double = -1.0
        var lastReportedTime: CFAbsoluteTime = 0
        var rejectedOversized: Bool = false
    }

    private let lock = NSLock()
    private var activeTasks: [Int: TaskEntry] = [:]
    private let cache: NSCache<NSURL, CachedImageEntry>
    private let delegateQueue: OperationQueue
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
    }()

    private override init() {
        let cache = NSCache<NSURL, CachedImageEntry>()
        cache.totalCostLimit = 50 * 1024 * 1024 // 50 MB
        cache.countLimit = 40
        self.cache = cache

        let queue = OperationQueue()
        queue.name = "org.yllan.Nally.ImagePreviewDecodeQueue"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        self.delegateQueue = queue
        super.init()
    }

    func cachedPayload(for url: URL) -> DecodedImagePayload? {
        cache.object(forKey: url as NSURL)?.payload
    }

    func storePayload(_ payload: DecodedImagePayload, for url: URL) {
        let entry = CachedImageEntry(payload: payload)
        cache.setObject(entry, forKey: url as NSURL, cost: payload.estimatedMemoryCost)
    }

    func clearCache() {
        cache.removeAllObjects()
    }

    func startDownload(for previewer: YLImagePreviewer, url: URL, fallbackFilename: String, maxDownloadBytes: Int64) -> URLSessionDownloadTask {
        let task = session.downloadTask(with: url)
        lock.withLock {
            activeTasks[task.taskIdentifier] = TaskEntry(
                previewer: previewer,
                url: url,
                fallbackFilename: fallbackFilename,
                maxDownloadBytes: maxDownloadBytes
            )
        }
        task.resume()
        return task
    }

    func cancelDownload(taskIdentifier: Int) {
        lock.withLock {
            _ = activeTasks.removeValue(forKey: taskIdentifier)
        }
    }

    // MARK: - URLSessionDownloadDelegate (non-main queue)

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskId = downloadTask.taskIdentifier
        let now = CFAbsoluteTimeGetCurrent()

        enum Action {
            case none
            case rejectOversized(YLImagePreviewer?)
            case reportProgress(YLImagePreviewer?, Double, String)
        }

        let action: Action = lock.withLock {
            guard var entry = activeTasks[taskId] else { return .none }
            if (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > entry.maxDownloadBytes)
                || totalBytesWritten > entry.maxDownloadBytes {
                entry.rejectedOversized = true
                activeTasks[taskId] = entry
                return .rejectOversized(entry.previewer)
            }

            let progress: Double = totalBytesExpectedToWrite > 0
                ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
                : 0.0

            let delta = abs(progress - entry.lastReportedProgress)
            let elapsed = now - entry.lastReportedTime
            let shouldReport = entry.lastReportedProgress < 0
                || delta >= 0.02
                || elapsed >= (1.0 / 30.0)
                || progress >= 1.0

            guard shouldReport else { return .none }
            entry.lastReportedProgress = progress
            entry.lastReportedTime = now
            activeTasks[taskId] = entry
            return .reportProgress(entry.previewer, progress, entry.fallbackFilename)
        }

        switch action {
        case .none:
            break
        case .rejectOversized(let previewer):
            downloadTask.cancel()
            Task { @MainActor [weak previewer] in
                previewer?.handleOversizedDownload()
            }
        case .reportProgress(let previewer, let progress, let filename):
            Task { @MainActor [weak previewer] in
                previewer?.applyDownloadProgress(progress, filename: filename)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let taskId = downloadTask.taskIdentifier
        let entry: TaskEntry? = lock.withLock { activeTasks[taskId] }
        guard let entry, !entry.rejectedOversized else { return }

        if let httpResponse = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            let previewer = entry.previewer
            Task { @MainActor [weak previewer] in
                previewer?.handleDownloadFailure(reason: nil)
            }
            return
        }

        // Enforce file size cap BEFORE loading file into memory
        if let fileSize = (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize),
           Int64(fileSize) > entry.maxDownloadBytes {
            let previewer = entry.previewer
            Task { @MainActor [weak previewer] in
                previewer?.handleOversizedDownload()
            }
            return
        }

        do {
            let data = try Data(contentsOf: location)
            if Int64(data.count) > entry.maxDownloadBytes {
                let previewer = entry.previewer
                Task { @MainActor [weak previewer] in
                    previewer?.handleOversizedDownload()
                }
                return
            }

            let suggestedFilename = (downloadTask.response as? HTTPURLResponse)?.suggestedFilename
            guard let payload = YLImagePreviewer.decodeImagePayload(
                from: data,
                suggestedFilename: suggestedFilename,
                fallbackFilename: entry.fallbackFilename
            ) else {
                let previewer = entry.previewer
                Task { @MainActor [weak previewer] in
                    previewer?.handleDownloadFailure(reason: nil)
                }
                return
            }

            storePayload(payload, for: entry.url)

            let previewer = entry.previewer
            Task { @MainActor [weak previewer] in
                previewer?.applyDecodedPayload(payload)
            }
        } catch {
            previewerLogger.error("Error loading downloaded image data: \(error.localizedDescription, privacy: .public)")
            let previewer = entry.previewer
            Task { @MainActor [weak previewer] in
                previewer?.handleDownloadFailure(reason: error.localizedDescription)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let entry: TaskEntry? = lock.withLock {
            activeTasks.removeValue(forKey: task.taskIdentifier)
        }
        guard let entry, !entry.rejectedOversized else { return }
        if let error = error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            previewerLogger.error("Image download failed: \(error.localizedDescription, privacy: .public)")
            let previewer = entry.previewer
            Task { @MainActor [weak previewer] in
                previewer?.handleDownloadFailure(reason: error.localizedDescription)
            }
        }
    }
}

@MainActor
@Observable
@objc(YLImagePreviewer)
public class YLImagePreviewer: NSObject, NSPopoverDelegate, NSWindowDelegate {
    public nonisolated static let defaultMaxDownloadBytes: Int64 = 25 * 1024 * 1024 // 25 MB
    public nonisolated static let maxDecodedPixelDimension: Int = 4096

    @ObservationIgnored private static var activePreviewer: YLImagePreviewer?

    @ObservationIgnored private var downloadTask: URLSessionDownloadTask?
    @ObservationIgnored private var downloadedData: Data?
    @ObservationIgnored public let maxDownloadBytes: Int64
    public private(set) var originalUrl: URL
    public private(set) var filename: String = "image"
    @ObservationIgnored public var allowBrowserFallback: Bool = true
    @ObservationIgnored public var opensInBackground: Bool = false
    @ObservationIgnored private var isCleanedUp: Bool = false

    public var downloadProgress: Double = 0.0
    public var isDownloading: Bool = true
    public var image: NSImage? = nil
    public var title: String = "Loading..."
    public var imageSizeText: String = ""
    public var formatName: String = ""
    public var zoomScale: CGFloat = 1.0
    public var panOffset: CGSize = .zero
    public var exifSummary: ExifSummary? = nil
    public var errorMessage: String? = nil

    public var hasExifData: Bool {
        exifSummary?.isEmpty == false
    }

    @ObservationIgnored private var window: NSPanel?
    @ObservationIgnored private var popover: NSPopover?

    @objc(initWithURL:)
    public convenience init(url: URL) {
        self.init(url: url, allowBrowserFallback: true, startDownload: true)
    }

    public init(
        url: URL,
        allowBrowserFallback: Bool = true,
        startDownload: Bool = true,
        maxDownloadBytes: Int64 = YLImagePreviewer.defaultMaxDownloadBytes
    ) {
        self.originalUrl = url
        self.allowBrowserFallback = allowBrowserFallback
        self.maxDownloadBytes = maxDownloadBytes
        self.filename = url.lastPathComponent.isEmpty ? "image" : url.lastPathComponent
        super.init()

        let pathExt = url.pathExtension.lowercased()
        if !pathExt.isEmpty {
            self.formatName = pathExt.uppercased()
        }

        if startDownload {
            beginDownload()
        }
    }

    // MARK: - Cache & Decoding Helpers (Off-Main Safe)

    public static func clearCache() {
        ImagePreviewDownloadManager.shared.clearCache()
    }

    public static func hasCachedEntry(for url: URL) -> Bool {
        ImagePreviewDownloadManager.shared.cachedPayload(for: url) != nil
    }

    public static func cacheDecodedPayload(_ payload: DecodedImagePayload, for url: URL) {
        ImagePreviewDownloadManager.shared.storePayload(payload, for: url)
    }

    public nonisolated static func decodeImagePayload(
        from data: Data,
        suggestedFilename: String?,
        fallbackFilename: String,
        maxPixelDimension: Int = YLImagePreviewer.maxDecodedPixelDimension
    ) -> DecodedImagePayload? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        var exifSummary: ExifSummary?
        var pixelWidth = 0
        var pixelHeight = 0
        var formatName = "IMAGE"

        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
            let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
            exifSummary = ExifSummary.extract(exif: exif, tiff: tiff)

            if let w = properties[kCGImagePropertyPixelWidth as String] as? Int,
               let h = properties[kCGImagePropertyPixelHeight as String] as? Int {
                pixelWidth = w
                pixelHeight = h
            }
        }

        if let type = CGImageSourceGetType(source) as String?,
           let utType = UTType(type) {
            formatName = utType.preferredFilenameExtension?.uppercased()
                ?? utType.localizedDescription
                ?? "IMAGE"
        }

        let cgImage: CGImage?
        if max(pixelWidth, pixelHeight) > maxPixelDimension {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true
            ]
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        }

        guard let decodedCGImage = cgImage else {
            return nil
        }

        let finalWidth = pixelWidth > 0 ? pixelWidth : decodedCGImage.width
        let finalHeight = pixelHeight > 0 ? pixelHeight : decodedCGImage.height
        let finalFilename = (suggestedFilename?.isEmpty == false ? suggestedFilename! : fallbackFilename)

        return DecodedImagePayload(
            data: data,
            cgImage: decodedCGImage,
            pixelWidth: finalWidth,
            pixelHeight: finalHeight,
            formatName: formatName,
            filename: finalFilename,
            imageSizeText: "\(finalWidth) × \(finalHeight)",
            exifSummary: exifSummary
        )
    }

    public func shouldRejectDownload(expectedBytes: Int64, writtenBytes: Int64) -> Bool {
        return (expectedBytes > 0 && expectedBytes > maxDownloadBytes) || writtenBytes > maxDownloadBytes
    }

    public func beginDownload() {
        guard downloadTask == nil else { return }
        isCleanedUp = false
        errorMessage = nil

        if let cached = ImagePreviewDownloadManager.shared.cachedPayload(for: originalUrl) {
            applyDecodedPayload(cached)
            return
        }

        downloadTask = ImagePreviewDownloadManager.shared.startDownload(
            for: self,
            url: originalUrl,
            fallbackFilename: filename,
            maxDownloadBytes: maxDownloadBytes
        )
    }

    private func registerAsActivePreviewer() {
        if let existing = Self.activePreviewer, existing !== self {
            existing.closePreview()
        }
        Self.activePreviewer = self
    }

    public func showPopover(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge = .minY) {
        guard positioningView.window != nil else { return }
        registerAsActivePreviewer()

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentSize = NSSize(width: 680, height: 500)

        let hostingView = NSHostingView(rootView: ImagePreviewerView(previewer: self))
        let viewController = NSViewController()
        viewController.view = hostingView
        popover.contentViewController = viewController

        self.popover = popover
        popover.show(relativeTo: positioningRect, of: positioningView, preferredEdge: preferredEdge)

        if let existingImage = image {
            updatePopoverSize(for: existingImage.size)
        }
    }

    public func showLoadingWindow() {
        if window != nil { return }
        registerAsActivePreviewer()

        let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .utilityWindow]
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 400),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        panel.minSize = NSSize(width: 540, height: 400)
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()
        panel.title = isDownloading ? "Loading \(filename)..." : filename

        let hostingView = NSHostingView(rootView: ImagePreviewerView(previewer: self))
        panel.contentView = hostingView

        self.window = panel
        panel.makeKeyAndOrderFront(nil)

        if let existingImage = image {
            updatePanelFrame(for: existingImage.size)
        }
    }

    public var isPresented: Bool {
        return (popover?.isShown ?? false) || (window?.isVisible ?? false)
    }

    public func closePreview() {
        let activePopover = popover
        let activeWindow = window
        popover = nil
        window = nil

        activePopover?.delegate = nil
        activePopover?.performClose(nil)
        activePopover?.contentViewController = nil

        activeWindow?.delegate = nil
        activeWindow?.close()
        activeWindow?.contentView = nil

        cleanupResources()
    }

    private func cleanupResources() {
        guard !isCleanedUp else { return }
        isCleanedUp = true

        if let task = downloadTask {
            ImagePreviewDownloadManager.shared.cancelDownload(taskIdentifier: task.taskIdentifier)
            task.cancel()
            downloadTask = nil
        }

        if Self.activePreviewer === self {
            Self.activePreviewer = nil
        }
    }

    // MARK: - NSPopoverDelegate & NSWindowDelegate

    public func popoverDidClose(_ notification: Notification) {
        popover?.contentViewController = nil
        popover = nil
        cleanupResources()
    }

    public func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        cleanupResources()
    }

    // MARK: - Actions

    public func copyImageToClipboard() {
        guard let img = self.image else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([img])
    }

    public func saveImage() {
        guard let dataToSave = downloadedData else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename

        let parentWindow = window ?? NSApp.mainWindow
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let saveUrl = panel.url else { return }
            Task.detached(priority: .userInitiated) {
                do {
                    try dataToSave.write(to: saveUrl, options: .atomic)
                    previewerLogger.info("Image saved successfully")
                } catch {
                    previewerLogger.error("Failed to save image: \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        if let parent = parentWindow {
            panel.beginSheetModal(for: parent, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    @MainActor
    public func showQuickLook() {
        guard let data = downloadedData else { return }
        let ext = originalUrl.pathExtension.isEmpty ? "png" : originalUrl.pathExtension
        Task.detached(priority: .userInitiated) {
            let tempDir = FileManager.default.temporaryDirectory
            let fileURL = tempDir.appendingPathComponent("nally_preview_\(UUID().uuidString).\(ext)")
            do {
                try data.write(to: fileURL, options: .atomic)
                await MainActor.run {
                    // Transfer temp-file ownership to YLQuickLookHelper so closing a transient popover
                    // does NOT delete the backing file while QLPreviewPanel is opening it.
                    YLQuickLookHelper.shared.preview(fileURL: fileURL, deleteOnClose: true)
                }
            } catch {
                previewerLogger.error("Failed to create QuickLook temp file: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func showExifData() {
        guard let summary = exifSummary, !summary.isEmpty else { return }
        if let exifController = AppState.shared.controller.exifController() {
            exifController.apply(summary: summary)
            exifController.showExifPanel()
        }
    }

    public func zoomIn() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
            zoomScale = min(5.0, (zoomScale * 1.25 * 100).rounded() / 100)
        }
    }

    public func zoomOut() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
            zoomScale = max(0.5, (zoomScale / 1.25 * 100).rounded() / 100)
        }
    }

    public func resetZoom() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            zoomScale = 1.0
            panOffset = .zero
        }
    }

    // MARK: - MainActor State Updates

    internal func applyDownloadProgress(_ progress: Double, filename: String) {
        guard !isCleanedUp else { return }
        self.downloadProgress = progress
        if progress > 0 {
            self.title = "Loading \(filename)... (\(Int(progress * 100))%)"
        } else {
            self.title = "Loading..."
        }
    }

    public func handleOversizedDownload() {
        guard !isCleanedUp else { return }
        downloadTask = nil
        let mbLimit = max(1, maxDownloadBytes / (1024 * 1024))
        self.errorMessage = String(
            format: NSLocalizedString("Image exceeds the %lld MB preview limit.", comment: "Oversized image error"),
            mbLimit
        )
        self.isDownloading = false
        self.image = nil
        if allowBrowserFallback {
            fallbackToBrowser()
        }
    }

    internal func handleDownloadFailure(reason: String?) {
        guard !isCleanedUp else { return }
        downloadTask = nil
        if let reason, !reason.isEmpty {
            self.errorMessage = reason
        }
        fallbackToBrowser()
    }

    internal func applyDecodedPayload(_ payload: DecodedImagePayload) {
        guard !isCleanedUp else { return }
        self.downloadTask = nil
        self.downloadedData = payload.data
        self.filename = payload.filename
        self.formatName = payload.formatName
        self.imageSizeText = payload.imageSizeText
        self.exifSummary = payload.exifSummary
        self.errorMessage = nil

        var displaySize = NSSize(width: payload.pixelWidth, height: payload.pixelHeight)
        if let screen = NSScreen.main {
            let visibleSize = screen.visibleFrame.size
            let maxWidth = max(400, visibleSize.width - 80)
            let maxHeight = max(300, visibleSize.height - 80)

            let aspect = displaySize.width > 0 ? (displaySize.height / displaySize.width) : 1
            if displaySize.width > maxWidth {
                displaySize.width = maxWidth
                displaySize.height = maxWidth * aspect
            }
            if displaySize.height > maxHeight {
                displaySize.height = maxHeight
                displaySize.width = aspect > 0 ? (maxHeight / aspect) : maxHeight
            }
        }

        let nsImage = NSImage(cgImage: payload.cgImage, size: displaySize)
        self.downloadProgress = 1.0
        self.isDownloading = false
        self.image = nsImage

        updatePopoverSize(for: displaySize)
        updatePanelFrame(for: displaySize)
    }

    private func updatePopoverSize(for displaySize: NSSize) {
        guard let pop = self.popover else { return }
        let targetW = min(880, max(540, displaySize.width + 32))
        let targetH = min(660, max(400, displaySize.height + 64))
        pop.contentSize = NSSize(width: targetW, height: targetH)
    }

    private func updatePanelFrame(for displaySize: NSSize) {
        guard let panel = self.window else { return }
        panel.title = self.filename

        let frameSize = panel.frame.size
        let viewSize = panel.contentView?.frame.size ?? .zero

        let newWidth = max(540, displaySize.width + (frameSize.width - viewSize.width))
        let newHeight = max(400, displaySize.height + (frameSize.height - viewSize.height))

        if let screen = NSScreen.main {
            let visibleFrame = screen.visibleFrame
            let originX = visibleFrame.origin.x + (visibleFrame.size.width - newWidth) / 2
            let originY = visibleFrame.origin.y + (visibleFrame.size.height - newHeight) / 1.618

            panel.setFrame(NSRect(x: originX, y: originY, width: newWidth, height: newHeight), display: true, animate: true)
        }
    }

    private func fallbackToBrowser() {
        guard !isCleanedUp else { return }
        if allowBrowserFallback {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = !opensInBackground
            NSWorkspace.shared.open(originalUrl, configuration: config, completionHandler: nil)
            closePreview()
        } else {
            self.isDownloading = false
            self.image = nil
        }
    }
}
