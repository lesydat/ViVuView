import CoreGraphics
import Foundation
import ImageIO

/// Animated GIF / APNG / WebP / AVIF / HEICS (docs/TECH_SPEC.md §10): frame timing from the file's
/// properties, frames decoded one at a time on demand (never the whole animation in RAM).
public enum AnimatedDecoder {
    /// Browsers treat delays of 10 ms or less as 100 ms; so do we.
    public static let minimumDelay = 0.011
    public static let fallbackDelay = 0.1

    /// Delay of every frame, seconds.
    public static func durations(_ url: URL) throws -> [Double] {
        let source = try ImageIODecoder.source(url)
        let count = CGImageSourceGetCount(source)
        return (0..<count).map { i in
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any] ?? [:]
            return delay(in: props) ?? fallbackDelay
        }
    }

    /// Finds "UnclampedDelayTime" or "DelayTime" in whichever format dictionary the file has
    /// ({GIF}, {PNG}, {WebP}, {HEICS}, {AVIS} …).
    static func delay(in props: [CFString: Any]) -> Double? {
        for value in props.values {
            guard let dict = value as? [String: Any] else { continue }
            let raw = (dict["UnclampedDelayTime"] as? NSNumber)?.doubleValue ?? (dict["DelayTime"] as? NSNumber)?.doubleValue
            if let raw { return raw < minimumDelay ? fallbackDelay : raw }
        }
        return nil
    }

    /// Frames of one file decoded through one ImageIO source kept open for the whole playback. ImageIO builds
    /// frame N of a GIF or APNG from the frames before it and remembers where it is: a fresh source per frame
    /// starts over each time (measured on a 300-frame GIF: 1.3 ms per frame with one source, 22 ms on average and
    /// growing with the frame number with a new one each time).
    public final class FrameReader: @unchecked Sendable {
        // Sendable: wraps a CGImageSource handle; `lock` lets one thread decode at a time.
        private let source: CGImageSource
        private let lock = NSLock()
        public let frameCount: Int

        public init(_ url: URL) throws {
            source = try ImageIODecoder.source(url)
            frameCount = CGImageSourceGetCount(source)
        }

        /// Frame `index` fitted to `maxPixel` (oriented, Display P3).
        public func frame(_ index: Int, maxPixel: Int) throws -> PixelBuffer {
            guard (0..<frameCount).contains(index) else { throw DecodeError.corrupt(String(localized: "error.frameMissing", defaultValue: "the frame does not exist")) }
            return try lock.withLock {
                try ImageIODecoder.viaThumbnailAPI(source: source, index: index, maxPixel: maxPixel, fromImage: true)
            }
        }
    }

    /// Frame `index` fitted to `maxPixel` (oriented, Display P3). One-off reads; playback uses `FrameReader`.
    public static func frame(_ url: URL, index: Int, maxPixel: Int) throws -> PixelBuffer {
        let source = try ImageIODecoder.source(url)
        guard index < CGImageSourceGetCount(source) else { throw DecodeError.corrupt(String(localized: "error.frameMissing", defaultValue: "the frame does not exist")) }
        return try ImageIODecoder.viaThumbnailAPI(source: source, index: index, maxPixel: maxPixel, fromImage: true)
    }
}
