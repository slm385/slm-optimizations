// The Mac version of SLM Optimizations: same look, but everything it does is made for macOS.
import AppKit
import SwiftUI

enum Look {
    static func rgb(_ hex: UInt32) -> Color { Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
    static let accent = rgb(0xFF8A47), soft = rgb(0x33251E), good = rgb(0x4FD1A1), warn = rgb(0xFFC857), text = rgb(0xF1F3F5), muted = rgb(0xA6AFBA)
    static let panel = rgb(0x1D2127), raised = rgb(0x2A3038), line = rgb(0x2B313A), edge = rgb(0x363E49), back = rgb(0x14171C), side = rgb(0x0F1216)
    static func title(_ size: CGFloat) -> Font { .custom("DIN Alternate", size: size) }
}

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", games = "Minecraft", tweaks = "Optimize", clean = "Clean up", big = "Large files", startup = "Startup", speed = "Performance"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: return "house"
        case .games: return "gamecontroller"
        case .tweaks: return "bolt"
        case .clean: return "trash"
        case .big: return "folder"
        case .startup: return "power"
        case .speed: return "waveform.path.ecg"
        }
    }
    var catSays: String {
        switch self {
        case .overview: return "Hi!"
        case .games: return "Let's play!"
        case .tweaks: return "Turning screws!"
        case .clean: return "Sweep away!"
        case .big: return "If I fits..."
        case .startup: return "5 more minutes..."
        case .speed: return "Run!"
        }
    }
}

// ------------------------------------------------------------ What the app knows

@MainActor
final class Model: ObservableObject {
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let support = home.appendingPathComponent("Library/Application Support")
    private static let state = support.appendingPathComponent("SLM Optimizations")

    @Published var page = Page.overview
    @Published var message: (title: String, text: String)?
    @Published var happy = false
    @Published var cpu = 0.0
    @Published var history = [Double](repeating: 0, count: 60)
    @Published var memory = Meters.memory()
    @Published var disk = Meters.disk()
    @Published var results: [String: CleanResult] = [:]
    @Published var chosen = Set<String>()
    @Published var cleaning = false
    @Published var cleanNote = ""
    @Published var files: [BigFile] = []
    @Published var searching = false
    @Published var searched = false
    @Published var apps: [AppMemory] = []
    @Published var startup: [StartupItem] = []
    @Published var games: [MinecraftGame] = []
    @Published var tweaksOn = Set<String>()
    @Published var tweaksBack = false
    @Published var update: String?

    let targets = Cleaner.targets(home: home)
    private let tweaks = Tweaks(file: state.appendingPathComponent("tweaks.plist"))
    private let minecraft = Minecraft(support: support, documents: home.appendingPathComponent("Documents"), state: state.appendingPathComponent("minecraft"))
    private let meters = Meters()
    private var search: Task<Void, Never>?

    func start() {
        _ = meters.cpu()
        chosen = Set(targets.filter { $0.defaultOn }.map { $0.id })
        loadTweaks()
        loadGames()
        startup = Startup.load()
        measure()
        Task {
            guard let (data, answer) = try? await URLSession.shared.data(from: Updates.info), (answer as? HTTPURLResponse)?.statusCode == 200, data.count < 10_000 else { return }
            update = Updates.isNewer(String(decoding: data, as: UTF8.self), than: Self.version)
        }
    }

    func tick() {
        cpu = meters.cpu()
        history = Array(history.dropFirst()) + [cpu]
        memory = Meters.memory()
        disk = Meters.disk()
    }

    func open(_ next: Page) {
        page = next
        if next == .speed { loadApps() }
        if next == .startup { startup = Startup.load() }
        if next == .tweaks { loadTweaks() }
        if next == .games { loadGames() }
    }

    func celebrate() {
        happy = true
        Task { try? await Task.sleep(nanoseconds: 2_500_000_000); happy = false }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work(); celebrate() } catch { message = (L.t("That didn't work"), error.localizedDescription) }
    }

    // Cleaning
    private var openApps: [String] { NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier } }
    var found: Int64 { results.values.reduce(0) { $0 + $1.bytes } }
    var picked: Int64 { results.filter { chosen.contains($0.key) }.values.reduce(0) { $0 + $1.bytes } }

    func measure() {
        if cleaning { return }
        cleaning = true
        let list = targets, open = openApps
        Task {
            let measured = await Task.detached { Dictionary(uniqueKeysWithValues: list.map { ($0.id, Cleaner.run($0, delete: false, open: open)) }) }.value
            results = measured
            cleaning = false
        }
    }

    func clean() {
        if cleaning { return }
        cleaning = true
        let list = targets.filter { chosen.contains($0.id) }, open = openApps
        Task {
            let done = await Task.detached { list.map { Cleaner.run($0, delete: true, open: open) } }.value
            let bytes = done.reduce(0) { $0 + $1.bytes }, skipped = done.reduce(0) { $0 + $1.skipped }
            cleanNote = Format.size(bytes) + " " + L.t("freed up.") + (skipped > 0 ? " \(skipped) " + L.t("files were in use or protected and were skipped.") : "")
            cleaning = false
            if bytes > 0 { celebrate() }
            measure()
        }
    }

    // Large files
    func find() {
        if let running = search { running.cancel(); return }
        searching = true
        search = Task {
            let work = Task.detached { BigFiles.scan(FileManager.default.homeDirectoryForCurrentUser, stop: { Task.isCancelled }) }
            files = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            searched = true
            searching = false
            search = nil
        }
    }

    // Lists
    func loadApps() { Task { apps = await Task.detached { Processes.top() }.value } }
    func loadGames() { games = minecraft.list() }
    func loadTweaks() { tweaksOn = Set(Tweaks.all.filter { tweaks.isOn($0) }.map { $0.id }); tweaksBack = tweaks.canRestore }

    func set(_ item: StartupItem, _ on: Bool) { attempt { try Startup.set(item, on: on) }; startup = Startup.load() }
    func set(_ list: [Tweak], _ on: Bool) { attempt { try tweaks.set(list, on: on) }; loadTweaks() }
    func undoTweaks() { set(Tweaks.all.filter { tweaksOn.contains($0.id) }, false) }
    func change(_ game: MinecraftGame) { attempt { if game.changes.isEmpty { try minecraft.restore(game) } else { try minecraft.apply(game) } }; loadGames() }

    // Asks the app to quit, just like Command-Q, so it can still ask to save your work.
    func running(_ app: AppMemory) -> NSRunningApplication? {
        guard let path = app.app else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && $0.bundleURL?.path == path && $0.bundleIdentifier != "com.apple.finder" && $0 != NSRunningApplication.current }
    }
    func quit(_ app: AppMemory) {
        running(app)?.terminate()
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); loadApps() }
    }
}

// ------------------------------------------------------------ Building blocks

struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }.frame(maxWidth: .infinity).background(Look.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(LinearGradient(colors: [Look.edge, Look.line], startPoint: .top, endPoint: .bottom)))
    }
}

struct Row<Left: View, Right: View>: View {
    let title: String, detail: String
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right
    @State private var over = false
    var body: some View {
        HStack(spacing: 14) {
            left
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold).foregroundColor(Look.text).lineLimit(1)
                if !detail.isEmpty { Text(detail).foregroundColor(Look.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            right
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Look.rgb(0x262C35)).padding(5).opacity(over ? 1 : 0))
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(.easeOut(duration: inside ? 0.1 : 0.3)) { over = inside } }
    }
}

struct Rule: View { var body: some View { Rectangle().fill(Look.line).frame(height: 1) } }

struct Bar: View {
    let part: Double
    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(Look.raised)
                Capsule().fill(LinearGradient(colors: [Look.accent, Look.rgb(0xFFB88E)], startPoint: .leading, endPoint: .trailing)).frame(width: space.size.width * min(1, max(0, part)))
            }
        }
        .frame(height: 6).animation(.easeOut(duration: 0.5), value: part)
    }
}

struct Press: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.fontWeight(.semibold).lineLimit(1).fixedSize().padding(.horizontal, 16).padding(.vertical, 9)
            .foregroundColor(primary ? Look.side : Look.text).background(primary ? Look.accent : Look.raised, in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? 1 : 0.45).scaleEffect(configuration.isPressed ? 0.94 : 1).animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct Pill: View {
    let text: String, strong: Bool
    var body: some View {
        Text(text).font(.system(size: 11)).padding(.horizontal, 9).padding(.vertical, 3).fixedSize()
            .foregroundColor(strong ? Look.accent : Look.muted).background(strong ? Look.soft : Look.raised, in: Capsule())
    }
}

struct Tile: View {
    let title: String, value: String, part: Double?
    var graph: [Double] = []
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).foregroundColor(Look.muted)
                Text(value).font(Look.title(24)).foregroundColor(Look.text).lineLimit(1).minimumScaleFactor(0.7)
                if let part = part { Bar(part: part).padding(.top, 6) } else { Graph(values: graph).frame(height: 18) }
            }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading).background(Look.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(over ? Look.accent : Look.line)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).offset(y: over ? -3 : 0).onHover { inside in withAnimation(.easeOut(duration: 0.18)) { over = inside } }
    }
}

struct Graph: View {
    let values: [Double]
    var body: some View {
        GeometryReader { space in
            Path { path in
                for (i, v) in values.enumerated() {
                    let point = CGPoint(x: space.size.width * Double(i) / Double(max(1, values.count - 1)), y: space.size.height * (1 - min(100, v) / 100))
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            .stroke(Look.accent, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        }
    }
}

struct Gauge: View {
    let part: Double, label: String, color: Color
    var body: some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(Look.raised, style: StrokeStyle(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: 0.75 * part).stroke(color, style: StrokeStyle(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(135)).animation(.easeOut(duration: 0.8), value: part)
            Text(label).font(Look.title(30)).foregroundColor(Look.text)
        }
    }
}

struct AppIcon: View {
    let path: String?
    var body: some View {
        if let path = path, FileManager.default.fileExists(atPath: path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 30, height: 30)
        } else {
            Image(systemName: "doc").font(.system(size: 18)).foregroundColor(Look.muted).frame(width: 30, height: 30)
        }
    }
}

struct Heading: View {
    let title: String, text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L.t(title)).font(Look.title(30)).foregroundColor(Look.text)
            Text(L.t(text)).foregroundColor(Look.muted).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Parts of a page come in one after another.
struct Arrive: ViewModifier {
    let order: Int
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var here = false
    func body(content: Content) -> some View {
        content.opacity(here || calm ? 1 : 0).offset(y: here || calm ? 0 : 18)
            .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.8).delay(Double(order) * 0.05)) { here = true } }
    }
}
extension View { func arrive(_ order: Int) -> some View { modifier(Arrive(order: order)) } }

// ------------------------------------------------------------ Pages

struct Overview: View {
    @ObservedObject var m: Model
    private var checks: [(ok: Bool, title: String, text: String, page: Page)] {
        let advised = Tweaks.all.filter { $0.advised && !m.tweaksOn.contains($0.id) }.count, slow = m.games.filter { !$0.changes.isEmpty }.count
        return [
            (m.disk.total == 0 || Double(m.disk.free) / Double(m.disk.total) > 0.1, "Your disk is almost full", "A full disk makes a Mac slow. See what takes the most space.", .big),
            (m.found < 1_000_000_000, "There is a lot to clean up", "Leftovers of apps take more than 1 GB.", .clean),
            (advised == 0, "Some advised tweaks are off", "They make the Mac feel faster and you can always undo them.", .tweaks),
            (slow == 0, "Minecraft can get more fps", "Not every version is set to fps yet.", .games),
            (m.startup.filter { $0.on }.count < 8, "Many programs start with your Mac", "Turn off what you don't need right away.", .startup),
            (m.memory.total == 0 || Double(m.memory.used) / Double(m.memory.total) < 0.88, "Your memory is almost full", "Close an app you don't use.", .speed)
        ]
    }
    var body: some View {
        let open = checks.filter { !$0.ok }, good = checks.count - open.count
        VStack(alignment: .leading, spacing: 16) {
            Card {
                HStack(spacing: 26) {
                    Gauge(part: Double(good) / Double(checks.count), label: "\(good)/\(checks.count)", color: open.isEmpty ? Look.good : Look.accent).frame(width: 104, height: 104)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L.t(open.isEmpty ? "Your Mac is in top shape" : "Your Mac can do better")).font(Look.title(27)).foregroundColor(Look.text)
                        Text(L.t(open.isEmpty ? "All points are fine." : "Below you see what helps most.")).foregroundColor(Look.muted)
                    }
                    Spacer()
                }.padding(24)
            }.arrive(0)
            HStack(spacing: 14) {
                Tile(title: L.t("Disk") + " " + Format.size(m.disk.total), value: Format.size(m.disk.free) + " " + L.t("free"), part: m.disk.total == 0 ? 0 : 1 - Double(m.disk.free) / Double(m.disk.total)) { m.open(.big) }
                Tile(title: L.t("Memory") + " " + Format.size(m.memory.total), value: "\(Int(100 * Double(m.memory.used) / Double(max(1, m.memory.total))))% " + L.t("in use"), part: Double(m.memory.used) / Double(max(1, m.memory.total))) { m.open(.speed) }
                Tile(title: L.t("Processor"), value: "\(Int(m.cpu))% " + L.t("in use"), part: nil, graph: m.history) { m.open(.speed) }
            }.arrive(1)
            Text(L.t("This helps your Mac most")).font(Look.title(18)).foregroundColor(Look.text).arrive(2)
            Card {
                if open.isEmpty { Row(title: L.t("Nothing to do"), detail: L.t("Nothing slows your Mac down noticeably right now.")) { Image(systemName: "checkmark").foregroundColor(Look.good) } right: { EmptyView() } }
                ForEach(Array(open.enumerated()), id: \.element.title) { i, check in
                    if i > 0 { Rule() }
                    Row(title: L.t(check.title), detail: L.t(check.text)) { Image(systemName: check.page.icon).foregroundColor(Look.accent).frame(width: 24) } right: { Button(L.t("View")) { m.open(check.page) }.buttonStyle(Press()) }
                }
            }.arrive(3)
        }
    }
}

struct Games: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Heading(title: "Minecraft", text: "Sets the video settings of Minecraft Java to fps. You can put everything back.").arrive(0)
            Card {
                if m.games.isEmpty { Row(title: L.t("No Minecraft Java found"), detail: L.t("Start the game once, then it shows up here.")) { Image(systemName: "gamecontroller").foregroundColor(Look.muted) } right: { EmptyView() } }
                ForEach(Array(m.games.enumerated()), id: \.element.id) { i, game in
                    if i > 0 { Rule() }
                    Row(title: "\(game.name) (\(game.launcher))", detail: game.changes.isEmpty ? L.t("Is set to fps") : game.changes.map { $0.text }.joined(separator: ", ")) {
                        Image(systemName: game.changes.isEmpty ? "checkmark" : "gauge").foregroundColor(game.changes.isEmpty ? Look.good : Look.accent).frame(width: 24)
                    } right: {
                        if !game.changes.isEmpty { Button(L.t("Set to fps")) { m.change(game) }.buttonStyle(Press(primary: true)) } else if game.canRestore { Button(L.t("Put back")) { m.change(game) }.buttonStyle(Press()) }
                    }
                }
            }.arrive(1)
            Text(L.t("Play in full screen: on Macs with an Apple chip, macOS then turns on its own Game Mode and gives the game priority.")).foregroundColor(Look.muted).fixedSize(horizontal: false, vertical: true).arrive(2)
        }
    }
}

struct TweakPage: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Heading(title: "Optimize", text: "Only settings that are safe. The app remembers how it was, so you can always go back.").arrive(0)
            Card {
                ForEach(Array(Tweaks.all.enumerated()), id: \.element.id) { i, tweak in
                    if i > 0 { Rule() }
                    Row(title: L.t(tweak.name), detail: L.t(tweak.detail)) { EmptyView() } right: {
                        Pill(text: L.t(tweak.advised ? "Advised" : "Taste"), strong: tweak.advised)
                        Toggle(L.t(tweak.name), isOn: Binding(get: { m.tweaksOn.contains(tweak.id) }, set: { m.set([tweak], $0) })).toggleStyle(.switch).tint(Look.accent).labelsHidden()
                    }
                }
            }.arrive(1)
            HStack {
                Button(L.t("Undo all tweaks")) { m.undoTweaks() }.buttonStyle(Press()).disabled(!m.tweaksBack)
                Spacer()
                Button(L.t("Turn on all advised")) { m.set(Tweaks.all.filter { $0.advised }, true) }.buttonStyle(Press(primary: true)).disabled(Tweaks.all.allSatisfy { !$0.advised || m.tweaksOn.contains($0.id) })
            }.arrive(2)
        }
    }
}

struct Clean: View {
    @ObservedObject var m: Model
    @State private var sure = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Heading(title: "Clean up", text: "Tick what may go. Nothing is deleted until you click Clean up.").arrive(0)
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(m.cleaning ? L.t("Working…") : Format.size(m.found) + " " + L.t("found")).font(Look.title(26)).foregroundColor(Look.text)
                        Spacer()
                        Text(Format.size(m.picked) + " " + L.t("selected")).foregroundColor(Look.muted)
                    }
                    Bar(part: m.found == 0 ? 0 : Double(m.picked) / Double(m.found))
                    if !m.cleanNote.isEmpty { Text(m.cleanNote).foregroundColor(Look.good) }
                }.padding(22)
            }.arrive(1)
            Card {
                ForEach(Array(m.targets.enumerated()), id: \.element.id) { i, target in
                    if i > 0 { Rule() }
                    Row(title: L.t(target.name), detail: L.t(target.detail)) {
                        Toggle(L.t(target.name), isOn: Binding(get: { m.chosen.contains(target.id) }, set: { if $0 { m.chosen.insert(target.id) } else { m.chosen.remove(target.id) } })).toggleStyle(.checkbox).tint(Look.accent).labelsHidden()
                    } right: { Text(m.results[target.id].map { $0.bytes == 0 ? L.t("Empty") : Format.size($0.bytes) } ?? "…").fontWeight(.semibold).foregroundColor(Look.text) }
                }
            }.disabled(m.cleaning).arrive(2)
            HStack {
                Spacer()
                Button(L.t("Measure again")) { m.cleanNote = ""; m.measure() }.buttonStyle(Press()).disabled(m.cleaning)
                Button(L.t("Clean up") + " (" + Format.size(m.picked) + ")") { sure = true }.buttonStyle(Press(primary: true)).disabled(m.cleaning || m.picked == 0)
            }.arrive(3)
        }
        .alert(L.t("Delete these files?"), isPresented: $sure) {
            Button(L.t("Clean up"), role: .destructive) { m.clean() }
            Button(L.t("Cancel"), role: .cancel) {}
        } message: { Text(m.targets.filter { m.chosen.contains($0.id) }.map { L.t($0.name) }.joined(separator: ", ") + ": " + Format.size(m.picked) + ". " + L.t("This can't be undone.")) }
    }
}

struct Big: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom) {
                Heading(title: "Large files", text: "Finds files larger than 50 MB in your own folders. macOS may ask if the app may look there. Nothing is deleted here.")
                Button(L.t(m.searching ? "Stop" : "Search")) { m.find() }.buttonStyle(Press(primary: true))
            }.arrive(0)
            Card {
                if m.files.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "folder.fill").font(.system(size: 64)).foregroundColor(Look.accent).overlay(Image(systemName: "magnifyingglass").font(.system(size: 34, weight: .bold)).foregroundColor(Look.text).offset(x: m.searching ? -14 : 18, y: 14).animation(m.searching ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default, value: m.searching))
                        Text(L.t(m.searching ? "Searching…" : m.searched ? "Nothing large found." : "Not searched yet.")).font(Look.title(18)).foregroundColor(Look.text)
                    }.padding(44)
                }
                ForEach(Array(m.files.enumerated()), id: \.element.id) { i, file in
                    if i > 0 { Rule() }
                    Row(title: file.url.lastPathComponent, detail: file.url.deletingLastPathComponent().path) { EmptyView() } right: {
                        Text(Format.size(file.bytes)).fontWeight(.semibold).foregroundColor(Look.text)
                        Button(L.t("Show")) { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }.buttonStyle(Press())
                    }
                }
            }.arrive(1)
        }
    }
}

struct StartupPage: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Heading(title: "Startup", text: "Background programs that start with your Mac. Turning off deletes nothing and counts from the next login.").arrive(0)
            Card {
                if m.startup.isEmpty { Row(title: L.t("Nothing found"), detail: L.t("No extra background programs start with your Mac.")) { Image(systemName: "checkmark").foregroundColor(Look.good) } right: { EmptyView() } }
                ForEach(Array(m.startup.enumerated()), id: \.element.id) { i, item in
                    if i > 0 { Rule() }
                    Row(title: item.name, detail: item.program) { AppIcon(path: item.program.range(of: ".app/").map { String(item.program[..<$0.lowerBound]) + ".app" }) } right: {
                        if item.shared { Pill(text: L.t("All users"), strong: false) }
                        Toggle(item.name, isOn: Binding(get: { item.on }, set: { m.set(item, $0) })).toggleStyle(.switch).tint(Look.accent).labelsHidden().disabled(item.shared)
                    }
                }
            }.arrive(1)
            Button(L.t("More login items in macOS")) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!) }.buttonStyle(Press()).arrive(2)
        }
    }
}

struct Speed: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom) {
                Heading(title: "Performance", text: "What uses the most memory. Closing works like Command-Q, so an app can still save your work.")
                Button(L.t("Refresh")) { m.loadApps() }.buttonStyle(Press())
            }.arrive(0)
            Card {
                if m.apps.isEmpty { Text(L.t("Working…")).foregroundColor(Look.muted).padding(24) }
                ForEach(Array(m.apps.enumerated()), id: \.element.id) { i, app in
                    if i > 0 { Rule() }
                    HStack(spacing: 14) {
                        AppIcon(path: app.app)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(app.name).fontWeight(.semibold).foregroundColor(Look.text).lineLimit(1)
                            Bar(part: Double(app.bytes) / Double(max(1, m.apps[0].bytes)))
                        }
                        Text(Format.size(app.bytes)).fontWeight(.semibold).foregroundColor(Look.text).frame(width: 80, alignment: .trailing)
                        Button(L.t("Close")) { m.quit(app) }.buttonStyle(Press()).disabled(m.running(app) == nil)
                    }.padding(.horizontal, 18).padding(.vertical, 10)
                }
            }.arrive(1)
        }
    }
}

// ------------------------------------------------------------ Window

struct Side: View {
    @ObservedObject var m: Model
    let moving: Bool
    @AppStorage("cat") private var cat = true
    @Namespace private var space
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Image(systemName: "gauge").font(.system(size: 26, weight: .bold)).foregroundColor(Look.accent)
                VStack(alignment: .leading, spacing: 0) { Text("SLM").font(Look.title(20)).foregroundColor(Look.text); Text("Optimizations").font(.system(size: 12)).foregroundColor(Look.muted) }
            }.padding(.bottom, 18).padding(.leading, 6)
            ForEach(Page.allCases) { page in
                Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { m.open(page) } } label: {
                    HStack(spacing: 12) { Image(systemName: page.icon).frame(width: 20); Text(L.t(page.rawValue)).fontWeight(m.page == page ? .semibold : .regular); Spacer() }
                        .foregroundColor(m.page == page ? Look.accent : Look.muted).padding(.horizontal, 12).padding(.vertical, 9)
                        .background { if m.page == page { RoundedRectangle(cornerRadius: 8).fill(Look.soft).overlay(alignment: .leading) { Capsule().fill(Look.accent).frame(width: 3).padding(.vertical, 8) }.matchedGeometryEffect(id: "mark", in: space) } }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Spacer()
            if cat { CatView(page: m.page, moving: moving, happy: m.happy).onTapGesture { m.celebrate() } }
            if let update = m.update { Button(L.t("Get version") + " " + update) { NSWorkspace.shared.open(Updates.page) }.buttonStyle(Press(primary: true)) }
            HStack {
                Text(L.t("Version") + " " + Model.version).font(.system(size: 11)).foregroundColor(Look.muted)
                Spacer()
                Button { cat.toggle() } label: { Image(systemName: cat ? "pawprint.fill" : "pawprint").foregroundColor(cat ? Look.accent : Look.muted) }.buttonStyle(.plain).help(L.t("Show or hide the cat")).accessibilityLabel(L.t("Show or hide the cat"))
            }.padding(.top, 8)
        }
        .padding(16).padding(.top, 20).frame(width: 218).background(Look.side)
    }
}

struct Main: View {
    @StateObject private var m = Model()
    @Environment(\.controlActiveState) private var window
    @Environment(\.accessibilityReduceMotion) private var calm
    private let clock = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()
    var body: some View {
        HStack(spacing: 0) {
            Side(m: m, moving: window != .inactive && !calm)
            ScrollView {
                Group {
                    switch m.page {
                    case .overview: Overview(m: m)
                    case .games: Games(m: m)
                    case .tweaks: TweakPage(m: m)
                    case .clean: Clean(m: m)
                    case .big: Big(m: m)
                    case .startup: StartupPage(m: m)
                    case .speed: Speed(m: m)
                    }
                }
                .id(m.page).padding(30)
            }
        }
        .frame(minWidth: 900, minHeight: 600).background(Look.back).preferredColorScheme(.dark).font(.system(size: 13))
        .onAppear { m.start(); Shots.take(m) }
        .onReceive(clock) { _ in if window != .inactive { m.tick() } }
        .alert(m.message?.title ?? "", isPresented: Binding(get: { m.message != nil }, set: { if !$0 { m.message = nil } })) { Button("OK") {} } message: { Text(m.message?.text ?? "") }
    }
}

// For the test on GitHub: --shots <folder> saves a picture of every page and quits. It changes nothing.
@MainActor
enum Shots {
    static func take(_ m: Model) {
        let words = CommandLine.arguments
        guard let at = words.firstIndex(of: "--shots"), words.count > at + 1 else { return }
        let folder = URL(fileURLWithPath: words[at + 1])
        Task {
            for page in Page.allCases {
                m.open(page)
                m.tick()
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(2) }
                view.cacheDisplay(in: view.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(page).png"))
            }
            exit(0)
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct SLMApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    var body: some Scene {
        WindowGroup("SLM Optimizations") { Main() }.windowStyle(.hiddenTitleBar).defaultSize(width: 1080, height: 740)
    }
}
