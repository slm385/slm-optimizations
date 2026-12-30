// Tests the engine on fake folders and a fake settings domain. Your own files and settings are only read.
import Foundation

@main
enum Tests {
    static var failed = 0
    static func check(_ name: String, _ ok: Bool) { print((ok ? "OK    " : "FAIL  ") + name); if !ok { failed += 1 } }

    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("slm-" + UUID().uuidString).resolvingSymlinksInPath()
        defer { try? files.removeItem(at: root) }
        func put(_ path: String, _ text: String, days: Double = 0) throws -> URL {
            let file = root.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            try files.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400)], ofItemAtPath: file.path)
            return file
        }
        func there(_ file: URL) -> Bool { files.fileExists(atPath: file.path) }
        L.dutch = false

        // Cleaning
        let old = try put("Library/Caches/some.app/a.bin", String(repeating: "x", count: 9000), days: 10), fresh = try put("Library/Caches/some.app/b.bin", "new")
        let apple = try put("Library/Caches/com.apple.Thing/c.bin", "x", days: 10), busy = try put("Library/Caches/Google/Chrome/d.bin", "x", days: 10)
        let outside = try put("Outside/keep.txt", "keep", days: 10), trash = try put(".Trash/t.txt", "x")
        try files.createSymbolicLink(at: root.appendingPathComponent("Library/Caches/some.app/link"), withDestinationURL: outside.deletingLastPathComponent())
        let targets = Cleaner.targets(home: root), caches = targets.first { $0.id == "caches" }!
        check("only folders that exist", targets.map { $0.id } == ["caches", "trash"])
        check("trash is never ticked in advance", targets.first { $0.id == "trash" }?.defaultOn == false)
        let measured = Cleaner.run(caches, delete: false, open: ["com.google.Chrome"])
        check("measuring finds one old file and deletes nothing", measured.files == 1 && measured.bytes >= 9000 && there(old))
        let cleaned = Cleaner.run(caches, delete: true, open: ["com.google.Chrome"])
        check("cleaning removes exactly what was measured", cleaned == measured && !there(old))
        check("new, Apple's, open apps' and linked files stay", there(fresh) && there(apple) && there(busy) && there(outside) && there(trash))
        check("open apps recognised", Cleaner.isBusy("com.spotify.client", open: ["com.spotify.client"]) && Cleaner.isBusy("com.x.app.helper", open: ["com.x.app"]) && !Cleaner.isBusy("com.other", open: ["com.x.app"]))

        // Large files
        let large = try put("Movies/large.bin", String(repeating: "y", count: 300_000))
        _ = try put("Library/large.bin", String(repeating: "y", count: 300_000))
        check("large file found, Library skipped", BigFiles.scan(root, atLeast: 200_000).map { $0.url.lastPathComponent } == [large.lastPathComponent])
        check("searching can be stopped", BigFiles.scan(root, atLeast: 1, stop: { true }).isEmpty)

        // Meters
        let meters = Meters(), memory = Meters.memory(), disk = Meters.disk()
        _ = meters.cpu(); usleep(300_000)
        let cpu = meters.cpu()
        print("      this Mac: cpu \(Int(cpu))%, memory \(Format.size(memory.used)) of \(Format.size(memory.total)), disk \(Format.size(disk.free)) free of \(Format.size(disk.total))")
        check("meters give possible values", (0...100).contains(cpu) && memory.used > 0 && memory.used < memory.total && disk.free > 0 && disk.free <= disk.total)
        let groups = Processes.group("  100 /Applications/A B.app/Contents/MacOS/A B\n 50 /Applications/A B.app/Contents/Frameworks/H.app/Contents/MacOS/H\n 120 /usr/sbin/thing\n", 5)
        check("helpers count for their app", groups.count == 2 && groups[0] == AppMemory(name: "A B", app: "/Applications/A B.app", bytes: 153_600, count: 2) && groups[1].name == "thing")
        check("real list has programs", Processes.top().count > 5)

        // Startup
        let agents = root.appendingPathComponent("Agents")
        try files.createDirectory(at: agents, withIntermediateDirectories: true)
        for (label, program) in [("com.a.helper", "/Applications/Zed.app/Contents/MacOS/zed"), ("com.b.helper", "/usr/local/bin/b"), ("com.apple.secret", "/x")] {
            try PropertyListSerialization.data(fromPropertyList: ["Label": label, "ProgramArguments": [program]], format: .xml, options: 0).write(to: agents.appendingPathComponent(label + ".plist"))
        }
        let items = Startup.list(folders: [(agents, false)], disabled: "disabled services = {\n\t\"com.a.helper\" => disabled\n\t\"com.b.helper\" => enabled\n}")
        check("startup items with their state", items.map { $0.name } == ["com.b.helper", "Zed"] && items.map { $0.on } == [true, false])
        check("older notation understood", Startup.parse("\"a\" => true\n\"b\" => false") == ["a": true, "b": false])
        print("      this Mac: \(Startup.load().count) startup items")

        // Tweaks, in a domain of our own
        let domain = "nl.slm.test." + UUID().uuidString, tweaks = Tweaks(file: root.appendingPathComponent("state/tweaks.plist"))
        var restarted: [String] = []
        tweaks.restart = { restarted.append($0) }
        let a = Tweak(id: "a", name: "", detail: "", domain: domain, key: "speed", value: 0.1, advised: true, restart: "Dock"), b = Tweak(id: "b", name: "", detail: "", domain: domain, key: "flag", value: false, advised: true, restart: "Dock")
        CFPreferencesSetValue("speed" as CFString, 0.7 as NSNumber, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        try tweaks.set([a, b], on: true)
        check("tweaks on, one restart", tweaks.isOn(a) && tweaks.isOn(b) && restarted == ["Dock"] && tweaks.canRestore)
        let again = Tweaks(file: tweaks.file)
        again.restart = { _ in }
        try again.set([a, b], on: false)
        check("exactly back, also after restarting the app", (again.current(a) as? NSNumber) == 0.7 && again.current(b) == nil && !again.canRestore)
        CFPreferencesSetValue("speed" as CFString, nil, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

        // Minecraft
        let text = "version:5136\r\nenableVsync:true\r\ngraphicsPreset:\"fancy\"\r\nmaxFps:120\r\nrenderClouds:\"true\"\r\nrenderDistance:32\r\nlang:nl_nl\r\nresourcePacks:[\"é:x.zip\"]\r\n"
        let options = try put("Support/ModrinthApp/profiles/Test/options.txt", text), low = try put("Support/minecraft/options.txt", "renderDistance:8\nmaxFps:260\n")
        let minecraft = Minecraft(support: root.appendingPathComponent("Support"), documents: root.appendingPathComponent("Documents"), state: root.appendingPathComponent("state/minecraft"))
        var open = true
        minecraft.isRunning = { open }
        func game() -> MinecraftGame { minecraft.list().first { $0.name == "Test" }! }
        check("both versions found, low settings stay low", minecraft.list().count == 2 && minecraft.list().first { $0.name == "Minecraft" }!.changes.isEmpty)
        var refused = false
        do { try minecraft.apply(game()) } catch { refused = true }
        check("game open: nothing changed", refused && (try? Data(contentsOf: options)) == Data(text.utf8))
        open = false
        try minecraft.apply(game())
        let expected = "version:5136\r\nenableVsync:false\r\ngraphicsPreset:\"custom\"\r\nmaxFps:260\r\nrenderClouds:\"false\"\r\nrenderDistance:12\r\nlang:nl_nl\r\nresourcePacks:[\"é:x.zip\"]\r\n"
        check("set to fps, rest untouched", (try? Data(contentsOf: options)) == Data(expected.utf8) && game().changes.isEmpty && game().canRestore)
        try minecraft.restore(game())
        check("back byte for byte", (try? Data(contentsOf: options)) == Data(text.utf8) && !game().canRestore && there(low))
        try minecraft.apply(game())
        try Data(expected.replacingOccurrences(of: "renderDistance:12", with: "renderDistance:10").utf8).write(to: options)
        try minecraft.restore(game())
        check("your own later choice stays", (try? Data(contentsOf: options)) == Data(text.replacingOccurrences(of: "renderDistance:32", with: "renderDistance:10").utf8))

        // Updates
        check("newer version seen", Updates.isNewer("version=1.10.0\n", than: "1.9.0") == "1.10.0" && Updates.isNewer("version=1.9.0", than: "1.9.0") == nil && Updates.isNewer("version=../x", than: "1") == nil && Updates.isNewer("<html>", than: "1") == nil)

        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
