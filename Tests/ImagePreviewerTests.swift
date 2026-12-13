//
//  ImagePreviewerTests.swift
//  Nally
//
//  Created by Antigravity on 2026/7/26.
//

import Testing
import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
@testable import Nally

@Suite("Modern Image Previewer & Format Detection Tests", .serialized)
@MainActor
struct ImagePreviewerTests {

    private static func makeSyntheticPNGData(width: Int = 4, height: Int = 4) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = ctx.makeImage()!

        let mutableData = NSMutableData()
        let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
        return mutableData as Data
    }

    @Test("Image Extension Recognition for Modern Formats")
    @MainActor
    func testImageURLRecognition() {
        let manager = YLContextualMenuManager.sharedInstance

        let webpURL = URL(string: "https://example.com/photo.webp")!
        #expect(manager.isImageURL(webpURL))

        let avifURL = URL(string: "https://example.com/picture.avif")!
        #expect(manager.isImageURL(avifURL))

        let heicURL = URL(string: "https://example.com/shot.heic")!
        #expect(manager.isImageURL(heicURL))

        let pngURL = URL(string: "https://example.com/banner.PNG")!
        #expect(manager.isImageURL(pngURL))
    }

    @Test("Popular Image Host Domain Recognition and Substring Spoofing Hardening")
    @MainActor
    func testImageHostRecognitionAndHardening() {
        let manager = YLContextualMenuManager.sharedInstance

        // Legitimate direct image hosts
        #expect(manager.isImageURL(URL(string: "https://imgur.com/aB1c2d3")!))
        #expect(manager.isImageURL(URL(string: "https://i.imgur.com/aB1c2d3")!))
        #expect(manager.isImageURL(URL(string: "https://postimg.cc/xyz123")!))
        #expect(manager.isImageURL(URL(string: "https://meee.com.tw/abcXYZ")!))
        #expect(manager.isImageURL(URL(string: "https://i.redd.it/abc123")!))

        // Non-image domains
        #expect(!manager.isImageURL(URL(string: "https://google.com/search")!))

        // Host substring spoofing MUST be rejected
        #expect(!manager.isImageURL(URL(string: "https://evilimgur.com/aB1c2d3")!))
        #expect(!manager.isImageURL(URL(string: "https://imgur.com.evil.com/aB1c2d3")!))
        #expect(!manager.isImageURL(URL(string: "https://notpostimg.cc/xyz123")!))
        #expect(!manager.isImageURL(URL(string: "https://fake-meee.com.tw/abc")!))

        // Album / gallery / HTML routes on imgur MUST be rejected
        #expect(!manager.isImageURL(URL(string: "https://imgur.com/a/abc123")!))
        #expect(!manager.isImageURL(URL(string: "https://imgur.com/gallery/xyz789")!))
        #expect(!manager.isImageURL(URL(string: "https://imgur.com/t/cats/abc")!))
        #expect(!manager.isImageURL(URL(string: "https://imgur.com/")!))

        // Non-HTTP(S) schemes MUST be rejected
        #expect(!manager.isImageURL(URL(string: "file:///tmp/photo.png")!))
        #expect(!manager.isImageURL(URL(string: "ftp://example.com/photo.png")!))
    }

    @Test("Precompiled PTT AID Regex Boundary Extraction")
    @MainActor
    func testPTTAIDRegexBoundaries() {
        let manager = YLContextualMenuManager.sharedInstance
        #expect(manager.extractPTTAID(from: "#1a2b3c4d") == "#1a2b3c4d")
        #expect(manager.extractPTTAID(from: "#1a2b3c4d5") == "#1a2b3c4d5")
        #expect(manager.extractPTTAID(from: "Check #1a2b3c4d now") == "#1a2b3c4d")
        #expect(manager.extractPTTAID(from: "#1a2b3c4d567890") == nil)
        #expect(manager.extractPTTAID(from: "#2a2b3c4d") == nil)
    }

    @Test("YLImagePreviewer Initialization, Zoom Controls, Reset Zoom, and Resource Cleanup")
    @MainActor
    func testPreviewerZoomReset() {
        let url = URL(string: "https://example.com/test.png")!
        let previewer = YLImagePreviewer(url: url, allowBrowserFallback: false, startDownload: false)

        previewer.zoomIn()
        #expect(previewer.zoomScale > 1.0)

        previewer.zoomOut()
        #expect(previewer.zoomScale >= 0.5)

        previewer.zoomScale = 2.5
        previewer.panOffset = CGSize(width: 50, height: 50)

        previewer.resetZoom()
        #expect(previewer.zoomScale == 1.0)
        #expect(previewer.panOffset == .zero)

        previewer.closePreview()
        #expect(previewer.isPresented == false)
    }

    @Test("YLImagePreviewer Max Download Byte Cap Rejection")
    @MainActor
    func testPreviewerDownloadSizeCap() {
        let url = URL(string: "https://example.com/huge.png")!
        let cap: Int64 = 1024 * 1024 // 1 MB
        let previewer = YLImagePreviewer(
            url: url,
            allowBrowserFallback: false,
            startDownload: false,
            maxDownloadBytes: cap
        )

        #expect(previewer.shouldRejectDownload(expectedBytes: cap, writtenBytes: 512) == false)
        #expect(previewer.shouldRejectDownload(expectedBytes: cap + 1, writtenBytes: 0) == true)
        #expect(previewer.shouldRejectDownload(expectedBytes: -1, writtenBytes: cap + 1) == true)

        previewer.handleOversizedDownload()
        #expect(previewer.isDownloading == false)
        #expect(previewer.image == nil)
        #expect(previewer.errorMessage != nil)
    }

    @Test("YLImagePreviewer Off-Main Decoding and Bounded Cache Hit")
    @MainActor
    func testPreviewerDecodeAndCacheHit() {
        YLImagePreviewer.clearCache()
        defer { YLImagePreviewer.clearCache() }

        let url = URL(string: "https://example.com/cached_sample.png")!
        let pngData = Self.makeSyntheticPNGData(width: 16, height: 12)

        let payload = YLImagePreviewer.decodeImagePayload(
            from: pngData,
            suggestedFilename: "cached_sample.png",
            fallbackFilename: "image"
        )
        #expect(payload != nil)
        #expect(payload?.pixelWidth == 16)
        #expect(payload?.pixelHeight == 12)
        #expect(payload?.imageSizeText == "16 × 12")
        #expect(payload?.formatName == "PNG")

        YLImagePreviewer.cacheDecodedPayload(payload!, for: url)
        #expect(YLImagePreviewer.hasCachedEntry(for: url) == true)

        // Starting a download for a cached URL serves immediately from cache without network I/O
        let previewer = YLImagePreviewer(url: url, allowBrowserFallback: false, startDownload: true)
        #expect(previewer.isDownloading == false)
        #expect(previewer.image != nil)
        #expect(previewer.imageSizeText == "16 × 12")
        #expect(previewer.hasExifData == false)
    }

    @Test("Cmd + Hover URL Preview Scheduling and Cancellation")
    @MainActor
    func testCmdHoverPreviewEvaluation() {
        let config = YLLGlobalConfig.sharedInstance()
        let prevPrefer = config.shouldPreferImagePreviewer
        let prevHover = UserDefaults.standard.object(forKey: "EnableCmdHoverPreview")
        defer {
            config.shouldPreferImagePreviewer = prevPrefer
            if let prevHover = prevHover {
                UserDefaults.standard.set(prevHover, forKey: "EnableCmdHoverPreview")
            } else {
                UserDefaults.standard.removeObject(forKey: "EnableCmdHoverPreview")
            }
        }

        config.shouldPreferImagePreviewer = true
        UserDefaults.standard.set(true, forKey: "EnableCmdHoverPreview")

        let view = YLView(frame: NSRect(x: 0, y: 0, width: 960, height: 576))
        view.configure()
        let conn = YLConnection()
        let term = YLTerminal()
        conn.terminal = term
        let tabItem = NSTabViewItem(identifier: conn)
        view.addTabViewItem(tabItem)
        view.selectTabViewItem(tabItem)

        term.feedData(Data("https://i.imgur.com/test123.png".utf8), connection: conn)

        let hoverPoint = NSPoint(x: view.fontWidth * 2, y: CGFloat(config.row - 1) * view.fontHeight + 4)

        view.evaluateCmdHoverPreview(at: hoverPoint, modifierFlags: [.command])
        #expect(view.hoveredPreviewURL == "https://i.imgur.com/test123.png")
        #expect(view.hoverPreviewTask != nil)

        view.evaluateCmdHoverPreview(at: hoverPoint, modifierFlags: [])
        #expect(view.hoveredPreviewURL == nil)
        #expect(view.hoverPreviewTask == nil)

        UserDefaults.standard.set(false, forKey: "EnableCmdHoverPreview")
        view.evaluateCmdHoverPreview(at: hoverPoint, modifierFlags: [.command])
        #expect(view.hoverPreviewTask == nil)
    }
}
