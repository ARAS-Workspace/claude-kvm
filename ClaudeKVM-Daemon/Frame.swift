import ClaudeKVMCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// A copy of the framebuffer at one moment, and what can be made of it.
/// Everything here is in the target's own pixels.
struct Frame {
    let pixels: Data
    let width: Int
    let height: Int

    struct Encoded {
        let png: Data
        let width: Int
        let height: Int
    }

    private static let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue

    /// The whole frame as an image, or nil when the bytes do not fit the size.
    func image() -> CGImage? {
        guard width > 0, height > 0, pixels.count >= width * height * 4,
              let provider = CGDataProvider(data: pixels as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo), provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// `image` as PNG, scaled down so its longest side is `maxDimension` at
    /// most. It is never scaled up; nil keeps the size.
    static func encode(_ image: CGImage, maxDimension: Int?) -> Encoded? {
        let longest = max(image.width, image.height)
        var output = image
        if let maxDimension, longest > maxDimension {
            let factor = Double(maxDimension) / Double(longest)
            let size = (
                width: max(1, Int((Double(image.width) * factor).rounded())),
                height: max(1, Int((Double(image.height) * factor).rounded()))
            )
            guard let context = context(width: size.width, height: size.height) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
            guard let scaled = context.makeImage() else { return nil }
            output = scaled
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, output, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Encoded(png: data as Data, width: output.width, height: output.height)
    }

    /// The square of `radius` around a point, clipped to the frame, with a
    /// red crosshair on the point. Returns the image and where it was cut.
    func crop(aroundX centerX: Int, y centerY: Int, radius: Int) -> (image: CGImage, box: CGRect)? {
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        let wanted = CGRect(x: centerX - radius, y: centerY - radius, width: radius * 2, height: radius * 2)
        let box = wanted.intersection(frame).integral
        guard !box.isEmpty, let cut = image()?.cropping(to: box),
              let context = Self.context(width: cut.width, height: cut.height) else { return nil }
        context.draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
        // Core Graphics counts rows from the bottom.
        let point = CGPoint(x: CGFloat(centerX) - box.minX + 0.5, y: box.maxY - CGFloat(centerY) - 0.5)
        context.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.setLineWidth(1)
        context.strokeLineSegments(between: [
            CGPoint(x: point.x - 12, y: point.y), CGPoint(x: point.x + 12, y: point.y),
            CGPoint(x: point.x, y: point.y - 12), CGPoint(x: point.x, y: point.y + 12)
        ])
        return context.makeImage().map { ($0, box) }
    }

    /// The text Vision reads in the frame, each with its box in pixels.
    func textElements() -> [JSONValue] {
        guard let image = image() else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            // Vision's boxes are normalised, with the origin at the bottom left.
            let box = observation.boundingBox
            return .object([
                "text": .string(candidate.string),
                "x": .int(Int((box.minX * CGFloat(width)).rounded())),
                "y": .int(Int(((1 - box.maxY) * CGFloat(height)).rounded())),
                "w": .int(Int((box.width * CGFloat(width)).rounded())),
                "h": .int(Int((box.height * CGFloat(height)).rounded())),
                "confidence": .double(Double(candidate.confidence))
            ])
        }
    }

    private static func context(width: Int, height: Int) -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: bitmapInfo
        )
    }
}
