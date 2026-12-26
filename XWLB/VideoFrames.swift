// Adapted from Video on CarPlay (MIT) — see THIRD_PARTY_LICENSE
import AVFoundation
import CoreImage
import UIKit

/// 从 AVPlayer 取当前帧，并在后台画成 600×600 的封面
final class VideoFrames {
    static let side: CGFloat = 600

    private var output: AVPlayerItemVideoOutput?
    private weak var item: AVPlayerItem?
    private let gpuContext = CIContext()
    // 后台（锁屏）时 iOS 可能不允许用 GPU
    private let softwareContext = CIContext(options: [.useSoftwareRenderer: true])

    func attach(to item: AVPlayerItem) {
        detach()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        self.output = output
        self.item = item
    }

    func detach() {
        if let output { item?.remove(output) }
        output = nil
        item = nil
    }

    /// 有新帧才返回，连同它在片源里的时间（主线程调用，很快）
    func nextFrame() -> (buffer: CVPixelBuffer, time: Double)? {
        guard let output else { return nil }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time) else { return nil }
        var shown = CMTime.invalid
        guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) else { return nil }
        return (buffer, shown.isValid ? shown.seconds : time.seconds)
    }

    func context(inBackground: Bool) -> CIContext { inBackground ? softwareContext : gpuContext }

    /// zoom 0：完整画面放进方块；1：铺满方块（裁掉两侧）；中间线性过渡
    nonisolated static func scale(width: CGFloat, height: CGFloat, zoom: Double) -> CGFloat {
        let fit = side / max(width, height)
        let fill = side / min(width, height)
        return fit + (fill - fit) * CGFloat(min(1, max(0, zoom)))
    }

    nonisolated static func render(_ buffer: CVPixelBuffer, zoom: Double, context: CIContext) -> UIImage? {
        var image = CIImage(cvPixelBuffer: buffer)
        let scale = scale(width: image.extent.width, height: image.extent.height, zoom: zoom)
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        image = image.transformed(by: CGAffineTransform(translationX: side / 2 - image.extent.midX,
                                                        y: side / 2 - image.extent.midY))
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        let composed = image.composited(over: CIImage(color: .black).cropped(to: square))
        guard let cg = context.createCGImage(composed, from: square) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// 静态封面：节目缩略图（完整放入黑色方块），没有缩略图时只写节目名
    static func still(thumbnail: UIImage?, title: String = "新闻联播", caption: String) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            func text(_ string: String, _ y: CGFloat, _ points: CGFloat) {
                (string as NSString).draw(in: CGRect(x: 0, y: y, width: side, height: points * 1.5), withAttributes: [
                    .font: UIFont.boldSystemFont(ofSize: points),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: style,
                ])
            }
            if let thumbnail, thumbnail.size.width > 0, thumbnail.size.height > 0 {
                let scale = min(side / thumbnail.size.width, side / thumbnail.size.height)
                let fitted = CGSize(width: thumbnail.size.width * scale, height: thumbnail.size.height * scale)
                thumbnail.draw(in: CGRect(x: (side - fitted.width) / 2, y: (side - fitted.height) / 2,
                                          width: fitted.width, height: fitted.height))
            } else {
                text(title, 250, 72)
            }
            text(caption, 520, 36)
            text("仅声音", 40, 36)
        }
    }
}
