// audio-lock: keeps macOS on the microphone and speaker you choose.
// It also stops macOS from using a Bluetooth speaker or headset as the mic: when a Bluetooth mic is in use, Bluetooth
// audio drops to a low-quality call mode and everything sounds muffled.
import CoreAudio
import Foundation

let label = "local.audio-lock"
let home = FileManager.default.homeDirectoryForCurrentUser
let plistURL = home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
let logURL = home.appendingPathComponent("Library/Logs/audio-lock.log")
let system = AudioObjectID(kAudioObjectSystemObject)

// MARK: CoreAudio

func address(_ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func number<T: Numeric>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ zero: T) -> T {
    var a = address(selector), value = zero, size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) }
    return status == noErr ? value : zero
}

enum Kind: String {
    case mic, speaker
    var selector: AudioObjectPropertySelector {
        self == .mic ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }
    var scope: AudioObjectPropertyScope { self == .mic ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput }
}

struct Device {
    let id: AudioObjectID
    var name: String {
        var a = address(kAudioObjectPropertyName), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, let value else { return "Unknown" }
        return value.takeRetainedValue() as String
    }
    var transport: UInt32 { number(id, kAudioDevicePropertyTransportType, UInt32(0)) }
    var sampleRate: Double { number(id, kAudioDevicePropertyNominalSampleRate, Double(0)) }
    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
    var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    var isWired: Bool { isBuiltIn || transport == kAudioDeviceTransportTypeUSB }
    func isA(_ kind: Kind) -> Bool {
        var a = address(kAudioDevicePropertyStreams, kind.scope), size = UInt32(0)
        return AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr && size > 0
    }
}

func devices(_ kind: Kind) -> [Device] {
    var a = address(kAudioHardwarePropertyDevices), size = UInt32(0)
    guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.map(Device.init).filter { $0.isA(kind) }
}

func current(_ kind: Kind) -> Device? {
    let id = number(system, kind.selector, AudioObjectID(0))
    return id == 0 ? nil : Device(id: id)
}

func select(_ device: Device, _ kind: Kind) -> Bool {
    var a = address(kind.selector), id = device.id
    return AudioObjectSetPropertyData(system, &a, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id) == noErr
}

// MARK: Commands

func say(_ text: String) {
    print("\(Date().formatted(date: .numeric, time: .standard))  \(text)")
    fflush(stdout)
}

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

/// The devices to stay on, by full name. nil: not locked.
struct Choice {
    var mic: String?
    var speaker: String?

    init(_ arguments: [String]) {
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            guard let value = rest.popFirst() else { fail(usage) }
            switch flag {
            case "--mic": mic = value
            case "--speaker": speaker = value
            default: fail(usage)
            }
        }
    }

    var arguments: [String] { (mic.map { ["--mic", $0] } ?? []) + (speaker.map { ["--speaker", $0] } ?? []) }

    /// Turns part of a name into the full name of one connected device, or stops with an explanation.
    mutating func resolve() {
        mic = mic.map { pick(.mic, $0).name }
        speaker = speaker.map { pick(.speaker, $0).name }
    }
}

func pick(_ kind: Kind, _ text: String) -> Device {
    let all = devices(kind)
    if let exact = all.first(where: { $0.name == text }) { return exact }
    let found = all.filter { $0.name.localizedCaseInsensitiveContains(text) }
    guard let first = found.first, !text.isEmpty else { fail("No connected \(kind.rawValue) matches \"\(text)\"") }
    let names = Set(found.map(\.name)).sorted()
    if names.count > 1 { fail("\"\(text)\" matches more than one \(kind.rawValue): \(names.joined(separator: ", "))") }
    return first
}

func change(_ kind: Kind, from old: Device, to new: Device) {
    let word = kind.rawValue.capitalized
    say(select(new, kind) ? "\(word) switched from \(old.name) to \(new.name)" : "\(word) could not switch to \(new.name)")
}

var lastMic: AudioObjectID = 0

/// A named device is used whenever it is connected. Without one, only a Bluetooth mic is replaced.
func enforce(_ choice: Choice) {
    for (kind, name) in [(Kind.speaker, choice.speaker), (.mic, choice.mic)] {
        guard let now = current(kind) else { continue }
        if let name, let locked = devices(kind).first(where: { $0.name == name }) {
            if now.name != name { change(kind, from: now, to: locked) }
        } else if kind == .mic {
            guard now.isBluetooth else { lastMic = now.id; continue }
            let mics = devices(.mic).filter { !$0.isBluetooth }
            let next = mics.first { $0.id == lastMic } ?? mics.first(where: \.isBuiltIn) ?? mics.first(where: \.isWired)
            if let next { change(.mic, from: now, to: next) } else { say("\(now.name) is the only mic available") }
        }
    }
}

func run(_ choice: Choice) -> Never {
    say("Watching audio devices")
    enforce(choice)
    for selector in [Kind.mic.selector, Kind.speaker.selector, kAudioHardwarePropertyDevices] {
        var a = address(selector)
        let status = AudioObjectAddPropertyListenerBlock(system, &a, .main) { _, _ in enforce(choice) }
        if status != noErr { fail("Could not watch audio devices (error \(status))") }
    }
    dispatchMain()
}

@discardableResult
func launchctl(_ arguments: String...) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = arguments
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

func isOn() -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = ["print", "gui/\(getuid())/\(label)"]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

func turnOff() {
    launchctl("bootout", "gui/\(getuid())/\(label)")
    for _ in 0..<20 where isOn() { usleep(100_000) }
    try? FileManager.default.removeItem(at: plistURL)
}

func turnOn(_ choice: Choice) {
    guard var program = Bundle.main.executableURL?.resolvingSymlinksInPath().path else {
        fail("Could not find the audio-lock program")
    }
    // Homebrew installs each version in its own folder. This path stays the same after an upgrade.
    program = program.replacingOccurrences(of: "/Cellar/audio-lock/[^/]+/", with: "/opt/audio-lock/",
                                           options: .regularExpression)
    turnOff()
    let job: [String: Any] = [
        "Label": label, "ProgramArguments": [program, "run"] + choice.arguments,
        "RunAtLoad": true, "KeepAlive": true,
        "StandardOutPath": logURL.path, "StandardErrorPath": logURL.path,
    ]
    do {
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: plistURL)
    } catch { fail("Could not write \(plistURL.path): \(error.localizedDescription)") }
    guard launchctl("bootstrap", "gui/\(getuid())", plistURL.path) == 0 else { fail("macOS refused to start audio-lock") }
    print("audio-lock is on, and starts by itself when you log in. Turn it off with: audio-lock off")
}

func status() {
    let job = NSDictionary(contentsOf: plistURL)?["ProgramArguments"] as? [String]
    let choice = Choice(Array((job ?? []).dropFirst(2)))
    print("audio-lock: \(isOn() ? "on" : "off")")
    for (kind, title, locked) in [(Kind.mic, "Mics", choice.mic), (.speaker, "Speakers", choice.speaker)] {
        print("\(title)\(locked.map { " (locked to \($0))" } ?? ""):")
        let now = current(kind)
        for d in devices(kind) { print("  \(d.id == now?.id ? "*" : " ") \(d.name)\(d.isBluetooth ? " (Bluetooth)" : "")") }
    }
    if let out = current(.speaker), out.isBluetooth, out.sampleRate > 0, out.sampleRate <= 24_000 {
        print("\(out.name) is in call mode and sounds muffled: an app is using its mic")
    }
}

let usage = """
    Usage:
      audio-lock status                                 show devices, and what is locked
      audio-lock on [--mic <name>] [--speaker <name>]   start now, and at every login
      audio-lock off                                    stop
      audio-lock use [--mic <name>] [--speaker <name>]  switch once, now
    """

let arguments = Array(CommandLine.arguments.dropFirst())
let options = Array(arguments.dropFirst())
switch arguments.first ?? "status" {
case "status": status()
case "run": run(Choice(options))
case "on":
    var choice = Choice(options)
    choice.resolve()
    turnOn(choice)
case "off": turnOff(); print("audio-lock is off")
case "use":
    let choice = Choice(options)
    if choice.arguments.isEmpty { fail(usage) }
    for (kind, name) in [(Kind.mic, choice.mic), (.speaker, choice.speaker)] {
        guard let name else { continue }
        let device = pick(kind, name)
        guard select(device, kind) else { fail("Could not switch to \(device.name)") }
        print("\(kind.rawValue.capitalized) is now \(device.name)")
    }
default: print(usage)
}
