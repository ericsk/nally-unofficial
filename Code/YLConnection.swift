//
//  YLConnection.swift
//  Nally
//
//  Created by Antigravity on 2026/7/14.
//  Copyright 2026 yllan.org. All rights reserved.
//

import Cocoa
import OSLog

private let connectionLogger = Logger(subsystem: "org.yllan.Nally", category: "Connection")

@MainActor
public protocol YLConnectionProtocol: AnyObject {
    func close()
    func reconnect()
    func connect(to site: YLSite) -> Bool
    func connect(toAddress addr: String) -> Bool
    func connect(toAddress addr: String, port: UInt32) -> Bool
    func receiveBytes(_ bytes: UnsafePointer<UInt8>, length: Int)
    func sendBytes(_ msg: UnsafePointer<UInt8>, length: Int)
    func sendData(_ msg: Data)
    
    var terminal: YLTerminal? { get set }
    var connected: Bool { get set }
    var connectionName: String? { get set }
    var connectionAddress: String? { get set }
    var icon: NSImage? { get set }
    var isProcessing: Bool { get set }
    var site: YLSite? { get set }
    func lastTouchDate() -> Date?
}

@MainActor
@objc(YLConnection)
public class YLConnection: NSObject, YLConnectionProtocol {
    @objc(connectionWithAddress:)
    public class func connection(withAddress addr: String) -> YLConnection {
        connectionLogger.debug("Creating connection for address: \(addr, privacy: .private)")
        if addr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("ssh://") {
            connectionLogger.debug("Selected YLSSH transport")
            return YLSSH()
        } else {
            connectionLogger.debug("Selected YLTelnet transport")
            return YLTelnet()
        }
    }
    
    private var _terminal: YLTerminal?
    @objc public var terminal: YLTerminal? {
        get { return _terminal }
        set {
            if _terminal !== newValue {
                _terminal = newValue
                _terminal?.connection = self
            }
        }
    }
    
    private var suppressStateNotification: Bool = false
    
    public override init() {
        super.init()
        suppressStateNotification = true
        self.icon = NSImage(named: "offline.pdf")
        suppressStateNotification = false
    }
    
    public static let stateDidChangeNotification = Notification.Name("YLConnectionStateDidChangeNotification")

    @objc public dynamic var connected: Bool = false {
        didSet {
            guard connected != oldValue else { return }
            suppressStateNotification = true
            if connected {
                let now = Date()
                lastTouchDateValue = now
                lastUserActivityDate = now
                icon = NSImage(named: "connect.pdf")
            } else {
                lastTouchDateValue = nil
                lastUserActivityDate = nil
                terminal?.hasMessage = false
                icon = NSImage(named: "offline.pdf")
            }
            suppressStateNotification = false
            NotificationCenter.default.post(name: YLConnection.stateDidChangeNotification, object: self)
        }
    }
    
    @objc public dynamic var connectionName: String?
    @objc public dynamic var connectionAddress: String?
    @objc public dynamic var icon: NSImage? {
        didSet {
            guard !suppressStateNotification else { return }
            if Self.areSameIcon(icon, oldValue) {
                return
            }
            NotificationCenter.default.post(name: YLConnection.stateDidChangeNotification, object: self)
        }
    }
    @objc public dynamic var isProcessing: Bool = false
    public var site: YLSite?
    
    @objc public var lastTouchDateValue: Date?
    public private(set) var lastUserActivityDate: Date?
    public private(set) var isSendingAntiIdlePulse: Bool = false
    
    @objc public func lastTouchDate() -> Date? {
        return lastTouchDateValue
    }
    
    internal func recordOutboundActivity() {
        let now = Date()
        lastTouchDateValue = now
        if !isSendingAntiIdlePulse {
            lastUserActivityDate = now
            if connected && Self.isSleepIcon(icon) {
                icon = NSImage(named: "connect.pdf")
            }
        }
    }
    
    private static func isSleepIcon(_ image: NSImage?) -> Bool {
        guard let name = image?.name() else { return false }
        return name == "sleep" || name == "sleep.pdf"
    }
    
    private static func areSameIcon(_ lhs: NSImage?, _ rhs: NSImage?) -> Bool {
        if lhs === rhs {
            return true
        }
        if let lhsName = lhs?.name(), let rhsName = rhs?.name() {
            return lhsName == rhsName
        }
        return false
    }
    
    @objc public func sendAntiIdlePulse() {
        guard connected else { return }
        isSendingAntiIdlePulse = true
        defer { isSendingAntiIdlePulse = false }
        var nulByte: UInt8 = 0x00
        sendBytes(&nulByte, length: 1)
    }
    
    @objc public func close() {}
    @objc public func reconnect() {}
    
    public func connect(to site: YLSite) -> Bool {
        self.site = site
        return connect(toAddress: site.address)
    }
    
    @objc(connectToAddress:)
    public func connect(toAddress addr: String) -> Bool {
        return true
    }
    
    @objc(connectToAddress:port:)
    public func connect(toAddress addr: String, port: UInt32) -> Bool {
        return true
    }
    
    @objc(receiveBytes:length:)
    public func receiveBytes(_ bytes: UnsafePointer<UInt8>, length: Int) {}
    
    @objc(sendBytes:length:)
    public func sendBytes(_ msg: UnsafePointer<UInt8>, length: Int) {}
    
    @objc(sendData:)
    public func sendData(_ msg: Data) {}
}
