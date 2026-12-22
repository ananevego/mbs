# MBS

Лёгкий нативный рекордер экрана и звука для macOS без Electron, FFmpeg и виртуальных аудиодрайверов.

## Зачем MBS

- **Системный звук и микрофон без BlackHole** — системный звук снимается через нативный CoreAudio Process Tap (с автоматическим откатом на `ScreenCaptureKit`), микрофон — через отдельный `AVAudioEngine`-пайплайн.
- **Защита от отвала звука** — непрерывный `20 ms` генератор опорной шкалы (`48 kHz Float32`) заполняет паузы тишиной и автоматически переподключает устройства при смене наушников/AirPods.
- **Раздельные дорожки или микс** — сохранение в 1 смешанную или 2 раздельные аудиодорожки (`.mp4` / `.mov`), с фрагментированной записью каждые 5 секунд для защиты файла при сбое.
- **Автосжатие на базе VideoToolbox** — фоновое аппаратное сжатие в `HEVC (H.265)` по порогу размера или под целевой лимит (например, `< 48 МБ` для мессенджеров), плюс сжатие любых видео перетаскиванием в окно истории.
- **Минимальный вес и нагрузка** — чистый Swift 6 (`AppKit` / `SwiftUI`), бандл ~4.5 МБ, плавающая панель управления (`sharingType = .none`, не попадает на запись).

## Требования

- macOS 15.0+ (рекомендуется Apple Silicon)
- Xcode 16+ и [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Сборка и установка

```bash
zsh scripts/install_app.sh
```

Скрипт сгенерирует иконку, соберёт `MBS.xcodeproj`, прогонит юнит-тесты (`MBSTests`), соберёт Release-версию и установит её в `/Applications/MBS.app`.

После установки приложение открывается как обычная программа через **Spotlight (`⌘Space` → `MBS`)** или папку **Программы**.

## Горячие клавиши

| Действие | Сочетание |
|---|---|
| Начать / остановить запись | `⌘⇧9` |
| Пауза / продолжить | `⌘⇧8` |
| Выключить / включить микрофон | `⌘⇧M` |

## Структура

```text
MBS/
├── Core/        # Общие контракты, модели настроек, PauseTimeMapper, логирование
├── Capture/     # ScreenCaptureKit, MicrophoneCaptureEngine, CoreAudio Process Tap
├── Audio/       # RingBuffer, AudioResampler, AudioPipelineCoordinator, DeviceMonitor
├── Compositor/  # CVPixelBufferPool и Metal-композитор (zero-copy NV12)
├── Encoder/     # HardwareVideoEncoder (VideoToolbox) и фоновый VideoCompressor
├── Output/      # MediaMuxer (AVAssetWriter) и RecordingSessionCoordinator
├── Settings/    # SettingsStore, RecordingsHistoryStore, SettingsView
├── Hotkeys/     # Глобальные шорткаты через Carbon EventHotKey
└── UI/          # Окно/поповер, FloatingControlHUD, AreaSelectionOverlay, HistoryView
```
