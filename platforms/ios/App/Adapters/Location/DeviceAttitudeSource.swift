import CoreMotion

/// 车辆姿态页（0x30）的手机侧滚转/俯仰来源。
///
/// 不直接用 `CMAttitude.roll/pitch`：那两个值是欧拉角，符号取决于参考系枚举，
/// 换一次 `.xArbitraryZVertical` / `.xAbsoluteZVertical` 就可能翻号。这里直接从
/// 重力向量算，定义写死成「以竖屏正面看」：
/// - roll（滚转）：屏幕纵轴偏离重力在屏幕平面内的投影。右倾为正。
/// - pitch（俯仰）：屏幕上沿绕自身横轴的后仰角。后仰（抬头）为正。
/// 手机在车把上是竖屏对骑手安装的，这两个轴正好对应压弯和加减速抬头。
@MainActor
final class DeviceAttitudeSource {
    struct Reading: Equatable {
        let rollDeg: Double
        let pitchDeg: Double
    }

    var onReading: ((Reading) -> Void)?

    /// 采样与推送都用 5 Hz：再快蓝牙也跟不上，再慢压弯时地平仪会明显滞后。
    private static let interval: TimeInterval = 0.2
    /// 低通时间常数。太短停车时地平线会随手抖抖，太长压弯建立不起倾角。
    private static let timeConstant: Double = 0.30

    private let manager = CMMotionManager()
    private var timer: Timer?
    private var smoothed: Reading?
    private var lastSampleAt: TimeInterval?

    func start() {
        guard timer == nil else { return }
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = Self.interval
        // 偏航用任意参考系：姿态页不显示航向，绝对参考系会让陀螺长期漂移
        // 顺带污染滚转。
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        manager.stopDeviceMotionUpdates()
        smoothed = nil
        lastSampleAt = nil
    }

    private func tick() {
        guard let motion = manager.deviceMotion else { return }
        let gravity = motion.gravity
        let gx = Double(gravity.x)
        let gy = Double(gravity.y)
        let gz = Double(gravity.z)
        // 模长明显不等于 1 说明还在积分收敛期（刚启动、或刚经历剧烈加速度），
        // 这时角度不可信，直接跳过这一帧。
        guard gx.isFinite, gy.isFinite, gz.isFinite else { return }
        let planar = (gx * gx + gy * gy).squareRoot()
        guard planar > 0.05 else { return }   // 几乎正好指向天空/地面，滚转未定义
        let roll = atan2(-gx, -gy) * 180 / .pi
        let pitch = atan2(-gz, planar) * 180 / .pi
        // systemUptime 和 CACurrentMediaTime 同一时基，不受改系统时间影响。
        let now = ProcessInfo.processInfo.systemUptime
        let raw = Reading(rollDeg: roll, pitchDeg: pitch)
        guard let previous = smoothed else {
            smoothed = raw
            lastSampleAt = now
            onReading?(raw)
            return
        }
        let dt = lastSampleAt.map { max(0.001, min(1.0, now - $0)) } ?? Self.interval
        lastSampleAt = now
        let alpha = dt / (Self.timeConstant + dt)
        let next = Reading(
            rollDeg: previous.rollDeg + (raw.rollDeg - previous.rollDeg) * alpha,
            pitchDeg: previous.pitchDeg + (raw.pitchDeg - previous.pitchDeg) * alpha
        )
        smoothed = next
        onReading?(next)
    }
}
