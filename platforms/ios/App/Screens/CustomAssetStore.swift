import AVFoundation
import Foundation
import UIKit

/// 手机端保存的自定义资产：图标组（最多 3 组 × 5 个入口图标）与表情视频（3 槽）。
///
/// 图标组：每组含 5 张 200×200 静态 RGB565 图，对应 设置/音乐/导航/等待链接/天气。
/// 组内每个槽可单独上传；一组准备好后整体推送到圆屏（selected=1 表示当前应用组）。
/// 表情视频：3 个槽，每个是一段不超过 5 秒视频抽出的 160×160 RGB565 帧序列，
/// 圆屏播放时整层放大铺满 466 的圆（协议 kCustomAssetFaceSide / kCustomAssetMaxFrames）。
///
/// 帧数据、预览图与视频原件落在 Application Support，元信息存 UserDefaults，
/// 结构与 CarouselStore 一致，抽帧直接复用 CarouselStore.rgb565/renderVideoFrames。
enum CustomAssetStore {
    static let iconSlotNames = ["设置", "音乐", "导航", "等待链接", "天气"]
    static let iconSlotCount = 5       // 设置/音乐/导航/等待/天气
    static let groupCount = 3          // 最多预上传 3 组图标
    static let faceCount = 3           // 表情页 3 段视频

    private static var root: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first else {
            return nil
        }
        let url = base.appendingPathComponent("CustomAssets", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func iconDirectory(group: Int, slot: Int) -> URL? {
        guard let root, group >= 0, group < groupCount,
              slot >= 0, slot < iconSlotCount else { return nil }
        let url = root.appendingPathComponent("icon_g\(group)_s\(slot)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func faceDirectory(_ slot: Int) -> URL? {
        guard let root, slot >= 0, slot < faceCount else { return nil }
        let url = root.appendingPathComponent("face\(slot)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - 图标组

    /// 某组某槽是否已有自定义图标。
    static func hasIcon(group: Int, slot: Int) -> Bool {
        guard let dir = iconDirectory(group: group, slot: slot) else { return false }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("frame.rgb565").path)
    }

    static func iconFrames(group: Int, slot: Int) -> Data? {
        guard let dir = iconDirectory(group: group, slot: slot) else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent("frame.rgb565"))
    }

    static func iconPreview(group: Int, slot: Int) -> UIImage? {
        guard let dir = iconDirectory(group: group, slot: slot) else { return nil }
        return UIImage(contentsOfFile: dir.appendingPathComponent("preview.jpg").path)
    }

    /// 保存一组里某个槽的静态图标（单帧 200×200 RGB565）。
    static func saveIcon(group: Int, slot: Int, frames: Data, preview: UIImage) {
        guard let dir = iconDirectory(group: group, slot: slot) else { return }
        try? frames.write(to: dir.appendingPathComponent("frame.rgb565"), options: .atomic)
        if let jpeg = preview.jpegData(compressionQuality: 0.9) {
            try? jpeg.write(to: dir.appendingPathComponent("preview.jpg"), options: .atomic)
        }
    }

    static func clearIcon(group: Int, slot: Int) {
        guard let dir = iconDirectory(group: group, slot: slot) else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    /// 一组是否至少上传了一个图标。
    static func groupHasAny(_ group: Int) -> Bool {
        (0 ..< iconSlotCount).contains { hasIcon(group: group, slot: $0) }
    }

    static func clearGroup(_ group: Int) {
        for slot in 0 ..< iconSlotCount { clearIcon(group: group, slot: slot) }
    }

    /// 当前选中的图标组编号（推送到圆屏的组）。
    static var selectedGroup: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: "rounddisplay.CustomAssetSelectedGroup")
            return min(max(value, 0), groupCount - 1)
        }
        set {
            UserDefaults.standard.set(min(max(newValue, 0), groupCount - 1),
                                      forKey: "rounddisplay.CustomAssetSelectedGroup")
        }
    }

    // MARK: - 表情视频

    struct FaceInfo: Equatable {
        var frameCount: Int
        var frameMs: UInt16
    }

    static func faceInfo(_ slot: Int) -> FaceInfo? {
        guard let dir = faceDirectory(slot),
              let frames = try? Data(contentsOf: dir.appendingPathComponent("frames.rgb565")),
              frames.count >= faceFrameBytes,
              let saved = UserDefaults.standard.dictionaryRepresentation()[
                  faceKey(slot)] as? [String: Any],
              let count = saved["frames"] as? Int,
              // 上一代表情是 200×200 帧，元信息里没有 side。几何变了就必须让旧槽
              // 作废：按新帧长解旧数据会把一帧拆成 1.56 帧，圆屏直接花屏。
              (saved["side"] as? Int ?? 0) == faceSide else { return nil }
        return FaceInfo(frameCount: min(count, frames.count / faceFrameBytes),
                        frameMs: UInt16(saved["ms"] as? Int ?? 0))
    }

    static func faceFrames(_ slot: Int) -> Data? {
        guard let dir = faceDirectory(slot) else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent("frames.rgb565"))
    }

    static func facePreview(_ slot: Int) -> UIImage? {
        guard let dir = faceDirectory(slot) else { return nil }
        return UIImage(contentsOfFile: dir.appendingPathComponent("preview.jpg").path)
    }

    static func faceVideoURL(_ slot: Int) -> URL? {
        guard let dir = faceDirectory(slot) else { return nil }
        let url = dir.appendingPathComponent("clip.mov")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func saveFace(slot: Int, frames: Data, preview: UIImage,
                         video: Data?, frameCount: Int, frameMs: UInt16) {
        guard let dir = faceDirectory(slot) else { return }
        try? frames.write(to: dir.appendingPathComponent("frames.rgb565"), options: .atomic)
        if let jpeg = preview.jpegData(compressionQuality: 0.9) {
            try? jpeg.write(to: dir.appendingPathComponent("preview.jpg"), options: .atomic)
        }
        let movie = dir.appendingPathComponent("clip.mov")
        if let video {
            try? video.write(to: movie, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: movie)
        }
        UserDefaults.standard.set([
            "frames": frameCount,
            "ms": Int(frameMs),
            "side": faceSide,
        ], forKey: faceKey(slot))
    }

    static func clearFace(_ slot: Int) {
        guard let dir = faceDirectory(slot) else { return }
        try? FileManager.default.removeItem(at: dir)
        UserDefaults.standard.removeObject(forKey: faceKey(slot))
    }

    private static func faceKey(_ slot: Int) -> String { "rounddisplay.CustomFaceSlot\(slot)" }

    /// 表情帧是 160×160（协议 kCustomAssetFaceSide），比图标的 200×200 小 36%，
    /// 同样的 PSRAM / storage 预算装得下 32 帧，5 秒视频能跑到 6.4fps。
    static let faceSide = 160
    static let faceFrameBytes = faceSide * faceSide * 2   // 51200 B/帧
    static let faceFPS = 6.4
    static let maxFaceFrames = 32

    static func renderFaceFrames(url: URL, start: Double, window: Double) async throws
        -> (frames: Data, preview: UIImage, frameCount: Int, frameMs: UInt16) {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        let step = 1.0 / faceFPS
        let count = max(1, min(maxFaceFrames, Int((window * faceFPS).rounded())))
        let intervalMs = UInt16((1000.0 / faceFPS).rounded())
        var data = Data(capacity: count * faceFrameBytes)
        var preview: UIImage?
        for index in 0 ..< count {
            let time = CMTime(seconds: start + Double(index) * step,
                              preferredTimescale: 600)
            let cgImage = try generator.copyCGImage(at: time, actualTime: nil)
            if preview == nil { preview = UIImage(cgImage: cgImage) }
            guard let frame = CarouselStore.rgb565(from: cgImage,
                                                   dimension: faceSide) else {
                throw BLECustomAssetError.failed("视频帧转换失败，请换一段视频。")
            }
            data.append(frame)
        }
        guard let preview else {
            throw BLECustomAssetError.failed("无法读取这段视频，请换一段。")
        }
        return (data, preview, count, intervalMs)
    }
}
