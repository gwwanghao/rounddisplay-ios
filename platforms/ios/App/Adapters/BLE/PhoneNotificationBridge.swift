import Foundation

/// 一条来自越狱插件的通知事件。
struct PhoneNotificationEvent {
    let kind: MotoBLENotificationKind
    let token: UInt32
    let eventUnixS: UInt32
    let app: String
    let title: String
    let body: String
    /// 插件附带的应用图标 PNG（仅图标变化时携带）。
    var iconPNG: Data?
    /// 插件为该应用图标计算的 CRC32，用于 App 侧缓存命中。没带 PNG 时
    /// App 用自己的持久图标库补上，见 NoticeIconLibrary。
    var iconCRC: UInt32 = 0
    /// App 读到该事件的时间，用于「最近消息」列表排序。
    var receivedAt: Date = Date()
}

/// 监听 SpringBoard 插件发来的系统通知/来电事件。
///
/// 插件每条事件走两条通道：CFMessagePort（直连，部分系统受限不可用）和
/// 池文件（4 字节小端长度 + 二进制 plist 追加写入）。池文件优先放在 App
/// 自己的 Documents 下，沙盒也能读取；旧版插件的公共路径保留兼容读取。
/// 写入后插件发 Darwin 通知，这里收到立即读取，同时保留低频轮询兜底。
final class PhoneNotificationBridge {
    static let portName = "org.example.motogps.notifybridge"
    static let darwinEvent = "org.example.motogps.notify.spool"
    static let legacySpoolPath = "/var/mobile/Documents/MotoNotifyBridge.spool"

    var onNotification: ((PhoneNotificationEvent) -> Void)?

    private var port: CFMessagePort?
    private var source: CFRunLoopSource?
    private var spoolTimer: Timer?
    private var started = false
    /// 两条通道可能先后送达同一条；键包含 kind，避免把来电的接通/挂断
    /// 误当成响铃的重复事件丢掉。
    private var recentEventKeys: [String] = []

    private var spoolPaths: [String] {
        var paths: [String] = []
        if let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask
        ).first {
            paths.append(documents.appendingPathComponent(
                "MotoNotifyBridge.spool"
            ).path)
        }
        paths.append(Self.legacySpoolPath)
        return paths
    }

    func start() {
        guard !started else { return }
        started = true
        var context = CFMessagePortContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        port = CFMessagePortCreateLocal(
            kCFAllocatorDefault,
            Self.portName as CFString,
            Self.callback,
            &context,
            nil
        )
        if let port {
            source = CFMessagePortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            if let source {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            }
        }
        MotoDarwinNotificationBridge.start(withName: Self.darwinEvent) {
            [weak self] in
            self?.drainSpoolFiles()
        }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.drainSpoolFiles()
        }
        RunLoop.main.add(timer, forMode: .common)
        spoolTimer = timer
    }

    deinit {
        spoolTimer?.invalidate()
        MotoDarwinNotificationBridge.stop()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMessagePortInvalidate(port) }
    }

    private static let callback: CFMessagePortCallBack = { _, _, data, info in
        if let info, let data {
            let bridge = Unmanaged<PhoneNotificationBridge>
                .fromOpaque(info)
                .takeUnretainedValue()
            bridge.handle(data as Data)
        }
        return nil
    }

    private func drainSpoolFiles() {
        for path in spoolPaths {
            drainSpoolFile(at: path)
        }
    }

    /// 先把池文件原子改名再读取，避免「读完清空」与插件追加之间丢事件。
    /// 插件下次以追加模式打开时会自动创建新池文件。
    private func drainSpoolFile(at path: String) {
        let manager = FileManager.default
        guard manager.fileExists(atPath: path) else { return }
        let readingPath = path + ".reading"
        try? manager.removeItem(atPath: readingPath)
        do {
            try manager.moveItem(atPath: path, toPath: readingPath)
        } catch {
            return
        }
        defer { try? manager.removeItem(atPath: readingPath) }
        guard let raw = manager.contents(atPath: readingPath), !raw.isEmpty else {
            return
        }
        var offset = 0
        let bytes = [UInt8](raw)
        while offset + 4 <= bytes.count {
            let length = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
                | (Int(bytes[offset + 2]) << 16) | (Int(bytes[offset + 3]) << 24)
            guard length > 0, offset + 4 + length <= bytes.count else { break }
            defer { offset += 4 + length }
            if let event = Self.parse(Data(bytes[(offset + 4)..<(offset + 4 + length)])) {
                handle(event)
            }
        }
    }

    private static func parse(_ data: Data) -> PhoneNotificationEvent? {
        guard
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
            ),
            let dictionary = plist as? [String: Any]
        else { return nil }
        let rawKind = (dictionary["kind"] as? NSNumber)?.intValue ?? 0
        guard let kind = MotoBLENotificationKind(rawValue: UInt8(clamping: rawKind)) else {
            return nil
        }
        var event = PhoneNotificationEvent(
            kind: kind,
            token: (dictionary["token"] as? NSNumber)?.uint32Value ?? 0,
            eventUnixS: (dictionary["unix"] as? NSNumber)?.uint32Value ?? 0,
            app: dictionary["app"] as? String ?? "",
            title: dictionary["title"] as? String ?? "",
            body: dictionary["body"] as? String ?? ""
        )
        event.iconPNG = dictionary["icon"] as? Data
        event.iconCRC = (dictionary["icon_crc"] as? NSNumber)?.uint32Value ?? 0
        return event
    }

    private func handle(_ data: Data) {
        guard let event = Self.parse(data) else { return }
        handle(event)
    }

    private func handle(_ event: PhoneNotificationEvent) {
        let key = "\(event.token):\(event.kind.rawValue):\(event.eventUnixS)"
        guard !recentEventKeys.contains(key) else { return }
        recentEventKeys.append(key)
        if recentEventKeys.count > 64 {
            recentEventKeys.removeFirst(recentEventKeys.count - 64)
        }
        DispatchQueue.main.async { [weak self] in
            self?.onNotification?(event)
        }
    }
}
