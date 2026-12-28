import CoreAudio
import AudioToolbox

struct AudioDevice: Identifiable, Hashable { let id: AudioDeviceID; let name: String }

final class AudioControl: ObservableObject {
    static let shared = AudioControl()
    @Published var outputs: [AudioDevice] = []
    @Published var current: AudioDeviceID = 0
    @Published var volume: Double = 0
    @Published var micMuted = false
    private var savedMicVolume: Float32 = 0.7

    private func addr(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private func getProp<T>(_ o: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: T) -> T? {
        var a = a, v = v, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &size, &v) == noErr ? v : nil
    }
    @discardableResult
    private func setProp<T>(_ o: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: T) -> Bool {
        var a = a, v = v, ok = DarwinBoolean(false)
        guard AudioObjectHasProperty(o, &a), AudioObjectIsPropertySettable(o, &a, &ok) == noErr, ok.boolValue else { return false }
        return AudioObjectSetPropertyData(o, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v) == noErr
    }
    private let sys = AudioObjectID(kAudioObjectSystemObject)
    private var input: AudioDeviceID { getProp(sys, addr(kAudioHardwarePropertyDefaultInputDevice), AudioDeviceID(0)) ?? 0 }
    private var volAddr: AudioObjectPropertyAddress { addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput) }
    private var micMuteAddr: AudioObjectPropertyAddress { addr(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput) }
    private var micVolAddr: AudioObjectPropertyAddress { addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeInput) }

    func refresh() {
        var a = addr(kAudioHardwarePropertyDevices), size: UInt32 = 0
        AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids)
        outputs = ids.compactMap { id in
            var s = addr(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput), n: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr, n > 0 else { return nil }
            var na = addr(kAudioObjectPropertyName), name: Unmanaged<CFString>?
            var ns = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &na, 0, nil, &ns, &name) == noErr, let nm = name else { return nil }
            return AudioDevice(id: id, name: nm.takeRetainedValue() as String)
        }
        current = getProp(sys, addr(kAudioHardwarePropertyDefaultOutputDevice), AudioDeviceID(0)) ?? 0
        volume = Double(getProp(current, volAddr, Float32(0)) ?? 0)
        micMuted = readMuted()
    }
    private func readMuted() -> Bool {
        if (getProp(input, micMuteAddr, UInt32(0)) ?? 0) == 1 { return true }
        if let v = getProp(input, micVolAddr, Float32(1)) { return v == 0 }
        return false
    }
    func select(_ id: AudioDeviceID) { setProp(sys, addr(kAudioHardwarePropertyDefaultOutputDevice), id); refresh() }
    func setVolume(_ v: Double) { volume = v; setProp(current, volAddr, Float32(v)) }
    func toggleMic() {
        let mute = !readMuted(), dev = input
        if mute, let v = getProp(dev, micVolAddr, Float32(0)), v > 0 { savedMicVolume = v }
        setProp(dev, micMuteAddr, UInt32(mute ? 1 : 0))
        setProp(dev, micVolAddr, mute ? Float32(0) : savedMicVolume)
        micMuted = readMuted()
        if micMuted != mute { HUD.show("Этот микрофон не даёт собой управлять") }
        else { HUD.show(mute ? "Микрофон выключен" : "Микрофон включён") }
    }
}
