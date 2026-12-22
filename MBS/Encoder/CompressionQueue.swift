import Foundation
import Observation

public final class AtomicCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// Manages background compression jobs sequentially at `.utility` QoS with real-time thread-safe cancellation.
@MainActor
@Observable
public final class CompressionQueue {
    public private(set) var activeItemID: UUID?
    public private(set) var activeProgress: Double = 0
    public private(set) var pendingCount: Int = 0

    private var queue: [(itemID: UUID, url: URL, preset: CompressionPreset, targetMB: Int?, trashOriginal: Bool)] = []
    private var activeCancelToken: AtomicCancelToken?
    private let compressor: any MediaCompressing

    public var onStatusUpdate: ((UUID, CompressionStatus, URL?, Int64?) -> Void)?

    public init(compressor: any MediaCompressing = VideoCompressor()) {
        self.compressor = compressor
    }

    public var isCompressing: Bool {
        activeItemID != nil
    }

    public func enqueueIfTriggered(item: RecordingItem, settings: RecordingSettings) {
        let sizeMB = Int(item.fileSizeBytes / 1_000_000)
        switch settings.autoCompressMode {
        case .disabled:
            return
        case .ifExceedsSize:
            guard sizeMB >= settings.autoCompressThresholdMB else { return }
            enqueue(
                itemID: item.id,
                url: item.fileURL,
                preset: settings.compressionPreset,
                targetMB: nil,
                trashOriginal: settings.trashOriginalAfterCompress
            )
        case .fitUnderLimit:
            guard sizeMB > settings.autoCompressTargetMB else { return }
            enqueue(
                itemID: item.id,
                url: item.fileURL,
                preset: settings.compressionPreset,
                targetMB: settings.autoCompressTargetMB,
                trashOriginal: settings.trashOriginalAfterCompress
            )
        case .always:
            enqueue(
                itemID: item.id,
                url: item.fileURL,
                preset: settings.compressionPreset,
                targetMB: nil,
                trashOriginal: settings.trashOriginalAfterCompress
            )
        }
    }

    public func enqueue(
        itemID: UUID,
        url: URL,
        preset: CompressionPreset,
        targetMB: Int?,
        trashOriginal: Bool
    ) {
        guard activeItemID != itemID, !queue.contains(where: { $0.itemID == itemID }) else { return }
        queue.append((itemID, url, preset, targetMB, trashOriginal))
        pendingCount = queue.count
        onStatusUpdate?(itemID, .queued, nil, nil)
        processNextIfNeeded()
    }

    public func cancelActive() {
        activeCancelToken?.cancel()
    }

    private func processNextIfNeeded() {
        guard activeItemID == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        pendingCount = queue.count
        activeItemID = job.itemID
        activeProgress = 0

        let token = AtomicCancelToken()
        activeCancelToken = token

        onStatusUpdate?(job.itemID, .compressing(0), nil, nil)

        let comp = compressor
        let weakSelf = self
        Task.detached(priority: .utility) {
            do {
                let result = try await comp.compress(
                    sourceURL: job.url,
                    preset: job.preset,
                    targetLimitMB: job.targetMB,
                    trashOriginal: job.trashOriginal,
                    onProgress: { pct in
                        Task { @MainActor [weak weakSelf] in
                            guard let self = weakSelf, self.activeItemID == job.itemID else { return }
                            self.activeProgress = pct
                            self.onStatusUpdate?(job.itemID, .compressing(pct), nil, nil)
                        }
                    },
                    isCancelled: {
                        token.isCancelled
                    }
                )

                await MainActor.run { [weak weakSelf] in
                    guard let self = weakSelf else { return }
                    if result.skippedBecauseOptimal {
                        self.onStatusUpdate?(job.itemID, .skippedOptimal, result.outputURL, result.originalBytes)
                    } else {
                        self.onStatusUpdate?(
                            job.itemID,
                            .compressed(originalBytes: result.originalBytes, compressedBytes: result.compressedBytes),
                            result.outputURL,
                            result.compressedBytes
                        )
                    }
                    self.activeItemID = nil
                    self.activeCancelToken = nil
                    self.activeProgress = 0
                    self.processNextIfNeeded()
                }
            } catch {
                await MainActor.run { [weak weakSelf] in
                    guard let self = weakSelf else { return }
                    self.onStatusUpdate?(job.itemID, .failed(error.localizedDescription), nil, nil)
                    self.activeItemID = nil
                    self.activeCancelToken = nil
                    self.activeProgress = 0
                    self.processNextIfNeeded()
                }
            }
        }
    }
}
