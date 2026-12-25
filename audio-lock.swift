// audio-lock: keeps macOS on the microphone and speaker you choose.
// It also stops macOS from using a Bluetooth speaker or headset as the mic: when a Bluetooth mic is in use, Bluetooth
// audio drops to a low-quality call mode and everything sounds muffled.
import CoreAudio
import SwiftUI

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

/// Returns what went wrong, or nil.
func turnOn(_ choice: Choice) -> String? {
    guard var program = Bundle.main.executableURL?.resolvingSymlinksInPath().path else {
        return "Could not find the audio-lock program"
    }
    if program.contains("/AppTranslocation/") || program.hasPrefix("/Volumes/") {
        return "Move Audio Lock to your Applications folder, then open it again"
    }
    // Homebrew installs each version in its own folder. This path stays the same after an upgrade.
    program = program.replacingOccurrences(of: "/Cellar/audio-lock/[^/]+/", with: "/opt/audio-lock/",
                                           options: .regularExpression)
    turnOff()
    let job: [String: Any] = [
        "Label": label, "ProgramArguments": [program, "run"] + choice.arguments,
        "RunAtLoad": true, "KeepAlive": ["PathState": [program: true]],  // stops by itself if the app is deleted
        "StandardOutPath": logURL.path, "StandardErrorPath": logURL.path,
    ]
    do {
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: plistURL)
    } catch { return "Could not write \(plistURL.path): \(error.localizedDescription)" }
    return launchctl("bootstrap", "gui/\(getuid())", plistURL.path) == 0 ? nil : "macOS refused to start audio-lock"
}

func savedChoice() -> Choice {
    let job = NSDictionary(contentsOf: plistURL)?["ProgramArguments"] as? [String]
    return Choice(Array((job ?? []).dropFirst(2)))
}

/// The speaker in use, if it is a Bluetooth one in call mode.
func muffledSpeaker() -> String? {
    guard let out = current(.speaker), out.isBluetooth, out.sampleRate > 0, out.sampleRate <= 24_000 else { return nil }
    return out.name
}

func status() {
    let choice = savedChoice()
    print("audio-lock: \(isOn() ? "on" : "off")")
    for (kind, title, locked) in [(Kind.mic, "Mics", choice.mic), (.speaker, "Speakers", choice.speaker)] {
        print("\(title)\(locked.map { " (locked to \($0))" } ?? ""):")
        let now = current(kind)
        for d in devices(kind) { print("  \(d.id == now?.id ? "*" : " ") \(d.name)\(d.isBluetooth ? " (Bluetooth)" : "")") }
    }
    if let name = muffledSpeaker() { print("\(name) is in call mode and sounds muffled: an app is using its mic") }
}

// MARK: App window

/// Shows and changes the same settings as the commands. The lock runs on its own, so the window can be closed.
final class Settings: ObservableObject {
    @Published var on = false
    @Published var choice = Choice([])
    @Published var mics: [String] = []
    @Published var speakers: [String] = []
    @Published var muffled: String?
    @Published var problem: String?

    init() {
        refresh()
        for selector in [Kind.mic.selector, Kind.speaker.selector, kAudioHardwarePropertyDevices] {
            var a = address(selector)
            AudioObjectAddPropertyListenerBlock(system, &a, .main) { [weak self] _, _ in self?.refresh() }
        }
    }

    func refresh() {
        on = isOn()
        if on { choice = savedChoice() }  // while off, keep showing the last choice
        mics = names(.mic, choice.mic)
        speakers = names(.speaker, choice.speaker)
        muffled = muffledSpeaker()
    }

    /// Connected devices once each, plus the locked one if it is not connected.
    func names(_ kind: Kind, _ locked: String?) -> [String] {
        var seen = Set<String>()
        let all = devices(kind).map(\.name) + (locked.map { [$0] } ?? [])
        return all.filter { seen.insert($0).inserted }
    }

    func apply(_ new: Choice) {
        problem = turnOn(new)
        refresh()
    }

    func set(on wanted: Bool) {
        if wanted { apply(choice) } else { turnOff(); refresh() }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: Settings

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(settings.on ? "Audio Lock is on" : "Audio Lock is off").font(.title2.weight(.semibold))
                Spacer()
                Toggle("Audio Lock", isOn: Binding(get: { settings.on }, set: { settings.set(on: $0) }))
                    .toggleStyle(.switch).labelsHidden()
            }
            VStack(spacing: 0) {
                row("Microphone", settings.mics, free: "Any, except Bluetooth", \.mic)
                Divider().padding(.horizontal, 16)
                row("Speaker", settings.speakers, free: "Any", \.speaker)
            }
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.05)))
            if let name = settings.muffled {
                note("\(name) sounds muffled because an app is using its mic. End the call and start it again.")
            }
            note(settings.on
                ? "Your Mac stays on these, even after a restart. You can close this window."
                : "Choose a microphone or speaker, and your Mac will stay on it.")
        }
        .padding(24)
        .frame(width: 420)
        .fixedSize()
        .alert("Audio Lock couldn’t turn on", isPresented: Binding(
            get: { settings.problem != nil }, set: { if !$0 { settings.problem = nil } })) {
            Button("OK") {}
        } message: { Text((settings.problem ?? "") + ".") }
    }

    func note(_ text: String) -> some View {
        Text(text).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    func row(_ title: String, _ names: [String], free: String, _ path: WritableKeyPath<Choice, String?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: Binding(
                get: { settings.choice[keyPath: path] ?? "" },
                set: { name in
                    var new = settings.choice
                    new[keyPath: path] = name.isEmpty ? nil : name
                    settings.apply(new)
                })) {
                Text(free).tag("")
                Divider()
                ForEach(names, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(maxWidth: 250, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu(), item = NSMenuItem(), menu = NSMenu()
        menu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        menu.addItem(withTitle: "Quit Audio Lock", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        item.submenu = menu
        bar.addItem(item)
        NSApp.mainMenu = bar

        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(settings: Settings())))
        window.title = "Audio Lock"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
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
if arguments.isEmpty, Bundle.main.bundleIdentifier != nil {
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.run()
}
switch arguments.first ?? "status" {
case "status": status()
case "run": run(Choice(options))
case "on":
    var choice = Choice(options)
    choice.resolve()
    if let problem = turnOn(choice) { fail(problem) }
    print("audio-lock is on, and starts by itself when you log in. Turn it off with: audio-lock off")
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
