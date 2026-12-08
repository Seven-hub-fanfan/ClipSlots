import Foundation
import AVFoundation
import CoreVideo

/// A bounded, store-free worker used by the local CineMap host. Each input
/// packet is one straight-alpha RGBA frame. The movie carries RGB above alpha,
/// matching the original Horizon shader, and never stores the source frames.
public enum CinemapPreviewEncoder {
    public static func run(arguments: [String]) throws {
        guard arguments.count == 5, let width = Int(arguments[1]), let height = Int(arguments[2]),
              let fps = Int32(arguments[3]), let count = Int(arguments[4]),
              (64...960).contains(width), (64...640).contains(height),
              width % 2 == 0, height % 2 == 0, (1...60).contains(fps), (2...3600).contains(count) else {
            throw failure("Invalid preview encoding parameters")
        }
        let destination = URL(fileURLWithPath: arguments[0])
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw failure("Preview output already exists")
        }
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height * 2,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: width * height * 8,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: 15,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height * 2,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ])
        guard writer.canAdd(input) else { throw failure("Preview encoder is unavailable") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? failure("Cannot start preview encoding") }
        writer.startSession(atSourceTime: .zero)
        var finished = false
        defer { if !finished { writer.cancelWriting(); try? FileManager.default.removeItem(at: destination) } }
        let bytes = width * height * 4
        for index in 0..<count {
            let header = try readExact(4)
            let length = header.reduce(0) { $0 << 8 | Int($1) }
            guard length == bytes else { throw failure("Invalid preview frame size") }
            let rgba = try readExact(bytes)
            let deadline = Date().addingTimeInterval(15)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < deadline else {
                    throw writer.error ?? failure("Preview encoding timed out")
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
            try autoreleasepool {
                guard let pool = adaptor.pixelBufferPool else { throw failure("Missing preview buffer pool") }
                var pixel: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess,
                      let pixel else { throw failure("Cannot allocate preview frame") }
                CVPixelBufferLockBaseAddress(pixel, [])
                defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
                guard let address = CVPixelBufferGetBaseAddress(pixel) else { throw failure("Missing preview pixels") }
                let out = address.assumingMemoryBound(to: UInt8.self)
                let stride = CVPixelBufferGetBytesPerRow(pixel)
                rgba.withUnsafeBytes { storage in
                    let src = storage.bindMemory(to: UInt8.self)
                    for y in 0..<height {
                        for x in 0..<width {
                            let source = (y * width + x) * 4
                            let target = y * stride + x * 4
                            let mask = (y + height) * stride + x * 4
                            let alpha = Int(src[source + 3])
                            out[target] = UInt8((Int(src[source + 2]) * alpha + 127) / 255)
                            out[target + 1] = UInt8((Int(src[source + 1]) * alpha + 127) / 255)
                            out[target + 2] = UInt8((Int(src[source]) * alpha + 127) / 255)
                            out[target + 3] = 255
                            out[mask] = UInt8(alpha); out[mask + 1] = UInt8(alpha)
                            out[mask + 2] = UInt8(alpha); out[mask + 3] = 255
                        }
                    }
                }
                guard adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(index), timescale: fps)) else {
                    throw writer.error ?? failure("Cannot append preview frame")
                }
            }
            FileHandle.standardOutput.write(Data("{\"frame\":\(index)}\n".utf8))
        }
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        guard semaphore.wait(timeout: .now() + 30) == .success, writer.status == .completed else {
            throw writer.error ?? failure("Cannot finish preview movie")
        }
        finished = true
        FileHandle.standardOutput.write(Data("{\"complete\":true,\"frames\":\(count)}\n".utf8))
    }

    private static func readExact(_ length: Int) throws -> Data {
        var data = Data()
        data.reserveCapacity(length)
        while data.count < length {
            guard let next = try FileHandle.standardInput.read(upToCount: length - data.count), !next.isEmpty else {
                throw failure("Incomplete preview stream")
            }
            data.append(next)
        }
        return data
    }
    private static func failure(_ message: String) -> Error {
        NSError(domain: "ClipFlow.CinemapPreviewEncoder", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}
