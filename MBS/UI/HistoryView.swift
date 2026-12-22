import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Dedicated window for past recordings, drag-and-drop compression, and batch actions.
struct HistoryView: View {
    @Bindable var appState: AppState
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if appState.historyStore.items.isEmpty {
                ContentUnavailableView {
                    Label("Пока нет записей", systemImage: "film.stack")
                } description: {
                    Text("Начните запись из строки меню или перетащите сюда любое видео для сжатия.")
                } actions: {
                    Button("Выбрать видео для сжатия…") {
                        pickVideoToCompress()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(appState.historyStore.items) { item in
                        HistoryItemRow(item: item, appState: appState)
                    }
                }
                .listStyle(.inset)
            }

            Divider()

            HStack {
                if appState.compressionQueue.isCompressing {
                    ProgressView(value: appState.compressionQueue.activeProgress)
                        .frame(width: 120)
                    Text("Сжатие \(Int(appState.compressionQueue.activeProgress * 100))%")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Отмена") {
                        appState.compressionQueue.cancelActive()
                    }
                    .controlSize(.small)
                } else {
                    Text("Перетащите сюда видеофайл (.mp4 / .mov), чтобы сжать его в HEVC")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Открыть папку") {
                    appState.openOutputFolder()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(minWidth: 520, minHeight: 360)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(6)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .onAppear {
            appState.historyStore.refreshMissingFiles()
        }
        .onDisappear {
            WindowPolicyCoordinator.restoreAccessoryIfNoVisibleWindows()
        }
    }

    private func pickVideoToCompress() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = true
        panel.prompt = "Сжать"
        if panel.runModal() == .OK {
            for url in panel.urls {
                appState.compressExternalFile(url: url)
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                guard let urlData = data as? Data,
                      let url = URL(dataRepresentation: urlData, relativeTo: nil) else { return }
                let ext = url.pathExtension.lowercased()
                guard ["mp4", "mov", "m4v"].contains(ext) else { return }
                Task { @MainActor in
                    appState.compressExternalFile(url: url)
                }
            }
        }
        return accepted
    }
}

private struct HistoryItemRow: View {
    let item: RecordingItem
    @Bindable var appState: AppState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "film")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.fileName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 8) {
                    if item.durationSeconds > 0 {
                        Text(AppState.formatDuration(item.durationSeconds))
                            .monospacedDigit()
                        Text("·")
                    }
                    statusView
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    appState.revealInFinder(item.fileURL)
                } label: {
                    Image(systemName: "folder")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("Показать в Finder")
                .accessibilityLabel("Показать в Finder")

                Button {
                    appState.copyFileToPasteboard(item.fileURL)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("Копировать файл")
                .accessibilityLabel("Копировать файл")

                Menu {
                    Button("Сжать (по профилю)") {
                        appState.compressItem(item, targetLimitMB: nil)
                    }
                    Button("Ужать до 48 МБ (Telegram)") {
                        appState.compressItem(item, targetLimitMB: 48)
                    }
                    Button("Ужать до 24 МБ") {
                        appState.compressItem(item, targetLimitMB: 24)
                    }
                    Divider()
                    Button("Переместить в Корзину", role: .destructive) {
                        appState.trashItem(item)
                    }
                } label: {
                    Image(systemName: "bolt.circle")
                        .frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Сжать или удалить")
                .accessibilityLabel("Действия с файлом")
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var statusView: some View {
        switch item.compressionStatus {
        case .none:
            Text(AppState.formatBytes(item.fileSizeBytes))
                .monospacedDigit()
        case .queued:
            Text("\(AppState.formatBytes(item.fileSizeBytes)) · В очереди сжатия")
        case .compressing(let pct):
            Text("Сжатие \(Int(pct * 100))%")
                .foregroundStyle(Color.accentColor)
                .monospacedDigit()
        case .compressed(let orig, let comp):
            Text("\(AppState.formatBytes(orig)) → \(AppState.formatBytes(comp))")
                .foregroundStyle(.green)
                .monospacedDigit()
        case .skippedOptimal:
            Text("\(AppState.formatBytes(item.fileSizeBytes)) (оптимальный размер)")
        case .failed(let msg):
            Text("Ошибка: \(msg)")
                .foregroundStyle(.red)
        }
    }
}
