import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Decodes the phone's H.264 stream (Annex-B access units, SPS/PPS before each keyframe,
/// PROTOCOL.md §6.9) with VideoToolbox. Call `decode` from one thread.
public final class H264Decoder {
    /// Decoded frame (called on a VideoToolbox thread).
    public var onFrame: ((CVPixelBuffer) -> Void)?
    /// A frame couldn't be decoded: the caller should ask the phone for a keyframe.
    public var onError: (() -> Void)?

    private var sps: Data?
    private var pps: Data?
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private let countLock = NSLock()
    private var _decoded = 0
    public var decodedFrames: Int { countLock.withLock { _decoded } }
    public private(set) var dimensions: CMVideoDimensions?

    public init() {}
    deinit { invalidate() }

    /// Drop the session and parameter sets; the next keyframe rebuilds everything.
    public func invalidate() {
        if let s = session { VTDecompressionSessionInvalidate(s) }
        session = nil
        format = nil
        dimensions = nil
        sps = nil
        pps = nil
    }

    /// NAL units of an Annex-B buffer (start codes 00 00 01 / 00 00 00 01 removed).
    public static func nalUnits(_ data: Data) -> [Data] {
        let b = [UInt8](data)
        var starts: [(start: Int, payload: Int)] = []
        var i = 0
        while i + 2 < b.count {
            if b[i] == 0, b[i + 1] == 0 {
                if b[i + 2] == 1 { starts.append((i, i + 3)); i += 3; continue }
                if i + 3 < b.count, b[i + 2] == 0, b[i + 3] == 1 { starts.append((i, i + 4)); i += 4; continue }
            }
            i += 1
        }
        return starts.enumerated().map { n, s in
            let end = n + 1 < starts.count ? starts[n + 1].start : b.count
            return Data(b[s.payload..<end])
        }
    }

    /// Decode one access unit. Returns false if it couldn't be submitted (e.g. no SPS/PPS yet).
    @discardableResult
    public func decode(annexB: Data, ptsUs: Int64) -> Bool {
        var slices: [Data] = []
        var newSps: Data?, newPps: Data?
        for nal in Self.nalUnits(annexB) where !nal.isEmpty {
            switch nal[nal.startIndex] & 0x1F {
            case 7: newSps = nal
            case 8: newPps = nal
            case 1, 5: slices.append(nal)
            default: break // AUD, SEI…
            }
        }
        if let s = newSps, let p = newPps, s != sps || p != pps || format == nil {
            invalidate()
            sps = s; pps = p
            guard makeFormat() else { onError?(); return false }
        }
        guard !slices.isEmpty else { return true }
        guard let format, ensureSession() else { onError?(); return false }

        var avcc = Data()
        for s in slices {
            var len = UInt32(s.count).bigEndian
            avcc.append(Data(bytes: &len, count: 4))
            avcc.append(s)
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: avcc.count, flags: 0, blockBufferOut: &block) == noErr, let block else { return false }
        avcc.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count) }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000), decodeTimeStamp: .invalid)
        var size = avcc.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample, let session else { return false }
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression],
                                                       infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard let self else { return }
            if status == noErr, let image {
                self.countLock.withLock { self._decoded += 1 }
                self.onFrame?(image)
            } else {
                self.onError?()
            }
        }
        if status == kVTInvalidSessionErr { // e.g. after sleep: rebuild from the next keyframe
            if let old = self.session { VTDecompressionSessionInvalidate(old) }
            self.session = nil
        }
        if status != noErr { onError?(); return false }
        return true
    }

    private func makeFormat() -> Bool {
        guard let sps, let pps else { return false }
        var fmt: CMVideoFormatDescription?
        let status = sps.withUnsafeBytes { s in
            pps.withUnsafeBytes { p in
                let ptrs = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2,
                                                                           parameterSetPointers: ptrs, parameterSetSizes: sizes,
                                                                           nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
            }
        }
        guard status == noErr, let fmt else { return false }
        let size = CMVideoFormatDescriptionGetDimensions(fmt)
        guard MirrorInfo.validSize(width: Int(size.width), height: Int(size.height)) else { return false }
        format = fmt
        dimensions = size
        return true
    }

    private func ensureSession() -> Bool {
        if session != nil { return true }
        guard let format else { return false }
        let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        var s: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format, decoderSpecification: nil,
                                                  imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &s)
        guard status == noErr, let s else { return false }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = s
        return true
    }
}
