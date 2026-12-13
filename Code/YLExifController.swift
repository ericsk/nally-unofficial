import Cocoa
import SwiftUI
import ImageIO

public struct ExifSummary: Sendable, Equatable {
    public let modelName: String?
    public let exposureTime: String?
    public let isoSpeed: String?
    public let fNumber: String?
    public let focalLength: String?
    public let date: String?

    public init(
        modelName: String? = nil,
        exposureTime: String? = nil,
        isoSpeed: String? = nil,
        fNumber: String? = nil,
        focalLength: String? = nil,
        date: String? = nil
    ) {
        self.modelName = modelName
        self.exposureTime = exposureTime
        self.isoSpeed = isoSpeed
        self.fNumber = fNumber
        self.focalLength = focalLength
        self.date = date
    }

    public var isEmpty: Bool {
        modelName == nil && exposureTime == nil && isoSpeed == nil
            && fNumber == nil && focalLength == nil && date == nil
    }

    public static func extract(exif: [String: Any]?, tiff: [String: Any]?) -> ExifSummary? {
        guard exif != nil || tiff != nil else { return nil }

        let make = (tiff?[kCGImagePropertyTIFFMake as String] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (tiff?[kCGImagePropertyTIFFModel as String] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedModel = "\(make) \(model)".trimmingCharacters(in: .whitespacesAndNewlines)
        let modelName = combinedModel.isEmpty ? nil : combinedModel

        var isoSpeed: String?
        if let isoArray = exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let iso = isoArray.first {
            isoSpeed = iso.stringValue
        } else if let iso = exif?[kCGImagePropertyExifISOSpeedRatings as String] as? NSNumber {
            isoSpeed = iso.stringValue
        } else if let raw = exif?[kCGImagePropertyExifISOSpeedRatings as String] {
            isoSpeed = String(describing: raw)
        }

        var exposureTime: String?
        if let eTime = exif?[kCGImagePropertyExifExposureTime as String] as? NSNumber {
            let val = eTime.doubleValue
            if val > 0 && val < 1 {
                exposureTime = String(format: "1/%g s", (1.0 / val).rounded())
            } else if val > 0 {
                exposureTime = "\(eTime.stringValue) s"
            }
        }

        let fNumber: String? = {
            guard let val = exif?[kCGImagePropertyExifFNumber as String] else { return nil }
            if let num = val as? NSNumber {
                return "f/\(num.stringValue)"
            }
            return String(describing: val)
        }()

        let focalLength: String? = {
            guard let val = exif?[kCGImagePropertyExifFocalLength as String] else { return nil }
            if let num = val as? NSNumber {
                return "\(num.stringValue) mm"
            }
            return String(describing: val)
        }()

        let date: String? = {
            guard let val = exif?[kCGImagePropertyExifDateTimeOriginal as String] else { return nil }
            return String(describing: val)
        }()

        let summary = ExifSummary(
            modelName: modelName,
            exposureTime: exposureTime,
            isoSpeed: isoSpeed,
            fNumber: fNumber,
            focalLength: focalLength,
            date: date
        )
        return summary.isEmpty ? nil : summary
    }
}

@MainActor
@objc(YLExifController)
@Observable
public class YLExifController: NSObject {
    @ObservationIgnored @objc public var exifData: NSDictionary?
    @objc public var modelName: String?

    public var isoSpeed: String?
    public var exposureTime: String?
    public var fNumber: String?
    public var focalLength: String?
    public var date: String?

    @ObservationIgnored private var windowController: NSWindowController?

    public func apply(summary: ExifSummary) {
        self.modelName = summary.modelName
        self.exposureTime = summary.exposureTime
        self.isoSpeed = summary.isoSpeed
        self.fNumber = summary.fNumber
        self.focalLength = summary.focalLength
        self.date = summary.date
    }

    @objc public func showExifPanel() {
        if let exif = exifData as? [String: Any] {
            if let extracted = ExifSummary.extract(exif: exif, tiff: nil) {
                self.exposureTime = extracted.exposureTime
                self.isoSpeed = extracted.isoSpeed
                self.fNumber = extracted.fNumber
                self.focalLength = extracted.focalLength
                self.date = extracted.date
            }
        }

        if windowController == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 220),
                styleMask: [.titled, .closable, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            panel.title = NSLocalizedString("EXIF Metadata", comment: "EXIF Panel Title")
            panel.center()
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false

            let hostView = NSHostingView(rootView: ExifView(controller: self))
            panel.contentView = hostView

            windowController = NSWindowController(window: panel)
        }

        windowController?.window?.makeKeyAndOrderFront(nil)
    }
}

struct ExifSummaryView: View {
    let summary: ExifSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("EXIF Metadata", systemImage: "camera.aperture")
                .font(.headline)
                .foregroundStyle(.primary)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("Model:").fontWeight(.semibold).foregroundStyle(.secondary)
                    Text(summary.modelName ?? "Unknown").foregroundStyle(.primary)
                }
                GridRow {
                    Text("Exposure:").fontWeight(.semibold).foregroundStyle(.secondary)
                    Text(summary.exposureTime ?? "Unknown").foregroundStyle(.primary)
                }
                GridRow {
                    Text("ISO:").fontWeight(.semibold).foregroundStyle(.secondary)
                    Text(summary.isoSpeed ?? "Unknown").foregroundStyle(.primary)
                }
                GridRow {
                    Text("F-Number:").fontWeight(.semibold).foregroundStyle(.secondary)
                    Text(summary.fNumber ?? "Unknown").foregroundStyle(.primary)
                }
                GridRow {
                    Text("Focal Length:").fontWeight(.semibold).foregroundStyle(.secondary)
                    Text(summary.focalLength ?? "Unknown").foregroundStyle(.primary)
                }
                GridRow {
                    Text("Date:").fontWeight(.semibold).foregroundStyle(.secondary)
                    Text(summary.date ?? "Unknown").foregroundStyle(.primary)
                }
            }
            .font(.system(.callout, design: .monospaced))
        }
        .padding(16)
    }
}

struct ExifView: View {
    let controller: YLExifController

    var body: some View {
        ExifSummaryView(
            summary: ExifSummary(
                modelName: controller.modelName,
                exposureTime: controller.exposureTime,
                isoSpeed: controller.isoSpeed,
                fNumber: controller.fNumber,
                focalLength: controller.focalLength,
                date: controller.date
            )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial)
    }
}
