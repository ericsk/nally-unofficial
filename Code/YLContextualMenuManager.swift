import Cocoa
import os

private let contextMenuLogger = Logger(subsystem: "org.yllan.Nally", category: "ContextualMenu")

@MainActor
@objc(YLContextualMenuManager)
public class YLContextualMenuManager: NSObject {
    @objc public static let sharedInstance = YLContextualMenuManager()

    private static let pttAIDRegex = #/(#1[0-9a-zA-Z_\-]{7,8})(?![0-9a-zA-Z_\-])|(\b1[0-9a-zA-Z_\-]{7,8}\b)/#

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "avif", "heic", "heif", "bmp", "svg", "tiff"
    ]

    private static let imgurNonImageRoutes: Set<String> = [
        "a", "gallery", "t", "r", "user", "account", "signin", "register",
        "upload", "about", "tos", "privacy", "jobs", "blog", "apps",
        "memegen", "search", "hot", "new", "top", "random"
    ]

    private static let postimgNonImageRoutes: Set<String> = [
        "gallery", "login", "register", "faq", "tos", "privacy"
    ]

    private override init() {
        super.init()
    }

    private func extractShortURL(from s: String) -> String {
        return s.filter { $0 >= "!" && $0 <= "~" }
    }

    private func extractLongURL(from s: String) -> String {
        return s.replacingOccurrences(of: "\\\r", with: "")
    }

    private func isUrlLike(_ s: String) -> Bool {
        let comps = s.components(separatedBy: ".")
        var count = 0
        for comp in comps {
            if !comp.isEmpty {
                count += 1
            } else {
                return false
            }
            if count > 1 {
                return true
            }
        }
        return false
    }

    private func protocolPrefixAppendedUrlString(_ s: String) -> String {
        let protocols = ["http://", "https://", "ftp://", "telnet://", "bbs://", "ssh://", "mailto:"]
        let lower = s.lowercased()
        for p in protocols {
            if lower.hasPrefix(p) {
                return s
            }
        }
        return "https://" + s
    }

    private static func host(_ host: String, matchesDomain domain: String) -> Bool {
        return host == domain || host.hasSuffix("." + domain)
    }

    @objc public func isImageURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }

        let pathExt = url.pathExtension.lowercased()
        if Self.imageExtensions.contains(pathExt) {
            return true
        }

        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }

        let segments = url.pathComponents.filter { $0 != "/" }
        guard !segments.isEmpty else {
            return false
        }

        if Self.host(host, matchesDomain: "imgur.com") {
            if host == "i.imgur.com" {
                return segments.count == 1
            }
            if host == "imgur.com" || host == "www.imgur.com" || host == "m.imgur.com" {
                guard segments.count == 1 else { return false }
                return !Self.imgurNonImageRoutes.contains(segments[0].lowercased())
            }
            return false
        }

        if Self.host(host, matchesDomain: "postimg.cc") {
            if host == "i.postimg.cc" {
                return true
            }
            guard segments.count == 1 else { return false }
            return !Self.postimgNonImageRoutes.contains(segments[0].lowercased())
        }

        if Self.host(host, matchesDomain: "upload.cc")
            || host == "i.redd.it"
            || host == "i.red.it"
            || Self.host(host, matchesDomain: "meee.com.tw") {
            return true
        }

        return false
    }

    @objc public func extractPTTAID(from string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard let match = trimmed.firstMatch(of: Self.pttAIDRegex) else {
            return nil
        }

        let matchedStr = String(match.0)
        return matchedStr.hasPrefix("#") ? matchedStr : "#" + matchedStr
    }

    @objc public func availableMenuItemForSelectionString(_ selectedString: String) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        let shortURL = extractShortURL(from: selectedString)
        let longURL = extractLongURL(from: selectedString)

        if let aid = extractPTTAID(from: selectedString) {
            let jumpTitle = String(format: NSLocalizedString("Jump to PTT Article (%@)", comment: "Menu"), aid)
            let jumpItem = NSMenuItem(title: jumpTitle, action: #selector(jumpToPTTAID(_:)), keyEquivalent: "")
            jumpItem.target = self
            jumpItem.representedObject = aid
            items.append(jumpItem)

            let copyAidTitle = String(format: NSLocalizedString("Copy PTT AID (%@)", comment: "Menu"), aid)
            let copyAidItem = NSMenuItem(title: copyAidTitle, action: #selector(copyPTTAID(_:)), keyEquivalent: "")
            copyAidItem.target = self
            copyAidItem.representedObject = aid
            items.append(copyAidItem)

            items.append(NSMenuItem.separator())
        }

        if isUrlLike(longURL) {
            let seps = CharacterSet(charactersIn: " \r\n")
            let blocks = longURL.components(separatedBy: seps)
            var urls: [String] = []
            for block in blocks {
                if isUrlLike(block) {
                    urls.append(protocolPrefixAppendedUrlString(block))
                }
            }

            if !urls.isEmpty {
                let title = urls.count > 1
                    ? NSLocalizedString("Open multiple URLs", comment: "Open multiple URLs")
                    : urls[0]

                let item = NSMenuItem(title: title, action: #selector(openURL(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = urls
                items.append(item)
            }
        }

        func isAllDigit(_ s: String) -> Bool {
            guard !s.isEmpty else { return false }
            let nonNumbers = CharacterSet.decimalDigits.inverted
            return s.rangeOfCharacter(from: nonNumbers) == nil
        }

        func addShortenedURLMenuItem(_ title: String, _ actualURLString: String) {
            let item = NSMenuItem(title: title, action: #selector(openURL(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [actualURLString]
            items.append(item)
        }

        if shortURL.hasPrefix("sm") && shortURL.count <= 10 && isAllDigit(String(shortURL.dropFirst(2))) {
            addShortenedURLMenuItem("NicoNico/\(shortURL)", "https://www.nicovideo.jp/watch/\(shortURL)")
        } else if shortURL.hasPrefix("id=") && shortURL.count <= 12 && isAllDigit(String(shortURL.dropFirst(3))) {
            let illustId = String(shortURL.dropFirst(3))
            addShortenedURLMenuItem("pixiv_illust/\(shortURL)", "https://www.pixiv.net/artworks/\(illustId)")
        } else if shortURL.hasPrefix("mid=") && shortURL.count <= 12 && isAllDigit(String(shortURL.dropFirst(4))) {
            let idStr = String(shortURL.dropFirst(4))
            addShortenedURLMenuItem("pixiv_member/\(idStr)", "https://www.pixiv.net/users/\(idStr)")
        } else if shortURL.lowercased().hasSuffix(".jpg") || shortURL.lowercased().hasSuffix(".jpeg") {
            var components = URLComponents(string: "https://www.google.com/searchbyimage")
            components?.queryItems = [URLQueryItem(name: "image_url", value: shortURL)]
            if let searchURLString = components?.url?.absoluteString {
                addShortenedURLMenuItem("Image search by GOOGLE", searchURLString)
            }
        } else if shortURL.count == 4 {
            addShortenedURLMenuItem("ppt.cc/\(shortURL)", "https://ppt.cc/\(shortURL)")
        } else if shortURL.count == 6 || shortURL.count == 7 {
            addShortenedURLMenuItem("tinyurl.com/\(shortURL)", "https://tinyurl.com/\(shortURL)")
        }

        if !selectedString.isEmpty {
            let googleItem = NSMenuItem(title: "Google", action: #selector(google(_:)), keyEquivalent: "")
            googleItem.target = self
            googleItem.representedObject = selectedString
            items.append(googleItem)

            let dictItem = NSMenuItem(title: NSLocalizedString("Lookup in Dictionary", comment: "Menu"), action: #selector(lookupDictionary(_:)), keyEquivalent: "")
            dictItem.target = self
            dictItem.representedObject = selectedString
            items.append(dictItem)

            let copyItem = NSMenuItem(title: NSLocalizedString("Copy", comment: "Menu"), action: NSSelectorFromString("copy:"), keyEquivalent: "")
            copyItem.target = NSApp.keyWindow?.firstResponder
            copyItem.representedObject = selectedString
            items.append(copyItem)
        } else {
            if let clippedString = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let url = URL(string: clippedString),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               url.host != nil {
                let tinyurlItem = NSMenuItem(title: NSLocalizedString("Paste tinyurl", comment: "Menu"), action: #selector(tinyurl(_:)), keyEquivalent: "")
                tinyurlItem.target = self
                tinyurlItem.representedObject = clippedString
                items.append(tinyurlItem)
            }
        }

        return items
    }

    @objc public func jumpToPTTAID(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let rawAid = item.representedObject as? String else { return }
        let cleanAid = rawAid.hasPrefix("#") ? String(rawAid.dropFirst()) : rawAid
        if let telnetView = AppState.shared.controller.telnetView() as? YLView {
            telnetView.insertText("#" + cleanAid + "\r", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    @objc public func copyPTTAID(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let aid = item.representedObject as? String else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(aid, forType: .string)
    }

    static func resolvedURL(from rawString: String) -> URL? {
        if let directURL = URL(string: rawString), directURL.scheme != nil {
            return directURL
        }
        if let escaped = rawString.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
           let encodedURL = URL(string: escaped), encodedURL.scheme != nil {
            return encodedURL
        }
        return nil
    }

    @objc public func openURL(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let urls = item.representedObject as? [String] else { return }
        for u in urls {
            let appended = protocolPrefixAppendedUrlString(u)
            if let url = Self.resolvedURL(from: appended) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    @objc public func google(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let query = item.representedObject as? String else { return }
        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        if let url = components?.url {
            NSWorkspace.shared.open(url)
        }
    }

    @objc public func lookupDictionary(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let text = item.representedObject as? String,
              !text.isEmpty else { return }
        let attributedText = NSAttributedString(string: text)
        if let telnetView = AppState.shared.controller.telnetView() as? YLView,
           let window = telnetView.window {
            let mouseInWindow = window.mouseLocationOutsideOfEventStream
            let pointInView = telnetView.convert(mouseInWindow, from: nil)
            let clamped = NSPoint(
                x: max(0, min(telnetView.bounds.width, pointInView.x)),
                y: max(0, min(telnetView.bounds.height, pointInView.y))
            )
            telnetView.showDefinition(for: attributedText, at: clamped)
        } else if let contentView = NSApp.keyWindow?.contentView {
            contentView.showDefinition(for: attributedText, at: NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
        }
    }

    @objc public func tinyurl(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let u = item.representedObject as? String else { return }
        var components = URLComponents(string: "https://tinyurl.com/api-create.php")
        components?.queryItems = [URLQueryItem(name: "url", value: u)]
        guard let url = components?.url else { return }

        // Capture the target terminal/connection before awaiting network I/O
        // so switching tabs mid-request cannot paste into the wrong session.
        guard let telnetView = AppState.shared.controller.telnetView() as? YLView,
              let targetConnection = telnetView.frontMostConnection() else {
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        Task { @MainActor [weak telnetView, weak targetConnection] in
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse,
                      httpResponse.statusCode == 200,
                      let result = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !result.isEmpty,
                      let targetConnection,
                      targetConnection.connected else {
                    return
                }
                if let telnetView, telnetView.frontMostConnection() === targetConnection {
                    telnetView.insertText(result, replacementRange: NSRange(location: NSNotFound, length: 0))
                } else if let payload = result.data(using: .utf8) {
                    targetConnection.sendData(payload)
                }
            } catch {
                contextMenuLogger.error("tinyurl shortening failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
