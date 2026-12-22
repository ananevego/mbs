import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo

/// Wraps AVAssetWriter for real-time video + 1 or 2 AAC audio tracks with 5s fragmented MP4/MOV crash resilience.
public final class MediaMuxer: MediaMuxingOutput, @unchecked Sendable {
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor
    private let primaryAudioInput: AVAssetWriterInput
    private let secondaryAudioInput: AVAssetWriterInput?
    private let writerQueue = DispatchQueue(label: "com.mbs.mediamuxer", qos: .userInitiated)

    private var sessionStarted = false
    private var isFinishing = false
    private var lastVideoPTS: CMTime = .invalid
    private var lastAudioPTS: CMTime = .invalid
    private var firstAudioPTS: CMTime = .invalid

    public let outputURL: URL

    public init(config: EncoderConfiguration) throws {
        self.outputURL = config.outputURL

        if FileManager.default.fileExists(atPath: config.outputURL.path) {
            try FileManager.default.removeItem(at: config.outputURL)
        }

        let fileType: AVFileType = config.containerFormat == .mov ? .mov : .mp4
        let assetWriter = try AVAssetWriter(outputURL: config.outputURL, fileType: fileType)
        assetWriter.movieFragmentInterval = CMTime(seconds: config.fragmentIntervalSeconds, preferredTimescale: 600)
        assetWriter.shouldOptimizeForNetworkUse = false
        self.writer = assetWriter

        let codecType: AVVideoCodecType = config.videoCodec == .hevc ? .hevc : .h264
        let compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: config.videoBitrate,
            AVVideoExpectedSourceFrameRateKey: config.geometry.frameRate,
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
            AVVideoAllowFrameReorderingKey: true
        ]

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: codecType,
            AVVideoWidthKey: config.geometry.width,
            AVVideoHeightKey: config.geometry.height,
            AVVideoCompressionPropertiesKey: compressionProps
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard assetWriter.canAdd(vInput) else {
            throw NSError(domain: "com.mbs.output", code: -1, userInfo: [NSLocalizedDescriptionKey: "Не удалось добавить видеодорожку в AVAssetWriter."])
        }
        assetWriter.add(vInput)
        self.videoInput = vInput

        let adaptorAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: config.geometry.pixelFormat,
            kCVPixelBufferWidthKey as String: config.geometry.width,
            kCVPixelBufferHeightKey as String: config.geometry.height,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        self.pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: adaptorAttributes
        )

        var channelLayout = AudioChannelLayout()
        channelLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &channelLayout, count: MemoryLayout<AudioChannelLayout>.size)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: MBSStandardAudioFormat.sampleRate,
            AVNumberOfChannelsKey: MBSStandardAudioFormat.channelCount,
            AVEncoderBitRateKey: 192_000,
            AVChannelLayoutKey: layoutData
        ]

        let a1 = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        a1.expectsMediaDataInRealTime = true
        guard assetWriter.canAdd(a1) else {
            throw NSError(domain: "com.mbs.output", code: -2, userInfo: [NSLocalizedDescriptionKey: "Не удалось добавить аудиодорожку в AVAssetWriter."])
        }
        assetWriter.add(a1)
        self.primaryAudioInput = a1

        if config.separateAudioTracks {
            let a2 = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            a2.expectsMediaDataInRealTime = true
            if assetWriter.canAdd(a2) {
                assetWriter.add(a2)
                self.secondaryAudioInput = a2
            } else {
                self.secondaryAudioInput = nil
            }
        } else {
            self.secondaryAudioInput = nil
        }

        guard assetWriter.startWriting() else {
            throw assetWriter.error ?? NSError(
                domain: "com.mbs.output",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter не смог начать запись."]
            )
        }
    }

    public func appendVideoFrame(_ frame: VideoFramePacket) {
        writerQueue.async { [weak self] in
            guard let self, !self.isFinishing else { return }
            guard self.writer.status == .writing else { return }

            let pts = frame.presentationTimeStamp
            if !self.sessionStarted {
                self.writer.startSession(atSourceTime: .zero)
                self.sessionStarted = true
            }

            if self.lastVideoPTS.isValid && CMTimeCompare(pts, self.lastVideoPTS) <= 0 {
                return
            }

            guard self.videoInput.isReadyForMoreMediaData else { return }

            if let sb = frame.sampleBuffer,
               let retimed = MediaGeometryUtils.retimeSampleBuffer(sb, newPTS: pts) {
                if self.videoInput.append(retimed) {
                    self.lastVideoPTS = pts
                }
            } else if let pb = frame.pixelBuffer {
                if self.pixelBufferAdaptor.append(pb, withPresentationTime: pts) {
                    self.lastVideoPTS = pts
                }
            }
        }
    }

    public func appendAudioPacket(_ packet: AudioTrackPacket) {
        writerQueue.async { [weak self] in
            guard let self, !self.isFinishing else { return }
            guard self.writer.status == .writing else { return }
            guard self.sessionStarted else { return }

            let rawPTS = packet.presentationTimeStamp
            if !self.firstAudioPTS.isValid {
                self.firstAudioPTS = rawPTS
            }
            let adjustedPTS = CMTimeSubtract(rawPTS, self.firstAudioPTS)
            guard CMTimeCompare(adjustedPTS, .zero) >= 0 else { return }
            if self.lastAudioPTS.isValid && CMTimeCompare(adjustedPTS, self.lastAudioPTS) <= 0 {
                return
            }

            switch packet {
            case .mixed(let buffer):
                guard self.primaryAudioInput.isReadyForMoreMediaData,
                      let retimed = MediaGeometryUtils.retimeSampleBuffer(buffer, newPTS: adjustedPTS) else {
                    return
                }
                if !self.primaryAudioInput.append(retimed) {
                    MBSLog.output.error("Failed to append mixed audio buffer: \(self.writer.error?.localizedDescription ?? "unknown", privacy: .public)")
                } else {
                    self.lastAudioPTS = adjustedPTS
                }

            case .separated(let sysBuffer, let micBuffer):
                if self.primaryAudioInput.isReadyForMoreMediaData,
                   let retimedSys = MediaGeometryUtils.retimeSampleBuffer(sysBuffer, newPTS: adjustedPTS) {
                    _ = self.primaryAudioInput.append(retimedSys)
                }
                if let sec = self.secondaryAudioInput, sec.isReadyForMoreMediaData,
                   let retimedMic = MediaGeometryUtils.retimeSampleBuffer(micBuffer, newPTS: adjustedPTS) {
                    _ = sec.append(retimedMic)
                }
                self.lastAudioPTS = adjustedPTS
            }
        }
    }

    public func currentEstimatedFileSizeBytes() -> Int64 {
        let values = try? outputURL.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    public func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.isFinishing = true
                if !self.sessionStarted {
                    self.writer.cancelWriting()
                    continuation.resume(throwing: NSError(
                        domain: "com.mbs.output",
                        code: -4,
                        userInfo: [NSLocalizedDescriptionKey: "Не было записано ни одного видеокадра."]
                    ))
                    return
                }

                self.videoInput.markAsFinished()
                self.primaryAudioInput.markAsFinished()
                self.secondaryAudioInput?.markAsFinished()

                self.writer.finishWriting {
                    if let error = self.writer.error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        }
    }

    public func cancel() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.isFinishing = true
                self.writer.cancelWriting()
                try? FileManager.default.removeItem(at: self.outputURL)
                continuation.resume()
            }
        }
    }
}
