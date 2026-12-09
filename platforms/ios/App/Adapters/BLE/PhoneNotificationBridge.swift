import Foundation

/// 一条来自越狱插件的通知事件。
struct PhoneNotificationEvent {
    let kind: MotoBLENotificationKind
    let token: UInt32
    let eventUnixS: UInt32
    let app: String
    let title: String
    let body: String
}

/// 监听 SpringBoard 插件通过 CFMessagePort 发来的系统通知/来电事件。
///
/// 插件运行在 SpringBoard 里，App 只负责把事件转成 BLE 的 PhoneNotification
/// 发到圆屏。App 需要保持后台连接，否则回调不会执行；连接由 CoreBluetooth
/// 的后台模式维持。
final class PhoneNotificationBridge {
    static let portName = "org.example.motogps.notifybridge"

    var onNotification: ((PhoneNotificationEvent) -> Void)?

    private var port: CFMessagePort?
    private var source: CFRunLoopSource?

    func start() {
        guard port == nil else { return }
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
        guard let port else { return }
        source = CFMessagePortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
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

    private func handle(_ data: Data) {
        guard
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
            ),
            let dictionary = plist as? [String: Any]
        else { return }
        let rawKind = (dictionary["kind"] as? NSNumber)?.intValue ?? 0
        guard let kind = MotoBLENotificationKind(rawValue: UInt8(clamping: rawKind)) else {
            return
        }
        let event = PhoneNotificationEvent(
            kind: kind,
            token: (dictionary["token"] as? NSNumber)?.uint32Value ?? 0,
            eventUnixS: (dictionary["unix"] as? NSNumber)?.uint32Value ?? 0,
            app: dictionary["app"] as? String ?? "",
            title: dictionary["title"] as? String ?? "",
            body: dictionary["body"] as? String ?? ""
        )
        DispatchQueue.main.async { [weak self] in
            self?.onNotification?(event)
        }
    }
}
