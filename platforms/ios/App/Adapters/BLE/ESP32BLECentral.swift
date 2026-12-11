@preconcurrency import CoreBluetooth
import Foundation
import MotoNavigationCore
import UIKit

enum BLEBootImageError: LocalizedError {
    static let expectedBytes = 466 * 466 * 2

    case unsupported
    case invalidSize
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unsupported: return "圆屏固件不支持自定义开机画面，请先更新固件。"
        case .invalidSize: return "开机图片尺寸不正确，请重新选择。"
        case .cancelled: return "已取消上传。"
        }
    }
}

struct BLEDeviceSnapshot: Equatable {
    enum Connection: Equatable {
        case idle
        case bluetoothUnavailable
        case scanning
        case connecting(name: String)
        case connected(name: String)
        case failed(message: String)
    }

    var connection: Connection = .idle
    var negotiatedProtocol = "--"
    var lastCommandID: UInt16?
    var supportsDisplaySettings = false
    var supportsNavigationStyle = false
    var supportsBootLogo = false
    var supportsBootImage = false
    var supportsDisplayCalibration = false
    var supportsDeviceReboot = false
    var supportsDisplayClock = false
    var supportsSpeedStyle = false
    /// Firmware honours the optional banner hold time appended to
    /// DisplaySettings.
    var supportsNoticeHold = false
    var supportsDisplayPageOrder = false
    var supportsActionCamera = false
    var supportsNotificationPage = false
    var supportsGtaTheme = false
    var supportsCarousel = false
    var supportsThemeBackground = false
    var supportsNavFrameMirror = false
    var supportsDeviceSettings = false
    var supportsSettingsPage = false
}

enum BLECarouselError: LocalizedError {
    case unsupported
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupported: return "圆屏固件不支持照片轮播，请先更新固件。"
        case .cancelled: return "已取消上传。"
        case .failed(let message): return message
        }
    }
}

enum BLEThemeBackgroundError: LocalizedError {
    case unsupported
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupported: return "圆屏固件不支持自定义主题背景，请先更新固件。"
        case .cancelled: return "已取消上传。"
        case .failed(let message): return message
        }
    }
}

/// Junction overlay as reported by the phone's navigation data source.
/// Empty `laneTurns` hides the lane strip; an unknown signal hides the lamp.
struct PhoneAheadGuidance: Equatable {
    var routeToken: UInt32
    var routeGeneration: UInt32
    var laneTurns: [UInt8] = []
    var recommendedLaneMask: UInt8 = 0
    var signalState: UInt8 = 0
    var signalCountdownSeconds: UInt8 = 0
    var signalDistanceMeters: UInt16 = 0

    func makeBLEInput() -> MotoBLEAheadGuidanceInput {
        let input = MotoBLEAheadGuidanceInput()
        input.routeToken = routeToken
        input.routeGeneration = routeGeneration
        input.laneTurns = laneTurns.map { NSNumber(value: $0) }
        input.recommendedLaneMask = recommendedLaneMask
        input.signalState = MotoBLESignalState(rawValue: signalState) ?? .unknown
        input.signalCountdownSeconds = signalCountdownSeconds
        input.signalDistanceMeters = signalDistanceMeters
        return input
    }
}

/// 越狱插件镜像过来的高德导航状态。只用于「投屏」，不进入 NavCore，也没有
/// 路线几何，所以它走的是同一条 NavigationSnapshot 消息但没有 geometry 帧。
struct MirrorNavigationState {
    let active: Bool
    let maneuver: String
    let instruction: String
    let road: String
    let distanceM: UInt32
    let remainM: UInt32
    let remainS: UInt32
    let speedKPH: UInt32
    let headingDeg: Double
    let limitKPH: UInt32
    let exit: UInt32
}

enum BLECommandDisposition: UInt8 {
    case accepted = 0
    case unsupported = 1
    case invalidState = 2
    case failed = 3
    case duplicate = 4
}

enum BLEWritePumpAction: Equatable {
    case idle
    case wait(milliseconds: UInt64)
    case sendOne
}

enum BLEWritePumpPolicy {
    static func action(
        pendingFrameCount: Int,
        canSend: Bool,
        nowMs: UInt64,
        lastSendMs: UInt64,
        pacingMs: UInt64
    ) -> BLEWritePumpAction {
        guard pendingFrameCount > 0 else { return .idle }
        let nextAllowed = lastSendMs &+ pacingMs
        if lastSendMs != 0, nowMs < nextAllowed {
            return .wait(milliseconds: nextAllowed - nowMs)
        }
        return canSend ? .sendOne : .idle
    }
}

/// Only elapsed time between app events may leave the phone. Keep the system
/// uptime used for local watchdogs out of the BLE heartbeat payload.
struct BLESessionHeartbeatClock {
    private var session: (id: UInt32, startedAtMs: UInt64)?

    mutating func begin(sessionID: UInt32, nowMs: UInt64) {
        session = (sessionID, nowMs)
    }

    mutating func reset() { session = nil }

    func elapsedMs(sessionID: UInt32, nowMs: UInt64) -> UInt32? {
        guard let session, session.id == sessionID else { return nil }
        let elapsed = nowMs >= session.startedAtMs ? nowMs - session.startedAtMs : 0
        return UInt32(truncatingIfNeeded: elapsed)
    }
}

/// Cancellation acknowledgements are not guaranteed for a restored link whose
/// physical device has gone away. Each teardown gets one bounded deadline;
/// cancelling it also invalidates a timeout already queued on the main actor.
struct BLETransportTeardown {
    static let timeoutMs: UInt64 = 2_000
    private var generation: UInt64 = 0
    private(set) var pendingGeneration: UInt64?

    var isWaiting: Bool { pendingGeneration != nil }

    mutating func begin() -> UInt64? {
        guard !isWaiting else { return nil }
        generation &+= 1
        pendingGeneration = generation
        return generation
    }

    mutating func cancel() {
        pendingGeneration = nil
    }

    mutating func consumeTimeout(generation: UInt64) -> Bool {
        guard pendingGeneration == generation else { return false }
        pendingGeneration = nil
        return true
    }
}

enum BLEOutboundBatch {
    /// Invokes the stateful protocol codec in the same order the frames will
    /// be written. Encoding order matters because each call allocates the next
    /// logical-message sequence number.
    static func encodeNavigation(
        geometryRequired: Bool,
        encodeGeometry: () throws -> [Data],
        encodeSnapshot: () throws -> [Data]
    ) rethrows -> [Data] {
        var frames: [Data] = []
        if geometryRequired {
            frames.append(contentsOf: try encodeGeometry())
        }
        frames.append(contentsOf: try encodeSnapshot())
        return frames
    }

    static func requiresGeometry(
        hasGeometry: Bool,
        geometryChanged: Bool,
        pendingFrameCount: Int,
        snapshotFrameCount: Int,
        queueCapacity: Int = 128
    ) -> Bool {
        hasGeometry && (
            geometryChanged || pendingFrameCount + snapshotFrameCount > queueCapacity
        )
    }
}

/// A queued map is not delivered until the terminal acknowledges its complete
/// logical message. Retries are freshly encoded to preserve wire sequence order.
struct BLEMapSceneDelivery {
    private(set) var acknowledgedRevision: UInt32?
    private(set) var pending: (revision: UInt32, sequence: UInt16, sentAtMs: UInt64?)?
    private(set) var timeoutCount = 0

    func shouldSend(revision: UInt32, queuedFrames: Int) -> Bool {
        pending == nil && acknowledgedRevision != revision && queuedFrames <= 32 && timeoutCount < 3
    }

    mutating func sent(revision: UInt32, sequence: UInt16, nowMs: UInt64) {
        pending = (revision, sequence, nowMs)
    }

    mutating func queued(revision: UInt32, sequence: UInt16) {
        pending = (revision, sequence, nil)
    }

    mutating func lastFragmentWritten(nowMs: UInt64) {
        guard let pending else { return }
        self.pending = (pending.revision, pending.sequence, nowMs)
    }

    @discardableResult
    mutating func acknowledge(sequence: UInt16, status: UInt8) -> Bool {
        guard let pending, pending.sequence == sequence else { return false }
        self.pending = nil
        if status == 0 || status == 4 {
            acknowledgedRevision = pending.revision
            timeoutCount = 0
        } else {
            timeoutCount += 1
        }
        return true
    }

    mutating func expire(nowMs: UInt64) {
        guard let pending, let sentAtMs = pending.sentAtMs, nowMs >= sentAtMs,
              nowMs - sentAtMs >= 3_000 else { return }
        self.pending = nil
        timeoutCount += 1
    }

    mutating func queueWasDiscarded() {
        pending = nil
        acknowledgedRevision = nil
    }
}

@MainActor
final class ESP32BLECentral: NSObject {
    // UUIDs belong to the CoreBluetooth transport adapter; the byte format is
    // implemented only by shared/ble_protocol through MotoBLEProtocolBridge.
    private static let serviceUUID = CBUUID(string: MotoBLEProtocolCodec.serviceUUIDString())
    private static let phoneToDeviceUUID = CBUUID(string: MotoBLEProtocolCodec.phoneToDeviceUUIDString())
    private static let deviceToPhoneUUID = CBUUID(string: MotoBLEProtocolCodec.deviceToPhoneUUIDString())

    var onSnapshotChange: ((BLEDeviceSnapshot) -> Void)?
    var onDeviceCommand: ((MotoBLEDeviceCommand) -> BLECommandDisposition)?
    var onTouchGesture: ((MotoBLETouchGesture) -> Void)?
    private(set) var snapshot = BLEDeviceSnapshot() {
        didSet { onSnapshotChange?(snapshot) }
    }

    private func trace(_ message: @autoclosure () -> String) {
        #if DEBUG
        print("[MotoBLE] \(message())")
        #endif
    }

    private static let restorationID = "org.example.motogps.central"
    private static let knownPeripheralKey = "MotoGPS.KnownPeripheralIdentifier"
    /// Whether the rider wants the display attached. `shouldMaintainConnection`
    /// is memory-only, so without this the flag dies with every relaunch and
    /// only an explicit connect() from the UI can revive it.
    private static let connectionDesiredKey = "MotoGPS.ConnectionDesired"
    /// The terminal only learns that the rider rotated the phone from these
    /// snapshots, so the merge window is the follow latency: 5 Hz needed four
    /// or five samples to absorb a turn even though the terminal interpolates
    /// heading/position locally at 40 Hz.
    private static let navigationTransmitIntervalMs: UInt64 = 100
    /// A turn of the mounted phone is only reported by a snapshot, and the
    /// terminal cannot predict it from the handlebar gyroscope, so once the
    /// heading moves this far the merge window is abandoned.
    private static let headingBypassDeltaDeg: Double = 10
    private static let headingBypassFloorMs: UInt64 = 50
    /// CoreBluetooth's `canSendWriteWithoutResponse` only reflects the
    /// phone-side buffer, not how quickly the terminal application drains its
    /// RX queue. Pace application frames instead of bursting every fragment in
    /// one run-loop turn.
    ///
    /// 圆屏实测（12-11，固件串口 spd_dbg_rx）：2M PHY + ATT MTU 517 + 30ms
    /// 连接间隔，理论吞吐 150 KB/s 以上，实际只到 18~20 KB/s，折算约等于
    /// 「每个连接事件只写出一个 512B 分块」。`peripheralIsReady` 每个连接
    /// 事件才回调一次，所以一次只写一帧会把吞吐钉死在 17 KB/s，镜像只有
    /// 3.3 fps。改为每个 pump 周期成批写出（每次写前重新判定 canSend），
    /// 并把间隔压到 1ms，让每个连接事件的空中时间被吃满。
    private static let writeWithoutResponsePacingMs: UInt64 = 1
    /// 单个 pump 周期最多连续写出的帧数，防止一次占满主线程 run-loop。
    private static let writeWithoutResponseBurstLimit = 6
    private static let mapSceneCapability: UInt32 = 1 << 7
    private static let displayPageOrderCapability: UInt32 = 1 << 8
    var displayPageOrder: Int16 = 57
    private var displayBrightness: UInt8 = 80
    private var displayNavStyle: UInt8 = 0
    private var displayBootLogo: UInt8 = 0
    private var displayRotationTenths: Int16 = 0
    private var displayOffsetX: Int8 = 0
    private var displayOffsetY: Int8 = 0
    private var displaySpeedShowKph: UInt8 = 15
    private var displaySpeedColorKph: UInt8 = 60
    private var displaySpeedColor565: UInt16 = 0xC227
    /// Zero keeps the firmware's own default; only sent when the firmware
    /// advertises the hold-time capability.
    private var displayNoticeHoldMs: UInt16 = 0
    private var displayAmapMirrorEnabled = false
    private var displayPageSwipeMode: UInt8 = 0
    /// 圆屏设置页是否可见，以及手机端算路方式（0 驾车 / 1 步行 / 2 骑行）。
    private var displaySettingsPageEnabled = true
    private var displayTravelMode: UInt8 = 0
    private var extendedPageOrder: UInt16 = 0
    private var displaySettingsPending = true
    private var displayRebootPending = false
    private var bootUploadTask: Task<Void, Never>?
    private var carouselUploadTask: Task<Void, Never>?
    private var themeBackgroundUploadTask: Task<Void, Never>?

    func updateDisplaySettings(
        brightness: UInt8,
        order: UInt16,
        navStyle: UInt8,
        bootLogo: UInt8,
        rotationTenths: Int16,
        offsetX: Int8,
        offsetY: Int8,
        speedShowKph: UInt8,
        speedColorKph: UInt8,
        speedColor565: UInt16,
        noticeHoldSeconds: Int = 5,
        amapMirrorEnabled: Bool = false,
        pageSwipeMode: UInt8 = 0,
        settingsPageEnabled: Bool = true,
        travelMode: UInt8 = 0
    ) {
        displayBrightness = brightness
        extendedPageOrder = order
        displayNavStyle = navStyle
        displayBootLogo = bootLogo
        displayRotationTenths = rotationTenths
        displayOffsetX = offsetX
        displayOffsetY = offsetY
        displaySpeedShowKph = speedShowKph
        displaySpeedColorKph = speedColorKph
        displaySpeedColor565 = speedColor565
        // 不能在这里按当前连接能力清零：App 通常在连接前就同步偏好，
        // 否则连上支持 notice-hold 的固件后仍会携带 0，导致编码校验失败。
        displayNoticeHoldMs = UInt16(min(30, max(1, noticeHoldSeconds)) * 1000)
        displayAmapMirrorEnabled = amapMirrorEnabled
        displayPageSwipeMode = min(1, pageSwipeMode)
        displaySettingsPageEnabled = settingsPageEnabled
        displayTravelMode = min(2, travelMode)
        displaySettingsPending = true
        flushDisplaySettings()
    }

    /// Uploads a raw 466x466 RGB565 image. Chunks are queued only while the
    /// outbound buffer has room, so navigation traffic keeps flowing and the
    /// 128-frame queue reset can never discard half of the image.
    func uploadBootImage(
        _ data: Data,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        bootUploadTask?.cancel()
        guard protocolReady, snapshot.supportsBootImage, let codec else {
            completion(.failure(BLEBootImageError.unsupported))
            return
        }
        guard data.count == BLEBootImageError.expectedBytes else {
            completion(.failure(BLEBootImageError.invalidSize))
            return
        }
        let total = UInt32(data.count)
        bootUploadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var offset = 0
            let chunkSize = 2_048
            while offset < data.count {
                if Task.isCancelled {
                    completion(.failure(BLEBootImageError.cancelled))
                    return
                }
                if self.outboundFrames.count > 48 {
                    try? await Task.sleep(for: .milliseconds(40))
                    continue
                }
                let end = min(offset + chunkSize, data.count)
                do {
                    let frames = try codec.encodeBootImage(
                        withOffset: UInt32(offset),
                        totalBytes: total,
                        data: data.subdata(in: offset ..< end)
                    )
                    _ = try self.send(frames)
                    offset = end
                    progress(Double(offset) / Double(data.count))
                } catch {
                    completion(.failure(error))
                    return
                }
            }
            self.bootUploadTask = nil
            completion(.success(()))
        }
    }

    /// Uploads one carousel slot (photo frames or pre-rendered video frames).
    /// `data` is frame_count * 200 * 200 * 2 bytes of little-endian RGB565.
    /// Same backpressure scheme as uploadBootImage so navigation keeps flowing.
    func uploadCarouselAsset(
        slot: Int,
        kind: MotoBLECarouselKind,
        transition: MotoBLECarouselTransition,
        frameCount: Int,
        frameMs: UInt16,
        data: Data,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        carouselUploadTask?.cancel()
        guard protocolReady, snapshot.supportsCarousel, let codec else {
            completion(.failure(BLECarouselError.unsupported))
            return
        }
        guard slot >= 0, slot < 5,
              frameCount >= 1, frameCount <= 26,
              data.count == frameCount * 200 * 200 * 2 else {
            completion(.failure(BLECarouselError.failed("轮播素材数据不完整，请重新生成。")))
            return
        }
        let total = UInt32(data.count)
        carouselUploadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var offset = 0
            let chunkSize = 2_048
            while offset < data.count {
                if Task.isCancelled {
                    completion(.failure(BLECarouselError.cancelled))
                    return
                }
                if self.outboundFrames.count > 48 {
                    try? await Task.sleep(for: .milliseconds(40))
                    continue
                }
                let end = min(offset + chunkSize, data.count)
                let input = MotoBLECarouselAssetInput()
                input.token = Self.carouselToken
                input.slot = UInt8(slot)
                input.kind = kind
                input.transition = transition
                input.frameCount = UInt16(frameCount)
                input.frameMs = frameMs
                input.offset = UInt32(offset)
                input.totalBytes = total
                input.data = data.subdata(in: offset ..< end)
                do {
                    let frames = try codec.encodeCarouselAsset(input)
                    _ = try self.send(frames)
                    offset = end
                    progress(Double(offset) / Double(data.count))
                } catch {
                    completion(.failure(error))
                    return
                }
            }
            self.carouselUploadTask = nil
            completion(.success(()))
        }
    }

    /// Carousel config revision; bumping it invalidates firmware-side partial
    /// uploads from a previous session.
    nonisolated static var carouselToken: UInt32 {
        let counter = UserDefaults.standard.integer(forKey: "rounddisplay.CarouselToken")
        return UInt32(max(counter, 1))
    }

    nonisolated static func bumpCarouselToken() {
        let counter = UserDefaults.standard.integer(forKey: "rounddisplay.CarouselToken")
        UserDefaults.standard.set(max(counter, 1) + 1, forKey: "rounddisplay.CarouselToken")
    }

    /// 圆屏主题背景：默认/纯色只有一包，照片按 466x466 小端 RGB565 分块上传。
    /// `mode` 与固件一致：0 默认、1 纯色、2 照片。
    func uploadThemeBackground(
        theme: Int,
        mode: UInt8,
        color: UInt16,
        image: Data?,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        themeBackgroundUploadTask?.cancel()
        guard protocolReady, snapshot.supportsThemeBackground, let codec else {
            completion(.failure(BLEThemeBackgroundError.unsupported))
            return
        }
        let photoBytes = 466 * 466 * 2
        let data: Data
        if mode == 2 {
            guard let image, image.count == photoBytes else {
                completion(.failure(BLEThemeBackgroundError.failed("背景照片数据不完整，请重新选择。")))
                return
            }
            data = image
        } else {
            guard mode == 0 || mode == 1 else {
                completion(.failure(BLEThemeBackgroundError.failed("未知的背景模式。")))
                return
            }
            guard image == nil else {
                completion(.failure(BLEThemeBackgroundError.failed("背景模式与数据不匹配。")))
                return
            }
            data = Data()
        }
        let token = Self.bumpThemeBackgroundToken()
        let total = UInt32(data.count)
        themeBackgroundUploadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if data.isEmpty {
                do {
                    let frames = try codec.encodeThemeBackgroundChunk(
                        withToken: token,
                        theme: UInt8(theme),
                        mode: mode,
                        color: color,
                        offset: 0,
                        totalBytes: 0,
                        data: Data()
                    )
                    _ = try self.send(frames)
                    self.themeBackgroundUploadTask = nil
                    completion(.success(()))
                } catch {
                    completion(.failure(error))
                }
                return
            }
            var offset = 0
            let chunkSize = 2_048
            while offset < data.count {
                if Task.isCancelled {
                    completion(.failure(BLEThemeBackgroundError.cancelled))
                    return
                }
                if self.outboundFrames.count > 48 {
                    try? await Task.sleep(for: .milliseconds(40))
                    continue
                }
                let end = min(offset + chunkSize, data.count)
                do {
                    let frames = try codec.encodeThemeBackgroundChunk(
                        withToken: token,
                        theme: UInt8(theme),
                        mode: mode,
                        color: color,
                        offset: UInt32(offset),
                        totalBytes: total,
                        data: data.subdata(in: offset ..< end)
                    )
                    _ = try self.send(frames)
                    offset = end
                    progress(Double(offset) / Double(data.count))
                } catch {
                    completion(.failure(error))
                    return
                }
            }
            self.themeBackgroundUploadTask = nil
            completion(.success(()))
        }
    }

    /// 背景上传批次标识；每次上传自增，让固件丢弃上一次未收齐的分块。
    nonisolated static func bumpThemeBackgroundToken() -> UInt32 {
        let counter = UserDefaults.standard.integer(forKey: "rounddisplay.ThemeBackgroundToken")
        let next = max(counter, 0) + 1
        UserDefaults.standard.set(next, forKey: "rounddisplay.ThemeBackgroundToken")
        return UInt32(next)
    }

    /// Reboots the round display. The panel goes dark for a moment, then the
    /// peripheral reconnects and the normal handshake resumes.
    func rebootDisplay() {
        guard protocolReady, snapshot.supportsDeviceReboot,
              snapshot.supportsDisplayCalibration else { return }
        displayRebootPending = true
        flushDisplaySettings()
    }

    /// Epoch seconds for the round display's idle clock; zero when the
    /// firmware cannot carry it (the payload then stays legacy-sized).
    private var clockUnixEpoch: UInt32 {
        snapshot.supportsDisplayClock ? UInt32(Date().timeIntervalSince1970) : 0
    }

    /// 旧固件不认识 notice-hold 时继续省略；新固件需要该前置块才能定位
    /// 尾部设备设置，历史值为 0 时补一个合法默认值。
    private var effectiveNoticeHoldMs: UInt16 {
        guard snapshot.supportsNoticeHold else { return 0 }
        if displayNoticeHoldMs == 0 { return 5_000 }
        return min(30_000, max(1_000, displayNoticeHoldMs))
    }

    private func flushDisplaySettings() {
        if displayRebootPending {
            guard protocolReady, snapshot.supportsDeviceReboot,
                  snapshot.supportsDisplayCalibration,
                  outboundFrames.count < 12, let codec else { return }
            do {
                try send(codec.encodeDisplaySettings(
                    withBrightness: displayBrightness,
                    pageOrder: extendedPageOrder,
                    navStyle: displayNavStyle,
                    bootLogo: displayBootLogo,
                    rotationTenthsDeg: displayRotationTenths,
                    offsetX: displayOffsetX,
                    offsetY: displayOffsetY,
                    reboot: true,
                    clockUnix: clockUnixEpoch,
                    speedShowKph: displaySpeedShowKph,
                    speedColorKph: displaySpeedColorKph,
                    speedColor565: displaySpeedColor565,
                    noticeHoldMs: effectiveNoticeHoldMs,
                    amapMirrorEnabled: displayAmapMirrorEnabled,
                    pageSwipeMode: displayPageSwipeMode,
                    includeDeviceSettings: snapshot.supportsDeviceSettings,
                    settingsPageEnabled: displaySettingsPageEnabled,
                    travelMode: displayTravelMode,
                    includeSettingsPage: snapshot.supportsSettingsPage
                ))
                displayRebootPending = false
                displaySettingsPending = false
            } catch {
                // 这是本地偏好编码失败，不是 GATT 链路故障。不能因此拆掉
                // 正常连接；跳过本次同步，导航/媒体等功能继续工作。
                trace("display settings encode skipped: \(error.localizedDescription)")
                displayRebootPending = false
                displaySettingsPending = false
            }
            return
        }
        guard protocolReady, snapshot.supportsDisplaySettings, displaySettingsPending,
              outboundFrames.count < 12, let codec else { return }
        do {
            if snapshot.supportsDisplayClock {
                // Clock-capable firmware also carries calibration and reboot,
                // so the payload uses the full shape with reboot=false.
                try send(codec.encodeDisplaySettings(
                    withBrightness: displayBrightness,
                    pageOrder: extendedPageOrder,
                    navStyle: displayNavStyle,
                    bootLogo: displayBootLogo,
                    rotationTenthsDeg: displayRotationTenths,
                    offsetX: displayOffsetX,
                    offsetY: displayOffsetY,
                    reboot: false,
                    clockUnix: clockUnixEpoch,
                    speedShowKph: displaySpeedShowKph,
                    speedColorKph: displaySpeedColorKph,
                    speedColor565: displaySpeedColor565,
                    noticeHoldMs: effectiveNoticeHoldMs,
                    amapMirrorEnabled: displayAmapMirrorEnabled,
                    pageSwipeMode: displayPageSwipeMode,
                    includeDeviceSettings: snapshot.supportsDeviceSettings,
                    settingsPageEnabled: displaySettingsPageEnabled,
                    travelMode: displayTravelMode,
                    includeSettingsPage: snapshot.supportsSettingsPage
                ))
            } else if snapshot.supportsDisplayCalibration {
                try send(codec.encodeDisplaySettings(
                    withBrightness: displayBrightness,
                    pageOrder: extendedPageOrder,
                    navStyle: displayNavStyle,
                    bootLogo: displayBootLogo,
                    rotationTenthsDeg: displayRotationTenths,
                    offsetX: displayOffsetX,
                    offsetY: displayOffsetY
                ))
            } else if snapshot.supportsBootLogo {
                try send(codec.encodeDisplaySettings(
                    withBrightness: displayBrightness,
                    pageOrder: extendedPageOrder,
                    navStyle: displayNavStyle,
                    bootLogo: displayBootLogo
                ))
            } else if snapshot.supportsNavigationStyle {
                try send(codec.encodeDisplaySettings(
                    withBrightness: displayBrightness,
                    pageOrder: extendedPageOrder,
                    navStyle: displayNavStyle
                ))
            } else {
                try send(codec.encodeDisplaySettings(
                    withBrightness: displayBrightness,
                    pageOrder: extendedPageOrder
                ))
            }
            displaySettingsPending = false
        } catch {
            trace("display settings encode skipped: \(error.localizedDescription)")
            displaySettingsPending = false
        }
    }

    private struct RouteGeometrySignature: Equatable {
        let routeID: String
        let generation: UInt32
        let originLongitudeE6: Int64
        let originLatitudeE6: Int64
        let pointCoordinatesE6: [Int64]
    }

    private lazy var central = CBCentralManager(
        delegate: self,
        queue: .main,
        options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restorationID]
    )
    private var peripheral: CBPeripheral?
    private var phoneToDeviceCharacteristic: CBCharacteristic?
    private var deviceToPhoneCharacteristic: CBCharacteristic?
    private var codec: MotoBLEProtocolCodec?
    private var handshake: BLEHandshakeGate?
    private var pendingNavigationState: MotoNavCoreSnapshot?
    /// 高德投屏的待发帧；优先级高于 pendingNavigationState。
    private var pendingMirrorState: MirrorNavigationState?
    /// 投屏进行中：此时 App 自己的导航快照只暂存，避免把圆屏画面抢回去。
    private var mirrorGuidanceActive = false
    /// 车道级实时画面（JPEG）。只保留最新一帧，旧帧在泵任务里被跳过。
    private var pendingNavFrame: (jpeg: Data, width: UInt16, height: UInt16)?
    private var navFrameTask: Task<Void, Never>?
    private var navFrameID: UInt32 = 0
    /// 投屏用的固定 route token（"MOTO"），固件据此把它当成一条独立路线。
    private static let mirrorRouteToken: UInt32 = 0x4D4F_544F
    /// Nearest named street from the offline map, used only when the live
    /// route provider does not supply a road name for the current step.
    var navigationRoadNameFallback: String?
    private var pendingMediaState: PhoneMediaState?
    private var artworkRow = 0
    private var artworkTask: Task<Void, Never>?
    private var artworkRowsPerChunk = 1
    private var latestCameraState: ActionCameraDisplayState?
    private var cameraStateSentAtMs: UInt64 = 0
    private var sentCameraState: ActionCameraDisplayState?
    private var pendingMapScene: OfflineMapSceneWindow?
    private var pendingAheadGuidance: PhoneAheadGuidance?
    private var lastDemoAheadGuidance: PhoneAheadGuidance?
    private var mapSceneDelivery = BLEMapSceneDelivery()
    private var mapSceneFinalFrame: Data?
    private var shouldMaintainConnection = false
    private var protocolReady = false
    private var peerCapabilities: UInt32 = 0
    private var transportTeardown = BLETransportTeardown()
    private var transportTeardownInProgress: Bool { transportTeardown.isWaiting }
    private var transportTeardownTask: Task<Void, Never>?
    private var requiresFreshDiscovery = false
    private var allowsStateRestoration = true
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    /// 退避到期时刻（单调毫秒），用于挂起回来后判断是否该立刻续跑。
    private var reconnectDueAtMs: UInt64 = 0
    private var connectionTimeoutTask: Task<Void, Never>?
    private var gattSetupTimeoutTask: Task<Void, Never>?
    private var handshakeTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var heartbeatClock = BLESessionHeartbeatClock()
    private var navigationTransmitTask: Task<Void, Never>?
    private var writePumpTask: Task<Void, Never>?
    private var lastNavigationTransmitAtMs: UInt64 = 0
    private var lastTransmittedHeadingDeg: Double?
    private var lastWriteWithoutResponseAtMs: UInt64 = 0
    private var lastRouteGeometrySignature: RouteGeometrySignature?
    private var lastValidDeviceFrameAtMs: UInt64 = 0
    private var deviceHeartbeatTimeoutMs: UInt64 = 5_000
    private var outboundFrames: [Data] = []
    private var writeWithResponseInFlight = false
    private var commandIDBySequence: [UInt16: UInt16] = [:]
    private var commandStatusByID: [UInt16: BLECommandDisposition] = [:]
    private var receivedCommandOrder: [UInt16] = []
    private var gattSetupInProgress = false
    private var sessionID: UInt32 = {
        var value = UInt32.random(in: 1 ... .max)
        if value == 0 { value = 1 }
        return value
    }()

    override init() {
        super.init()
        // CoreBluetooth hands the restoration dictionary to the delegate when
        // the manager is created. A background relaunch never reaches a
        // user-initiated connect(), so the manager has to exist at launch;
        // centralManagerDidUpdateState then starts the reconnect loop.
        _ = central
        if UserDefaults.standard.bool(forKey: Self.connectionDesiredKey) {
            shouldMaintainConnection = true
            allowsStateRestoration = true
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
    }

    /// 挂起进程不会推进 Task.sleep 的退避计时，所以退到后台时把重连交给系统：
    /// 直接挂一个 connect 请求（外设一上线 iOS 就自己连上并唤醒 App），拿不到
    /// 已知外设时退化成带服务过滤的后台扫描。回到前台时若退避已到期，立刻续跑。
    @objc private func applicationDidEnterBackground() {
        guard shouldMaintainConnection, central.state == .poweredOn,
              !transportTeardownInProgress
        else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        reconnectDueAtMs = 0
        trace("entered background; maintaining=\(shouldMaintainConnection) peripheral=\(peripheral?.state.rawValue ?? -1)")
        connectKnownPeripheralOrScan()
    }

    /// Reconnect backoff sleeps do not advance while the process is suspended,
    /// so a long tier would otherwise stall attachment until the next BLE event.
    @objc private func applicationDidBecomeActive() {
        guard shouldMaintainConnection, peripheral == nil,
              central.state == .poweredOn
        else { return }
        if reconnectTask != nil, reconnectDueAtMs != 0,
           Self.monotonicMs() >= reconnectDueAtMs {
            reconnectTask?.cancel()
            reconnectTask = nil
        }
        guard reconnectTask == nil else { return }
        connectKnownPeripheralOrScan()
    }

    func toggleConnection() {
        switch snapshot.connection {
        case .connected, .connecting, .scanning:
            disconnect()
        case .idle, .bluetoothUnavailable, .failed:
            connect()
        }
    }

    func connect() {
        trace("connect requested; central=\(central.state.rawValue)")
        shouldMaintainConnection = true
        allowsStateRestoration = true
        UserDefaults.standard.set(true, forKey: Self.connectionDesiredKey)
        reconnectTask?.cancel()
        reconnectTask = nil
        switch central.state {
        case .poweredOn:
            connectKnownPeripheralOrScan()
        case .unknown, .resetting:
            snapshot.connection = .scanning
        default:
            snapshot.connection = .bluetoothUnavailable
        }
    }

    func disconnect() {
        shouldMaintainConnection = false
        allowsStateRestoration = false
        UserDefaults.standard.set(false, forKey: Self.connectionDesiredKey)
        reconnectTask?.cancel()
        reconnectTask = nil
        cancelTransportTeardown()
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        central.stopScan()
        if let peripheral {
            peripheral.delegate = nil
            central.cancelPeripheralConnection(peripheral)
        }
        self.peripheral = nil
        clearProtocolState()
        snapshot = BLEDeviceSnapshot(connection: .idle)
    }

    func sendNavigationSnapshot(_ state: MotoNavCoreSnapshot) {
        // 投屏期间核心快照只记住不发：圆屏当前该显示的是越狱插件的高德画面，
        // 等投屏结束（active=false 的那帧）再补发。
        pendingNavigationState = state
        guard !mirrorGuidanceActive else { return }
        scheduleNavigationTransmit()
    }

    /// 越狱插件的高德导航状态。inactive 帧同样要发，圆屏才知道该回 idle。
    func sendMirrorNavigationState(_ state: MirrorNavigationState) {
        pendingMirrorState = state
        mirrorGuidanceActive = state.active
        scheduleNavigationTransmit()
    }

    /// 车道级实时画面：插件经回环 TCP 送来 JPEG，这里按 2 KiB 分块发往固件。
    /// 带宽有限时只保留最新一帧，旧帧直接丢，保证镜像延迟不累积。
    func sendLiveNavFrame(jpeg: Data, width: UInt16, height: UInt16) {
        guard protocolReady, snapshot.supportsNavFrameMirror,
              !jpeg.isEmpty, jpeg.count <= 96 * 1_024
        else { return }
        pendingNavFrame = (jpeg, width, height)
        startNavFramePumpIfNeeded()
    }

    /// 退出实时画面模式：取消在途帧并通知固件立即交还合成器。
    func stopLiveNavFrameMirror() {
        pendingNavFrame = nil
        navFrameTask?.cancel()
        navFrameTask = nil
        guard protocolReady, snapshot.supportsNavFrameMirror, let codec else { return }
        do {
            let frames = try codec.encodeNavFrameChunk(
                withFrameID: navFrameID,
                offset: 0,
                totalBytes: 0,
                width: 0,
                height: 0,
                format: 1,
                flags: 2,
                data: Data()
            )
            _ = try send(frames)
        } catch {
            trace("nav frame stop failed: \(error.localizedDescription)")
        }
    }

    private func startNavFramePumpIfNeeded() {
        guard navFrameTask == nil, pendingNavFrame != nil,
              protocolReady, snapshot.supportsNavFrameMirror, codec != nil
        else { return }
        navFrameTask = Task { @MainActor [weak self] in
            while true {
                guard let self, let frame = self.pendingNavFrame else { break }
                self.pendingNavFrame = nil
                self.navFrameID &+= 1
                let frameID = self.navFrameID
                let total = UInt32(frame.jpeg.count)
                var offset = 0
                var interrupted = false
                while offset < frame.jpeg.count {
                    if Task.isCancelled {
                        interrupted = true
                        break
                    }
                    // 必须把当前帧发到最后一个分块：固件按 offset 顺序重组，
                    // 中途放弃会让这一帧永远收不齐（圆屏镜像超时退出）。
                    // 实时性靠「只保留最新待发帧」保证：发送期间新帧覆盖
                    // pendingNavFrame，本帧发完后循环自然取最新画面。
                    guard self.protocolReady, let codec = self.codec else {
                        interrupted = true
                        break
                    }
                    if self.outboundFrames.count > 16 {
                        try? await Task.sleep(for: .milliseconds(8))
                        continue
                    }
                    let end = min(offset + 2_048, frame.jpeg.count)
                    do {
                        let frames = try codec.encodeNavFrameChunk(
                            withFrameID: frameID,
                            offset: UInt32(offset),
                            totalBytes: total,
                            width: frame.width,
                            height: frame.height,
                            format: 1,
                            flags: 0,
                            data: frame.jpeg.subdata(in: offset ..< end)
                        )
                        _ = try self.send(frames)
                    } catch {
                        self.trace("nav frame send failed: \(error.localizedDescription)")
                        interrupted = true
                        break
                    }
                    offset = end
                }
                if interrupted { break }
            }
            guard let self else { return }
            self.navFrameTask = nil
            if self.pendingNavFrame != nil, self.protocolReady {
                self.startNavFramePumpIfNeeded()
            }
        }
    }

    /// Retains the newest Apple Music projection while disconnected and sends
    /// it as soon as the encrypted v1 session becomes ready.
    func sendMediaState(_ state: PhoneMediaState) {
        if pendingMediaState?.trackToken != state.trackToken ||
            pendingMediaState?.artworkRGB565 != state.artworkRGB565 {
            artworkRow = 0
        }
        pendingMediaState = state
        flushPendingMediaState()
    }

    func sendActionCameraState(_ state: ActionCameraDisplayState) {
        latestCameraState = state
        flushActionCameraState()
    }

    /// Map scenes are sparse, low-frequency replacements.  Retain only the
    /// newest local window while disconnected or while a prior write drains.
    func sendMapScene(_ scene: OfflineMapSceneWindow) {
        pendingMapScene = scene
        flushPendingMapScene()
    }

    /// Lane and signal guidance is superseded wholesale, so only the newest
    /// copy is retained while the link is down.
    func sendAheadGuidance(_ guidance: PhoneAheadGuidance) {
        pendingAheadGuidance = guidance
        flushPendingAheadGuidance()
    }

    /// Average-speed (区间测速) zone overlay for the round display's classic
    /// zone card. Sent as its own low-frequency message; the newest value is
    /// re-transmitted with every navigation snapshot, so a failed write is
    /// simply dropped and retried by the next snapshot.
    func sendZoneState(
        active: Bool, avgKPH: UInt8, limitKPH: UInt8, progress: UInt8
    ) {
        guard let codec else { return }
        guard protocolReady else { return }
        do {
            let input = MotoBLEZoneStateInput()
            input.active = active
            input.avgKPH = avgKPH
            input.limitKPH = limitKPH
            input.progress = progress
            try send(codec.encodeZoneState(input))
        } catch {
            recoverFromTransportError(error.localizedDescription)
        }
    }

    /// 把插件发来的图标 PNG 缩放成 48x48 RGB565+A8（布局与固件
    /// LV_COLOR_FORMAT_RGB565A8 一致：先 RGB 平面再 alpha 平面）。
    static func noticeIconPixels(from png: Data) -> Data? {
        let side = 48
        guard let image = UIImage(data: png), let cg = image.cgImage else {
            return nil
        }
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &rgba,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var pixels = Data(capacity: side * side * 3)
        var alpha = [UInt8](repeating: 0, count: side * side)
        // CGBitmapContext 的缓冲第 0 行就是图像顶行（Quartz 绘制已按此落盘），
        // 逐行再翻转会让圆屏图标上下颠倒。
        for y in 0..<side {
            for x in 0..<side {
                let base = (y * side + x) * 4
                alpha[y * side + x] = rgba[base + 3]
                let value = UInt16(rgba[base] >> 3) << 11
                    | UInt16(rgba[base + 1] >> 2) << 5
                    | UInt16(rgba[base + 2] >> 3)
                pixels.append(UInt8(value & 0xFF))
                pixels.append(UInt8(value >> 8))
            }
        }
        pixels.append(contentsOf: alpha)
        return pixels
    }

    /// CRC32 (IEEE) 用于与插件侧的 icon_crc 比对。
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
            }
        }
        return ~crc
    }

    /// 越狱插件截获的系统通知/来电，经 App 转成 PhoneNotification (0x1B)
    /// 发给圆屏。旧固件没有对应能力位，直接忽略。固件支持图标时，先按
    /// PhoneNotificationIcon (0x1C) 分块发图标再发通知本体；插件这次没带
    /// PNG 也要从 NoticeIconLibrary 取到像素，否则圆屏横幅就没有图标。
    func sendPhoneNotification(kind: MotoBLENotificationKind, token: UInt32,
                               eventUnixS: UInt32, app: String, title: String,
                               body: String, iconPNG: Data? = nil,
                               iconCRC: UInt32 = 0) {
        guard let codec, protocolReady else { return }
        guard peerCapabilities & MotoBLEProtocolCodec.phoneNotificationCapability != 0 else {
            return
        }
        do {
            if kind != MotoBLENotificationKind.clear,
               peerCapabilities & MotoBLEProtocolCodec.noticeIconCapability != 0,
               let pixels = NoticeIconLibrary.pixels(app: app, png: iconPNG,
                                                     crc: iconCRC) {
                let total = UInt32(pixels.count)
                let chunkSize = 2_304
                var offset = 0
                while offset < pixels.count {
                    let end = min(offset + chunkSize, pixels.count)
                    let frames = try codec.encodeNoticeIconChunk(
                        withToken: token,
                        offset: UInt32(offset),
                        totalBytes: total,
                        data: pixels.subdata(in: offset..<end)
                    )
                    _ = try send(frames)
                    offset = end
                }
            }
            let input = MotoBLEPhoneNotificationInput()
            input.kind = kind
            input.token = token
            input.eventUnixS = eventUnixS
            input.app = app
            input.title = title
            input.body = body
            try send(codec.encodePhoneNotification(input))
        } catch {
            recoverFromTransportError(error.localizedDescription)
        }
    }

    /// 协议 kind=4：让圆屏立即删掉当前横幅，并清空通知页保留的最近几条消息。
    /// 固件只支持整体清空，没有按条删除。
    func sendNotificationClear() {
        let now = UInt32(Date().timeIntervalSince1970)
        sendPhoneNotification(kind: MotoBLENotificationKind.clear, token: now,
                              eventUnixS: now, app: "", title: "", body: "")
    }

    /// Demo-only synthetic junction guidance. The built-in ride has no AMap
    /// lane feed, so it mirrors the firmware demo: three lanes with the lane
    /// matching the next turn recommended, plus a red/green lamp inside 160 m.
    func sendDemoAheadGuidance(for state: MotoNavCoreSnapshot) {
        guard let codec else { return }
        let token = codec.routeToken(forRouteID: state.routeID)
        let isNavigating = state.stateName == "navigating"
        let hasManeuver = state.hasNextManeuver && state.distanceToManeuverM > 0
        guard isNavigating, hasManeuver else {
            clearDemoAheadGuidance()
            return
        }

        let demo = Self.demoLanes(for: state.maneuverTypeName)
        var guidance = PhoneAheadGuidance(
            routeToken: token,
            routeGeneration: state.routeGeneration,
            laneTurns: demo.turns,
            recommendedLaneMask: demo.recommended
        )
        if state.distanceToManeuverM <= 160 {
            // 14 s cycle, 8 s red then 6 s green, matching the device demo.
            let phase = Int(state.nowMs % 14_000)
            let red = phase < 8_000
            let half = red ? phase : phase - 8_000
            guidance.signalState = red ? 1 : 3
            guidance.signalCountdownSeconds =
                UInt8(max(1, (8_000 - half + 999) / 1_000))
            guidance.signalDistanceMeters =
                UInt16(clamping: Int(state.distanceToManeuverM.rounded()))
        }
        lastDemoAheadGuidance = guidance
        sendAheadGuidance(guidance)
    }

    /// Removes the synthetic overlay when the demo stops. Real phone guidance
    /// is untouched because the device clears it on route generation changes.
    func clearDemoAheadGuidance() {
        guard var guidance = lastDemoAheadGuidance else { return }
        lastDemoAheadGuidance = nil
        guidance.laneTurns = []
        guidance.recommendedLaneMask = 0
        guidance.signalState = 0
        guidance.signalCountdownSeconds = 0
        guidance.signalDistanceMeters = 0
        sendAheadGuidance(guidance)
    }

    private static func demoLanes(
        for maneuverType: String
    ) -> (turns: [UInt8], recommended: UInt8) {
        // 1 left, 3 straight, 5 right, matching the shared LaneTurn table.
        let lanes: [UInt8] = [1, 2, 3, 4, 5]
        if maneuverType.contains("left") || maneuverType.contains("uturn") {
            return (lanes, 0x01)
        }
        if maneuverType.contains("right") || maneuverType == "exit" ||
            maneuverType == "roundabout" {
            return (lanes, 0x10)
        }
        return (lanes, 0x04)
    }

    private func startScan() {
        guard central.state == .poweredOn else { return }
        snapshot.connection = .scanning
        central.scanForPeripherals(
            withServices: [Self.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    private func connectKnownPeripheralOrScan() {
        guard shouldMaintainConnection, !transportTeardownInProgress else { return }
        if let peripheral {
            if peripheral.state == .connecting {
                if connectionTimeoutTask == nil {
                    scheduleConnectionTimeout(for: peripheral)
                }
                return
            }
            if peripheral.state == .connected {
                beginGattSetup(for: peripheral)
                return
            }
        }
        if requiresFreshDiscovery {
            startScan()
            return
        }
        if let rawIdentifier = UserDefaults.standard.string(forKey: Self.knownPeripheralKey),
           let identifier = UUID(uuidString: rawIdentifier),
           let known = central.retrievePeripherals(withIdentifiers: [identifier]).first
        {
            attachAndConnect(known)
            return
        }
        if let connected = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID]).first {
            attachAndConnect(connected)
            return
        }
        startScan()
    }

    private func attachAndConnect(_ peripheral: CBPeripheral) {
        guard shouldMaintainConnection, !transportTeardownInProgress else { return }
        requiresFreshDiscovery = false
        central.stopScan()
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        self.peripheral = peripheral
        peripheral.delegate = self
        snapshot.connection = .connecting(name: peripheral.name ?? "roundDisplay")
        if peripheral.state == .connected {
            peripheral.discoverServices([Self.serviceUUID])
        } else {
            central.connect(peripheral)
            scheduleConnectionTimeout(for: peripheral)
        }
    }

    private func scheduleConnectionTimeout(for candidate: CBPeripheral) {
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = Task { @MainActor [weak self, weak candidate] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled,
                  let self,
                  let candidate,
                  self.shouldMaintainConnection,
                  candidate === self.peripheral,
                  candidate.state != .connected
            else { return }

            // A stale retrievePeripherals result can otherwise remain pending
            // indefinitely and prevent discovery of a replacement device.
            UserDefaults.standard.removeObject(forKey: Self.knownPeripheralKey)
            self.recoverFromTransportError("连接设备超时，正在重新扫描")
        }
    }

    /// State restoration can return an already-connected CBPeripheral while
    /// CBCentralManager is still `.unknown`. Starting discovery from
    /// `willRestoreState` is unreliable: CoreBluetooth may never deliver the
    /// discovery callback, and the old code then remained in Connecting
    /// forever. This entry point is only called after the central is powered on
    /// and can also resume from CoreBluetooth's restored GATT cache.
    private func beginGattSetup(for candidate: CBPeripheral) {
        guard shouldMaintainConnection,
              !transportTeardownInProgress,
              central.state == .poweredOn,
              candidate === peripheral,
              candidate.state == .connected,
              codec == nil,
              !gattSetupInProgress
        else { return }

        gattSetupInProgress = true
        scheduleGattSetupTimeout(for: candidate)

        if let service = candidate.services?.first(where: { $0.uuid == Self.serviceUUID }) {
            if hasRequiredCharacteristics(service) {
                configureCharacteristics(from: service, on: candidate)
            } else {
                trace("using restored navigation service; rediscovering characteristics")
                candidate.discoverCharacteristics(
                    [Self.phoneToDeviceUUID, Self.deviceToPhoneUUID],
                    for: service
                )
            }
        } else {
            trace("discovering navigation service")
            candidate.discoverServices([Self.serviceUUID])
        }
    }

    private func scheduleGattSetupTimeout(for candidate: CBPeripheral) {
        gattSetupTimeoutTask?.cancel()
        gattSetupTimeoutTask = Task { @MainActor [weak self, weak candidate] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled,
                  let self,
                  let candidate,
                  candidate === self.peripheral,
                  self.shouldMaintainConnection,
                  self.codec == nil
            else { return }
            self.recoverFromTransportError("恢复圆屏服务超时，正在重新连接")
        }
    }

    private func hasRequiredCharacteristics(_ service: CBService) -> Bool {
        let characteristics = service.characteristics ?? []
        return characteristics.contains(where: { $0.uuid == Self.phoneToDeviceUUID }) &&
            characteristics.contains(where: { $0.uuid == Self.deviceToPhoneUUID })
    }

    private func configureCharacteristics(
        from service: CBService,
        on candidate: CBPeripheral
    ) {
        guard shouldMaintainConnection,
              candidate === peripheral,
              service.uuid == Self.serviceUUID
        else { return }

        let characteristics = service.characteristics ?? []
        guard let rx = characteristics.first(where: { $0.uuid == Self.phoneToDeviceUUID }),
              rx.properties.contains(.writeWithoutResponse) || rx.properties.contains(.write),
              let tx = characteristics.first(where: { $0.uuid == Self.deviceToPhoneUUID }),
              tx.properties.contains(.notify)
        else {
            recoverFromTransportError("设备 BLE 特征或权限与 v1 不匹配")
            return
        }

        phoneToDeviceCharacteristic = rx
        deviceToPhoneCharacteristic = tx
        trace("characteristics ready; rx=\(rx.properties.rawValue) tx=\(tx.properties.rawValue) notifying=\(tx.isNotifying)")

        if tx.isNotifying {
            finishProtocolSetup(for: candidate)
        } else {
            candidate.setNotifyValue(true, for: tx)
        }
    }

    private func finishProtocolSetup(for peripheral: CBPeripheral) {
        guard codec == nil,
              !protocolReady,
              let rx = phoneToDeviceCharacteristic,
              deviceToPhoneCharacteristic?.isNotifying == true
        else { return }
        gattSetupTimeoutTask?.cancel()
        gattSetupTimeoutTask = nil
        gattSetupInProgress = false
        let writeType: CBCharacteristicWriteType = rx.properties.contains(.writeWithoutResponse)
            ? .withoutResponse
            : .withResponse
        let maximum = peripheral.maximumWriteValueLength(for: writeType)
        let localMaximumFrameSize = max(
            BLEHandshakeGate.minimumFrameSize,
            min(BLEHandshakeGate.maximumFrameSize, maximum)
        )
        let codec = MotoBLEProtocolCodec(
            maximumFrameSize: UInt(localMaximumFrameSize)
        )
        self.codec = codec
        sessionID = Self.makeSessionID()
        heartbeatClock.begin(sessionID: sessionID, nowMs: Self.monotonicMs())
        trace("starting v1 handshake; session=\(sessionID) frame=\(localMaximumFrameSize) notify=\(deviceToPhoneCharacteristic?.isNotifying == true)")
        do {
            #if DEBUG
            try BLEProtocolGoldenCheck.verify(codec: codec)
            #endif
            var handshake = BLEHandshakeGate(
                localMaximumFrameSize: localMaximumFrameSize
            )
            try handshake.begin(sessionID: sessionID)
            self.handshake = handshake
            try sendHandshakeFrame(for: .awaitingInitialDeviceReady, codec: codec)
            scheduleHandshakeTimeout(for: .awaitingInitialDeviceReady)
        } catch {
            recoverFromTransportError(error.localizedDescription)
        }
    }

    private func acceptDeviceReady(_ value: MotoBLEConnectionStatus) {
        guard var handshake, let codec else {
            recoverFromTransportError("设备在握手开始前发送了状态")
            return
        }

        let status = BLEDeviceHandshakeStatus(
            role: value.role,
            state: value.state,
            minimumVersion: value.minimumVersion,
            maximumVersion: value.maximumVersion,
            capabilities: value.capabilities,
            sessionID: value.sessionID,
            maximumFrameSize: value.maximumFrameSize,
            heartbeatIntervalMs: value.heartbeatIntervalMs
        )

        do {
            let transition = try handshake.acceptDeviceReady(status)
            self.handshake = handshake
            switch transition {
            case let .sendPhoneReady(maximumFrameSize):
                trace("received initial Device Ready; negotiated frame=\(maximumFrameSize)")
                codec.setMaximumFrameSize(UInt(maximumFrameSize))
                try sendHandshakeFrame(for: .awaitingFinalDeviceReady, codec: codec)
                scheduleHandshakeTimeout(for: .awaitingFinalDeviceReady)

            case let .protocolReady(maximumFrameSize):
                trace("received final Device Ready; protocol ready frame=\(maximumFrameSize)")
                codec.setMaximumFrameSize(UInt(maximumFrameSize))
                handshakeTask?.cancel()
                handshakeTask = nil
                protocolReady = true
                peerCapabilities = value.capabilities
                // Send at most a few fragments of artwork ahead of navigation.
                artworkRowsPerChunk = max(1, min(8, (Int(maximumFrameSize) - 12) * 3 / (RoundDisplayArtwork.side * 2)))
                // A physical connection is not healthy until service discovery,
                // subscription and the full application handshake all succeed.
                // Keeping the attempt count until here gives repeated GATT or
                // handshake failures a real exponential backoff.
                reconnectAttempt = 0
                reconnectDueAtMs = 0
                deviceHeartbeatTimeoutMs = handshake.deviceLivenessTimeoutMs
                snapshot.supportsDisplaySettings = peerCapabilities & MotoBLEProtocolCodec.displaySettingsCapability != 0
                snapshot.supportsNavigationStyle = peerCapabilities & MotoBLEProtocolCodec.navigationStyleCapability != 0
                snapshot.supportsBootLogo = peerCapabilities & MotoBLEProtocolCodec.bootLogoCapability != 0
                snapshot.supportsBootImage = peerCapabilities & MotoBLEProtocolCodec.bootImageCapability != 0
                snapshot.supportsDisplayCalibration =
                    peerCapabilities & MotoBLEProtocolCodec.displayCalibrationCapability != 0
                snapshot.supportsDeviceReboot =
                    peerCapabilities & MotoBLEProtocolCodec.deviceRebootCapability != 0
                snapshot.supportsDisplayClock =
                    peerCapabilities & MotoBLEProtocolCodec.deviceClockCapability != 0
                snapshot.supportsSpeedStyle =
                    peerCapabilities & MotoBLEProtocolCodec.speedStyleCapability != 0
                snapshot.supportsNoticeHold =
                    peerCapabilities & MotoBLEProtocolCodec.noticeHoldCapability != 0
                snapshot.supportsDisplayPageOrder = peerCapabilities & Self.displayPageOrderCapability != 0
                snapshot.supportsActionCamera = peerCapabilities & MotoBLEProtocolCodec.actionCameraCapability != 0
                snapshot.supportsNotificationPage =
                    peerCapabilities & MotoBLEProtocolCodec.notificationPageCapability != 0
                snapshot.supportsGtaTheme =
                    peerCapabilities & MotoBLEProtocolCodec.navigationThemeGtaCapability != 0
                snapshot.supportsCarousel =
                    peerCapabilities & MotoBLEProtocolCodec.carouselCapability != 0
                snapshot.supportsThemeBackground =
                    peerCapabilities & MotoBLEProtocolCodec.themeBackgroundCapability != 0
                snapshot.supportsNavFrameMirror =
                    peerCapabilities & MotoBLEProtocolCodec.navFrameMirrorCapability != 0
                snapshot.supportsDeviceSettings =
                    peerCapabilities & MotoBLEProtocolCodec.deviceSettingsCapability != 0
                snapshot.supportsSettingsPage =
                    peerCapabilities & MotoBLEProtocolCodec.settingsPageCapability != 0
                snapshot.connection = .connected(
                    name: peripheral?.name ?? "roundDisplay"
                )
                snapshot.negotiatedProtocol = "V1"
                lastValidDeviceFrameAtMs = Self.monotonicMs()
                // Re-send the saved display preferences on every (re)connect so
                // a firmware update, which adds capabilities, picks them up.
                displaySettingsPending = true
                flushDisplaySettings()
                startHeartbeat()
                // 投屏优先补发；核心快照此时会被 mirrorGuidanceActive 抑制，
                // 只暂存，等插件发来 inactive 帧再恢复。
                if pendingMirrorState != nil {
                    scheduleNavigationTransmit()
                }
                if let pendingNavigationState {
                    sendNavigationSnapshot(pendingNavigationState)
                }
                flushPendingMediaState()
                flushActionCameraState()
                flushPendingMapScene()
                flushPendingAheadGuidance()
            }
        } catch {
            recoverFromTransportError(error.localizedDescription)
        }
    }

    private func scheduleHandshakeTimeout(for expectedStage: BLEHandshakeStage) {
        handshakeTask?.cancel()
        handshakeTask = Task { @MainActor [weak self] in
            // Notification delivery and write-without-response may briefly be
            // delayed while iOS restores encryption/CCCD state. Re-send the
            // idempotent session frame before tearing down a healthy radio
            // link. The ESP32 answers both Starting and Ready repeatedly.
            for attempt in 1 ... 5 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled,
                      let self,
                      self.handshake?.stage == expectedStage,
                      !self.protocolReady,
                      let codec = self.codec
                else { return }
                do {
                    self.trace("retrying handshake stage=\(expectedStage) attempt=\(attempt)")
                    try self.sendHandshakeFrame(for: expectedStage, codec: codec)
                } catch {
                    self.recoverFromTransportError(error.localizedDescription)
                    return
                }
            }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled,
                  let self,
                  self.handshake?.stage == expectedStage,
                  !self.protocolReady
            else { return }
            self.recoverFromTransportError("BLE v1 握手超时，正在重新连接")
        }
    }

    private func sendHandshakeFrame(
        for stage: BLEHandshakeStage,
        codec: MotoBLEProtocolCodec
    ) throws {
        let frames: [Data]
        switch stage {
        case .awaitingInitialDeviceReady:
            frames = try codec.encodePhoneStarting(withSessionID: sessionID)
        case .awaitingFinalDeviceReady:
            frames = try codec.encodePhoneReady(withSessionID: sessionID)
        case .idle, .ready:
            return
        }

        // ConnectionStatus is a single short frame. Prefer an acknowledged
        // GATT write here: canSendWriteWithoutResponse can remain false during
        // CoreBluetooth restoration without issuing its readiness callback,
        // which previously left every handshake frame queued forever.
        if frames.count == 1,
           let peripheral,
           let characteristic = phoneToDeviceCharacteristic,
           characteristic.properties.contains(.write),
           !writeWithResponseInFlight
        {
            writeWithResponseInFlight = true
            peripheral.writeValue(frames[0], for: characteristic, type: .withResponse)
            trace("sent reliable handshake frame stage=\(stage) bytes=\(frames[0].count)")
            return
        }
        try send(frames)
    }

    private func clearProtocolState() {
        gattSetupTimeoutTask?.cancel()
        gattSetupTimeoutTask = nil
        handshakeTask?.cancel()
        handshakeTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        heartbeatClock.reset()
        navigationTransmitTask?.cancel()
        navigationTransmitTask = nil
        writePumpTask?.cancel()
        writePumpTask = nil
        lastNavigationTransmitAtMs = 0
        lastTransmittedHeadingDeg = nil
        lastWriteWithoutResponseAtMs = 0
        lastRouteGeometrySignature = nil
        artworkTask?.cancel()
        artworkTask = nil
        artworkRow = 0
        mapSceneDelivery = BLEMapSceneDelivery()
        mapSceneFinalFrame = nil
        pendingAheadGuidance = nil
        phoneToDeviceCharacteristic = nil
        deviceToPhoneCharacteristic = nil
        codec = nil
        handshake = nil
        protocolReady = false
        peerCapabilities = 0
        lastValidDeviceFrameAtMs = 0
        deviceHeartbeatTimeoutMs = 5_000
        outboundFrames.removeAll()
        writeWithResponseInFlight = false
        commandIDBySequence.removeAll()
        commandStatusByID.removeAll()
        receivedCommandOrder.removeAll()
        gattSetupInProgress = false
        snapshot.negotiatedProtocol = "--"
        snapshot.supportsDisplaySettings = false
        snapshot.supportsNoticeHold = false
        displaySettingsPending = true
        displayRebootPending = false
        snapshot.supportsDisplayPageOrder = false
        snapshot.supportsActionCamera = false
        snapshot.supportsNotificationPage = false
        snapshot.supportsGtaTheme = false
        snapshot.supportsCarousel = false
        snapshot.supportsThemeBackground = false
        snapshot.supportsNavFrameMirror = false
        snapshot.supportsDeviceSettings = false
        navFrameTask?.cancel()
        navFrameTask = nil
        pendingNavFrame = nil
        sentCameraState = nil
        snapshot.lastCommandID = nil
    }

    /// GATT discovery, subscription and write failures cannot recover while the
    /// peripheral remains connected. Keep the failed object until CoreBluetooth
    /// confirms teardown, then didDisconnect/didFail enters the backoff path.
    /// A bounded fallback replaces the manager if that callback never arrives.
    private func recoverFromTransportError(_ message: String) {
        guard !transportTeardownInProgress else { return }
        trace("transport recovery: \(message)")
        let failedPeripheral = peripheral
        central.stopScan()
        reconnectTask?.cancel()
        reconnectTask = nil
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        clearProtocolState()

        // A late delegate callback can arrive after a user-requested disconnect.
        // It must not replace Idle with Failed or restart the connection loop.
        guard shouldMaintainConnection else {
            cancelTransportTeardown()
            failedPeripheral?.delegate = nil
            peripheral = nil
            snapshot.connection = .idle
            return
        }
        snapshot.connection = .failed(message: message)

        if let failedPeripheral,
           failedPeripheral.state != .disconnected
        {
            startTransportTeardownTimeout()
            central.cancelPeripheralConnection(failedPeripheral)
            return
        }
        cancelTransportTeardown()
        failedPeripheral?.delegate = nil
        peripheral = nil
        scheduleReconnect()
    }

    private func cancelTransportTeardown() {
        transportTeardownTask?.cancel()
        transportTeardownTask = nil
        transportTeardown.cancel()
    }

    private func startTransportTeardownTimeout() {
        guard let generation = transportTeardown.begin() else { return }
        transportTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(BLETransportTeardown.timeoutMs))
            guard !Task.isCancelled, let self,
                  self.shouldMaintainConnection,
                  self.transportTeardown.consumeTimeout(generation: generation)
            else { return }
            self.transportTeardownTask = nil
            self.trace("transport teardown timed out; replacing central and scanning afresh")
            // Reattaching the same cached peripheral would let a delayed old
            // disconnect callback tear down its new link. A new manager and
            // identity checks on its delegates isolate those old callbacks.
            self.peripheral?.delegate = nil
            self.peripheral = nil
            self.central.delegate = nil
            self.requiresFreshDiscovery = true
            self.allowsStateRestoration = false
            self.central = CBCentralManager(
                delegate: self,
                queue: .main,
                options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restorationID]
            )
            self.scheduleReconnect()
        }
    }

    @discardableResult
    private func send(_ frames: [Data]) throws -> Bool {
        guard phoneToDeviceCharacteristic != nil else { return false }
        var resetQueuedFrames = false
        if outboundFrames.count + frames.count > 128 {
            // Preserve the newest complete snapshot rather than growing without
            // bound while iOS waits for CoreBluetooth backpressure to clear.
            outboundFrames.removeAll(keepingCapacity: true)
            // A queued geometry frame may have been discarded. Force the next
            // coalesced navigation send to restore a complete route before we
            // resume snapshot-only updates.
            lastRouteGeometrySignature = nil
            artworkRow = 0
            scheduleArtworkIfNeeded()
            mapSceneDelivery.queueWasDiscarded()
            mapSceneFinalFrame = nil
            sentCameraState = nil
            displaySettingsPending = true
            resetQueuedFrames = true
        }
        outboundFrames.append(contentsOf: frames)
        flushWrites()
        return resetQueuedFrames
    }

    private func scheduleNavigationTransmit() {
        guard protocolReady,
              codec != nil,
              pendingNavigationState != nil || pendingMirrorState != nil
        else { return }

        let now = Self.monotonicMs()
        // The terminal only rotates the map for a phone turn once this snapshot
        // lands, so a deliberate turn is worth skipping the merge window for.
        // The floor keeps a sustained spin on the handlebar from turning the
        // snapshot channel into a 30 Hz firehose and starving map transfers.
        if let state = pendingNavigationState, headingJumped(state),
           now >= lastNavigationTransmitAtMs &+ Self.headingBypassFloorMs {
            navigationTransmitTask?.cancel()
            navigationTransmitTask = nil
            flushPendingNavigationState()
            return
        }

        guard navigationTransmitTask == nil else { return }

        let nextAllowed = lastNavigationTransmitAtMs &+
            Self.navigationTransmitIntervalMs
        if lastNavigationTransmitAtMs == 0 || now >= nextAllowed {
            flushPendingNavigationState()
            return
        }

        let delayMs = nextAllowed - now
        navigationTransmitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.navigationTransmitTask = nil
            self.flushPendingNavigationState()
        }
    }

    private func headingJumped(_ state: MotoNavCoreSnapshot) -> Bool {
        guard let previous = lastTransmittedHeadingDeg,
              state.headingDeg.isFinite
        else { return false }
        let raw = (state.headingDeg - previous)
            .truncatingRemainder(dividingBy: 360)
        let delta = abs((raw + 540).truncatingRemainder(dividingBy: 360) - 180)
        return delta >= Self.headingBypassDeltaDeg
    }

    private func flushPendingNavigationState() {
        guard protocolReady,
              let codec
        else { return }

        // 投屏帧优先：插件数据比 App 内导航更新，先把它送出去。
        if let mirror = pendingMirrorState {
            pendingMirrorState = nil
            do {
                let input = mirror.active
                    ? makeMirrorSnapshotInput(mirror)
                    : Self.makeIdleMirrorSnapshotInput()
                let frames = try BLEOutboundBatch.encodeNavigation(
                    geometryRequired: false,
                    encodeGeometry: { [] },
                    encodeSnapshot: {
                        try codec.encodeNavigationSnapshot(input)
                    }
                )
                try send(frames)
                // 投屏没有路线轮廓，队列被重置后也没有几何要补。
                lastRouteGeometrySignature = nil
                lastNavigationTransmitAtMs = Self.monotonicMs()
            } catch {
                // 保留最新投屏帧，等下一次握手完成再发。
                if pendingMirrorState == nil {
                    pendingMirrorState = mirror
                }
                recoverFromTransportError(error.localizedDescription)
                return
            }
            if !mirror.active, pendingNavigationState != nil {
                // 投屏刚结束：把最新的 App 内快照补回去，圆屏才不会停在 idle。
                scheduleNavigationTransmit()
            }
            return
        }

        // 投屏进行中，核心快照一律只暂存。
        guard !mirrorGuidanceActive,
              let state = pendingNavigationState
        else { return }

        // Take the newest immutable NavCore snapshot. Any update published
        // while encoding runs will become the next coalesced transmission.
        pendingNavigationState = nil
        let geometrySignature = Self.routeGeometrySignature(for: state)
        do {
            // NavigationSnapshot is at most 211 bytes in v1, hence at most two
            // 182-byte GATT values. Use that conservative upper bound before
            // touching the stateful codec so queue-reset recovery does not
            // require encoding the snapshot first and consuming its sequence.
            let geometryRequired = BLEOutboundBatch.requiresGeometry(
                hasGeometry: geometrySignature != nil,
                geometryChanged: geometrySignature != lastRouteGeometrySignature,
                pendingFrameCount: outboundFrames.count,
                snapshotFrameCount: 2
            )
            let frames = try BLEOutboundBatch.encodeNavigation(
                geometryRequired: geometryRequired,
                encodeGeometry: { try codec.encodeRouteGeometry(from: state) },
                encodeSnapshot: {
                    try codec.encodeNavigationSnapshot(
                        makeSnapshotInput(state, codec: codec)
                    )
                }
            )
            let didResetQueue = try send(frames)
            if geometrySignature == nil || geometryRequired || !didResetQueue {
                lastRouteGeometrySignature = geometrySignature
            } else {
                // Defensive fallback if batching rules change: never claim a
                // geometry survived a queue reset unless it was in this batch.
                lastRouteGeometrySignature = nil
            }
            lastNavigationTransmitAtMs = Self.monotonicMs()
            lastTransmittedHeadingDeg = state.headingDeg
            flushPendingMapScene()
        } catch {
            // Preserve the newest state for the next protocol-ready session.
            if pendingNavigationState == nil {
                pendingNavigationState = state
            }
            recoverFromTransportError(error.localizedDescription)
            return
        }

        if pendingNavigationState != nil {
            scheduleNavigationTransmit()
        }
    }

    private func flushPendingMediaState() {
        guard protocolReady,
              let codec,
              let state = pendingMediaState
        else { return }

        do {
            try send(codec.encodeMediaState(makeMediaStateInput(state)))
            scheduleArtworkIfNeeded()
        } catch {
            // Keep the immutable latest state for the next healthy session.
            recoverFromTransportError(error.localizedDescription)
        }
    }

    private func scheduleArtworkIfNeeded() {
        guard protocolReady, peerCapabilities & MotoBLEProtocolCodec.mediaArtworkCapability != 0,
              let state = pendingMediaState, state.connected, state.trackToken != 0,
              artworkRow < RoundDisplayArtwork.side, artworkTask == nil else { return }
        artworkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            self.artworkTask = nil
            self.sendNextArtworkRows()
        }
    }

    private func sendNextArtworkRows() {
        guard protocolReady, let codec, let state = pendingMediaState, state.connected,
              state.trackToken != 0, artworkRow < RoundDisplayArtwork.side else { return }
        defer { scheduleArtworkIfNeeded() }
        guard outboundFrames.count < 5 else { return }
        let side = RoundDisplayArtwork.side
        let stride = side * 2
        let next = min(side, artworkRow + artworkRowsPerChunk)
        let pixels: Data
        if let cover = state.artworkRGB565, cover.count == side * stride {
            pixels = cover.subdata(in: artworkRow * stride ..< next * stride)
        } else {
            pixels = Data()
        }
        do {
            let frames = try codec.encodeArtwork(forTrack: state.trackToken,
                                                 firstRow: pixels.isEmpty ? 0 : UInt8(artworkRow),
                                                 pixels: pixels)
            try send(frames)
            artworkRow = pixels.isEmpty ? side : next
        } catch {
            // An optional picture must not interrupt the navigation session.
            artworkRow = side
            trace("Skipping media artwork: \(error.localizedDescription)")
        }
    }

    private func flushActionCameraState() {
        guard protocolReady, snapshot.supportsActionCamera, let codec,
              let state = latestCameraState, outboundFrames.count < 24 else { return }
        let now = Self.monotonicMs()
        // Camera adapters own telemetry freshness and invalidate stale sessions.
        // The display link periodically republishes their state even when it is unchanged.
        let needsRefresh = state.brand != nil && now - cameraStateSentAtMs >= 2_500
        guard state != sentCameraState || needsRefresh else { return }
        do {
            let input = state.makeWireInput(supportsPreRecording:
                peerCapabilities & MotoBLEProtocolCodec.cameraPreRecordingCapability != 0)
            try send(codec.encodeActionCameraState(input))
            sentCameraState = state
            cameraStateSentAtMs = now
        } catch {
            recoverFromTransportError(error.localizedDescription)
        }
    }

    private func flushPendingMapScene() {
        guard protocolReady,
              peerCapabilities & Self.mapSceneCapability != 0,
              let codec,
              let scene = pendingMapScene,
              mapSceneDelivery.shouldSend(revision: scene.revision,
                                          queuedFrames: outboundFrames.count)
        else { return }

        do {
            let frames = try codec.encodeMapScene(scene.makeBLEInput())
            let sequence = codec.lastEncodedSequence
            mapSceneDelivery.queued(revision: scene.revision, sequence: sequence)
            mapSceneFinalFrame = frames.last
            try send(frames)
            trace("map queued revision=\(scene.revision) roads=\(scene.roads.count) buildings=\(scene.buildings.count) frames=\(frames.count)")
            // Keep the latest complete scene so a later BLE reconnection can
            // restore the map even when the motorcycle has not moved 100 m.
        } catch {
            // Retain the newest window for a future protocol-ready session.
            recoverFromTransportError(error.localizedDescription)
        }
    }

    private func flushPendingAheadGuidance() {
        guard protocolReady,
              peerCapabilities & MotoBLEProtocolCodec.aheadGuidanceCapability != 0,
              let codec,
              let guidance = pendingAheadGuidance
        else { return }

        pendingAheadGuidance = nil
        do {
            try send(codec.encodeAheadGuidance(guidance.makeBLEInput()))
        } catch {
            // Keep the newest overlay for the next healthy session.
            pendingAheadGuidance = guidance
            recoverFromTransportError(error.localizedDescription)
        }
    }

    private static func routeGeometrySignature(
        for state: MotoNavCoreSnapshot
    ) -> RouteGeometrySignature? {
        guard state.hasRouteView,
              !state.routeID.isEmpty,
              !state.routeViewPoints.isEmpty
        else { return nil }

        var coordinates: [Int64] = []
        coordinates.reserveCapacity(state.routeViewPoints.count * 2)
        for point in state.routeViewPoints {
            coordinates.append(coordinateE6(point.longitudeDeg))
            coordinates.append(coordinateE6(point.latitudeDeg))
        }
        return RouteGeometrySignature(
            routeID: state.routeID,
            generation: state.routeGeneration,
            originLongitudeE6: coordinateE6(state.routeViewOriginLongitudeDeg),
            originLatitudeE6: coordinateE6(state.routeViewOriginLatitudeDeg),
            pointCoordinatesE6: coordinates
        )
    }

    private static func coordinateE6(_ value: Double) -> Int64 {
        guard value.isFinite else { return 0 }
        return Int64((value * 1_000_000).rounded())
    }

    private func flushWrites() {
        guard let peripheral,
              let characteristic = phoneToDeviceCharacteristic,
              !outboundFrames.isEmpty
        else { return }

        if characteristic.properties.contains(.writeWithoutResponse) {
            guard writePumpTask == nil else { return }
            let now = Self.monotonicMs()
            switch BLEWritePumpPolicy.action(
                pendingFrameCount: outboundFrames.count,
                canSend: peripheral.canSendWriteWithoutResponse,
                nowMs: now,
                lastSendMs: lastWriteWithoutResponseAtMs,
                pacingMs: Self.writeWithoutResponsePacingMs
            ) {
            case .idle:
                return
            case let .wait(milliseconds):
                scheduleWritePump(afterMs: milliseconds)
                return
            case .sendOne:
                // 见 writeWithoutResponseBurstLimit 注释：一次只写一帧会被
                // 连接事件节流到 ~17 KB/s，这里成批写出并每次重新判定空间。
                var sent = 0
                while sent < Self.writeWithoutResponseBurstLimit,
                      !outboundFrames.isEmpty,
                      peripheral.canSendWriteWithoutResponse {
                    let frame = outboundFrames.removeFirst()
                    peripheral.writeValue(
                        frame,
                        for: characteristic,
                        type: .withoutResponse
                    )
                    markMapFragmentWritten(frame)
                    sent += 1
                }
                lastWriteWithoutResponseAtMs = now
                if !outboundFrames.isEmpty {
                    scheduleWritePump(afterMs: Self.writeWithoutResponsePacingMs)
                }
            }
            return
        }

        guard characteristic.properties.contains(.write),
              !writeWithResponseInFlight
        else { return }
        writeWithResponseInFlight = true
        let frame = outboundFrames.removeFirst()
        peripheral.writeValue(
            frame,
            for: characteristic,
            type: .withResponse
        )
        markMapFragmentWritten(frame)
    }

    private func markMapFragmentWritten(_ frame: Data) {
        guard frame == mapSceneFinalFrame else { return }
        mapSceneFinalFrame = nil
        mapSceneDelivery.lastFragmentWritten(nowMs: Self.monotonicMs())
    }

    private func scheduleWritePump(afterMs delayMs: UInt64) {
        guard writePumpTask == nil else { return }
        writePumpTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.writePumpTask = nil
            self.flushWrites()
        }
    }

    private func scheduleReconnect() {
        guard shouldMaintainConnection else { return }
        reconnectTask?.cancel()
        let delays: [UInt64] = [1, 2, 4, 8, 15, 30]
        let delay = delays[min(reconnectAttempt, delays.count - 1)]
        reconnectAttempt = min(reconnectAttempt + 1, delays.count - 1)
        reconnectDueAtMs = Self.monotonicMs() + delay * 1_000
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.reconnectTask = nil
            self.reconnectDueAtMs = 0
            guard self.shouldMaintainConnection,
                  self.central.state == .poweredOn
            else { return }
            self.connectKnownPeripheralOrScan()
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled,
                      let self,
                      self.protocolReady,
                      let codec = self.codec,
                      self.peripheral != nil
                else { return }

                let now = Self.monotonicMs()
                guard let sessionElapsed = self.heartbeatClock.elapsedMs(sessionID: self.sessionID, nowMs: now)
                else { return }
                if self.lastValidDeviceFrameAtMs > 0,
                   now > self.lastValidDeviceFrameAtMs + self.deviceHeartbeatTimeoutMs
                {
                    self.recoverFromTransportError("设备心跳超时，正在重连")
                    return
                }

                do {
                    self.mapSceneDelivery.expire(nowMs: now)
                    if self.mapSceneDelivery.timeoutCount >= 3 {
                        self.recoverFromTransportError("周边地图传输未确认，正在重新连接")
                        return
                    }
                    try self.send(
                        codec.encodeHeartbeat(
                            withSessionID: self.sessionID,
                            monotonicMs: sessionElapsed,
                            displayPages: self.snapshot.supportsDisplayPageOrder && !self.snapshot.supportsDisplaySettings ? self.displayPageOrder : -1
                        )
                    )
                    self.flushDisplaySettings()
                    self.flushPendingMapScene()
                    self.flushActionCameraState()
                } catch {
                    self.recoverFromTransportError(error.localizedDescription)
                    return
                }
            }
        }
    }

    private func remember(
        commandID: UInt16,
        sequence: UInt16,
        status: BLECommandDisposition
    ) {
        commandIDBySequence[sequence] = commandID
        commandStatusByID[commandID] = status
        receivedCommandOrder.append(commandID)
        while receivedCommandOrder.count > 64 {
            let stale = receivedCommandOrder.removeFirst()
            commandStatusByID.removeValue(forKey: stale)
            commandIDBySequence = commandIDBySequence.filter { $0.value != stale }
        }
    }

    private func acknowledge(
        sequence: UInt16,
        commandID: UInt16,
        status: BLECommandDisposition
    ) {
        guard let codec else { return }
        do {
            try send(
                codec.encodeAck(
                    forSequence: sequence,
                    status: status.rawValue,
                    commandID: commandID
                )
            )
        } catch {
            recoverFromTransportError(error.localizedDescription)
        }
    }

    private static func monotonicMs() -> UInt64 {
        UInt64(ProcessInfo.processInfo.systemUptime * 1_000)
    }

    private static func makeSessionID() -> UInt32 {
        var value = UInt32.random(in: 1 ... .max)
        if value == 0 { value = 1 }
        return value
    }

    private func makeSnapshotInput(
        _ state: MotoNavCoreSnapshot,
        codec: MotoBLEProtocolCodec
    ) -> MotoBLENavigationSnapshotInput {
        let input = MotoBLENavigationSnapshotInput()
        input.stateName = state.stateName
        input.networkName = state.networkName
        input.displayPageName = state.displayPageName == "camera" && !snapshot.supportsDisplaySettings
            ? "navigation" : state.displayPageName
        input.hasDestination = state.hasDestination
        input.hasFix = state.hasUsableFix
        input.gnssStale = state.gnssStale
        input.offRoute = state.offRoute
        input.routeRequestInFlight = state.routeRequestInFlight
        input.trafficRequestInFlight = state.trafficRequestInFlight
        input.hasRouteView = state.hasRouteView
        input.routeToken = codec.routeToken(forRouteID: state.routeID)
        input.routeGeneration = state.routeGeneration
        input.maneuverID = state.maneuverID
        input.maneuverName = state.maneuverTypeName
        input.distanceToManeuverM = clampedUInt32(state.distanceToManeuverM)
        input.remainingDistanceM = clampedUInt32(state.remainingDistanceM)
        input.remainingDurationS = state.remainingDurationS
        input.routeProgressM = clampedUInt32(state.routeProgressM)
        input.totalDistanceM = clampedUInt32(state.totalDistanceM)
        input.speedDeciKPH = UInt16(clamping: Int((state.speedMPS * 36).rounded()))
        input.speedLimitKPH = state.speedLimitKPH
        if state.headingDeg.isFinite {
            let heading = state.headingDeg
            let normalized = heading.truncatingRemainder(dividingBy: 360) + (heading < 0 ? 360 : 0)
            input.headingCentiDegrees = UInt16(clamping: Int((normalized * 100).rounded()))
        }
        input.accuracyDecimeters = UInt16(clamping: Int((state.horizontalAccuracyM * 10).rounded()))
        input.crossTrackDecimeters = UInt16(clamping: Int((state.crossTrackDistanceM * 10).rounded()))
        input.roundaboutExit = state.roundaboutExit
        let roadName = state.roadName.trimmingCharacters(in: .whitespacesAndNewlines)
        input.roadName = roadName.isEmpty ? (navigationRoadNameFallback ?? "") : state.roadName
        input.instructionText = state.instructionText
        input.trafficName = state.trafficName
        return input
    }

    /// 高德投屏快照：字段几乎全部来自插件，App 只补协议要求的固定项。
    private func makeMirrorSnapshotInput(
        _ state: MirrorNavigationState
    ) -> MotoBLENavigationSnapshotInput {
        let input = MotoBLENavigationSnapshotInput()
        input.stateName = "navigating"
        input.networkName = "online"
        input.displayPageName = "navigation"
        input.maneuverName = state.maneuver
        input.hasDestination = true
        input.hasFix = true
        input.hasRouteView = false
        input.routeToken = Self.mirrorRouteToken
        input.routeGeneration = 1
        input.maneuverID = Self.mirrorManeuverID(
            instruction: state.instruction,
            maneuver: state.maneuver
        )
        input.distanceToManeuverM = state.distanceM
        input.remainingDistanceM = state.remainM
        input.remainingDurationS = state.remainS
        input.speedDeciKPH = UInt16(clamping: Int(state.speedKPH) * 10)
        input.speedLimitKPH = UInt16(clamping: state.limitKPH)
        let heading = state.headingDeg.isFinite
            ? state.headingDeg.truncatingRemainder(dividingBy: 360)
            : 0
        let normalized = heading < 0 ? heading + 360 : heading
        input.headingCentiDegrees = UInt16(clamping: Int((normalized * 100).rounded()))
        input.roundaboutExit = UInt8(clamping: state.exit)
        input.roadName = state.road
        input.instructionText = state.instruction
        return input
    }

    /// 投屏结束帧：显式 idle，圆屏才会收起导航卡片。
    private static func makeIdleMirrorSnapshotInput() -> MotoBLENavigationSnapshotInput {
        let input = MotoBLENavigationSnapshotInput()
        input.stateName = "idle"
        input.networkName = "online"
        input.displayPageName = "navigation"
        input.maneuverName = "unknown"
        input.hasDestination = false
        input.hasFix = false
        input.hasRouteView = false
        input.routeToken = mirrorRouteToken
        input.routeGeneration = 1
        input.maneuverID = 0
        input.roadName = ""
        input.instructionText = ""
        return input
    }

    /// 指令 + 转向做稳定 FNV-1a。固件只在 maneuverID 变化时刷新转向卡片，
    /// 用随机值会让每一帧都被当成新指令而反复重绘。
    private static func mirrorManeuverID(
        instruction: String,
        maneuver: String
    ) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in Array("\(maneuver)|\(instruction)".utf8) {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return hash == 0 ? 1 : hash
    }

    private func makeMediaStateInput(
        _ state: PhoneMediaState
    ) -> MotoBLEMediaStateInput {
        let input = MotoBLEMediaStateInput()
        input.connected = state.connected
        input.playing = state.playing
        input.likeAvailable = state.likeAvailable
        input.liked = state.liked
        input.trackToken = state.trackToken
        input.positionSeconds = state.positionSeconds
        input.durationSeconds = state.durationSeconds
        input.sourceName = state.sourceName
        input.trackTitle = state.trackTitle
        input.artistName = state.artistName
        return input
    }

    private func clampedUInt32(_ value: Double) -> UInt32 {
        UInt32(clamping: Int(max(0, min(value.rounded(), Double(UInt32.max)))))
    }
}

extension ESP32BLECentral: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        trace("central state changed to \(central.state.rawValue)")
        if central.state == .poweredOn, shouldMaintainConnection {
            if reconnectTask == nil { connectKnownPeripheralOrScan() }
        } else if central.state != .poweredOn {
            reconnectTask?.cancel()
            reconnectTask = nil
            connectionTimeoutTask?.cancel()
            connectionTimeoutTask = nil
            if let peripheral, peripheral.state != .disconnected {
                central.cancelPeripheralConnection(peripheral)
            }
            cancelTransportTeardown()
            peripheral?.delegate = nil
            peripheral = nil
            clearProtocolState()
            snapshot.connection = shouldMaintainConnection ? .bluetoothUnavailable : .idle
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        willRestoreState dict: [String: Any]
    ) {
        guard central === self.central, allowsStateRestoration,
              !transportTeardownInProgress
        else { return }
        shouldMaintainConnection = true
        UserDefaults.standard.set(true, forKey: Self.connectionDesiredKey)
        guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let peripheral = restored.first
        else {
            // Terminated while scanning leaves an empty peripheral list. Keep
            // the intent alive so didUpdateState resumes the scan instead of
            // leaving didDiscover blocked on shouldMaintainConnection.
            trace("restored without peripherals; resuming discovery")
            if central.state == .poweredOn { connectKnownPeripheralOrScan() }
            return
        }
        trace("restored peripheral \(peripheral.identifier); state=\(peripheral.state.rawValue) services=\(peripheral.services?.count ?? 0)")
        cancelTransportTeardown()
        self.peripheral = peripheral
        peripheral.delegate = self
        snapshot.connection = .connecting(name: peripheral.name ?? "roundDisplay")
        // Do not start GATT discovery while the restored central is still in
        // `.unknown`; centralManagerDidUpdateState will call
        // connectKnownPeripheralOrScan(), which resumes this peripheral.
        if peripheral.state == .connected, central.state == .poweredOn {
            beginGattSetup(for: peripheral)
        } else if central.state == .poweredOn {
            central.connect(peripheral)
            scheduleConnectionTimeout(for: peripheral)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData _: [String: Any],
        rssi _: NSNumber
    ) {
        // stopScan is asynchronous; accept only the first callback already
        // queued on the main actor.
        guard central === self.central, shouldMaintainConnection,
              !transportTeardownInProgress, self.peripheral == nil else { return }
        attachAndConnect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central else { return }
        guard shouldMaintainConnection, !transportTeardownInProgress,
              peripheral === self.peripheral else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        reconnectTask?.cancel()
        reconnectTask = nil
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        cancelTransportTeardown()
        trace("physical link connected; peripheral=\(peripheral.identifier)")
        clearProtocolState()
        UserDefaults.standard.set(
            peripheral.identifier.uuidString,
            forKey: Self.knownPeripheralKey
        )
        // Physical BLE connection is only the first stage. Keep the UI in
        // Connecting until GATT discovery, subscription and the v1 handshake
        // have all completed in acceptDeviceReady().
        snapshot.connection = .connecting(name: peripheral.name ?? "roundDisplay")
        beginGattSetup(for: peripheral)
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        guard central === self.central, peripheral === self.peripheral else { return }
        trace("physical link disconnected; error=\(error?.localizedDescription ?? "none")")
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        clearProtocolState()
        cancelTransportTeardown()
        peripheral.delegate = nil
        self.peripheral = nil
        snapshot.connection = shouldMaintainConnection
            ? .failed(message: error?.localizedDescription ?? "无法连接设备")
            : .idle
        scheduleReconnect()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard central === self.central, peripheral === self.peripheral else { return }
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        clearProtocolState()
        cancelTransportTeardown()
        peripheral.delegate = nil
        self.peripheral = nil
        trace("link disconnected; error=\(error?.localizedDescription ?? "none") background=\(UIApplication.shared.applicationState == .background) desired=\(shouldMaintainConnection)")
        snapshot.connection = shouldMaintainConnection
            ? .failed(message: error?.localizedDescription ?? "设备连接已断开，等待重连")
            : .idle
        // 统一交给后台重连任务，避免这里裸 connect 与定时器重复发起连接。
        scheduleReconnect()
    }
}

extension ESP32BLECentral: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard shouldMaintainConnection, !transportTeardownInProgress,
              peripheral === self.peripheral else { return }
        if let error {
            recoverFromTransportError(error.localizedDescription)
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            recoverFromTransportError("设备缺少 roundDisplay 导航服务")
            return
        }
        trace("navigation service discovered")
        peripheral.discoverCharacteristics(
            [Self.phoneToDeviceUUID, Self.deviceToPhoneUUID],
            for: service
        )
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard shouldMaintainConnection, !transportTeardownInProgress,
              peripheral === self.peripheral else { return }
        if let error {
            recoverFromTransportError(error.localizedDescription)
            return
        }
        configureCharacteristics(from: service, on: peripheral)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard shouldMaintainConnection, !transportTeardownInProgress,
              peripheral === self.peripheral else { return }
        // CoreBluetooth may recreate equivalent CBCharacteristic objects
        // across restoration/reconnection. Object identity is not stable; the
        // delegate's current peripheral plus canonical UUIDs are the safe
        // boundary. Session validation below rejects restored payloads.
        guard characteristic.uuid == Self.deviceToPhoneUUID,
              characteristic.service?.uuid == Self.serviceUUID
        else { return }
        trace("notification state updated; enabled=\(characteristic.isNotifying) error=\(error?.localizedDescription ?? "none")")
        if let error {
            recoverFromTransportError(error.localizedDescription)
            return
        }
        guard characteristic.isNotifying, phoneToDeviceCharacteristic != nil else {
            recoverFromTransportError("设备通知订阅没有生效")
            return
        }
        finishProtocolSetup(for: peripheral)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard shouldMaintainConnection, !transportTeardownInProgress,
              peripheral === self.peripheral else { return }
        guard characteristic.uuid == Self.deviceToPhoneUUID,
              characteristic.service?.uuid == Self.serviceUUID
        else { return }
        if let error {
            recoverFromTransportError(error.localizedDescription)
            return
        }
        // CoreBluetooth restoration can deliver a stale/empty notification
        // from the previous process before this connection has recreated its
        // codec. It is not a transport failure; the new handshake will start
        // as soon as notification subscription setup finishes.
        guard let codec else { return }
        guard let frame = characteristic.value, !frame.isEmpty else { return }

        do {
            let inbound = try codec.pushDeviceFrame(
                frame,
                receivedAtMs: Self.monotonicMs()
            )
            lastValidDeviceFrameAtMs = Self.monotonicMs()

            if inbound.duplicate {
                if inbound.ackRequested,
                   let commandID = commandIDBySequence[inbound.sequence],
                   let originalStatus = commandStatusByID[commandID]
                {
                    acknowledge(
                        sequence: inbound.sequence,
                        commandID: commandID,
                        status: originalStatus
                    )
                }
                return
            }

            guard inbound.complete else { return }
            if let status = inbound.connectionStatus {
                trace("Device status received; state=\(status.state) session=\(status.sessionID) frame=\(status.maximumFrameSize)")
                // A restored link can deliver the previous process's final
                // Ready before the ESP32 consumes our new Starting frame.
                // It belongs to a dead session and must not poison the new
                // reassembler's sequence baseline or tear down the radio.
                guard status.sessionID == sessionID else {
                    trace("ignored stale Device status for session=\(status.sessionID)")
                    codec.resetInboundState()
                    return
                }
                guard !protocolReady else { return }
                acceptDeviceReady(status)
                return
            }
            if let heartbeat = inbound.heartbeat {
                guard protocolReady, let handshake else {
                    trace("ignored heartbeat while establishing new session")
                    codec.resetInboundState()
                    return
                }
                try handshake.validateProtocolSession(heartbeat.sessionID)
                return
            }
            guard protocolReady else {
                trace("ignored restored business message before handshake")
                codec.resetInboundState()
                return
            }
            if let ack = inbound.acknowledgement {
                if mapSceneDelivery.acknowledge(sequence: ack.acknowledgedSequence,
                                                status: ack.status) {
                    trace("map acknowledged sequence=\(ack.acknowledgedSequence) status=\(ack.status)")
                    if mapSceneDelivery.timeoutCount >= 3 {
                        recoverFromTransportError("周边地图连续接收失败，正在重新连接")
                        return
                    }
                    flushPendingMapScene()
                }
                return
            }
            if let gesture = inbound.touchGesture {
                onTouchGesture?(gesture)
                return
            }
            guard let command = inbound.deviceCommand else { return }
            guard protocolReady else { return }
            snapshot.lastCommandID = command.commandID

            let status: BLECommandDisposition
            if commandStatusByID[command.commandID] != nil {
                status = .duplicate
                commandIDBySequence[command.sequence] = command.commandID
            } else {
                status = onDeviceCommand?(command) ?? .unsupported
                remember(
                    commandID: command.commandID,
                    sequence: command.sequence,
                    status: status
                )
            }
            if command.ackRequested {
                acknowledge(
                    sequence: command.sequence,
                    commandID: command.commandID,
                    status: status
                )
            }
        } catch {
            recoverFromTransportError(error.localizedDescription)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard shouldMaintainConnection, !transportTeardownInProgress,
              peripheral === self.peripheral else { return }
        flushWrites()
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard shouldMaintainConnection, !transportTeardownInProgress,
              peripheral === self.peripheral else { return }
        guard characteristic.uuid == Self.phoneToDeviceUUID,
              characteristic.service?.uuid == Self.serviceUUID
        else { return }
        writeWithResponseInFlight = false
        trace("reliable write completed; error=\(error?.localizedDescription ?? "none")")
        if let error {
            recoverFromTransportError(error.localizedDescription)
            return
        }
        flushWrites()
    }
}
