import Cocoa
import CoreText
import CoreGraphics
import QuartzCore
import os

@objc(YLView)
public final class YLView: NSView {
    private static let logger = Logger(subsystem: "org.yllan.Nally", category: "View")

    // Custom lightweight Tab Item container (replacing NSTabView inheritance)
    public static let tabSelectionDidChangeNotification = Notification.Name("YLTabSelectionDidChangeNotification")
    public var tabViewItems: [NSTabViewItem] = []
    public var selectedTabViewItem: NSTabViewItem?
    public weak var delegate: AnyObject?

    // Properties matching YLView.h
    public var _fontWidth: CGFloat = 12.0
    public var _fontHeight: CGFloat = 24.0

    public var _bitmapContext: CGContext?
    public var _backedImageCG: CGImage?
    public var _x: Int32 = 0
    public var _y: Int32 = 0

    public var _markedText: NSAttributedString?
    public var _selectedRange = NSRange(location: NSNotFound, length: 0)
    public var _markedRange = NSRange(location: NSNotFound, length: 0)

    public var _textField: YLMarkedTextView?

    // Per-row GPU composited layers (eliminates AppKit double backing store & 24x CoW traffic)
    private let rowsContainerLayer = CALayer()
    private var rowLayers: [CALayer] = []
    private var rowContexts: [CGContext] = []
    private var backingPixelWidth: Int = 0
    private var backingRowPixelHeight: Int = 0
    private var backingRowCount: Int = 0
    private var backingScale: CGFloat = 0

    // Independent GPU overlay layers
    private let blinkLayer = CALayer()
    private var blinkSublayers: [Int: CAShapeLayer] = [:]
    private var blinkOverlayDirty: Bool = false
    private let urlUnderlineLayer = CAShapeLayer()
    private var hasDisplayedURLUnderlines: Bool = false
    private let cursorLayer = CALayer()
    private let selectionLayer = CAShapeLayer()

    // Cached render snapshot (refreshed once per dirty frame, never inside cell loops)
    let renderStyleCache = RenderStyleCache()

    // CADisplayLink VSync frame coalescing (macOS 14+)
    private var displayLink: CADisplayLink?
    private var displayLinkProxy: DisplayLinkProxy?
    private var pendingDisplayLinkRender: Bool = false
    private var isFallbackTickScheduled: Bool = false

    // Selection tracking (avoids redundant CAShapeLayer path rebuilds)
    var _selectionAnchor: Int32 = 0
    private var lastSelectionLoc: Int32 = 0
    private var lastSelectionLen: Int32 = 0
    private var lastSelectionWidth: CGFloat = -1
    private var lastSelectionHeight: CGFloat = -1
    private var lastSelectionHasTerminal: Bool = false

    // Accessibility notification throttling
    private var lastA11yValueNotifyTime: ContinuousClock.Instant?

    // Paste task cancellation generation guard
    var pasteGeneration: UInt64 = 0

    public var _selectionLocation: Int32 = 0 {
        didSet {
            if _selectionLocation != oldValue {
                updateSelectionLayer()
            }
        }
    }
    public var _selectionLength: Int32 = 0 {
        didSet {
            if _selectionLength != oldValue {
                updateSelectionLayer()
                if NSWorkspace.shared.isVoiceOverEnabled {
                    NSAccessibility.post(element: self, notification: .selectedTextChanged)
                }
            }
        }
    }

    public var _shouldOpenUrlInBackground: Bool = false
    public var _shouldUseImagePreviewer: Bool = true

    // Active asynchronous paste streaming task
    public var activePasteTask: Task<Void, Never>?

    // Cmd + Hover quick URL preview & trackpad scroll state
    private var hoverTrackingArea: NSTrackingArea?
    var hoveredPreviewURL: String?
    var hoverPreviewTask: Task<Void, Never>?
    weak var hoverPreviewer: YLImagePreviewer?
    var scrollDeltaAccumulator: CGFloat = 0.0

    @objc public func cancelCurrentPaste() {
        pasteGeneration &+= 1
        activePasteTask?.cancel()
        activePasteTask = nil
    }

    func cancelPendingHoverPreview(dismissActive: Bool = false) {
        hoverPreviewTask?.cancel()
        hoverPreviewTask = nil
        hoveredPreviewURL = nil
        if dismissActive {
            hoverPreviewer?.closePreview()
            hoverPreviewer = nil
        }
    }

    static let ANSIColorPBoardType = NSPasteboard.PasteboardType("ANSIColorPBoardType")

    private static let disabledLayerActions: [String: CAAction] = [
        "onOrderIn": NSNull(),
        "onOrderOut": NSNull(),
        "sublayers": NSNull(),
        "contents": NSNull(),
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "path": NSNull(),
        "hidden": NSNull(),
        "backgroundColor": NSNull()
    ]

    public var fontWidth: CGFloat { return _fontWidth }
    public var fontHeight: CGFloat { return _fontHeight }
    public var x: Int32 {
        get { return _x }
        set { _x = newValue }
    }
    public var y: Int32 {
        get { return _y }
        set { _y = newValue }
    }

    static let initializeCursor: NSCursor = {
        let cursorImage = NSImage(size: CGSize(width: 11.0, height: 20.0), flipped: false) { _ in
            NSColor.clear.set()
            CGRect(x: 0, y: 0, width: 11, height: 20).fill()
            NSColor.white.set()
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.move(to: CGPoint(x: 1.5, y: 1.5))
            path.line(to: CGPoint(x: 2.5, y: 1.5))
            path.line(to: CGPoint(x: 5.5, y: 4.5))
            path.line(to: CGPoint(x: 8.5, y: 1.5))
            path.line(to: CGPoint(x: 9.5, y: 1.5))
            path.move(to: CGPoint(x: 5.5, y: 4.5))
            path.line(to: CGPoint(x: 5.5, y: 15.5))
            path.line(to: CGPoint(x: 2.5, y: 18.5))
            path.line(to: CGPoint(x: 1.5, y: 18.5))
            path.move(to: CGPoint(x: 5.5, y: 15.5))
            path.line(to: CGPoint(x: 8.5, y: 18.5))
            path.line(to: CGPoint(x: 9.5, y: 18.5))
            path.move(to: CGPoint(x: 3.5, y: 9.5))
            path.line(to: CGPoint(x: 7.5, y: 9.5))
            path.lineWidth = 3
            path.stroke()
            path.lineWidth = 1
            NSColor.black.set()
            path.stroke()
            return true
        }
        return NSCursor(image: cursorImage, hotSpot: CGPoint(x: 5.5, y: 9.5))
    }()

    // MARK: - Initializers
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .onSetNeedsDisplay
        setupLayers()
        configure()
        _selectionLength = 0
        _selectionLocation = 0
    }

    // MARK: - DisplayLink VSync Pacing
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil

        if self.window != nil {
            let proxy = DisplayLinkProxy(owner: self)
            let link = self.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
            link.isPaused = !pendingDisplayLinkRender
            link.add(to: .main, forMode: .common)
            self.displayLinkProxy = proxy
            self.displayLink = link
        }
    }

    func scheduleDisplayLinkRender() {
        if let link = displayLink {
            if link.isPaused {
                link.isPaused = false
            }
            return
        }
        // Fallback when view is not yet attached to a window (e.g., headless tests)
        pendingDisplayLinkRender = true
        guard !isFallbackTickScheduled else { return }
        isFallbackTickScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isFallbackTickScheduled = false
            if self.displayLink == nil && self.pendingDisplayLinkRender {
                self.pendingDisplayLinkRender = false
                self.tick()
            }
        }
    }

    fileprivate func handleDisplayLink(_ link: CADisplayLink) {
        link.isPaused = true
        pendingDisplayLinkRender = false
        tick()
    }

    // MARK: - Tab Item Container Management
    public var numberOfTabViewItems: Int {
        return tabViewItems.count
    }

    public func tabViewItem(at index: Int) -> NSTabViewItem {
        return tabViewItems[index]
    }

    public func indexOfTabViewItem(_ tabViewItem: NSTabViewItem) -> Int {
        return tabViewItems.firstIndex(of: tabViewItem) ?? NSNotFound
    }

    public func addTabViewItem(_ tabViewItem: NSTabViewItem) {
        tabViewItems.append(tabViewItem)
        if selectedTabViewItem == nil {
            selectTabViewItem(tabViewItem)
        }
        notifyDelegateTabCountChanged()
    }

    public func removeTabViewItem(_ tabViewItem: NSTabViewItem) {
        guard let index = tabViewItems.firstIndex(of: tabViewItem) else { return }
        let wasSelected = (selectedTabViewItem == tabViewItem)
        if wasSelected {
            cancelCurrentPaste()
            cancelPendingHoverPreview(dismissActive: true)
        }
        notifyDelegateWillClose(tabViewItem)
        tabViewItems.remove(at: index)
        if wasSelected {
            let nextIndex = min(index, tabViewItems.count - 1)
            let nextItem = nextIndex >= 0 ? tabViewItems[nextIndex] : nil
            selectTabViewItem(nextItem)
        }
        notifyDelegateDidClose(tabViewItem)
        notifyDelegateTabCountChanged()
    }

    public func moveTab(fromIndex: Int, toIndex: Int) {
        guard fromIndex >= 0 && fromIndex < tabViewItems.count,
              toIndex >= 0 && toIndex < tabViewItems.count,
              fromIndex != toIndex else { return }
        let item = tabViewItems.remove(at: fromIndex)
        tabViewItems.insert(item, at: toIndex)
        notifyDelegateTabCountChanged()
    }

    public func selectTabViewItem(_ tabViewItem: NSTabViewItem?) {
        cancelCurrentPaste()
        cancelPendingHoverPreview(dismissActive: true)
        guard let item = tabViewItem else {
            selectedTabViewItem = nil
            updateBackedImage()
            updateSelectionLayer(force: true)
            NotificationCenter.default.post(name: YLView.tabSelectionDidChangeNotification, object: self)
            return
        }
        guard tabViewItems.contains(item) else { return }
        if let del = delegate as? YLController {
            if !del.tabView(self, shouldSelect: item) { return }
            del.tabView(self, willSelect: item)
            selectedTabViewItem = item
            // Mark dirty BEFORE didSelect so didSelect + updateBackedImage renders at most ONCE
            item.terminal?.setAllDirty()
            del.tabView(self, didSelect: item)
        } else {
            selectedTabViewItem = item
            item.terminal?.setAllDirty()
        }
        // Early-returns immediately if didSelect already rendered all dirty rows
        updateBackedImage()
        updateSelectionLayer(force: true)
        if (delegate as? YLController) == nil {
            NotificationCenter.default.post(name: YLView.tabSelectionDidChangeNotification, object: self)
        }
    }

    public func selectTabViewItem(at index: Int) {
        guard index >= 0 && index < tabViewItems.count else { return }
        selectTabViewItem(tabViewItems[index])
    }

    public func selectFirstTabViewItem(_ sender: Any?) {
        guard !tabViewItems.isEmpty else { return }
        selectTabViewItem(tabViewItems.first)
    }

    public func selectLastTabViewItem(_ sender: Any?) {
        guard !tabViewItems.isEmpty else { return }
        selectTabViewItem(tabViewItems.last)
    }

    public func selectNextTabViewItem(_ sender: Any?) {
        guard let current = selectedTabViewItem,
              let index = tabViewItems.firstIndex(of: current),
              index + 1 < tabViewItems.count else { return }
        selectTabViewItem(tabViewItems[index + 1])
    }

    public func selectPreviousTabViewItem(_ sender: Any?) {
        guard let current = selectedTabViewItem,
              let index = tabViewItems.firstIndex(of: current),
              index - 1 >= 0 else { return }
        selectTabViewItem(tabViewItems[index - 1])
    }

    private func notifyDelegateTabCountChanged() {
        if let del = delegate as? YLController {
            del.tabViewDidChangeNumberOfTabViewItems(self)
        }
    }

    private func notifyDelegateWillClose(_ item: NSTabViewItem) {
        if let del = delegate as? YLController {
            del.tabView(self, willClose: item)
        }
    }

    private func notifyDelegateDidClose(_ item: NSTabViewItem) {
        if let del = delegate as? YLController {
            del.tabView(self, didClose: item)
        }
    }

    // MARK: - Configuration & Layout
    @discardableResult
    public func configure() -> Bool {
        let config = YLLGlobalConfig.sharedInstance()
        let gColumn = Int(config.column)
        let gRow = Int(config.row)
        _fontWidth = config.cellWidth
        _fontHeight = config.cellHeight

        let targetSize = CGSize(width: _fontWidth * CGFloat(gColumn), height: _fontHeight * CGFloat(gRow))
        if self.frame.size != targetSize || self.frame.origin != .zero {
            self.frame = CGRect(origin: .zero, size: targetSize)
        }

        renderStyleCache.refresh(from: config, fontWidth: _fontWidth, fontHeight: _fontHeight)
        let recreated = recreateRowBackingStoresIfNeeded(force: false)

        _markedText = nil
        _selectedRange = NSRange(location: NSNotFound, length: 0)
        _markedRange = NSRange(location: NSNotFound, length: 0)
        if let tf = _textField {
            tf.isHidden = true
            tf.updateFontSize(config.chineseFontSize)
        }

        syncOverlayLayerFrames()
        updateCursorLayer()
        updateSelectionLayer(force: true)

        var didFullRedraw = false
        if let terminal = frontMostTerminal() {
            if recreated || terminal.hasAnyDirtyRow {
                terminal.setAllDirty()
                updateBackedImage()
                didFullRedraw = true
            }
        } else if let mainLayer = self.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            mainLayer.backgroundColor = renderStyleCache.cgColor(index: 9, hilite: false)
            CATransaction.commit()
        }
        return didFullRedraw
    }

    public override func layout() {
        super.layout()
        syncOverlayLayerFrames()
        if bounds.width > 0 && bounds.height > 0 {
            let recreated = recreateRowBackingStoresIfNeeded(force: false)
            if recreated, let terminal = frontMostTerminal() {
                terminal.setAllDirty()
                updateBackedImage()
            }
        }
        updateSelectionLayer()
        updateCursorLayer()
    }

    private func syncOverlayLayerFrames() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        rowsContainerLayer.frame = b
        blinkLayer.frame = b
        urlUnderlineLayer.frame = b
        selectionLayer.frame = b
        for sublayer in blinkSublayers.values {
            sublayer.frame = b
        }
        CATransaction.commit()
    }

    @discardableResult
    private func recreateRowBackingStoresIfNeeded(force: Bool = false) -> Bool {
        let config = YLLGlobalConfig.sharedInstance()
        let gRow = max(1, Int(config.row))
        let gColumn = max(1, Int(config.column))
        let viewWidth = CGFloat(gColumn) * _fontWidth
        let scale = self.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let pixelWidth = Int((viewWidth * scale).rounded())
        let rowPixelHeight = Int((_fontHeight * scale).rounded())
        guard pixelWidth > 0 && rowPixelHeight > 0 else { return false }

        if !force &&
            backingPixelWidth == pixelWidth &&
            backingRowPixelHeight == rowPixelHeight &&
            backingRowCount == gRow &&
            backingScale == scale &&
            rowContexts.count == gRow &&
            rowLayers.count == gRow {
            return false
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let bgColor = renderStyleCache.cgColor(index: 9, hilite: false)

        var newContexts: [CGContext] = []
        newContexts.reserveCapacity(gRow)
        var newLayers: [CALayer] = []
        newLayers.reserveCapacity(gRow)

        let rowRect = CGRect(x: 0, y: 0, width: viewWidth, height: _fontHeight)

        var firstRowImage: CGImage?
        for r in 0..<gRow {
            guard let ctx = CGContext(
                data: nil,
                width: pixelWidth,
                height: rowPixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            ctx.scaleBy(x: scale, y: scale)
            ctx.setFillColor(bgColor)
            ctx.fill(rowRect)

            let img = ctx.makeImage()
            if r == 0 {
                firstRowImage = img
            }

            let layer = CALayer()
            layer.actions = Self.disabledLayerActions
            layer.isOpaque = true
            layer.contentsScale = scale
            layer.frame = CGRect(
                x: 0,
                y: CGFloat(gRow - 1 - r) * _fontHeight,
                width: viewWidth,
                height: _fontHeight
            )
            layer.contents = img

            newContexts.append(ctx)
            newLayers.append(layer)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rowsContainerLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        for layer in newLayers {
            rowsContainerLayer.addSublayer(layer)
        }
        CATransaction.commit()

        rowContexts = newContexts
        rowLayers = newLayers
        backingPixelWidth = pixelWidth
        backingRowPixelHeight = rowPixelHeight
        backingRowCount = gRow
        backingScale = scale

        _bitmapContext = rowContexts.first
        _backedImageCG = firstRowImage
        return true
    }

    // MARK: - Actions (See YLView+Actions.swift)

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let action = menuItem.action
        if action == #selector(copy(_:)) && (frontMostTerminal() == nil || _selectionLength == 0) {
            return false
        } else if (action == #selector(paste(_:)) ||
                    action == #selector(pasteWrap(_:)) ||
                    action == #selector(pasteColor(_:))) && !connected() {
            return false
        } else if action == #selector(selectAll(_:)) && frontMostTerminal() == nil {
            return false
        }
        return true
    }

    @objc public func refreshHiddenRegion() {
        guard let ds = frontMostTerminal() else { return }
        let config = YLLGlobalConfig.sharedInstance()
        let gRow = Int(config.row)
        let gColumn = Int(config.column)

        for r in 0..<gRow {
            let row32 = Int32(r)
            ds.withRowBuffer(row32) { currRow in
                let cols = min(gColumn, currRow.count)
                for c in 0..<cols {
                    let attr = currRow[c].attr
                    if attr.isHidden {
                        ds.setDirty(true, atRow: row32, column: Int32(c))
                        let db = attr.doubleByte
                        if db == 1 && c + 1 < cols {
                            ds.setDirty(true, atRow: row32, column: Int32(c + 1))
                        } else if db == 2 && c > 0 {
                            ds.setDirty(true, atRow: row32, column: Int32(c - 1))
                        }
                    }
                }
            }
        }
    }

    @objc(loadUrlOfString:)
    public func loadUrl(of urlString: String) {
        guard let url = URL(string: urlString) else { return }
        cancelPendingHoverPreview()

        let isImage = YLContextualMenuManager.sharedInstance.isImageURL(url)
        let isHTTPS = url.scheme?.lowercased() == "https"
        if isImage && _shouldUseImagePreviewer && isHTTPS {
            let previewer = YLImagePreviewer(url: url, allowBrowserFallback: true)
            previewer.opensInBackground = _shouldOpenUrlInBackground
            let style = UserDefaults.standard.string(forKey: "ImagePreviewStyle") ?? "popover"
            if style == "popover" {
                let centerRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
                previewer.showPopover(relativeTo: centerRect, of: self, preferredEdge: .minY)
            } else {
                previewer.showLoadingWindow()
            }
        } else {
            openInSystemBrowser(url)
        }
    }

    func openInSystemBrowser(_ url: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !_shouldOpenUrlInBackground
        NSWorkspace.shared.open(url, configuration: configuration, completionHandler: nil)
    }

    func resolveShortUrl(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5.0

        let redirectDelegate = URLSessionRedirectDelegate(originalURL: url) { [weak self] resolvedURL, fallbackToBrowser in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if fallbackToBrowser {
                    self.openInSystemBrowser(resolvedURL)
                } else {
                    self.loadUrl(of: resolvedURL.absoluteString)
                }
            }
        }
        let session = URLSession(configuration: .ephemeral, delegate: redirectDelegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        task.resume()
        session.finishTasksAndInvalidate()
    }

    // MARK: - Conversion
    @objc(convertIndexFromPoint:)
    public func convertIndex(from p: NSPoint) -> Int {
        let config = YLLGlobalConfig.sharedInstance()
        let gRow = Int(config.row)
        let gColumn = Int(config.column)

        var pt = p
        if pt.x >= CGFloat(gColumn) * _fontWidth { pt.x = CGFloat(gColumn) * _fontWidth - 0.001 }
        if pt.y >= CGFloat(gRow) * _fontHeight { pt.y = CGFloat(gRow) * _fontHeight - 0.001 }
        if pt.x < 0 { pt.x = 0 }
        if pt.y < 0 { pt.y = 0 }

        let cx = Int(pt.x / _fontWidth)
        let cy = gRow - Int(pt.y / _fontHeight) - 1
        return cy * gColumn + cx
    }

    // MARK: - Drawing & Layer-Update Pipeline
    @objc public func tick() {
        autoreleasepool {
            updateBackedImage()
            updateCursorLayer()
        }
    }

    public override var wantsUpdateLayer: Bool {
        return true
    }

    public override func updateLayer() {
        guard let mainLayer = self.layer else { return }
        let config = YLLGlobalConfig.sharedInstance()
        let bgColor = renderStyleCache.cgColor(index: 9, hilite: false)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mainLayer.backgroundColor = bgColor

        if let ds = frontMostTerminal() {
            let hasBlink = ds.hasBlinkCell()
            if hasBlink && blinkOverlayDirty {
                rebuildBlinkOverlay(for: ds)
            }
            blinkLayer.isHidden = !(hasBlink && config.blinkTicker)
        } else {
            blinkLayer.isHidden = true
        }
        CATransaction.commit()
    }

    public func drawBlink(in context: CGContext) {
        let config = YLLGlobalConfig.sharedInstance()
        guard config.blinkTicker else { return }
        guard let ds = frontMostTerminal(), ds.hasBlinkCell() else { return }

        let gRow = Int(config.row)
        let gColumn = Int(config.column)

        for r in 0..<gRow where ds.hasBlinkCell(inRow: Int32(r)) {
            ds.withRowBuffer(Int32(r)) { currRow in
                let cols = min(gColumn, currRow.count)
                let rowY = CGFloat(gRow - r - 1) * _fontHeight
                for c in 0..<cols {
                    let cellItem = currRow[c]
                    if cellItem.isBlink {
                        let bgColor = renderStyleCache.cgColor(index: cellItem.attr.bgColorIndex, hilite: cellItem.attr.bgBold)
                        context.setFillColor(bgColor)
                        context.fill(CGRect(x: CGFloat(c) * _fontWidth, y: rowY, width: _fontWidth, height: _fontHeight))
                    }
                }
            }
        }
    }

    @objc public func updateBackedImage() {
        let config = YLLGlobalConfig.sharedInstance()
        let gRow = Int(config.row)
        let gColumn = Int(config.column)

        guard let ds = frontMostTerminal() else {
            renderStyleCache.refresh(from: config, fontWidth: _fontWidth, fontHeight: _fontHeight)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.layer?.backgroundColor = renderStyleCache.cgColor(index: 9, hilite: false)
            rowsContainerLayer.isHidden = true
            blinkLayer.isHidden = true
            urlUnderlineLayer.path = nil
            urlUnderlineLayer.isHidden = true
            hasDisplayedURLUnderlines = false
            CATransaction.commit()
            updateCursorLayer()
            updateSelectionLayer()
            return
        }

        ds.syncEncodingIfNeeded()

        // Ensure per-row backing stores exist (handles first draw or scale/geometry change)
        let recreated = recreateRowBackingStoresIfNeeded(force: false)
        if recreated {
            ds.setAllDirty()
        }

        // Fast early return when no row is dirty: zero bitmap writes, zero makeImage() copies
        guard ds.hasAnyDirtyRow else {
            updateCursorLayer()
            return
        }

        // Snapshot YLLGlobalConfig ONCE per dirty frame (never inside per-row/per-cell loops)
        renderStyleCache.refresh(from: config, fontWidth: _fontWidth, fontHeight: _fontHeight)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.layer?.backgroundColor = renderStyleCache.cgColor(index: 9, hilite: false)
        rowsContainerLayer.isHidden = false

        let smoothFonts = renderStyleCache.shouldSmoothFonts
        let safeRowCount = min(gRow, rowContexts.count, rowLayers.count)

        for r in 0..<safeRowCount {
            let row32 = Int32(r)
            guard ds.isRowDirty(row32) else { continue }
            let ctx = rowContexts[r]

            // 1. Paint dirty background spans into this row's local context (y = 0)
            var x = 0
            while x < gColumn {
                if ds.isDirty(atRow: row32, column: Int32(x)) {
                    let startx = x
                    while x < gColumn && ds.isDirty(atRow: row32, column: Int32(x)) {
                        x += 1
                    }
                    updateBackgroundInternal(forRow: row32, from: Int32(startx), to: Int32(x), context: ctx, rowOriginY: 0, terminal: ds, style: renderStyleCache)
                }
                x += 1
            }

            // 2. Paint text, special symbols, and underlines into this row's local context (y = 0)
            ctx.saveGState()
            ctx.setShouldSmoothFonts(smoothFonts)
            drawStringInternal(forRow: row32, context: ctx, rowOriginY: 0, terminal: ds, style: renderStyleCache)
            ctx.restoreGState()

            ds.clearDirty(forRow: row32)
            let rowImg = ctx.makeImage()
            rowLayers[r].contents = rowImg
            if r == 0 || self._backedImageCG == nil {
                self._backedImageCG = rowImg
            }
        }

        // 3. Update GPU URL underline layer ONLY when URLs exist or need clearing
        updateURLUnderlineLayer(for: ds, gRow: gRow, gColumn: gColumn)

        // 4. Update GPU blink overlay ONLY when blink cells exist or need clearing
        let hasBlink = ds.hasBlinkCell()
        if hasBlink {
            blinkOverlayDirty = true
            if config.blinkTicker {
                rebuildBlinkOverlay(for: ds)
                blinkLayer.isHidden = false
            } else {
                blinkLayer.isHidden = true
            }
        } else {
            blinkOverlayDirty = false
            if !blinkSublayers.isEmpty {
                for sub in blinkSublayers.values {
                    sub.removeFromSuperlayer()
                }
                blinkSublayers.removeAll(keepingCapacity: true)
            }
            blinkLayer.isHidden = true
        }

        CATransaction.commit()

        updateCursorLayer()
        postThrottledAccessibilityValueChanged()
    }

    private func updateURLUnderlineLayer(for ds: YLTerminal, gRow: Int, gColumn: Int) {
        guard ds.hasAnyURL else {
            if hasDisplayedURLUnderlines {
                urlUnderlineLayer.path = nil
                urlUnderlineLayer.isHidden = true
                hasDisplayedURLUnderlines = false
            }
            return
        }

        let path = CGMutablePath()
        var hasSegments = false

        for r in 0..<gRow where ds.hasURL(inRow: Int32(r)) {
            let y = CGFloat(gRow - r - 1) * _fontHeight + 0.5
            ds.withRowBuffer(Int32(r)) { currRow in
                let cols = min(gColumn, currRow.count)
                var c = 0
                while c < cols {
                    if currRow[c].attr.url {
                        let start = c
                        while c < cols && currRow[c].attr.url {
                            c += 1
                        }
                        path.move(to: CGPoint(x: CGFloat(start) * _fontWidth, y: y))
                        path.addLine(to: CGPoint(x: CGFloat(c) * _fontWidth, y: y))
                        hasSegments = true
                    }
                    c += 1
                }
            }
        }

        if hasSegments {
            urlUnderlineLayer.path = path
            urlUnderlineLayer.isHidden = false
            hasDisplayedURLUnderlines = true
        } else {
            urlUnderlineLayer.path = nil
            urlUnderlineLayer.isHidden = true
            hasDisplayedURLUnderlines = false
        }
    }

    private func rebuildBlinkOverlay(for ds: YLTerminal) {
        blinkOverlayDirty = false
        let gRow = renderStyleCache.row
        let gColumn = renderStyleCache.column

        var pathsByColorKey: [Int: CGMutablePath] = [:]

        for r in 0..<gRow where ds.hasBlinkCell(inRow: Int32(r)) {
            let rowY = CGFloat(gRow - r - 1) * _fontHeight
            ds.withRowBuffer(Int32(r)) { currRow in
                let cols = min(gColumn, currRow.count)
                var c = 0
                while c < cols {
                    let cellItem = currRow[c]
                    if cellItem.isBlink {
                        let bgIdx = cellItem.attr.bgColorIndex
                        let bgBold = cellItem.attr.bgBold
                        let key = (bgBold ? 10 : 0) + ((bgIdx >= 0 && bgIdx < 10) ? bgIdx : 9)
                        let startCol = c
                        c += 1
                        while c < cols {
                            let nextCell = currRow[c]
                            if !nextCell.isBlink { break }
                            let nextIdx = nextCell.attr.bgColorIndex
                            let nextKey = (nextCell.attr.bgBold ? 10 : 0) + ((nextIdx >= 0 && nextIdx < 10) ? nextIdx : 9)
                            if nextKey != key { break }
                            c += 1
                        }
                        let rect = CGRect(
                            x: CGFloat(startCol) * _fontWidth,
                            y: rowY,
                            width: CGFloat(c - startCol) * _fontWidth,
                            height: _fontHeight
                        )
                        if let existing = pathsByColorKey[key] {
                            existing.addRect(rect)
                        } else {
                            let p = CGMutablePath()
                            p.addRect(rect)
                            pathsByColorKey[key] = p
                        }
                    } else {
                        c += 1
                    }
                }
            }
        }

        // Remove stale color sublayers
        for (key, layer) in blinkSublayers where pathsByColorKey[key] == nil {
            layer.removeFromSuperlayer()
            blinkSublayers.removeValue(forKey: key)
        }

        // Update or create shape layers per active blink background color
        let b = bounds
        for (key, path) in pathsByColorKey {
            let shapeLayer: CAShapeLayer
            if let existing = blinkSublayers[key] {
                shapeLayer = existing
            } else {
                let created = CAShapeLayer()
                created.actions = Self.disabledLayerActions
                created.strokeColor = nil
                created.frame = b
                blinkLayer.addSublayer(created)
                blinkSublayers[key] = created
                shapeLayer = created
            }
            let hilite = key >= 10
            let idx = key % 10
            shapeLayer.fillColor = renderStyleCache.cgColor(index: idx, hilite: hilite)
            shapeLayer.frame = b
            shapeLayer.path = path
        }
    }

    // MARK: - Overrides
    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    public override var acceptsFirstResponder: Bool {
        return true
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let config = YLLGlobalConfig.sharedInstance()
        renderStyleCache.refresh(from: config, fontWidth: _fontWidth, fontHeight: _fontHeight)
        recreateRowBackingStoresIfNeeded(force: true)
        frontMostTerminal()?.setAllDirty()
        updateBackedImage()
    }

    public override var canBecomeKeyView: Bool {
        return true
    }

    public override var isFlipped: Bool {
        return false
    }

    public override var isOpaque: Bool {
        return true
    }

    // MARK: - Accessibility
    public override func isAccessibilityElement() -> Bool {
        return true
    }

    public override func accessibilityRole() -> NSAccessibility.Role? {
        return .textArea
    }

    public override func accessibilityRoleDescription() -> String? {
        return NSAccessibility.Role.description(for: self)
    }

    public override func accessibilityLabel() -> String? {
        if let name = frontMostConnection()?.connectionName, !name.isEmpty {
            return name
        }
        return NSLocalizedString("Terminal", comment: "Accessibility label for terminal canvas")
    }

    public override func accessibilityValue() -> Any? {
        return frontMostTerminal()?.accessibilityScreenText() ?? ""
    }

    public override func accessibilityNumberOfCharacters() -> Int {
        return (frontMostTerminal()?.accessibilityScreenText() ?? "").utf16.count
    }

    public override func accessibilitySelectedText() -> String? {
        return selectedPlainString() ?? ""
    }

    public override func accessibilitySelectedTextRange() -> NSRange {
        guard let ds = frontMostTerminal() else { return NSRange(location: 0, length: 0) }
        if _selectionLength == 0 {
            let text = ds.accessibilityScreenText()
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let rowIdx = max(0, min(Int(ds.cursorRow), lines.count - 1))
            var offset = 0
            for i in 0..<rowIdx {
                offset += lines[i].utf16.count + 1
            }
            if rowIdx < lines.count {
                offset += min(Int(ds.cursorColumn), lines[rowIdx].utf16.count)
            }
            return NSRange(location: offset, length: 0)
        }
        let selected = selectedPlainString() ?? ""
        return NSRange(location: 0, length: selected.utf16.count)
    }

    private func postThrottledAccessibilityValueChanged() {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let now = ContinuousClock.now
        if let last = lastA11yValueNotifyTime, last.duration(to: now) < .milliseconds(250) {
            return
        }
        lastA11yValueNotifyTime = now
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    // MARK: - Accessors & Helpers
    @objc public func connected() -> Bool {
        return frontMostConnection()?.connected ?? false
    }

    @objc public func frontMostTerminal() -> YLTerminal? {
        return frontMostConnection()?.terminal
    }

    @objc public func frontMostConnection() -> YLConnection? {
        return selectedTabViewItem?.connection
    }

    @objc public func selectedPlainString() -> String? {
        if _selectionLength == 0 { return nil }

        let location: Int
        let length: Int
        if _selectionLength >= 0 {
            location = Int(_selectionLocation)
            length = Int(_selectionLength)
        } else {
            location = Int(_selectionLocation + _selectionLength)
            length = 0 - Int(_selectionLength)
        }
        return frontMostTerminal()?.stringFromIndex(Int32(location), length: Int32(length))
    }

    @objc public func hasBlinkCell() -> Bool {
        return frontMostTerminal()?.hasBlinkCell() ?? false
    }

    // MARK: - SwiftBridge Compatibility
    @objc public func swiftFrontMostTerminal() -> YLTerminal? {
        return frontMostTerminal()
    }

    // MARK: - Internal Helpers
    func isEnglishNumberAlphabet(_ c: UInt8) -> Bool {
        return (UInt8(ascii: "0") <= c && c <= UInt8(ascii: "9")) ||
               (UInt8(ascii: "A") <= c && c <= UInt8(ascii: "Z")) ||
               (UInt8(ascii: "a") <= c && c <= UInt8(ascii: "z")) ||
               (c == UInt8(ascii: "-")) ||
               (c == UInt8(ascii: "_")) ||
               (c == UInt8(ascii: "."))
    }

    // MARK: - Layer Setup & GPU Updates
    private func setupLayers() {
        guard let mainLayer = self.layer else { return }

        mainLayer.actions = Self.disabledLayerActions

        let managedLayers: [CALayer] = [rowsContainerLayer, blinkLayer, urlUnderlineLayer, selectionLayer, cursorLayer]
        for layer in managedLayers {
            layer.removeFromSuperlayer()
            layer.actions = Self.disabledLayerActions
        }

        rowsContainerLayer.frame = mainLayer.bounds
        mainLayer.addSublayer(rowsContainerLayer)

        blinkLayer.frame = mainLayer.bounds
        blinkLayer.isHidden = true
        mainLayer.addSublayer(blinkLayer)

        urlUnderlineLayer.strokeColor = NSColor.orange.cgColor
        urlUnderlineLayer.fillColor = nil
        urlUnderlineLayer.lineWidth = 1.0
        urlUnderlineLayer.frame = mainLayer.bounds
        urlUnderlineLayer.isHidden = true
        mainLayer.addSublayer(urlUnderlineLayer)

        selectionLayer.fillColor = NSColor(srgbRed: 0.6, green: 0.9, blue: 0.6, alpha: 0.4).cgColor
        selectionLayer.strokeColor = nil
        selectionLayer.frame = mainLayer.bounds
        selectionLayer.isHidden = true
        mainLayer.addSublayer(selectionLayer)

        cursorLayer.backgroundColor = NSColor.white.cgColor
        cursorLayer.frame = .zero
        cursorLayer.isHidden = true
        mainLayer.addSublayer(cursorLayer)
    }

    @objc public func updateCursor() {
        updateCursorLayer()
    }

    public func updateCursorLayer() {
        guard let ds = frontMostTerminal() else {
            if !cursorLayer.isHidden {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                cursorLayer.isHidden = true
                CATransaction.commit()
            }
            return
        }
        let gRow = Int(YLLGlobalConfig.sharedInstance().row)
        let cursorX = CGFloat(ds.cursorColumn) * _fontWidth
        let cursorY = CGFloat(gRow - 1 - Int(ds.cursorRow)) * _fontHeight + 1
        let targetFrame = CGRect(x: cursorX, y: cursorY, width: _fontWidth, height: 2.0)

        if cursorLayer.isHidden || cursorLayer.frame != targetFrame || _x != ds.cursorColumn || _y != ds.cursorRow {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorLayer.frame = targetFrame
            cursorLayer.isHidden = false
            CATransaction.commit()
            _x = ds.cursorColumn
            _y = ds.cursorRow
        }
    }

    public func updateSelectionLayer(force: Bool = false) {
        let hasTerminal = frontMostTerminal() != nil
        if !force &&
            lastSelectionLoc == _selectionLocation &&
            lastSelectionLen == _selectionLength &&
            lastSelectionWidth == _fontWidth &&
            lastSelectionHeight == _fontHeight &&
            lastSelectionHasTerminal == hasTerminal {
            return
        }
        lastSelectionLoc = _selectionLocation
        lastSelectionLen = _selectionLength
        lastSelectionWidth = _fontWidth
        lastSelectionHeight = _fontHeight
        lastSelectionHasTerminal = hasTerminal

        guard hasTerminal, _selectionLength != 0 else {
            if !selectionLayer.isHidden || selectionLayer.path != nil {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                selectionLayer.path = nil
                selectionLayer.isHidden = true
                CATransaction.commit()
            }
            return
        }

        let config = YLLGlobalConfig.sharedInstance()
        let gRow = Int(config.row)
        let gColumn = Int(config.column)
        guard gRow > 0 && gColumn > 0 else { return }

        var location = Int(_selectionLocation)
        var length = Int(_selectionLength)

        if length < 0 {
            location += length
            length = -length
        }
        if location < 0 {
            length += location
            location = 0
        }
        guard length > 0 else { return }

        var x = location % gColumn
        var y = location / gColumn

        let path = CGMutablePath()
        while length > 0 && y < gRow {
            if x + length <= gColumn {
                let rect = CGRect(x: CGFloat(x) * _fontWidth, y: CGFloat(gRow - y - 1) * _fontHeight, width: _fontWidth * CGFloat(length), height: _fontHeight)
                path.addRect(rect)
                length = 0
            } else {
                let rect = CGRect(x: CGFloat(x) * _fontWidth, y: CGFloat(gRow - y - 1) * _fontHeight, width: _fontWidth * CGFloat(gColumn - x), height: _fontHeight)
                path.addRect(rect)
                length -= (gColumn - x)
            }
            x = 0
            y += 1
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionLayer.frame = bounds
        selectionLayer.path = path
        selectionLayer.isHidden = false
        CATransaction.commit()
    }
}

// MARK: - Weak DisplayLink Target Proxy
private final class DisplayLinkProxy: NSObject {
    weak var owner: YLView?

    init(owner: YLView) {
        self.owner = owner
    }

    @objc @MainActor func step(_ link: CADisplayLink) {
        owner?.handleDisplayLink(link)
    }
}

// MARK: - Sendable URLSessionRedirectDelegate (HTTP HEAD, Ephemeral Session, Zero @unchecked Sendable)
private final class URLSessionRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let originalURL: URL
    private let didHandle = OSAllocatedUnfairLock(initialState: false)
    private let onResolved: @Sendable (URL, Bool) -> Void

    init(originalURL: URL, onResolved: @escaping @Sendable (URL, Bool) -> Void) {
        self.originalURL = originalURL
        self.onResolved = onResolved
    }

    private func claimHandling() -> Bool {
        didHandle.withLock { handled in
            if handled { return false }
            handled = true
            return true
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if claimHandling(), let redirectedURL = request.url {
            onResolved(redirectedURL, false)
        }
        completionHandler(nil) // Cancel redirection since we only need the resolved target URL
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard claimHandling() else { return }
        if error == nil, let finalURL = task.response?.url {
            onResolved(finalURL, false)
        } else {
            onResolved(originalURL, true)
        }
    }
}
