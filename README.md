<p align="center">
  <img src="docs/screenshots/icon.png" width="96" height="96" alt="MBS icon" />
</p>

<h1 align="center">MBS</h1>

<p align="center">
  Лёгкий нативный рекордер экрана и звука для macOS — без Electron, FFmpeg и виртуальных аудиодрайверов.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.0%2B-111111?style=flat-square&logo=apple" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
  <img src="https://img.shields.io/badge/Размер-.app%204.0%20МБ-22c55e?style=flat-square" alt="App size 4.0 MB" />
</p>

<p align="center">
  <img src="docs/screenshots/recorder.png" width="320" alt="Главное окно MBS" />
</p>

---

## Возможности

- **Запись экрана, окна или области** — нативный `ScreenCaptureKit` с zero-copy буферами `NV12` и исключением самого интерфейса MBS из захвата.
- **Системный звук и микрофон без BlackHole** — системный звук снимается напрямую через CoreAudio Process Tap (с откатом на `SCStream`), микрофон — через отдельный `AVAudioEngine`-пайплайн.
- **Стабильность звука на длинных сессиях** — опорный `20 ms` генератор (`48 kHz Float32`) заполняет паузы тишиной, автоматически отслеживает реальную частоту устройства (`24 / 44.1 / 48 kHz` — корректно работает с AirPods HFP/A2DP) и переподключается при смене наушников.
- **1 микс или 2 раздельные дорожки** — запись в `.mp4` / `.mov` с фрагментированными заголовками каждые 5 секунд для защиты файла при сбое.
- **Предпросмотр веб-камеры** — встроенное превью прямо в окне MBS с зеркалированием и опциональным плавающим окном поверх экрана (можно включить или скрыть из записи).
- **Автосжатие через VideoToolbox** — фоновое аппаратное сжатие в `HEVC (H.265)` по порогу размера или под лимит (например, `< 48 МБ` для мессенджеров) и Drag & Drop сжатие любых видеофайлов.
- **Живые VU-метры и плавающий HUD** — контроль обоих аудиоканалов до и во время записи; мини-панель управления (`sharingType = .none`) не попадает на видео.

## Интерфейс

<p align="center">
  <img src="docs/screenshots/hud.png" width="440" alt="Плавающая панель управления во время записи" />
</p>

<table>
  <tr>
    <td align="center" width="52%">
      <img src="docs/screenshots/history.png" alt="История записей и фоновое сжатие" /><br />
      <sub>История записей и Drag &amp; Drop сжатие в HEVC</sub>
    </td>
    <td align="center" width="48%">
      <img src="docs/screenshots/settings.png" alt="Настройки автосжатия и сохранения" /><br />
      <sub>Настройки автосжатия и параметров сохранения</sub>
    </td>
  </tr>
</table>

## Установка

Требуются **macOS 15.0+**, **Xcode 16+** и **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`).

```bash
git clone https://github.com/ananevego/mbs.git
cd mbs
zsh scripts/install_app.sh
```

Скрипт сгенерирует иконку, создаст `MBS.xcodeproj`, прогонит юнит-тесты (`MBSTests`), соберёт Release-версию и установит её в `/Applications/MBS.app`.

После установки запускайте через **Spotlight (`⌘Space` → `MBS`)** или папку **Программы**. При первом запуске выдайте разрешения на запись экрана/системного звука и микрофон (и на камеру при включении превью).

## Горячие клавиши

Глобальные сочетания работают через Carbon `EventHotKey` и не требуют прав *Accessibility*.

| Действие | Сочетание |
|---|---|
| Начать / остановить запись | `⌘⇧9` |
| Пауза / продолжить | `⌘⇧8` |
| Выключить / включить микрофон | `⌘⇧M` |

## Архитектура

```text
MBS/
├── Core/        # Общие контракты, модели настроек, PauseTimeMapper, логирование
├── Capture/     # ScreenCaptureKit, CoreAudio Process Tap, микрофон, веб-камера
├── Audio/       # RingBuffer, AudioResampler, AudioPipelineCoordinator, DeviceMonitor
├── Compositor/  # CVPixelBufferPool и Metal-композитор (zero-copy NV12)
├── Encoder/     # HardwareVideoEncoder (VideoToolbox) и фоновый VideoCompressor
├── Output/      # MediaMuxer (AVAssetWriter) и RecordingSessionCoordinator
├── Settings/    # SettingsStore, RecordingsHistoryStore, SettingsView
├── Hotkeys/     # Глобальные шорткаты Carbon EventHotKey
└── UI/          # Окно/поповер, FloatingControlHUD, CameraPreview, AreaSelection, History
```

Подробная техническая спецификация — в [`TECHNICAL_DESIGN.md`](TECHNICAL_DESIGN.md).
