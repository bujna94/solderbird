import PCBCore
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
        let url: URL
        let document: PCBDocument
    }

    private(set) var current: Open?
    /// Why the last design couldn't be opened or saved, to show.
    var problem: String?

    private let folder = URL.documentsDirectory

    init() {
        #if DEBUG
        // `-example cm5-motor` opens an example, for screenshots.
        if let id = UserDefaults.standard.string(forKey: "example"), let example = Examples.all.first(where: { $0.id == id }) {
            newDesign(Examples.document(example), named: example.title)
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

    /// Writes the open design to its file.
    func save() {
        guard let current else { return }
        let document = current.document
        do {
            let wrapper = try DesignArchive.fileWrapper(for: document.design, conversation: document.conversation, generator: PCBDocument.generator)
            try wrapper.write(to: current.url, options: .atomic, originalContentsURL: nil)
        } catch {
            problem = "Couldn't save “\(current.url.deletingPathExtension().lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    private func load(_ url: URL) -> Open? {
        do {
            let contents = try DesignArchive.contents(of: FileWrapper(url: url, options: .immediate))
            let document = PCBDocument(design: contents.design, opensInThreeD: PCBDocument.isBlank(contents.design))
            document.conversation = contents.conversation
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
                    .onChange(of: open.document.revision) { scheduleSave() }
                    .onChange(of: open.document.conversation.count) { scheduleSave() }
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
                Button("New Design", systemImage: "plus") { store.newDesign() }
                Menu("New from Example", systemImage: "sparkles.rectangle.stack") {
                    ForEach(Examples.all) { example in
                        Button(example.title) { store.newDesign(Examples.document(example), named: example.title) }
                    }
                }
                Button("Open from Files…", systemImage: "folder") { showsImporter = true }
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
        pendingSave = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            store.save()
        }
    }
}
