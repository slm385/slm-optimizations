// The engine of the Mac version. No windows in here, so the tests can run everything on fake folders.
import Foundation
import Darwin

// English is the source; Dutch comes from the table in Words.swift.
enum L {
    static var dutch = Locale.preferredLanguages.first?.hasPrefix("nl") ?? false
    static func t(_ text: String) -> String { dutch ? (Words.dutch[text] ?? text) : text }
}

enum Format {
    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

@discardableResult
func runTool(_ path: String, _ arguments: [String]) -> (code: Int32, output: String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return (-1, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

struct Problem: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

// ------------------------------------------------------------ Cleaning

struct CleanTarget: Identifiable {
    let id: String, name: String, detail: String
    let folder: URL
    let days: Double          // only files that were not changed for this long
    let defaultOn: Bool
    var skipsApps = false     // leave the folders of macOS itself and of open apps alone
}

struct CleanResult: Equatable {
    var bytes: Int64 = 0, files = 0, skipped = 0
}

enum Cleaner {
    static func targets(home: URL) -> [CleanTarget] {
        let library = home.appendingPathComponent("Library")
        return [
            CleanTarget(id: "caches", name: "App caches", detail: "Temporary files of apps, older than 3 days. Open apps are skipped; passwords and logins stay.", folder: library.appendingPathComponent("Caches"), days: 3, defaultOn: true, skipsApps: true),
            CleanTarget(id: "logs", name: "Old logs", detail: "Reports from apps and crashes, older than 7 days", folder: library.appendingPathComponent("Logs"), days: 7, defaultOn: true),
            CleanTarget(id: "xcode", name: "Xcode leftovers", detail: "Build files; Xcode makes them again", folder: library.appendingPathComponent("Developer/Xcode/DerivedData"), days: 0, defaultOn: false),
            CleanTarget(id: "trash", name: "Trash", detail: "Empties it for good; this can't be undone", folder: home.appendingPathComponent(".Trash"), days: 0, defaultOn: false)
        ].filter { FileManager.default.fileExists(atPath: $0.folder.path) }
    }

    // Folder names in Caches that belong to an open app, by bundle id, maker ("Google") or name.
    static func isBusy(_ folder: String, open: [String]) -> Bool {
        let name = folder.lowercased()
        if name.hasPrefix("com.apple.") || name == "cloudkit" || name == "familycircle" { return true }
        for app in open {
            let id = app.lowercased(), parts = id.split(separator: ".")
            if name == id || name.hasPrefix(id + ".") { return true }
            if parts.count > 2, name == String(parts[1]) || name == String(parts[parts.count - 1]) { return true }
        }
        return false
    }

    // The enumerator never follows links, so nothing outside the folder is touched.
    static func run(_ target: CleanTarget, delete: Bool, open: [String], now: Date = Date()) -> CleanResult {
        var result = CleanResult()
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .totalFileAllocatedSizeKey]
        if (try? target.folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return result }
        guard let walk = files.enumerator(at: target.folder, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }) else { return result }
        for case let file as URL in walk {
            guard let about = try? file.resourceValues(forKeys: keys) else { continue }
            if walk.level == 1, target.skipsApps, isBusy(file.lastPathComponent, open: open) {
                if about.isDirectory == true { walk.skipDescendants() }
                continue
            }
            guard about.isRegularFile == true, about.isSymbolicLink != true else { continue }
            guard let changed = about.contentModificationDate, now.timeIntervalSince(changed) >= target.days * 86400 else { continue }
            let size = Int64(about.totalFileAllocatedSize ?? 0)
            if delete {
                do { try files.removeItem(at: file) } catch { result.skipped += 1; continue }
            }
            result.bytes += size
            result.files += 1
        }
        return result
    }
}

// ------------------------------------------------------------ Large files

struct BigFile: Identifiable, Equatable {
    let url: URL
    let bytes: Int64
    var id: String { url.path }
}

enum BigFiles {
    // Only looks. The Library belongs to apps and photo libraries count as one thing, so neither is opened.
    static func scan(_ root: URL, atLeast: Int64 = 50_000_000, most: Int = 60, stop: () -> Bool = { false }) -> [BigFile] {
        var found: [BigFile] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsPackageDescendants], errorHandler: { _, _ in true }) else { return [] }
        for case let file as URL in walk {
            if stop() { break }
            if walk.level == 1 && file.lastPathComponent == "Library" { walk.skipDescendants(); continue }
            guard let about = try? file.resourceValues(forKeys: keys), about.isRegularFile == true else { continue }
            let size = Int64(about.totalFileAllocatedSize ?? 0)
            if size >= atLeast { found.append(BigFile(url: file, bytes: size)) }
        }
        return Array(found.sorted { $0.bytes > $1.bytes }.prefix(most))
    }
}

// ------------------------------------------------------------ Meters

final class Meters {
    private var last: (busy: UInt64, all: UInt64)?

    // Percentage since the previous call.
    func cpu() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let answer = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard answer == KERN_SUCCESS else { return 0 }
        let busy = UInt64(info.cpu_ticks.0) + UInt64(info.cpu_ticks.1) + UInt64(info.cpu_ticks.3), all = busy + UInt64(info.cpu_ticks.2)
        defer { last = (busy, all) }
        guard let before = last, all > before.all, busy >= before.busy else { return 0 }
        return 100 * Double(busy - before.busy) / Double(all - before.all)
    }

    // Counts like "Memory used" in Activity Monitor.
    static func memory() -> (used: Int64, total: Int64) {
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let answer = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard answer == KERN_SUCCESS else { return (0, total) }
        let pages = Int64(info.internal_page_count) - Int64(info.purgeable_count) + Int64(info.wire_count) + Int64(info.compressor_page_count)
        return (min(total, max(0, pages * Int64(getpagesize()))), total)
    }

    static func disk(_ path: String = "/") -> (free: Int64, total: Int64) {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let about = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys) else { return (0, 0) }
        return (about.volumeAvailableCapacityForImportantUsage ?? 0, Int64(about.volumeTotalCapacity ?? 0))
    }
}

struct AppMemory: Identifiable, Equatable {
    let name: String
    var app: String?   // path of the .app, if it is one
    var bytes: Int64, count: Int
    var id: String { app ?? name }
}

enum Processes {
    static func top(_ most: Int = 12) -> [AppMemory] { group(runTool("/bin/ps", ["-axo", "rss=,comm="]).output, most) }

    // Helpers inside an app count for that app.
    static func group(_ listing: String, _ most: Int) -> [AppMemory] {
        var found: [String: AppMemory] = [:]
        for line in listing.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, let kilobytes = Int64(parts[0]) else { continue }
            let path = parts[1].trimmingCharacters(in: .whitespaces)
            var app: String?
            if let end = path.range(of: ".app/") { app = String(path[..<end.lowerBound]) + ".app" }
            let name = ((app ?? path) as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
            var item = found[app ?? name] ?? AppMemory(name: name, app: app, bytes: 0, count: 0)
            item.bytes += kilobytes * 1024
            item.count += 1
            found[app ?? name] = item
        }
        return Array(found.values.sorted { $0.bytes > $1.bytes }.prefix(most))
    }
}

// ------------------------------------------------------------ Startup

struct StartupItem: Identifiable, Equatable {
    let label: String, program: String
    let shared: Bool   // for every user of this Mac; only macOS settings can change it
    var on: Bool
    var id: String { label + (shared ? "*" : "") }
    var name: String { program.contains(".app/") ? Processes.group("1 " + program, 1).first?.name ?? label : label }
}

enum Startup {
    static func list(folders: [(URL, Bool)], disabled: String) -> [StartupItem] {
        let off = parse(disabled)
        var items: [StartupItem] = []
        for (folder, shared) in folders {
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: file), let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                      let label = plist["Label"] as? String, !label.hasPrefix("com.apple.") else { continue }
                let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first ?? ""
                items.append(StartupItem(label: label, program: program, shared: shared, on: !(off[label] ?? (plist["Disabled"] as? Bool ?? false))))
            }
        }
        return items.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    // launchctl writes "label" => disabled, or => true on older versions.
    static func parse(_ text: String) -> [String: Bool] {
        var off: [String: Bool] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.components(separatedBy: "\" => ")
            guard parts.count == 2, let quote = parts[0].firstIndex(of: "\"") else { continue }
            let state = parts[1].trimmingCharacters(in: .whitespaces)
            off[String(parts[0][parts[0].index(after: quote)...])] = state == "disabled" || state == "true"
        }
        return off
    }

    static func load() -> [StartupItem] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return list(folders: [(home.appendingPathComponent("Library/LaunchAgents"), false), (URL(fileURLWithPath: "/Library/LaunchAgents"), true)],
                    disabled: runTool("/bin/launchctl", ["print-disabled", "gui/\(getuid())"]).output)
    }

    // Counts from the next login. Nothing is deleted and nothing that is running gets stopped.
    static func set(_ item: StartupItem, on: Bool) throws {
        if item.shared { throw Problem(text: L.t("This item is for every user of the Mac. Change it in System Settings, under Login Items.")) }
        if runTool("/bin/launchctl", [on ? "enable" : "disable", "gui/\(getuid())/\(item.label)"]).code != 0 { throw Problem(text: L.t("macOS refused this change.")) }
    }
}

// ------------------------------------------------------------ Tweaks

struct Tweak: Identifiable {
    let id: String, name: String, detail: String
    let domain: String, key: String   // domain "" = for all apps
    let value: Any
    let advised: Bool
    var restart: String?              // the part of macOS that has to start again
}

final class Tweaks {
    static let all = [
        Tweak(id: "windows", name: "Windows open without animation", detail: "New windows are there at once", domain: "", key: "NSAutomaticWindowAnimationsEnabled", value: false, advised: true),
        Tweak(id: "resize", name: "Dialogs drop down faster", detail: "Save and open dialogs no longer slide slowly", domain: "", key: "NSWindowResizeTime", value: 0.001, advised: true),
        Tweak(id: "mission", name: "Faster Mission Control", detail: "The overview of all windows opens faster", domain: "com.apple.dock", key: "expose-animation-duration", value: 0.12, advised: true, restart: "Dock"),
        Tweak(id: "launch", name: "No bouncing icons", detail: "Apps start without jumping up and down in the Dock", domain: "com.apple.dock", key: "launchanim", value: false, advised: false, restart: "Dock"),
        Tweak(id: "dock", name: "Dock appears at once", detail: "Only matters if you hide the Dock automatically", domain: "com.apple.dock", key: "autohide-delay", value: 0.0, advised: false, restart: "Dock"),
        Tweak(id: "mouse", name: "Mouse acceleration off", detail: "Your mouse always moves equally far; good for shooters. Counts after you log in again", domain: "", key: "com.apple.mouse.linear", value: true, advised: false),
        Tweak(id: "keys", name: "Holding a key repeats it", detail: "Instead of the menu with accents such as é", domain: "", key: "ApplePressAndHoldEnabled", value: false, advised: false)
    ]

    let file: URL
    var restart: (String) -> Void = { runTool("/usr/bin/killall", [$0]) }
    init(file: URL) { self.file = file }

    private func domain(_ t: Tweak) -> CFString { t.domain.isEmpty ? kCFPreferencesAnyApplication : t.domain as CFString }
    func current(_ t: Tweak) -> Any? { CFPreferencesCopyValue(t.key as CFString, domain(t), kCFPreferencesCurrentUser, kCFPreferencesAnyHost) }
    private func write(_ t: Tweak, _ value: Any?) throws {
        CFPreferencesSetValue(t.key as CFString, value as AnyObject?, domain(t), kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        if !CFPreferencesSynchronize(domain(t), kCFPreferencesCurrentUser, kCFPreferencesAnyHost) { throw Problem(text: L.t("macOS refused this change.")) }
    }

    func isOn(_ t: Tweak) -> Bool { (current(t) as? NSNumber) == (t.value as? NSNumber) }

    // The old values, written down before anything changes. An empty list means the setting did not exist.
    private func backup() -> [String: [Any]] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: [Any]] ?? [:]
    }
    private func save(_ old: [String: [Any]]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: old, format: .xml, options: 0).write(to: file, options: .atomic)
    }

    var canRestore: Bool { !backup().isEmpty }

    func set(_ tweaks: [Tweak], on: Bool) throws {
        var old = backup(), again = Set<String>()
        for t in tweaks where isOn(t) != on {
            if on {
                old[t.id] = old[t.id] ?? (current(t).map { [$0] } ?? [])
                try save(old)
                try write(t, t.value)
            } else {
                try write(t, old[t.id]?.first)
                old[t.id] = nil
                try save(old)
            }
            if let part = t.restart { again.insert(part) }
        }
        again.forEach(restart)
    }
}

// ------------------------------------------------------------ Minecraft

struct OptionChange: Equatable {
    let key: String, old: String, new: String, text: String
}

struct MinecraftGame: Identifiable {
    let name: String, launcher: String
    let options: URL
    var changes: [OptionChange] = []
    var canRestore = false
    var id: String { options.path }
}

final class Minecraft {
    let support: URL, documents: URL, state: URL
    var isRunning: () -> Bool = {
        runTool("/bin/ps", ["-axo", "command="]).output.split(separator: "\n").contains { let l = $0.lowercased(); return l.contains("java") && l.contains("minecraft") }
    }

    init(support: URL, documents: URL, state: URL) { self.support = support; self.documents = documents; self.state = state }

    func list() -> [MinecraftGame] {
        var found: [MinecraftGame] = []
        func add(_ launcher: String, _ name: String, _ folder: URL) {
            let options = folder.appendingPathComponent("options.txt")
            guard let data = try? Data(contentsOf: options) else { return } // never started: nothing to set
            found.append(MinecraftGame(name: name, launcher: launcher, options: options, changes: Self.plan(Self.read(data)), canRestore: FileManager.default.fileExists(atPath: backup(options).path)))
        }
        func each(_ root: URL, _ body: (URL) -> Void) {
            for folder in ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path < $1.path }) { body(folder) }
        }
        add("Minecraft Launcher", "Minecraft", support.appendingPathComponent("minecraft"))
        each(support.appendingPathComponent("ModrinthApp/profiles")) { add("Modrinth", $0.lastPathComponent, $0) }
        each(documents.appendingPathComponent("curseforge/minecraft/Instances")) { add("CurseForge", $0.lastPathComponent, $0) }
        each(support.appendingPathComponent("PrismLauncher/instances")) { folder in
            let plain = folder.appendingPathComponent("minecraft")
            add("Prism", folder.lastPathComponent, FileManager.default.fileExists(atPath: plain.path) ? plain : folder.appendingPathComponent(".minecraft"))
        }
        return found
    }

    // Works on bytes, so every other byte of the file stays the same, line endings included.
    private static func lines(_ data: Data) -> [(key: String, value: String, start: Int, end: Int)] {
        let bytes = [UInt8](data)
        var found: [(String, String, Int, Int)] = [], start = 0
        while start < bytes.count {
            let next = bytes[start...].firstIndex(of: 10) ?? bytes.count
            let end = next > start && bytes[next - 1] == 13 ? next - 1 : next
            if let colon = bytes[start..<end].firstIndex(of: 58) {
                found.append((String(decoding: bytes[start..<colon], as: UTF8.self), String(decoding: bytes[(colon + 1)..<end], as: UTF8.self), colon + 1, end))
            }
            start = next + 1
        }
        return found
    }
    static func read(_ data: Data) -> [String: String] { Dictionary(lines(data).map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first }) }
    static func write(_ data: Data, _ values: [String: String]) -> Data {
        let bytes = [UInt8](data)
        var result: [UInt8] = [], from = 0, done = Set<String>()
        for line in lines(data) {
            guard let value = values[line.key], done.insert(line.key).inserted else { continue }
            result += bytes[from..<line.start]
            result += Array(value.utf8)
            from = line.end
        }
        return Data(result + bytes[from...])
    }

    // The same choices as the Windows version.
    static func plan(_ now: [String: String]) -> [OptionChange] {
        var changes: [OptionChange] = []
        func want(_ key: String, _ text: String, _ better: (String) -> String?) {
            guard let old = now[key] else { return }
            let bare = old.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard let value = better(bare), value != bare else { return }
            changes.append(OptionChange(key: key, old: old, new: old.hasPrefix("\"") ? "\"\(value)\"" : value, text: L.t(text)))
        }
        func most(_ key: String, _ limit: Int, _ text: String) { want(key, text) { (Double($0) ?? 0) > Double(limit) ? String(limit) : nil } }
        func off(_ key: String, _ text: String) { want(key, text) { $0 == "true" ? "false" : nil } }
        most("renderDistance", 12, "view distance 12")
        most("simulationDistance", 8, "simulation 8")
        off("enableVsync", "VSync off")
        want("maxFps", "no fps limit") { let n = Double($0) ?? 0; return n > 0 && n < 260 ? "260" : nil }
        want("graphicsMode", "fast graphics") { $0 == "1" || $0 == "2" ? "0" : nil }
        off("fancyGraphics", "fast graphics")
        most("biomeBlendRadius", 1, "less colour blending")
        off("entityShadows", "mob shadows off")
        off("renderClouds", "clouds off")
        if !changes.isEmpty { want("graphicsPreset", "own graphics preset") { $0 != "custom" ? "custom" : nil } }
        return changes
    }

    private func backup(_ options: URL) -> URL {
        var hash: UInt64 = 14695981039346656037
        for byte in options.path.lowercased().utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return state.appendingPathComponent(String(hash, radix: 16) + ".plist")
    }
    private func saved(_ options: URL) -> [String: [String]] {
        guard let data = try? Data(contentsOf: backup(options)) else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: [String]] ?? [:]
    }
    private func check() throws {
        if isRunning() { throw Problem(text: L.t("Quit Minecraft completely first. The game writes its own settings when it stops.")) }
    }

    func apply(_ game: MinecraftGame) throws {
        try check()
        let data = try Data(contentsOf: game.options), changes = Self.plan(Self.read(data))
        if changes.isEmpty { return }
        // Write down first, then change. An earlier old value stays the real old value.
        var old = saved(game.options)
        for c in changes { old[c.key] = [old[c.key]?.first ?? c.old, c.new] }
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: old, format: .xml, options: 0).write(to: backup(game.options), options: .atomic)
        try Self.write(data, Dictionary(uniqueKeysWithValues: changes.map { ($0.key, $0.new) })).write(to: game.options)
    }

    func restore(_ game: MinecraftGame) throws {
        try check()
        let data = try Data(contentsOf: game.options), now = Self.read(data)
        // What you changed yourself afterwards stays.
        let back = saved(game.options).filter { $0.value.count == 2 && now[$0.key] == $0.value[1] }.mapValues { $0[0] }
        try Self.write(data, back).write(to: game.options)
        try FileManager.default.removeItem(at: backup(game.options))
    }
}

// ------------------------------------------------------------ Updates

enum Updates {
    static let page = URL(string: "https://github.com/slm385/slm-optimizations/releases/latest")!
    static let info = URL(string: "https://github.com/slm385/slm-optimizations/releases/latest/download/mac-update.txt")!

    static func isNewer(_ text: String, than mine: String) -> String? {
        guard let line = text.split(whereSeparator: { $0.isNewline }).first(where: { $0.hasPrefix("version=") }) else { return nil }
        let version = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
        guard version.range(of: "^[0-9]+(\\.[0-9]+){1,3}$", options: .regularExpression) != nil else { return nil }
        return version.compare(mine, options: .numeric) == .orderedDescending ? version : nil
    }
}
