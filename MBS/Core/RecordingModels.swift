import Foundation
import CoreGraphics
import CoreMedia

// MARK: - Capture & Video Domain Models

public enum CaptureSourceType: String, Codable, CaseIterable, Identifiable, Sendable {
    case display
    case window
    case area

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .display: "Экран"
        case .window: "Окно"
        case .area: "Область"
        }
    }

    public var systemImage: String {
        switch self {
        case .display: "display"
        case .window: "macwindow"
        case .area: "rectangle.dashed"
        }
    }
}

public struct CodableRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    public init(_ rect: CGRect) {
        self.x = rect.origin.x
        self.y = rect.origin.y
        self.width = rect.size.width
        self.height = rect.size.height
    }
}

public enum ResolutionCap: String, Codable, CaseIterable, Identifiable, Sendable {
    case native
    case qhd1440
    case fhd1080
    case hd720

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .native: "Нативное"
        case .qhd1440: "1440p"
        case .fhd1080: "1080p"
        case .hd720: "720p"
        }
    }

    public var maxHeight: Int? {
        switch self {
        case .native: nil
        case .qhd1440: 1440
        case .fhd1080: 1080
        case .hd720: 720
        }
    }
}

public enum VideoCodecOption: String, Codable, CaseIterable, Identifiable, Sendable {
    case hevc
    case h264

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hevc: "HEVC (H.265)"
        case .h264: "H.264"
        }
    }
}

public enum RecordingQualityPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case crisp
    case balanced
    case compact

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .crisp: "Чёткий экран (Native)"
        case .balanced: "Баланс (1080p 60 fps)"
        case .compact: "Экономный (1080p 30 fps)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .crisp: "Чёткий"
        case .balanced: "Баланс"
        case .compact: "Экономный"
        }
    }

    public var frameRate: Int {
        switch self {
        case .crisp: 60
        case .balanced: 60
        case .compact: 30
        }
    }

    public var resolutionCap: ResolutionCap {
        switch self {
        case .crisp: .native
        case .balanced: .fhd1080
        case .compact: .fhd1080
        }
    }

    public var targetVideoBitrate: Int {
        switch self {
        case .crisp: 18_000_000
        case .balanced: 10_000_000
        case .compact: 5_000_000
        }
    }
}

public enum AudioTrackLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case singleMixed
    case separateTracks

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .singleMixed: "1 дорожка (микс)"
        case .separateTracks: "2 дорожки (раздельно)"
        }
    }
}

public enum ContainerFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case mp4
    case mov

    public var id: String { rawValue }

    public var fileExtension: String { rawValue }

    public var title: String {
        switch self {
        case .mp4: "MP4"
        case .mov: "MOV"
        }
    }
}

// MARK: - Compression Models

public enum AutoCompressMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case disabled
    case ifExceedsSize
    case fitUnderLimit
    case always

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .disabled: "Выключено"
        case .ifExceedsSize: "Если больше порога"
        case .fitUnderLimit: "Ужать под лимит (мессенджер)"
        case .always: "Всегда после записи"
        }
    }
}

public enum CompressionPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case crispHEVC
    case compact1080p
    case messenger720p

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .crispHEVC: "Чёткий текст (HEVC)"
        case .compact1080p: "Компактный (1080p HEVC)"
        case .messenger720p: "Для мессенджеров (720p)"
        }
    }

    public var maxHeight: Int? {
        switch self {
        case .crispHEVC: 1440
        case .compact1080p: 1080
        case .messenger720p: 720
        }
    }

    public var targetFrameRate: Int {
        switch self {
        case .crispHEVC: 60
        case .compact1080p: 30
        case .messenger720p: 30
        }
    }

    public var qualityFactor: Float {
        switch self {
        case .crispHEVC: 0.62
        case .compact1080p: 0.50
        case .messenger720p: 0.44
        }
    }

    public var audioBitrate: Int {
        switch self {
        case .crispHEVC: 160_000
        case .compact1080p: 128_000
        case .messenger720p: 96_000
        }
    }
}

// MARK: - Recording Settings

public struct RecordingSettings: Codable, Equatable, Sendable {
    public var captureSourceType: CaptureSourceType = .display
    public var selectedDisplayID: UInt32?
    public var selectedWindowID: UInt32?
    public var selectedWindowTitle: String?
    public var selectedArea: CodableRect?
    public var areaDisplayID: UInt32?

    public var cameraPreviewEnabled: Bool = false
    public var selectedCameraUID: String?
    public var mirrorCameraPreview: Bool = true
    public var showFloatingCameraWindow: Bool = false
    public var includeCameraInRecording: Bool = true

    public var qualityPreset: RecordingQualityPreset = .balanced
    public var customFrameRate: Int = 60
    public var resolutionCap: ResolutionCap = .fhd1080
    public var videoCodec: VideoCodecOption = .hevc
    public var showCursor: Bool = true
    public var excludeMBSFromCapture: Bool = true

    public var captureSystemAudio: Bool = true
    public var systemAudioVolume: Float = 1.0
    public var captureMicrophone: Bool = true
    public var microphoneDeviceUID: String?
    public var microphoneVolume: Float = 1.0
    public var enableVoiceIsolation: Bool = false
    public var audioTrackLayout: AudioTrackLayout = .singleMixed

    public var outputDirectoryPath: String = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("MBS", isDirectory: true).path ?? NSHomeDirectory() + "/Movies/MBS"
    public var containerFormat: ContainerFormat = .mp4
    public var showFloatingHUD: Bool = true

    public var autoCompressMode: AutoCompressMode = .ifExceedsSize
    public var autoCompressThresholdMB: Int = 150
    public var autoCompressTargetMB: Int = 48
    public var compressionPreset: CompressionPreset = .crispHEVC
    public var trashOriginalAfterCompress: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = RecordingSettings()

        captureSourceType = try container.decodeIfPresent(CaptureSourceType.self, forKey: .captureSourceType) ?? defaults.captureSourceType
        selectedDisplayID = try container.decodeIfPresent(UInt32.self, forKey: .selectedDisplayID)
        selectedWindowID = try container.decodeIfPresent(UInt32.self, forKey: .selectedWindowID)
        selectedWindowTitle = try container.decodeIfPresent(String.self, forKey: .selectedWindowTitle)
        selectedArea = try container.decodeIfPresent(CodableRect.self, forKey: .selectedArea)
        areaDisplayID = try container.decodeIfPresent(UInt32.self, forKey: .areaDisplayID)

        cameraPreviewEnabled = try container.decodeIfPresent(Bool.self, forKey: .cameraPreviewEnabled) ?? defaults.cameraPreviewEnabled
        selectedCameraUID = try container.decodeIfPresent(String.self, forKey: .selectedCameraUID)
        mirrorCameraPreview = try container.decodeIfPresent(Bool.self, forKey: .mirrorCameraPreview) ?? defaults.mirrorCameraPreview
        showFloatingCameraWindow = try container.decodeIfPresent(Bool.self, forKey: .showFloatingCameraWindow) ?? defaults.showFloatingCameraWindow
        includeCameraInRecording = try container.decodeIfPresent(Bool.self, forKey: .includeCameraInRecording) ?? defaults.includeCameraInRecording

        qualityPreset = try container.decodeIfPresent(RecordingQualityPreset.self, forKey: .qualityPreset) ?? defaults.qualityPreset
        customFrameRate = try container.decodeIfPresent(Int.self, forKey: .customFrameRate) ?? defaults.customFrameRate
        resolutionCap = try container.decodeIfPresent(ResolutionCap.self, forKey: .resolutionCap) ?? defaults.resolutionCap
        videoCodec = try container.decodeIfPresent(VideoCodecOption.self, forKey: .videoCodec) ?? defaults.videoCodec
        showCursor = try container.decodeIfPresent(Bool.self, forKey: .showCursor) ?? defaults.showCursor
        excludeMBSFromCapture = try container.decodeIfPresent(Bool.self, forKey: .excludeMBSFromCapture) ?? defaults.excludeMBSFromCapture

        captureSystemAudio = try container.decodeIfPresent(Bool.self, forKey: .captureSystemAudio) ?? defaults.captureSystemAudio
        systemAudioVolume = try container.decodeIfPresent(Float.self, forKey: .systemAudioVolume) ?? defaults.systemAudioVolume
        captureMicrophone = try container.decodeIfPresent(Bool.self, forKey: .captureMicrophone) ?? defaults.captureMicrophone
        microphoneDeviceUID = try container.decodeIfPresent(String.self, forKey: .microphoneDeviceUID)
        microphoneVolume = try container.decodeIfPresent(Float.self, forKey: .microphoneVolume) ?? defaults.microphoneVolume
        enableVoiceIsolation = try container.decodeIfPresent(Bool.self, forKey: .enableVoiceIsolation) ?? defaults.enableVoiceIsolation
        audioTrackLayout = try container.decodeIfPresent(AudioTrackLayout.self, forKey: .audioTrackLayout) ?? defaults.audioTrackLayout

        outputDirectoryPath = try container.decodeIfPresent(String.self, forKey: .outputDirectoryPath) ?? defaults.outputDirectoryPath
        containerFormat = try container.decodeIfPresent(ContainerFormat.self, forKey: .containerFormat) ?? defaults.containerFormat
        showFloatingHUD = try container.decodeIfPresent(Bool.self, forKey: .showFloatingHUD) ?? defaults.showFloatingHUD

        autoCompressMode = try container.decodeIfPresent(AutoCompressMode.self, forKey: .autoCompressMode) ?? defaults.autoCompressMode
        autoCompressThresholdMB = try container.decodeIfPresent(Int.self, forKey: .autoCompressThresholdMB) ?? defaults.autoCompressThresholdMB
        autoCompressTargetMB = try container.decodeIfPresent(Int.self, forKey: .autoCompressTargetMB) ?? defaults.autoCompressTargetMB
        compressionPreset = try container.decodeIfPresent(CompressionPreset.self, forKey: .compressionPreset) ?? defaults.compressionPreset
        trashOriginalAfterCompress = try container.decodeIfPresent(Bool.self, forKey: .trashOriginalAfterCompress) ?? defaults.trashOriginalAfterCompress
    }

    public var autoCompressSummary: String {
        switch autoCompressMode {
        case .disabled:
            return "Автосжатие: выкл"
        case .ifExceedsSize:
            return "Автосжатие: если > \(autoCompressThresholdMB) МБ"
        case .fitUnderLimit:
            return "Автосжатие: ужать до \(autoCompressTargetMB) МБ"
        case .always:
            return "Автосжатие: всегда (\(compressionPreset.title))"
        }
    }
}

// MARK: - Recording Lifecycle & History

public enum RecordingPhase: Equatable, Sendable {
    case idle
    case preparing
    case recording
    case paused
    case finalizing
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .recording, .paused: true
        default: false
        }
    }

    public var statusText: String {
        switch self {
        case .idle: "Готов к записи"
        case .preparing: "Подготовка…"
        case .recording: "Идёт запись"
        case .paused: "Пауза"
        case .finalizing: "Сохранение…"
        case .failed(let msg): "Ошибка: \(msg)"
        }
    }
}

public enum CompressionStatus: Codable, Equatable, Sendable {
    case none
    case queued
    case compressing(Double)
    case compressed(originalBytes: Int64, compressedBytes: Int64)
    case skippedOptimal
    case failed(String)
}

public struct RecordingItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var fileURL: URL
    public var createdAt: Date
    public var durationSeconds: TimeInterval
    public var fileSizeBytes: Int64
    public var compressionStatus: CompressionStatus

    public init(
        id: UUID,
        fileURL: URL,
        createdAt: Date,
        durationSeconds: TimeInterval,
        fileSizeBytes: Int64,
        compressionStatus: CompressionStatus
    ) {
        self.id = id
        self.fileURL = fileURL
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
        self.compressionStatus = compressionStatus
    }

    public var fileName: String {
        fileURL.lastPathComponent
    }
}

public struct VideoInputDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let uid: String
    public let name: String

    public init(uid: String, name: String) {
        self.id = uid
        self.uid = uid
        self.name = name
    }
}

public struct AudioInputDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: UInt32
    public let uid: String
    public let name: String

    public init(id: UInt32, uid: String, name: String) {
        self.id = id
        self.uid = uid
        self.name = name
    }
}
