import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import AppKit

/// Hardware-accelerated HEVC compressor using AVAssetReader + AVAssetWriter (no external FFmpeg).
public final class VideoCompressor: MediaCompressing, @unchecked Sendable {
    public enum CompressionError: LocalizedError {
        case noVideoTrack
        case cannotCreateReader
        case cannotCreateWriter
        case cancelled
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .noVideoTrack: "В файле не найдена видеодорожка."
            case .cannotCreateReader: "Не удалось открыть исходное видео для сжатия."
            case .cannotCreateWriter: "Не удалось создать выходной файл сжатия."
            case .cancelled: "Сжатие отменено."
            case .failed(let msg): msg
            }
        }
    }

    public init() {}

    public static func targetBitrate(
        targetBytes: Int64,
        durationSeconds: TimeInterval,
        audioBitrate: Int,
        outputHeight: Int
    ) -> Int {
        let safeDuration = max(1.0, durationSeconds)
        let totalBitsBudget = Double(targetBytes) * 8.0 * 0.92
        let totalBitsPerSec = totalBitsBudget / safeDuration
        let rawVideoBps = Int(totalBitsPerSec) - audioBitrate
        let floorBps = outputHeight <= 720 ? 450_000 : 850_000
        return max(floorBps, rawVideoBps)
    }

    public func compress(
        sourceURL: URL,
        preset: CompressionPreset,
        targetLimitMB: Int?,
        trashOriginal: Bool,
        onProgress: @escaping @Sendable (Double) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> CompressionJobResult {
        let asset = AVURLAsset(url: sourceURL)
        let duration = try await asset.load(.duration)
        let durationSec = max(0.1, CMTimeGetSeconds(duration))

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceVideoTrack = videoTracks.first else {
            throw CompressionError.noVideoTrack
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        let naturalSize = try await sourceVideoTrack.load(.naturalSize)
        let preferredTransform = try await sourceVideoTrack.load(.preferredTransform)
        let transformedSize = naturalSize.applying(preferredTransform)
        let srcW = abs(Int(round(transformedSize.width)))
        let srcH = abs(Int(round(transformedSize.height)))

        let effectiveMaxH: Int?
        if let limitMB = targetLimitMB, limitMB <= 50, srcH > 720 {
            effectiveMaxH = min(preset.maxHeight ?? 1080, 1080)
        } else {
            effectiveMaxH = preset.maxHeight
        }
        let (outW, outH) = MediaGeometryUtils.cappedSize(width: srcW, height: srcH, maxHeight: effectiveMaxH)

        let originalSize = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0

        let tempURL = sourceURL.deletingLastPathComponent()
            .appendingPathComponent(".\(sourceURL.deletingPathExtension().lastPathComponent).compressing.mp4")
        if FileManager.default.fileExists(atPath: tempURL.path) {
            try? FileManager.default.removeItem(at: tempURL)
        }

        guard let reader = try? AVAssetReader(asset: asset) else {
            throw CompressionError.cannotCreateReader
        }
        guard let writer = try? AVAssetWriter(outputURL: tempURL, fileType: .mp4) else {
            throw CompressionError.cannotCreateWriter
        }
        writer.shouldOptimizeForNetworkUse = true

        let readerVideoSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        let videoOutput = AVAssetReaderTrackOutput(track: sourceVideoTrack, outputSettings: readerVideoSettings)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw CompressionError.cannotCreateReader }
        reader.add(videoOutput)

        let audioTotalBitrate = max(1, audioTracks.count) * preset.audioBitrate
        var compressionProps: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: preset.targetFrameRate,
            AVVideoMaxKeyFrameIntervalDurationKey: 6.0,
            AVVideoAllowFrameReorderingKey: true
        ]

        if let limitMB = targetLimitMB {
            let targetBytes = Int64(limitMB) * 1_000_000
            let bps = Self.targetBitrate(
                targetBytes: targetBytes,
                durationSeconds: durationSec,
                audioBitrate: audioTotalBitrate,
                outputHeight: outH
            )
            compressionProps[AVVideoAverageBitRateKey] = bps
        } else {
            let nominalBitrate = max(1_200_000, Int(Double(outW * outH) * 1.4))
            compressionProps[AVVideoAverageBitRateKey] = min(nominalBitrate, 8_000_000)
            compressionProps[AVVideoQualityKey] = preset.qualityFactor
        }

        let writerVideoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoCompressionPropertiesKey: compressionProps
        ]

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: writerVideoSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw CompressionError.cannotCreateWriter }
        writer.add(videoInput)

        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        var channelLayout = AudioChannelLayout()
        channelLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &channelLayout, count: MemoryLayout<AudioChannelLayout>.size)

        for track in audioTracks {
            let readerAudioOut = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: MBSStandardAudioFormat.sampleRate,
                    AVNumberOfChannelsKey: MBSStandardAudioFormat.channelCount,
                    AVLinearPCMBitDepthKey: MBSStandardAudioFormat.bitsPerChannel,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false
                ]
            )
            readerAudioOut.alwaysCopiesSampleData = false
            guard reader.canAdd(readerAudioOut) else { continue }
            reader.add(readerAudioOut)

            let writerAudioIn = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: MBSStandardAudioFormat.sampleRate,
                    AVNumberOfChannelsKey: MBSStandardAudioFormat.channelCount,
                    AVEncoderBitRateKey: preset.audioBitrate,
                    AVChannelLayoutKey: layoutData
                ]
            )
            writerAudioIn.expectsMediaDataInRealTime = false
            guard writer.canAdd(writerAudioIn) else { continue }
            writer.add(writerAudioIn)
            audioPairs.append((readerAudioOut, writerAudioIn))
        }

        guard reader.startReading() else {
            throw reader.error ?? CompressionError.cannotCreateReader
        }
        guard writer.startWriting() else {
            throw writer.error ?? CompressionError.cannotCreateWriter
        }
        writer.startSession(atSourceTime: .zero)

        let pumpBox = CompressionPumpBox(
            reader: reader,
            writer: writer,
            videoOutput: videoOutput,
            videoInput: videoInput,
            audioPairs: audioPairs
        )

        try await pumpBox.run(
            durationSec: durationSec,
            tempURL: tempURL,
            onProgress: onProgress,
            isCancelled: isCancelled
        )

        let compressedSize = (try? tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        guard compressedSize > 0 else {
            try? FileManager.default.removeItem(at: tempURL)
            throw CompressionError.failed("Сжатый файл получился пустым.")
        }

        if targetLimitMB == nil && originalSize > 0 && compressedSize >= Int64(Double(originalSize) * 0.92) {
            try? FileManager.default.removeItem(at: tempURL)
            onProgress(1.0)
            return CompressionJobResult(
                outputURL: sourceURL,
                originalBytes: originalSize,
                compressedBytes: originalSize,
                skippedBecauseOptimal: true
            )
        }

        let finalURL: URL
        if trashOriginal {
            let baseName = sourceURL.deletingPathExtension().lastPathComponent
            let targetURL = sourceURL.deletingLastPathComponent().appendingPathComponent("\(baseName).mp4")
            _ = try? await NSWorkspace.shared.recycle([sourceURL])
            if FileManager.default.fileExists(atPath: targetURL.path) {
                try? FileManager.default.removeItem(at: targetURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: targetURL)
            finalURL = targetURL
        } else {
            let baseName = sourceURL.deletingPathExtension().lastPathComponent
            let targetURL = sourceURL.deletingLastPathComponent().appendingPathComponent("\(baseName) (compressed).mp4")
            if FileManager.default.fileExists(atPath: targetURL.path) {
                try? FileManager.default.removeItem(at: targetURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: targetURL)
            finalURL = targetURL
        }

        onProgress(1.0)
        return CompressionJobResult(
            outputURL: finalURL,
            originalBytes: originalSize,
            compressedBytes: compressedSize,
            skippedBecauseOptimal: false
        )
    }
}

private final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var error: Error?

    func setIfNil(_ err: Error) {
        lock.lock()
        if error == nil { error = err }
        lock.unlock()
    }

    func get() -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return error
    }
}

private final class CompressionPumpBox: @unchecked Sendable {
    let reader: AVAssetReader
    let writer: AVAssetWriter
    let videoOutput: AVAssetReaderTrackOutput
    let videoInput: AVAssetWriterInput
    let audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)]

    init(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        videoOutput: AVAssetReaderTrackOutput,
        videoInput: AVAssetWriterInput,
        audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)]
    ) {
        self.reader = reader
        self.writer = writer
        self.videoOutput = videoOutput
        self.videoInput = videoInput
        self.audioPairs = audioPairs
    }

    func run(
        durationSec: TimeInterval,
        tempURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()
            let errorBox = ErrorBox()

            let videoQueue = DispatchQueue(label: "com.mbs.compress.video", qos: .utility)
            group.enter()
            videoInput.requestMediaDataWhenReady(on: videoQueue) {
                var finished = false
                while self.videoInput.isReadyForMoreMediaData {
                    if isCancelled() {
                        errorBox.setIfNil(VideoCompressor.CompressionError.cancelled)
                        self.videoInput.markAsFinished()
                        finished = true
                        break
                    }
                    if let sample = self.videoOutput.copyNextSampleBuffer() {
                        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                        let pct = min(0.98, max(0.0, CMTimeGetSeconds(pts) / durationSec))
                        onProgress(pct)
                        if !self.videoInput.append(sample) {
                            errorBox.setIfNil(self.writer.error ?? VideoCompressor.CompressionError.failed("Ошибка записи видео при сжатии."))
                            self.videoInput.markAsFinished()
                            finished = true
                            break
                        }
                    } else {
                        if self.reader.status == .failed {
                            errorBox.setIfNil(self.reader.error ?? VideoCompressor.CompressionError.failed("Ошибка чтения видео."))
                        }
                        self.videoInput.markAsFinished()
                        finished = true
                        break
                    }
                }
                if finished {
                    group.leave()
                }
            }

            for idx in audioPairs.indices {
                let aQueue = DispatchQueue(label: "com.mbs.compress.audio.\(idx)", qos: .utility)
                group.enter()
                audioPairs[idx].1.requestMediaDataWhenReady(on: aQueue) {
                    let (aOut, aIn) = self.audioPairs[idx]
                    var finished = false
                    while aIn.isReadyForMoreMediaData {
                        if isCancelled() {
                            aIn.markAsFinished()
                            finished = true
                            break
                        }
                        if let sample = aOut.copyNextSampleBuffer() {
                            if !aIn.append(sample) {
                                aIn.markAsFinished()
                                finished = true
                                break
                            }
                        } else {
                            aIn.markAsFinished()
                            finished = true
                            break
                        }
                    }
                    if finished {
                        group.leave()
                    }
                }
            }

            group.notify(queue: DispatchQueue.global(qos: .utility)) {
                if let err = errorBox.get() {
                    self.reader.cancelReading()
                    self.writer.cancelWriting()
                    try? FileManager.default.removeItem(at: tempURL)
                    continuation.resume(throwing: err)
                    return
                }

                self.writer.finishWriting {
                    if let wErr = self.writer.error {
                        try? FileManager.default.removeItem(at: tempURL)
                        continuation.resume(throwing: wErr)
                    } else {
                        continuation.resume()
                    }
                }
            }
        }
    }
}
