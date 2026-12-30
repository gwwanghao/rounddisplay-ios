import AVFoundation
import AVKit
import PhotosUI
import SwiftUI
import UIKit

/// 轮播的界面（选图、剪裁、过渡动画、上传）已在 12-30 的死代码清理里整块删掉，
/// 这里只剩两样还在被别处用的东西：200×200 的边长常量，和 CGImage 转小端 RGB565 的抽帧函数。
/// 自定义图标组与表情视频（CustomAssetStore / CustomAssetSettingsView）复用这个抽帧函数。

enum CarouselStore {
    static let side = 200
    static let frameBytes = side * side * 2

    /// 把一张 CGImage 居中裁成 dimension×dimension 并转成小端 RGB565（左上原点）。
    /// 默认按轮播的 200 边长；表情视频走 160（协议 kCustomAssetFaceSide）。
    static func rgb565(from cgImage: CGImage,
                       dimension: Int = CarouselStore.side) -> Data? {
        var rgba = [UInt8](repeating: 0, count: dimension * dimension * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              rgba.withUnsafeMutableBytes({
                  guard let base = $0.baseAddress else { return false }
                  let context = CGContext(data: base,
                                          width: dimension,
                                          height: dimension,
                                          bitsPerComponent: 8,
                                          bytesPerRow: dimension * 4,
                                          space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                  guard let context else { return false }
                  context.interpolationQuality = .medium
                  // aspect-fill 居中
                  let scale = max(CGFloat(dimension) / CGFloat(cgImage.width),
                                  CGFloat(dimension) / CGFloat(cgImage.height))
                  let width = CGFloat(cgImage.width) * scale
                  let height = CGFloat(cgImage.height) * scale
                  context.draw(cgImage, in: CGRect(x: (CGFloat(dimension) - width) / 2,
                                                   y: (CGFloat(dimension) - height) / 2,
                                                   width: width, height: height))
                  return true
              }) else { return nil }
        var data = Data(count: dimension * dimension * 2)
        data.withUnsafeMutableBytes { output in
            guard let destination = output.bindMemory(to: UInt16.self).baseAddress else { return }
            for index in 0 ..< (dimension * dimension) {
                let r = UInt16(rgba[index * 4]) >> 3
                let g = UInt16(rgba[index * 4 + 1]) >> 2
                let b = UInt16(rgba[index * 4 + 2]) >> 3
                destination[index] = (r << 11) | (g << 5) | b
            }
        }
        return data
    }

}
