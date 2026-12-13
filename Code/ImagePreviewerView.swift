//
//  ImagePreviewerView.swift
//  Nally
//
//  Created by Antigravity on 2026/7/26.
//

import SwiftUI
import Cocoa

struct ImagePreviewerView: View {
    var previewer: YLImagePreviewer
    @FocusState private var isFocused: Bool
    @State private var currentMagnification: CGFloat = 1.0
    @State private var currentOffset: CGSize = .zero
    @State private var showExifPopover: Bool = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            if previewer.isDownloading {
                VStack(spacing: 16) {
                    ProgressView(value: previewer.downloadProgress) {
                        Text(previewer.title)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    .progressViewStyle(.linear)
                    .frame(width: 260)

                    Text("\(Int(previewer.downloadProgress * 100))%")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(32)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Loading image \(previewer.filename)")
                .accessibilityValue("\(Int(previewer.downloadProgress * 100)) percent")
            } else if let image = previewer.image {
                ZStack(alignment: .topTrailing) {
                    GeometryReader { geometry in
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .scaleEffect(previewer.zoomScale * currentMagnification)
                            .offset(
                                x: previewer.panOffset.width + currentOffset.width,
                                y: previewer.panOffset.height + currentOffset.height
                            )
                            .gesture(
                                MagnifyGesture()
                                    .onChanged { value in
                                        currentMagnification = value.magnification
                                    }
                                    .onEnded { value in
                                        previewer.zoomScale = max(0.5, min(5.0, previewer.zoomScale * value.magnification))
                                        currentMagnification = 1.0
                                    }
                            )
                            .simultaneousGesture(
                                DragGesture()
                                    .onChanged { value in
                                        currentOffset = value.translation
                                    }
                                    .onEnded { value in
                                        previewer.panOffset.width += value.translation.width
                                        previewer.panOffset.height += value.translation.height
                                        currentOffset = .zero
                                    }
                            )
                            .onTapGesture(count: 2) {
                                previewer.resetZoom()
                            }
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .accessibilityLabel("Preview of \(previewer.filename)")
                            .accessibilityValue("\(previewer.imageSizeText), zoom \(Int(previewer.zoomScale * 100)) percent")
                    }

                    // Format & Info Badges (Top Right)
                    badgesView
                        .padding(12)
                }

                // Bottom floating action controls bar
                controlsBarView
                    .padding(12)
            } else {
                ContentUnavailableView(
                    "Unable to Display Image",
                    systemImage: "exclamationmark.triangle",
                    description: Text(previewer.errorMessage ?? "The image could not be decoded or downloaded.")
                )
                .padding(24)
            }
        }
        .frame(minWidth: 540, minHeight: 400)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear {
            isFocused = true
        }
        .onKeyPress(.space) {
            previewer.showQuickLook()
            return .handled
        }
        .onKeyPress(.escape) {
            if showExifPopover {
                showExifPopover = false
            } else {
                previewer.closePreview()
            }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "iI")) { _ in
            guard previewer.hasExifData else { return .ignored }
            showExifPopover.toggle()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "+=")) { _ in
            previewer.zoomIn()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "-_")) { _ in
            previewer.zoomOut()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "0")) { _ in
            previewer.resetZoom()
            return .handled
        }
    }

    @ViewBuilder
    private var badgesView: some View {
        HStack(spacing: 6) {
            if !previewer.formatName.isEmpty {
                Text(previewer.formatName)
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .modifier(PreviewBadgeStyleModifier(isAccent: true))
                    .accessibilityLabel("Format \(previewer.formatName)")
            }
            if !previewer.imageSizeText.isEmpty {
                Text(previewer.imageSizeText)
                    .font(.system(.caption2, design: .monospaced).weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .modifier(PreviewBadgeStyleModifier(isAccent: false))
                    .accessibilityLabel("Dimensions \(previewer.imageSizeText)")
            }
        }
    }

    @ViewBuilder
    private var controlsBarView: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 12) {
                controlButtonsRow
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular.interactive(), in: .capsule)
            }
        } else {
            legacyControlsBarView
        }
        #else
        legacyControlsBarView
        #endif
    }

    private var legacyControlsBarView: some View {
        controlButtonsRow
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.thinMaterial)
            .clipShape(.rect(cornerRadius: 14))
            .shadow(radius: 4)
    }

    private var controlButtonsRow: some View {
        HStack(spacing: 10) {
            Button {
                previewer.showQuickLook()
            } label: {
                Label("Quick Look", systemImage: "eye")
            }
            .help("Quick Look (Space)")

            Button {
                previewer.copyImageToClipboard()
            } label: {
                Label("Copy Image", systemImage: "doc.on.doc")
            }
            .keyboardShortcut("c", modifiers: .command)
            .help("Copy Image (Cmd+C)")

            Button {
                previewer.saveImage()
            } label: {
                Label("Save Image", systemImage: "square.and.arrow.down")
            }
            .help("Save Image")

            Button {
                showExifPopover.toggle()
            } label: {
                Label("EXIF Metadata", systemImage: "info.circle")
            }
            .disabled(!previewer.hasExifData)
            .help(previewer.hasExifData ? "View EXIF Data (I)" : "No EXIF Data Available")
            .popover(isPresented: $showExifPopover, arrowEdge: .top) {
                if let summary = previewer.exifSummary {
                    ExifSummaryView(summary: summary)
                        .frame(minWidth: 260)
                }
            }

            Divider()
                .frame(height: 16)

            Button {
                previewer.zoomOut()
            } label: {
                Label("Zoom Out", systemImage: "minus.magnifyingglass")
            }
            .help("Zoom Out (-)")

            Button {
                previewer.resetZoom()
            } label: {
                Label("Actual Size", systemImage: "1.magnifyingglass")
            }
            .help("Reset Zoom (0)")

            Button {
                previewer.zoomIn()
            } label: {
                Label("Zoom In", systemImage: "plus.magnifyingglass")
            }
            .help("Zoom In (+)")

            Spacer(minLength: 12)

            Button {
                NSWorkspace.shared.open(previewer.originalUrl)
            } label: {
                Label("Open in Browser", systemImage: "safari")
            }
            .help("Open in Browser")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.regular)
    }
}

private struct PreviewBadgeStyleModifier: ViewModifier {
    let isAccent: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .foregroundStyle(isAccent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                .glassEffect(.regular, in: .capsule)
        } else {
            legacyStyled(content)
        }
        #else
        legacyStyled(content)
        #endif
    }

    private func legacyStyled(_ content: Content) -> some View {
        content
            .foregroundStyle(.white)
            .background(
                Capsule()
                    .fill(isAccent ? Color.accentColor.opacity(0.85) : Color.black.opacity(0.55))
            )
    }
}
