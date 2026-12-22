import Foundation
import Observation

@MainActor
@Observable
public final class SettingsStore {
    private static let settingsKey = "com.mbs.recorder.settings.v1"
    private let defaults: UserDefaults

    public var settings: RecordingSettings {
        didSet {
            save()
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(RecordingSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = RecordingSettings()
        }
        ensureOutputDirectoryExists()
    }

    public func save() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Self.settingsKey)
        }
    }

    public func ensureOutputDirectoryExists() {
        let url = URL(fileURLWithPath: settings.outputDirectoryPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public func makeOutputFileURL() -> URL {
        ensureOutputDirectoryExists()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let timestamp = formatter.string(from: Date())
        let filename = "MBS \(timestamp).\(settings.containerFormat.fileExtension)"
        return URL(fileURLWithPath: settings.outputDirectoryPath, isDirectory: true)
            .appendingPathComponent(filename)
    }

    public func applyPreset(_ preset: RecordingQualityPreset) {
        settings.qualityPreset = preset
        settings.customFrameRate = preset.frameRate
        settings.resolutionCap = preset.resolutionCap
    }

    public func resetToDefaults() {
        settings = RecordingSettings()
    }
}

@MainActor
@Observable
public final class RecordingsHistoryStore {
    public private(set) var items: [RecordingItem] = []
    private let fileURL: URL

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = appSupport.appendingPathComponent("MBS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    public var latestItem: RecordingItem? {
        items.first
    }

    public func add(_ item: RecordingItem) {
        items.insert(item, at: 0)
        if items.count > 100 {
            items.removeLast(items.count - 100)
        }
        save()
    }

    public func update(id: UUID, transform: (inout RecordingItem) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        transform(&items[idx])
        save()
    }

    public func remove(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    public func refreshMissingFiles() {
        items.removeAll { !FileManager.default.fileExists(atPath: $0.fileURL.path) }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([RecordingItem].self, from: data) else {
            return
        }
        items = decoded.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
