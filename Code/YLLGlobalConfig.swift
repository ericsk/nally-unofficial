import Foundation
import Observation
import Cocoa

@MainActor
@Observable
@objc(YLLGlobalConfig)
public class YLLGlobalConfig: NSObject {
    private static var sSharedInstance: YLLGlobalConfig?

    @objc public class func sharedInstance() -> YLLGlobalConfig {
        if sSharedInstance == nil {
            sSharedInstance = YLLGlobalConfig()
        }
        return sSharedInstance!
    }

    @ObservationIgnored private var isInitializing = true
    @ObservationIgnored public var onAppearanceChange: (() -> Void)?
    @ObservationIgnored public var onLayoutChange: (() -> Void)?
    @ObservationIgnored public var onMessageCountChange: ((Int32) -> Void)?
    @ObservationIgnored public var onHiddenTextChange: (() -> Void)?
    @ObservationIgnored public var onDetectDoubleByteChange: ((Bool) -> Void)?
    @ObservationIgnored public var onAntiIdleChange: ((Bool) -> Void)?

    // Store 2x10 color tables (0 = normal, 1 = hilite).
    // Ignored by @Observable so mutating one color only notifies that specific color's keyPath.
    @ObservationIgnored private var colorTable: [[NSColor]] = Array(
        repeating: Array(repeating: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1.0), count: 10),
        count: 2
    )

    // Store 2x10 CoreText attributes
    @ObservationIgnored private var cCTAttribute: [[CFDictionary?]] = Array(repeating: Array(repeating: nil, count: 10), count: 2)
    @ObservationIgnored private var eCTAttribute: [[CFDictionary?]] = Array(repeating: Array(repeating: nil, count: 10), count: 2)

    @ObservationIgnored public var chineseCTFont: CTFont?
    @ObservationIgnored public var englishCTFont: CTFont?

    // Coalesced color UserDefaults persistence during color picker drags
    @ObservationIgnored private var pendingColorWrites: [String: NSColor] = [:]
    @ObservationIgnored private var colorSaveTask: Task<Void, Never>?

    public func chineseAttribute(withHilite hilite: Int, index: Int) -> CFDictionary? {
        guard index >= 0 && index < 10 && hilite >= 0 && hilite < 2 else { return nil }
        return cCTAttribute[hilite][index]
    }

    public func englishAttribute(withHilite hilite: Int, index: Int) -> CFDictionary? {
        guard index >= 0 && index < 10 && hilite >= 0 && hilite < 2 else { return nil }
        return eCTAttribute[hilite][index]
    }

    // Modern Observable Properties
    public var messageCount: Int32 = 0 {
        didSet {
            guard !isInitializing else { return }
            onMessageCountChange?(messageCount)
        }
    }
    public var row: Int32 = 24
    public var column: Int32 = 80
    public var cellWidth: CGFloat = 12.0 {
        didSet {
            guard !isInitializing, oldValue != cellWidth else { return }
            UserDefaults.standard.set(Float(cellWidth), forKey: "CellWidth")
            onLayoutChange?()
        }
    }
    public var cellHeight: CGFloat = 24.0 {
        didSet {
            guard !isInitializing, oldValue != cellHeight else { return }
            UserDefaults.standard.set(Float(cellHeight), forKey: "CellHeight")
            onLayoutChange?()
        }
    }
    public var showHiddenText: Bool = false {
        didSet {
            guard !isInitializing, oldValue != showHiddenText else { return }
            UserDefaults.standard.set(showHiddenText, forKey: "ShowHiddenText")
            onHiddenTextChange?()
        }
    }
    public var shouldSmoothFonts: Bool = false {
        didSet {
            guard !isInitializing, oldValue != shouldSmoothFonts else { return }
            UserDefaults.standard.set(shouldSmoothFonts, forKey: "ShouldSmoothFonts")
            onAppearanceChange?()
        }
    }
    public var repeatBounce: Bool = false {
        didSet {
            guard !isInitializing, oldValue != repeatBounce else { return }
            UserDefaults.standard.set(repeatBounce, forKey: "RepeatBounce")
        }
    }
    public var detectDoubleByte: Bool = false {
        didSet {
            guard !isInitializing, oldValue != detectDoubleByte else { return }
            UserDefaults.standard.set(detectDoubleByte, forKey: "DetectDoubleByte")
            onDetectDoubleByteChange?(detectDoubleByte)
        }
    }
    public var shouldPreferImagePreviewer: Bool = true {
        didSet {
            guard !isInitializing, oldValue != shouldPreferImagePreviewer else { return }
            UserDefaults.standard.set(shouldPreferImagePreviewer, forKey: "ShouldPreferImagePreviewer")
        }
    }
    public var enableMouseWheelScroll: Bool = true {
        didSet {
            guard !isInitializing, oldValue != enableMouseWheelScroll else { return }
            UserDefaults.standard.set(enableMouseWheelScroll, forKey: "EnableMouseWheelScroll")
        }
    }
    public var defaultEncoding: YLEncoding = .YLBig5Encoding {
        didSet {
            guard !isInitializing, oldValue != defaultEncoding else { return }
            UserDefaults.standard.set(Int(defaultEncoding.rawValue), forKey: "DefaultEncoding")
        }
    }
    public var defaultANSIColorKey: YLANSIColorKey = .YLCtrlUANSIColorKey {
        didSet {
            guard !isInitializing, oldValue != defaultANSIColorKey else { return }
            UserDefaults.standard.set(Int(defaultANSIColorKey.rawValue), forKey: "DefaultANSIColorKey")
        }
    }
    public var antiIdleEnabled: Bool = false {
        didSet {
            guard !isInitializing, oldValue != antiIdleEnabled else { return }
            UserDefaults.standard.set(antiIdleEnabled, forKey: "AntiIdleEnabled")
            onAntiIdleChange?(antiIdleEnabled)
        }
    }
    public var antiIdleInterval: Int = 120 {
        didSet {
            guard !isInitializing else { return }
            let clamped = max(30, min(600, antiIdleInterval))
            if clamped != antiIdleInterval {
                antiIdleInterval = clamped
                return
            }
            guard oldValue != antiIdleInterval else { return }
            UserDefaults.standard.set(antiIdleInterval, forKey: "AntiIdleInterval")
        }
    }
    @ObservationIgnored public var blinkTicker: Bool = false

    public var chineseFontSize: CGFloat = 22.0 {
        didSet {
            guard !isInitializing, oldValue != chineseFontSize else { return }
            UserDefaults.standard.set(Float(chineseFontSize), forKey: "ChineseFontSize")
            refreshFont()
            onAppearanceChange?()
        }
    }
    public var englishFontSize: CGFloat = 18.0 {
        didSet {
            guard !isInitializing, oldValue != englishFontSize else { return }
            UserDefaults.standard.set(Float(englishFontSize), forKey: "EnglishFontSize")
            refreshFont()
            onAppearanceChange?()
        }
    }
    public var chineseFontPaddingLeft: CGFloat = 1.0 {
        didSet {
            guard !isInitializing, oldValue != chineseFontPaddingLeft else { return }
            UserDefaults.standard.set(Float(chineseFontPaddingLeft), forKey: "ChinesePaddingLeft")
            onAppearanceChange?()
        }
    }
    public var englishFontPaddingLeft: CGFloat = 1.0 {
        didSet {
            guard !isInitializing, oldValue != englishFontPaddingLeft else { return }
            UserDefaults.standard.set(Float(englishFontPaddingLeft), forKey: "EnglishPaddingLeft")
            onAppearanceChange?()
        }
    }
    public var chineseFontPaddingBottom: CGFloat = 1.0 {
        didSet {
            guard !isInitializing, oldValue != chineseFontPaddingBottom else { return }
            UserDefaults.standard.set(Float(chineseFontPaddingBottom), forKey: "ChinesePaddingBottom")
            onAppearanceChange?()
        }
    }
    public var englishFontPaddingBottom: CGFloat = 2.0 {
        didSet {
            guard !isInitializing, oldValue != englishFontPaddingBottom else { return }
            UserDefaults.standard.set(Float(englishFontPaddingBottom), forKey: "EnglishPaddingBottom")
            onAppearanceChange?()
        }
    }
    public var chineseFontName: String = "HiraKakuPro-W3" {
        didSet {
            guard !isInitializing, oldValue != chineseFontName else { return }
            UserDefaults.standard.set(chineseFontName, forKey: "ChineseFontName")
            refreshFont()
            onAppearanceChange?()
        }
    }
    public var englishFontName: String = "Monaco" {
        didSet {
            guard !isInitializing, oldValue != englishFontName else { return }
            UserDefaults.standard.set(englishFontName, forKey: "EnglishFontName")
            refreshFont()
            onAppearanceChange?()
        }
    }
    @ObservationIgnored public var bgColorIndex: Int32 = 9
    @ObservationIgnored public var fgColorIndex: Int32 = 7

    public override init() {
        super.init()
        defer { isInitializing = false }
        let defaults = UserDefaults.standard

        showHiddenText = defaults.bool(forKey: "ShowHiddenText")
        shouldSmoothFonts = defaults.bool(forKey: "ShouldSmoothFonts")
        detectDoubleByte = defaults.bool(forKey: "DetectDoubleByte")
        defaultEncoding = YLEncoding(rawValue: UInt16(defaults.integer(forKey: "DefaultEncoding"))) ?? .YLBig5Encoding
        defaultANSIColorKey = YLANSIColorKey(rawValue: UInt16(defaults.integer(forKey: "DefaultANSIColorKey"))) ?? .YLCtrlUANSIColorKey
        repeatBounce = defaults.bool(forKey: "RepeatBounce")
        antiIdleEnabled = defaults.bool(forKey: "AntiIdleEnabled")
        let savedInterval = defaults.integer(forKey: "AntiIdleInterval")
        antiIdleInterval = savedInterval >= 30 ? min(600, savedInterval) : 120

        if defaults.object(forKey: "ShouldPreferImagePreviewer") != nil {
            shouldPreferImagePreviewer = defaults.bool(forKey: "ShouldPreferImagePreviewer")
        } else {
            shouldPreferImagePreviewer = true
        }
        if defaults.object(forKey: "EnableMouseWheelScroll") != nil {
            enableMouseWheelScroll = defaults.bool(forKey: "EnableMouseWheelScroll")
        } else {
            enableMouseWheelScroll = true
        }

        row = 24
        column = 80

        let width = defaults.float(forKey: "CellWidth")
        cellWidth = width == 0 ? 12.0 : CGFloat(width)

        let height = defaults.float(forKey: "CellHeight")
        cellHeight = height == 0 ? 24.0 : CGFloat(height)

        chineseFontName = defaults.string(forKey: "ChineseFontName") ?? "HiraKakuPro-W3"
        englishFontName = defaults.string(forKey: "EnglishFontName") ?? "Monaco"

        let cSize = defaults.float(forKey: "ChineseFontSize")
        chineseFontSize = cSize == 0 ? 22.0 : CGFloat(cSize)

        let eSize = defaults.float(forKey: "EnglishFontSize")
        englishFontSize = eSize == 0 ? 18.0 : CGFloat(eSize)

        if defaults.object(forKey: "ChinesePaddingLeft") != nil {
            chineseFontPaddingLeft = CGFloat(defaults.float(forKey: "ChinesePaddingLeft"))
        } else {
            chineseFontPaddingLeft = 1.0
        }

        if defaults.object(forKey: "EnglishPaddingLeft") != nil {
            englishFontPaddingLeft = CGFloat(defaults.float(forKey: "EnglishPaddingLeft"))
        } else {
            englishFontPaddingLeft = 1.0
        }

        if defaults.object(forKey: "ChinesePaddingBottom") != nil {
            chineseFontPaddingBottom = CGFloat(defaults.float(forKey: "ChinesePaddingBottom"))
        } else {
            chineseFontPaddingBottom = 1.0
        }

        if defaults.object(forKey: "EnglishPaddingBottom") != nil {
            englishFontPaddingBottom = CGFloat(defaults.float(forKey: "EnglishPaddingBottom"))
        } else {
            englishFontPaddingBottom = 2.0
        }

        // Colors init from user defaults or standard defaults
        loadColor(index: 0, key: "ColorBlack", defaultColor: NSColor(calibratedRed: 0.00, green: 0.00, blue: 0.00, alpha: 1.0))
        loadColor(index: 0, key: "ColorBlackHilite", hilite: true, defaultColor: NSColor(calibratedRed: 0.25, green: 0.25, blue: 0.25, alpha: 1.0))
        loadColor(index: 1, key: "ColorRed", defaultColor: NSColor(calibratedRed: 0.50, green: 0.00, blue: 0.00, alpha: 1.0))
        loadColor(index: 1, key: "ColorRedHilite", hilite: true, defaultColor: NSColor(calibratedRed: 1.00, green: 0.00, blue: 0.00, alpha: 1.0))
        loadColor(index: 2, key: "ColorGreen", defaultColor: NSColor(calibratedRed: 0.00, green: 0.50, blue: 0.00, alpha: 1.0))
        loadColor(index: 2, key: "ColorGreenHilite", hilite: true, defaultColor: NSColor(calibratedRed: 0.00, green: 1.00, blue: 0.00, alpha: 1.0))
        loadColor(index: 3, key: "ColorYellow", defaultColor: NSColor(calibratedRed: 0.50, green: 0.50, blue: 0.00, alpha: 1.0))
        loadColor(index: 3, key: "ColorYellowHilite", hilite: true, defaultColor: NSColor(calibratedRed: 1.00, green: 1.00, blue: 0.00, alpha: 1.0))
        loadColor(index: 4, key: "ColorBlue", defaultColor: NSColor(calibratedRed: 0.00, green: 0.00, blue: 0.50, alpha: 1.0))
        loadColor(index: 4, key: "ColorBlueHilite", hilite: true, defaultColor: NSColor(calibratedRed: 0.00, green: 0.00, blue: 1.00, alpha: 1.0))
        loadColor(index: 5, key: "ColorMagenta", defaultColor: NSColor(calibratedRed: 0.50, green: 0.00, blue: 0.50, alpha: 1.0))
        loadColor(index: 5, key: "ColorMagentaHilite", hilite: true, defaultColor: NSColor(calibratedRed: 1.00, green: 0.00, blue: 1.00, alpha: 1.0))
        loadColor(index: 6, key: "ColorCyan", defaultColor: NSColor(calibratedRed: 0.00, green: 0.50, blue: 0.50, alpha: 1.0))
        loadColor(index: 6, key: "ColorCyanHilite", hilite: true, defaultColor: NSColor(calibratedRed: 0.00, green: 1.00, blue: 1.00, alpha: 1.0))
        loadColor(index: 7, key: "ColorWhite", defaultColor: NSColor(calibratedRed: 0.50, green: 0.50, blue: 0.50, alpha: 1.0))
        loadColor(index: 7, key: "ColorWhiteHilite", hilite: true, defaultColor: NSColor(calibratedRed: 1.00, green: 1.00, blue: 1.00, alpha: 1.0))

        colorTable[0][8] = NSColor(calibratedRed: 0.75, green: 0.75, blue: 0.75, alpha: 1.0)
        colorTable[1][8] = NSColor(calibratedRed: 1.00, green: 1.00, blue: 1.00, alpha: 1.0)

        loadColor(index: 9, key: "ColorBG", defaultColor: NSColor(calibratedRed: 0.00, green: 0.00, blue: 0.00, alpha: 1.0))
        loadColor(index: 9, key: "ColorBGHilite", hilite: true, defaultColor: NSColor(calibratedRed: 0.00, green: 0.00, blue: 0.00, alpha: 1.0))

        bgColorIndex = 9
        fgColorIndex = 7

        refreshFont()
    }

    private func loadColor(index: Int, key: String, hilite: Bool = false, defaultColor: NSColor) {
        let h = hilite ? 1 : 0
        if let c = UserDefaults.standard.myColor(forKey: key) {
            colorTable[h][index] = c.usingColorSpace(.sRGB) ?? c
        } else {
            colorTable[h][index] = defaultColor
        }
    }

    private func saveColor(index: Int, key: String, hilite: Bool = false, color: NSColor?) {
        let h = hilite ? 1 : 0
        let c = (color ?? NSColor.black).usingColorSpace(.sRGB) ?? (color ?? NSColor.black)
        colorTable[h][index] = c
        pendingColorWrites[key] = c
        scheduleColorPersistenceFlush()
        if !isInitializing {
            refreshColorAttributes(hilite: h, index: index)
            onAppearanceChange?()
        }
    }

    private func scheduleColorPersistenceFlush() {
        colorSaveTask?.cancel()
        colorSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.flushPendingColorSaves()
        }
    }

    public func flushPendingColorSaves() {
        colorSaveTask?.cancel()
        colorSaveTask = nil
        guard !pendingColorWrites.isEmpty else { return }
        let writes = pendingColorWrites
        pendingColorWrites.removeAll()
        let defaults = UserDefaults.standard
        for (key, color) in writes {
            defaults.setMyColor(color, forKey: key)
        }
    }

    public func refreshColorAttributes(hilite: Int, index: Int) {
        guard index >= 0 && index < 10 && hilite >= 0 && hilite < 2 else { return }
        if chineseCTFont == nil || englishCTFont == nil {
            refreshFont()
            return
        }
        guard let cFont = chineseCTFont, let eFont = englishCTFont else { return }
        let number = NSNumber(value: 0)
        let cgColor = colorTable[hilite][index].cgColor

        let cDict: [CFString: Any] = [
            kCTFontAttributeName: cFont,
            kCTForegroundColorAttributeName: cgColor,
            kCTLigatureAttributeName: number
        ]
        cCTAttribute[hilite][index] = cDict as CFDictionary

        let eDict: [CFString: Any] = [
            kCTFontAttributeName: eFont,
            kCTForegroundColorAttributeName: cgColor,
            kCTLigatureAttributeName: number
        ]
        eCTAttribute[hilite][index] = eDict as CFDictionary
    }

    public func refreshFont() {
        let cFont = CTFontCreateWithName(chineseFontName as CFString, chineseFontSize, nil)
        let eFont = CTFontCreateWithName(englishFontName as CFString, englishFontSize, nil)
        chineseCTFont = cFont
        englishCTFont = eFont

        let number = NSNumber(value: 0)

        for i in 0..<10 {
            for j in 0..<2 {
                let cgColor = colorTable[j][i].cgColor
                let cDict: [CFString: Any] = [
                    kCTFontAttributeName: cFont,
                    kCTForegroundColorAttributeName: cgColor,
                    kCTLigatureAttributeName: number
                ]
                cCTAttribute[j][i] = cDict as CFDictionary

                let eDict: [CFString: Any] = [
                    kCTFontAttributeName: eFont,
                    kCTForegroundColorAttributeName: cgColor,
                    kCTLigatureAttributeName: number
                ]
                eCTAttribute[j][i] = eDict as CFDictionary
            }
        }
    }

    /// Batches font family name and point size updates into a single CoreText rebuild and redraw.
    public func setFont(chinese: Bool, name: String, size: CGFloat) {
        let clampedSize = max(6.0, size)
        isInitializing = true
        if chinese {
            chineseFontName = name
            chineseFontSize = clampedSize
        } else {
            englishFontName = name
            englishFontSize = clampedSize
        }
        isInitializing = false

        let defaults = UserDefaults.standard
        if chinese {
            defaults.set(name, forKey: "ChineseFontName")
            defaults.set(Float(clampedSize), forKey: "ChineseFontSize")
        } else {
            defaults.set(name, forKey: "EnglishFontName")
            defaults.set(Float(clampedSize), forKey: "EnglishFontSize")
        }

        refreshFont()
        onAppearanceChange?()
    }

    public func updateBlinkTicker() {
        blinkTicker = !blinkTicker
    }

    public func colorAtIndex(_ i: Int32, hilite h: Bool) -> NSColor {
        let hIdx = h ? 1 : 0
        if i >= 0 && i < 10 {
            return colorTable[hIdx][Int(i)]
        }
        return colorTable[0][9]
    }

    public func setColor(_ c: NSColor?, hilite h: Bool, atIndex i: Int32) {
        let hIdx = h ? 1 : 0
        guard i >= 0 && i < 10 else { return }
        let idx = Int(i)
        let update = {
            let color = c ?? NSColor.black
            self.colorTable[hIdx][idx] = color.usingColorSpace(.sRGB) ?? color
            if !self.isInitializing {
                self.refreshColorAttributes(hilite: hIdx, index: idx)
                self.onAppearanceChange?()
            }
        }
        if let keyPath = colorKeyPath(hilite: h, index: idx) {
            withMutation(keyPath: keyPath, update)
        } else {
            update()
        }
    }

    private func colorKeyPath(hilite: Bool, index: Int) -> KeyPath<YLLGlobalConfig, NSColor?>? {
        switch (hilite, index) {
        case (false, 0): return \.colorBlack
        case (true, 0): return \.colorBlackHilite
        case (false, 1): return \.colorRed
        case (true, 1): return \.colorRedHilite
        case (false, 2): return \.colorGreen
        case (true, 2): return \.colorGreenHilite
        case (false, 3): return \.colorYellow
        case (true, 3): return \.colorYellowHilite
        case (false, 4): return \.colorBlue
        case (true, 4): return \.colorBlueHilite
        case (false, 5): return \.colorMagenta
        case (true, 5): return \.colorMagentaHilite
        case (false, 6): return \.colorCyan
        case (true, 6): return \.colorCyanHilite
        case (false, 7): return \.colorWhite
        case (true, 7): return \.colorWhiteHilite
        case (false, 9): return \.colorBG
        default: return nil
        }
    }

    // Color Properties (fine-grained per-property @Observable tracking)
    public var colorBlack: NSColor? {
        get { access(keyPath: \.colorBlack); return colorTable[0][0] }
        set { withMutation(keyPath: \.colorBlack) { saveColor(index: 0, key: "ColorBlack", color: newValue) } }
    }
    public var colorBlackHilite: NSColor? {
        get { access(keyPath: \.colorBlackHilite); return colorTable[1][0] }
        set { withMutation(keyPath: \.colorBlackHilite) { saveColor(index: 0, key: "ColorBlackHilite", hilite: true, color: newValue) } }
    }
    public var colorRed: NSColor? {
        get { access(keyPath: \.colorRed); return colorTable[0][1] }
        set { withMutation(keyPath: \.colorRed) { saveColor(index: 1, key: "ColorRed", color: newValue) } }
    }
    public var colorRedHilite: NSColor? {
        get { access(keyPath: \.colorRedHilite); return colorTable[1][1] }
        set { withMutation(keyPath: \.colorRedHilite) { saveColor(index: 1, key: "ColorRedHilite", hilite: true, color: newValue) } }
    }
    public var colorGreen: NSColor? {
        get { access(keyPath: \.colorGreen); return colorTable[0][2] }
        set { withMutation(keyPath: \.colorGreen) { saveColor(index: 2, key: "ColorGreen", color: newValue) } }
    }
    public var colorGreenHilite: NSColor? {
        get { access(keyPath: \.colorGreenHilite); return colorTable[1][2] }
        set { withMutation(keyPath: \.colorGreenHilite) { saveColor(index: 2, key: "ColorGreenHilite", hilite: true, color: newValue) } }
    }
    public var colorYellow: NSColor? {
        get { access(keyPath: \.colorYellow); return colorTable[0][3] }
        set { withMutation(keyPath: \.colorYellow) { saveColor(index: 3, key: "ColorYellow", color: newValue) } }
    }
    public var colorYellowHilite: NSColor? {
        get { access(keyPath: \.colorYellowHilite); return colorTable[1][3] }
        set { withMutation(keyPath: \.colorYellowHilite) { saveColor(index: 3, key: "ColorYellowHilite", hilite: true, color: newValue) } }
    }
    public var colorBlue: NSColor? {
        get { access(keyPath: \.colorBlue); return colorTable[0][4] }
        set { withMutation(keyPath: \.colorBlue) { saveColor(index: 4, key: "ColorBlue", color: newValue) } }
    }
    public var colorBlueHilite: NSColor? {
        get { access(keyPath: \.colorBlueHilite); return colorTable[1][4] }
        set { withMutation(keyPath: \.colorBlueHilite) { saveColor(index: 4, key: "ColorBlueHilite", hilite: true, color: newValue) } }
    }
    public var colorMagenta: NSColor? {
        get { access(keyPath: \.colorMagenta); return colorTable[0][5] }
        set { withMutation(keyPath: \.colorMagenta) { saveColor(index: 5, key: "ColorMagenta", color: newValue) } }
    }
    public var colorMagentaHilite: NSColor? {
        get { access(keyPath: \.colorMagentaHilite); return colorTable[1][5] }
        set { withMutation(keyPath: \.colorMagentaHilite) { saveColor(index: 5, key: "ColorMagentaHilite", hilite: true, color: newValue) } }
    }
    public var colorCyan: NSColor? {
        get { access(keyPath: \.colorCyan); return colorTable[0][6] }
        set { withMutation(keyPath: \.colorCyan) { saveColor(index: 6, key: "ColorCyan", color: newValue) } }
    }
    public var colorCyanHilite: NSColor? {
        get { access(keyPath: \.colorCyanHilite); return colorTable[1][6] }
        set { withMutation(keyPath: \.colorCyanHilite) { saveColor(index: 6, key: "ColorCyanHilite", hilite: true, color: newValue) } }
    }
    public var colorWhite: NSColor? {
        get { access(keyPath: \.colorWhite); return colorTable[0][7] }
        set { withMutation(keyPath: \.colorWhite) { saveColor(index: 7, key: "ColorWhite", color: newValue) } }
    }
    public var colorWhiteHilite: NSColor? {
        get { access(keyPath: \.colorWhiteHilite); return colorTable[1][7] }
        set { withMutation(keyPath: \.colorWhiteHilite) { saveColor(index: 7, key: "ColorWhiteHilite", hilite: true, color: newValue) } }
    }
    public var colorBG: NSColor? {
        get { access(keyPath: \.colorBG); return colorTable[0][9] }
        set { withMutation(keyPath: \.colorBG) { saveColor(index: 9, key: "ColorBG", color: newValue) } }
    }

    // MARK: - Dynamic Scaling & Zoom
    @MainActor
    public func applyCellSize(width: CGFloat, height: CGFloat) {
        let clampedWidth = max(6.0, min(30.0, (width * 2.0).rounded() / 2.0))
        let clampedHeight = max(12.0, min(60.0, (height * 2.0).rounded() / 2.0))
        guard clampedWidth != cellWidth || clampedHeight != cellHeight else { return }

        let scale = clampedHeight / 24.0
        isInitializing = true
        cellWidth = clampedWidth
        cellHeight = clampedHeight
        chineseFontSize = max(10.0, (22.0 * scale).rounded())
        englishFontSize = max(9.0, (18.0 * scale).rounded())
        isInitializing = false

        let defaults = UserDefaults.standard
        defaults.set(Float(cellWidth), forKey: "CellWidth")
        defaults.set(Float(cellHeight), forKey: "CellHeight")
        defaults.set(Float(chineseFontSize), forKey: "ChineseFontSize")
        defaults.set(Float(englishFontSize), forKey: "EnglishFontSize")

        refreshFont()
        onLayoutChange?()
    }

    @MainActor
    public func zoomIn() {
        applyCellSize(width: cellWidth + 1.0, height: cellHeight + 2.0)
    }

    @MainActor
    public func zoomOut() {
        applyCellSize(width: cellWidth - 1.0, height: cellHeight - 2.0)
    }

    @MainActor
    public func resetZoom() {
        applyCellSize(width: 12.0, height: 24.0)
    }
}
