import Cocoa
import os

private let appLogger = Logger(subsystem: "org.yllan.Nally", category: "Application")

extension UserDefaults {
    @objc public func setMyColor(_ aColor: NSColor?, forKey aKey: String) {
        guard let aColor = aColor else {
            self.removeObject(forKey: aKey)
            return
        }
        do {
            let theData = try NSKeyedArchiver.archivedData(withRootObject: aColor, requiringSecureCoding: true)
            self.set(theData, forKey: aKey)
        } catch {
            appLogger.error("Failed to archive color for key \(aKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    @objc public func myColor(forKey aKey: String) -> NSColor? {
        guard let theData = self.data(forKey: aKey) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: theData)
    }
}

@objc(YLApplication)
public class YLApplication: NSApplication {
}
