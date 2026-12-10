import Foundation
import Network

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

// MARK: - 高德导航投屏

/// 插件写入共享偏好域的一条高德导航状态。App 只读，从不写回。
struct NaviMirrorEvent {
    let seq: UInt32
    let eventUnixS: UInt32
    let distanceM: UInt32
    let remainM: UInt32
    let remainS: UInt32
    let speedKPH: UInt32
    let headingDeg: UInt32
    let limitKPH: UInt32
    let exit: UInt32
    let active: Bool
    let source: String
    let maneuver: String
    let instruction: String
    let road: String
    let nextRoad: String
}

/// 读取越狱插件共享的高德导航状态，转成 NaviMirrorEvent。
///
/// 插件把字典写进 CFPreferences 域 `org.example.motogps.navbridge` 的 `nav`
/// 键，写完再 notify_post。TrollStore 下 App 非沙盒，直接读偏好文件最省事；
/// cfprefsd 偶尔还没把新值落盘，文件里读不到 `nav` 时退回 CFPreferences 查询。
final class NaviMirrorBridge {
    static let preferencesDomain = "org.example.motogps.navbridge"
    static let darwinEvent = "org.example.motogps.nav.update"
    static let preferencesPath =
        "/var/mobile/Library/Preferences/org.example.motogps.navbridge.plist"

    var onEvent: ((NaviMirrorEvent) -> Void)?

    private var timer: Timer?
    private var started = false
    /// (seq, ts, active, maneuver, instruction, distance) 签名。Darwin 通知和
    /// 轮询会反复读到同一条记录，签名不变就不回调，省掉重复的 BLE 帧。
    private var lastSignature: String?

    func start() {
        guard !started else { return }
        started = true
        // MotoDarwinNotificationBridge 是单例、只存一个名字，已经被
        // PhoneNotificationBridge 占用；这里自己注册，免得两边互相顶掉。
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                Unmanaged<NaviMirrorBridge>
                    .fromOpaque(observer)
                    .takeUnretainedValue()
                    .requestPoll()
            },
            Self.darwinEvent as CFString,
            nil,
            .deliverImmediately
        )
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.requestPoll()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        started = false
        // 观察者指针就是 self，按指针注销比复用 CFNotificationName 桥接更稳。
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque()
        )
    }

    deinit {
        stop()
    }

    /// Darwin 回调的线程不确定，解析和回调都收敛到主线程，lastSignature
    /// 也就不会被并发读写。
    private func requestPoll() {
        if Thread.isMainThread {
            poll()
        } else {
            DispatchQueue.main.async { [weak self] in self?.poll() }
        }
    }

    private func poll() {
        guard let dictionary = readSettings() else { return }
        let event = Self.parse(dictionary)
        let signature = "\(event.seq)|\(event.eventUnixS)|\(event.active)"
            + "|\(event.maneuver)|\(event.instruction)|\(event.distanceM)"
        guard signature != lastSignature else { return }
        lastSignature = signature
        onEvent?(event)
    }

    /// 先读文件（插件写的 bplist），读不到 nav 再走 CFPreferences。
    private func readSettings() -> [String: Any]? {
        if let data = FileManager.default.contents(atPath: Self.preferencesPath),
           let plist = try? PropertyListSerialization.propertyList(
               from: data, options: [], format: nil
           ),
           let root = plist as? [String: Any],
           let nav = root["nav"] as? [String: Any] {
            return nav
        }
        return readPreferencesDomain()
    }

    private func readPreferencesDomain() -> [String: Any]? {
        guard let value = CFPreferencesCopyValue(
            "nav" as CFString,
            Self.preferencesDomain as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        ) else { return nil }
        return (value as? NSDictionary) as? [String: Any]
    }

    /// 缺失的键给默认值：插件版本差异不能把整条事件丢掉。
    private static func parse(_ dictionary: [String: Any]) -> NaviMirrorEvent {
        func number(_ key: String) -> UInt32 {
            (dictionary[key] as? NSNumber)?.uint32Value ?? 0
        }
        return NaviMirrorEvent(
            seq: number("seq"),
            eventUnixS: number("ts"),
            distanceM: number("distance_m"),
            remainM: number("remain_m"),
            remainS: number("remain_s"),
            speedKPH: number("speed_kph"),
            headingDeg: number("heading_deg"),
            limitKPH: number("limit_kph"),
            exit: number("exit"),
            active: (dictionary["active"] as? NSNumber)?.boolValue ?? false,
            source: dictionary["source"] as? String ?? "",
            maneuver: dictionary["maneuver"] as? String ?? "unknown",
            instruction: dictionary["instruction"] as? String ?? "",
            road: dictionary["road"] as? String ?? "",
            nextRoad: dictionary["next_road"] as? String ?? ""
        )
    }
}

// MARK: - 车道级实时画面接收

/// 高德投屏的两种模式，也会写进 CFPreferences 给越狱插件读取。
enum AmapMirrorMode: String, CaseIterable, Identifiable {
    case live
    case info

    var id: String { rawValue }

    var title: String {
        switch self {
        case .live: return "实时画面"
        case .info: return "导航信息"
        }
    }
}

/// 接收越狱插件经回环 TCP 送来的车道级画面 JPEG。
///
/// 帧格式：16 字节头 "MFR1" + frameID(u32 BE) + width(u16 BE)
/// + height(u16 BE) + jpegLen(u32 BE)，后接 JPEG 数据。
/// 走 TCP 而不是 HTTP，是为了绕开 ATS 对本地明文请求的限制。
final class NavFrameReceiver {
    static let port: UInt16 = 47_823

    var onFrame: ((Data, UInt16, UInt16) -> Void)?

    private let queue = DispatchQueue(label: "motogps.navframe.receiver")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    func start() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: "127.0.0.1",
            port: NWEndpoint.Port(rawValue: Self.port)!
        )
        do {
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.stateUpdateHandler = { state in
                if case let .failed(error) = state {
                    NSLog("navframe listener failed: %@", "\(error)")
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            NSLog("navframe listener start failed: %@", "\(error)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values {
            connection.cancel()
        }
        connections.removeAll()
    }

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.connections.removeValue(forKey: key)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                NSLog("navframe connection error: %@", "\(error)")
                connection.cancel()
                return
            }
            var pending = buffer
            if let data {
                pending.append(data)
            }
            pending = self.drain(pending)
            if isComplete {
                connection.cancel()
                return
            }
            self.receive(on: connection, buffer: pending)
        }
    }

    /// 返回尚未凑成完整帧的剩余字节。头部失步时逐字节丢弃重新找 "MFR1"。
    private func drain(_ input: Data) -> Data {
        var buffer = input
        while buffer.count >= 16 {
            let header = [UInt8](buffer.prefix(16))
            guard header[0] == 0x4D, header[1] == 0x46,
                  header[2] == 0x52, header[3] == 0x31
            else {
                buffer.removeFirst()
                continue
            }
            let width = UInt16(header[8]) << 8 | UInt16(header[9])
            let height = UInt16(header[10]) << 8 | UInt16(header[11])
            let length = Int(header[12]) << 24 | Int(header[13]) << 16
                | Int(header[14]) << 8 | Int(header[15])
            guard length > 0, length <= 512 * 1_024 else {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= 16 + length else { break }
            let jpeg = buffer.subdata(in: 16 ..< (16 + length))
            buffer.removeFirst(16 + length)
            if let onFrame {
                DispatchQueue.main.async {
                    onFrame(jpeg, width, height)
                }
            }
        }
        return buffer
    }
}
