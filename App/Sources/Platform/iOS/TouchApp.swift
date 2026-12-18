import PCBAI
import PCBCore
import PCBLibrary
import SwiftUI
import UniformTypeIdentifiers

/// Solderbird on iPad and iPhone: the same documents, editor and AI as on
/// the Mac, laid out for touch.
///
/// It opens straight into a design, the last one worked on or a new one,
/// never a file browser first. Designs are kept in the app's folder in Files
/// (On My iPad › Solderbird) and saved as they change.
@main
struct TouchApp: App {
    @State private var store = DesignStore()

    init() {
        // Datasheets the AI read here before.
        DatasheetReader.loadSaved(into: .builtIn)
    }

    var body: some Scene {
        WindowGroup {
            TouchDesignView(store: store)
                .onOpenURL { url in store.open(url) }
        }
    }
}

/// The designs in the app's folder, and the one open.
@MainActor
@Observable
final class DesignStore {
    struct Open: Identifiable {
        let id = UUID()
        var url: URL
        let document: PCBDocument
    }

    private(set) var current: Open? {
        didSet {
            guard current?.url != oldValue?.url || current?.id != oldValue?.id else { return }
            isSaved = true
            savedAt = (try? current?.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }
    /// Why the last design couldn't be opened or saved, to show.
    var problem: String?
    /// Whether the open design's file has every change: shown by the
    /// designs menu, so leaving it for a new one is plainly safe.
    var isSaved = true
    /// When the open design was last written to its file.
    private(set) var savedAt: Date?

    /// "Saved at 14:32", "Saved yesterday at 09:10", "Saved 3 Dec at 18:05":
    /// a time rather than "2 min ago", which a menu wouldn't keep current.
    var savedText: String {
        guard isSaved else { return "Saving…" }
        guard let savedAt else { return "Saved" }
        let time = savedAt.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(savedAt) { return "✓ Saved at \(time)" }
        if calendar.isDateInYesterday(savedAt) { return "✓ Saved yesterday at \(time)" }
        let day = savedAt.formatted(.dateTime.day().month(.abbreviated))
        return "✓ Saved \(day) at \(time)"
    }

    /// The open design's name.
    var currentName: String {
        current?.url.deletingPathExtension().lastPathComponent ?? "Board"
    }

    private let folder = URL.documentsDirectory

    init() {
        #if DEBUG
        // `-example cm5-motor` opens an example, for screenshots.
        if let id = UserDefaults.standard.string(forKey: "example"), let example = Examples.all.first(where: { $0.id == id }) {
            newDesign(Examples.document(example), named: example.title)
            return
        }
        // `-design /path/to/design.json` opens that design, for the tests
        // of the phone's screens.
        if let path = UserDefaults.standard.string(forKey: "design"),
           let data = try? Data(contentsOf: URL(filePath: path)),
           let design = try? JSONDecoder().decode(Design.self, from: data) {
            // The same file each time, so the tests don't fill the list,
            // and none of an earlier run's bring-up answers.
            let url = folder.appending(path: "Test Board.spcb")
            UserDefaults.standard.removeObject(forKey: "BringUpCheck.v1:\(url.standardizedFileURL.path)")
            current = Open(url: url, document: PCBDocument(design: design))
            return
        }
        // `-new YES` starts a new design, as on a first launch.
        if UserDefaults.standard.bool(forKey: "new") {
            newDesign()
            return
        }
        #endif
        let latest = designs.first
        if let latest, let open = load(latest) { current = open } else { newDesign() }
    }

    /// The saved designs, most recently changed first.
    var designs: [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        func modified(_ url: URL) -> Date { (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast }
        return files.filter { $0.pathExtension == Self.fileExtension }.sorted { modified($0) > modified($1) }
    }

    static var fileExtension: String {
        UTType.pcbDesign.preferredFilenameExtension ?? "spcb"
    }

    func newDesign(_ document: PCBDocument = .blank(), named name: String = "Board") {
        save()
        let url = freeURL(for: name)
        current = Open(url: url, document: document)
        save()
    }

    func open(_ url: URL) {
        save()
        // A design from elsewhere (Files, Mail) is copied in, so it's
        // saved here like the rest.
        var local = url
        if url.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            local = freeURL(for: url.deletingPathExtension().lastPathComponent)
            do {
                try FileManager.default.copyItem(at: url, to: local)
            } catch {
                problem = "Couldn't open “\(url.lastPathComponent)”: \(error.localizedDescription)"
                return
            }
        }
        if let open = load(local) { current = open }
    }

    // MARK: Names

    /// Names the app gave ("Board", "Board 2"), which a board's own title
    /// replaces; one the user chose stays.
    static func isPlaceholderName(_ url: URL) -> Bool {
        url.deletingPathExtension().lastPathComponent.wholeMatch(of: /Board( \d+)?/) != nil
    }

    /// Gives each design still called "Board" a name from what it is: the
    /// title its plan gave, or one made from its description.
    func nameDesigns() async {
        for url in designs where Self.isPlaceholderName(url) {
            let design: Design
            if url == current?.url, let open = current {
                design = open.document.design
            } else {
                guard let contents = try? DesignArchive.contents(of: FileWrapper(url: url, options: .immediate)) else { continue }
                design = contents.design
            }
            var title = design.intent.title
            if title == nil, !design.intent.description.isEmpty, let client = AISettings.shared.client() {
                title = try? await BoardNamer.name(description: design.intent.description, client: client, model: BoardNamer.model(for: AISettings.shared.designModel.provider))
            }
            guard let title, !title.isEmpty, FileManager.default.fileExists(atPath: url.path) else { continue }
            rename(url, to: title)
        }
    }

    private func rename(_ url: URL, to name: String) {
        if url == current?.url { save() }
        let renamed = freeURL(for: name)
        do {
            try FileManager.default.moveItem(at: url, to: renamed)
        } catch {
            return
        }
        if url == current?.url { current?.url = renamed }
    }

    /// Writes the open design to its file.
    func save() {
        guard let current else { return }
        let document = current.document
        do {
            let wrapper = try DesignArchive.fileWrapper(for: document.design, conversation: document.conversation, generator: PCBDocument.generator)
            try wrapper.write(to: current.url, options: .atomic, originalContentsURL: nil)
            isSaved = true
            savedAt = .now
        } catch {
            isSaved = false
            problem = "Couldn't save “\(current.url.deletingPathExtension().lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    private func load(_ url: URL) -> Open? {
        do {
            let contents = try DesignArchive.contents(of: FileWrapper(url: url, options: .immediate))
            let document = PCBDocument(design: contents.design, opensInThreeD: PCBDocument.isBlank(contents.design))
            document.conversation = contents.conversation
            document.reopened()
            return Open(url: url, document: document)
        } catch {
            problem = "Couldn't open “\(url.lastPathComponent)”: \(error.localizedDescription)"
            return nil
        }
    }

    /// "Board", "Board 2", … whichever isn't taken.
    private func freeURL(for name: String) -> URL {
        var url = folder.appending(path: "\(name).\(Self.fileExtension)")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(name) \(number).\(Self.fileExtension)")
            number += 1
        }
        return url
    }
}

/// The open design, saved a moment after each change and when the app
/// goes to the background, with Settings a sheet away.
private struct TouchDesignView: View {
    @Bindable var store: DesignStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsSettings = false
    @State private var showsImporter = false
    @State private var pendingSave: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            if let open = store.current {
                ContentView(document: open.document, fileURL: open.url, viewMode: Self.launchViewMode)
                    .id(open.id)
                    .toolbar { designsMenu }
                    // In the background the app may be suspended any moment:
                    // a change made there (work kept when a job stops) is
                    // saved at once.
                    .onChange(of: open.document.revision) { if scenePhase == .active { scheduleSave() } else { store.save() } }
                    // A plan names the board; boards from before plans did
                    // are named from their descriptions.
                    .task(id: open.document.design.intent.title) { await store.nameDesigns() }
                    .onChange(of: open.document.conversation.count) { if scenePhase == .active { scheduleSave() } else { store.save() } }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { store.save() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showSettings)) { _ in showsSettings = true }
        #if DEBUG
        // `-settings YES` opens Settings, for screenshots.
        .task {
            guard UserDefaults.standard.bool(forKey: "settings") else { return }
            try? await Task.sleep(for: .seconds(1))
            showsSettings = true
        }
        #endif
        .sheet(isPresented: $showsSettings) {
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsSettings = false }
                        }
                    }
            }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.pcbDesign]) { result in
            if case .success(let url) = result { store.open(url) }
        }
        .alert("Solderbird", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK") { store.problem = nil }
        } message: {
            Text(store.problem ?? "")
        }
    }

    /// New, examples, recent designs and Settings.
    @ToolbarContentBuilder
    private var designsMenu: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                // The open board, and that it's safe to leave.
                Section {
                    Button {} label: {
                        Text(store.currentName)
                        Text(store.savedText)
                    }
                }
                Section {
                    Button("New Design", systemImage: "plus") { store.newDesign() }
                    Menu("New from Example", systemImage: "sparkles.rectangle.stack") {
                        ForEach(Examples.all) { example in
                            Button(example.title) { store.newDesign(Examples.document(example), named: example.title) }
                        }
                    }
                    Button("Open from Files…", systemImage: "folder") { showsImporter = true }
                }
                let recent = store.designs.filter { $0 != store.current?.url }.prefix(8)
                if !recent.isEmpty {
                    Section("Recent") {
                        ForEach(Array(recent), id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) { store.open(url) }
                        }
                    }
                }
                Divider()
                Button("Settings", systemImage: "gear") { showsSettings = true }
            } label: {
                Label("Designs", systemImage: "square.grid.2x2")
            }
        }
    }

    /// `-view board3D` opens in that view, for screenshots; nil otherwise.
    private static var launchViewMode: EditorModel.ViewMode? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "view").flatMap(EditorModel.ViewMode.init(rawValue:))
        #else
        nil
        #endif
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        store.isSaved = false
        pendingSave = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            store.save()
        }
    }
}
