import Foundation
import CoreAudio

/// Monitors CoreAudio default input/output device changes so the pipeline can recover or adapt when headphones/Bluetooth change.
public final class AudioDeviceMonitor: @unchecked Sendable {
    public var onDefaultOutputChanged: (@Sendable () -> Void)?
    public var onDefaultInputChanged: (@Sendable () -> Void)?

    private var isStarted = false
    private let listenerQueue = DispatchQueue(label: "com.mbs.audiodevicemonitor")

    private var outputListenerBlock: AudioObjectPropertyListenerBlock?
    private var inputListenerBlock: AudioObjectPropertyListenerBlock?

    public init() {}

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        var outputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onDefaultOutputChanged?()
        }
        outputListenerBlock = outBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &outputAddress,
            listenerQueue,
            outBlock
        )

        var inputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let inBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onDefaultInputChanged?()
        }
        inputListenerBlock = inBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &inputAddress,
            listenerQueue,
            inBlock
        )
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        if let outBlock = outputListenerBlock {
            var outputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &outputAddress,
                listenerQueue,
                outBlock
            )
            outputListenerBlock = nil
        }

        if let inBlock = inputListenerBlock {
            var inputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &inputAddress,
                listenerQueue,
                inBlock
            )
            inputListenerBlock = nil
        }
    }

    deinit {
        stop()
    }
}
