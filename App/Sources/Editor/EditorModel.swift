import Observation
import PCBCore
import PCBLibrary
import PCBRules
import SwiftUI

/// Editing state for one design window: selection, view mode and the actions
/// the toolbar, menus and canvas share. All design changes go through
/// `perform(_:)` so they're undoable and errors surface in one place.
@MainActor
@Observable
final class EditorModel {
    enum Tool: String, CaseIterable, Identifiable {
        case select, route, dimension, text
        var id: Self { self }
    }

    enum ViewMode: String, CaseIterable, Identifiable {
        case board2D, board3D, schematic
        var id: Self { self }
        var title: String {
            switch self {
            case .board2D: "2D"
            case .board3D: "3D"
            case .schematic: "Schematic"
            }
        }
    }

    let document: PCBDocument
    let library: PartLibrary
    @ObservationIgnored var undoManager: UndoManager?
    /// The 2D canvas, for viewport commands such as zooming.
    @ObservationIgnored weak var canvas: BoardCanvasView?
    @ObservationIgnored var cachedAnalysis: DesignAnalysis?
    @ObservationIgnored var analysisRevisionInFlight: Int?
    /// Set when a background analysis finishes.
    var latestAnalysis: DesignAnalysis?

    var selection: Set<ID<Part>> = []
    var selectedTracks: Set<ID<Track>> = []
    var selectedVias: Set<ID<Via>> = []
    var selectedTexts: Set<ID<BoardText>> = []
    var selectedHoles: Set<ID<MountingHole>> = []
    var viewMode: ViewMode = .board2D
    /// The 3D view fits the board seen from the front corner, low, rather
    /// than from the front: for a new board, until the board is turned.
    var prefersSideView = false
    var tool: Tool = .select
    /// The copper layer new tracks go on.
    var activeLayer = CopperLayer.top
    /// What the router is doing, shown over the canvas while routing.
    var routeStatus: String?
    /// The document's file name without extension, for suggested export names.
    var documentName = "Board"
    /// Where the board is saved; nil until it is.
    var fileURL: URL?
    /// Whether the "Describe your board" card is showing.
    var showsDescribePanel = false
    /// A PCBWay order upload is in flight.
    var isUploadingOrder = false
    /// What the AI is doing right now, if anything.
    var aiActivity: AIActivity? {
        didSet { aiActivityChanged(from: oldValue) }
    }
    /// The request the running job was started with from the bar: put
    /// back there if it fails, and added to if more is sent meanwhile.
    var lastRequest: String?
    /// Whether that request plans a new board, rather than changing one.
    var lastRequestPlans = false
    /// What's typed in the "Ask Claude" field and not sent yet. Kept here
    /// because the field isn't always there: the one over the board and the
    /// one in the sidebar take turns, and both step aside for a running job.
    var requestDraft = ""
    /// The Decision Card answers the current board was planned with.
    var plannedAnswers: [String: String] = [:]
    /// Whether the conversation with Claude is on screen, where replies go
    /// instead of a notice over the board.
    var showsConversation = false {
        didSet { if showsConversation { unreadReplies = 0 } }
    }
    /// On a phone a reply isn't a notice over the board but a count on the
    /// conversation button, until the conversation is opened.
    @ObservationIgnored var repliesAsBadge = false
    /// Replies since the conversation was last on screen.
    var unreadReplies = 0
    /// How long the conversation was when the running job began: what it
    /// says lies beyond, and only that is told in its notification.
    var conversationAtJobStart = 0
    /// The banner up when it began, likewise: an older one isn't its result.
    var noticeAtJobStart: UUID?
    /// Routing that left connections found four copper layers route them
    /// all: offered under that message while the board is still `base`.
    var fourLayerOffer: FourLayerOffer?
    @ObservationIgnored var startTask: Task<Void, Never>?
    /// Start's board once the AI has wired it, before routing: kept if
    /// routing is then cut off, so only routing is left to do.
    @ObservationIgnored var wiredCheckpoint: (from: Design, wired: Design, summary: String)?
    /// Routing stopped when the app went to the background, to carry on
    /// when it's back on screen.
    @ObservationIgnored var routesWhenBack = false
    /// The app is in the background (iPhone and iPad), where routing waits.
    @ObservationIgnored var isInBackground = false {
        didSet {
            guard isInBackground != oldValue else { return }
            if isInBackground { backgroundSince = .now }
            else if let since = backgroundSince { backgroundSeconds += Date.now.timeIntervalSince(since); backgroundSince = nil }
        }
    }
    /// Time spent in the background, for a reply's log: routing there goes
    /// gently, and iOS can pause the app.
    @ObservationIgnored var backgroundSeconds: TimeInterval = 0
    @ObservationIgnored private var backgroundSince: Date?
    var secondsInBackground: TimeInterval {
        backgroundSeconds + (backgroundSince.map { Date.now.timeIntervalSince($0) } ?? 0)
    }
    /// Counts the AI and routing jobs started or cancelled, so one that was
    /// cancelled can tell it's no longer the one the busy state belongs to.
    @ObservationIgnored var jobCount = 0
    /// The latest problem to show briefly over the canvas.
    var notice: Notice?
    /// What the user asked Claude and what it answered, newest last; saved
    /// with the design.
    var conversation: [ConversationEntry] {
        get { document.conversation }
        set { document.conversation = newValue }
    }
    /// The problems list is open (the badge's popover).
    var showsProblemList = false
    /// The safety review before manufacturing is open.
    var showsSafetyReview = false
    /// What to go on with once the review is done.
    var pendingRelease: ReleaseAction?
    /// The review before an export or order just ran: the export or order
    /// it goes on with doesn't offer it again.
    @ObservationIgnored var skipsEngineeringReviewOnce = false
    /// Asks the window to bring the conversation on screen.
    var opensConversation = false
    /// What Auto Place or Grow Board is doing, shown where it was asked for.
    var placementWork: PlacementWork?
    /// How the last Auto Place went, while parts still wait beside the board.
    var placementResult: String?
    /// Incremented to ask the canvas to fit the board in view.
    var zoomToFitRequest = 0
    @ObservationIgnored private var storedVoice: VoiceTalk?
    /// Talk: saying what to change instead of typing it.
    var voice: VoiceTalk {
        if let voice = storedVoice { return voice }
        let voice = VoiceTalk(editor: self)
        storedVoice = voice
        return voice
    }
    @ObservationIgnored private var storedDictation: Dictation?
    /// Dictating into the Ask field.
    var dictation: Dictation {
        if let dictation = storedDictation { return dictation }
        let dictation = Dictation(editor: self)
        storedDictation = dictation
        return dictation
    }
    /// Stops listening, if Talk was ever used in this window.
    func stopTalking() {
        storedVoice?.stop()
    }
    /// The bring-up check is open.
    var showsBringUp = false
    @ObservationIgnored private var storedBringUpCheck: BringUpCheck?
    /// The bring-up check's steps and answers, kept while the window is
    /// open (and on this Mac for a saved board).
    var bringUpCheck: BringUpCheck {
        if let check = storedBringUpCheck { return check }
        let check = BringUpCheck(editor: self)
        storedBringUpCheck = check
        return check
    }
    /// The current view already shows the whole board (or sheet), so
    /// fitting it would change nothing. Kept up to date by the views.
    var showsWholeBoard = true

    /// A place on the board to bring into view, such as where a problem
    /// is: the board view glides there and marks it, the 3D view flies
    /// there. Each request is new, even to the same place.
    var focusRequest: FocusRequest?

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let message: String
    }

    struct FocusRequest: Identifiable, Equatable {
        let id = UUID()
        let point: Point
        /// The face to look at it from.
        let side: BoardSide
    }

    init(document: PCBDocument, library: PartLibrary = .builtIn) {
        self.document = document
        self.library = library
        // Parts placed before the library had a real 3D model of them.
        var upgraded = document.design
        if upgraded.adoptLibraryModels(from: library) { document.design = upgraded }
        let design = document.design
        showsDescribePanel = design.parts.isEmpty && design.intent.description.isEmpty
        plannedAnswers = design.intent.answers
        if let unanswered = document.unansweredRequest { requestDraft = unanswered }
        if document.opensInThreeD {
            viewMode = .board3D
            prefersSideView = true
        }
    }

    var design: Design { document.design }

    /// Moves a text the checks flag (under a part, over pads, past the
    /// edge) to the nearest clear spot, as one undoable step.
    func moveTextClear(_ id: ID<BoardText>) {
        var moved = design
        guard moved.moveTextClear(id) else {
            show("There's no clear spot for it nearby. Drag it somewhere clear, or make room.")
            return
        }
        let result = moved
        perform(DesignEdit(name: "Move Text Clear") { $0 = result })
    }

    var selectedParts: [Part] {
        design.parts.filter { selection.contains($0.id) }
    }

    func zoomToFit() {
        zoomToFitRequest += 1
    }

    /// Asks the 3D view or the schematic to zoom by `factor` (above 1 is
    /// closer); the board view is zoomed directly.
    var zoomStepRequest = ZoomStep(count: 0, factor: 1)

    struct ZoomStep: Equatable {
        var count: Int
        var factor: CGFloat
    }

    /// Zooms whichever view is showing a step in or out, around the middle
    /// of the clear part of it: ⌘+ and ⌘−, or + and − alone.
    func zoom(in closer: Bool) {
        let factor: CGFloat = closer ? 1.5 : 1 / 1.5
        if viewMode == .board2D, let canvas {
            canvas.zoom(by: factor)
        } else {
            zoomStepRequest = ZoomStep(count: zoomStepRequest.count + 1, factor: factor)
        }
    }

    /// Selects a problem's parts and brings where it is into view: the
    /// problem's own place when it has one (a clearance between two pads),
    /// else its first part.
    func focus(on problem: DesignAnalysis.Problem) {
        clearSelection()
        selection = Set(problem.parts)
        let part = problem.parts.lazy.compactMap { self.design.part($0) }.first
        guard let point = problem.location ?? part?.placement.position else { return }
        focusRequest = FocusRequest(point: point, side: part?.placement.side ?? workingSide)
    }

    /// The problems that involve any of `parts`, for the inspector.
    func problems(involving parts: Set<ID<Part>>) -> [DesignAnalysis.Problem] {
        analysis.problems.filter { problem in problem.parts.contains(where: parts.contains) }
    }

    /// Applies an edit, or shows why it couldn't be applied.
    @discardableResult
    func perform(_ edit: DesignEdit) -> Bool {
        do {
            try document.perform(edit, undoManager: undoManager)
            pruneSelection()
            placementResult = nil
            // A text field ending its edit in the same event can clear the
            // undo group's name, leaving a bare "Undo" in the Edit menu.
            let name = edit.name
            DispatchQueue.main.async { [weak undoManager] in
                guard let undoManager, undoManager.canUndo, undoManager.undoActionName.isEmpty else { return }
                undoManager.setActionName(name)
            }
            return true
        } catch {
            show(error.localizedDescription)
            return false
        }
    }

    func show(_ message: String) {
        notice = Notice(message: message)
    }

    /// Places a library part, by default in the middle of the board, and
    /// selects it.
    /// The side of the board being worked on: the bottom while the bottom
    /// copper layer is active, otherwise the top.
    var workingSide: BoardSide {
        activeLayer == .bottom(of: design.board.stackup) ? .bottom : .top
    }

    func place(_ part: LibraryPart, at position: Point? = nil, side: BoardSide? = nil) {
        let side = side ?? workingSide
        let id = ID<Part>()
        let center = position ?? design.board.bounds.center
        // A chip with an exposed pad gets vias through it, to shed its heat.
        let part = library.withThermalVias(part, smallestHole: design.board.smallestHole)
        if perform(.place(part, at: Placement(position: center, side: side), id: id)) {
            selection = [id]
        }
    }

    func rotateSelection(clockwise: Bool = false) {
        let angle = PCBCore.Angle.degrees(clockwise ? -90 : 90)
        guard hasMovableSelection else { return }
        perform(onSelection(parts: { .rotateParts($0, by: angle) }, texts: { .rotateTexts($0, by: angle) }))
    }

    func flipSelection() {
        guard hasMovableSelection else { return }
        perform(onSelection(parts: { .flipParts($0) }, texts: { .flipTexts($0) }))
    }

    /// Deletes the selected parts, tracks, vias, texts and holes at once,
    /// as one step that Undo brings back (as on the web).
    func deleteSelection() {
        let parts = selection, tracks = selectedTracks, vias = selectedVias, texts = selectedTexts, holes = selectedHoles
        guard !parts.isEmpty || !tracks.isEmpty || !vias.isEmpty || !texts.isEmpty || !holes.isEmpty else { return }
        if parts.isEmpty, tracks.isEmpty, vias.isEmpty, texts.isEmpty {
            perform(.removeMountingHoles(holes))
            return
        }
        perform(DesignEdit(name: "Delete") { design in
            if !holes.isEmpty {
                try DesignEdit.removeMountingHoles(holes).apply(to: &design)
            }
            if !tracks.isEmpty || !vias.isEmpty {
                try DesignEdit.removeCopper(tracks: tracks, vias: vias).apply(to: &design)
            }
            if !texts.isEmpty {
                try DesignEdit.removeTexts(texts).apply(to: &design)
            }
            if !parts.isEmpty {
                try DesignEdit.removeParts(parts).apply(to: &design)
            }
        })
    }

    var hasSelection: Bool {
        !selection.isEmpty || !selectedTracks.isEmpty || !selectedVias.isEmpty || !selectedTexts.isEmpty || !selectedHoles.isEmpty
    }

    /// Whether parts or texts are selected: what Rotate, Flip and Lock act on.
    var hasMovableSelection: Bool {
        !selection.isEmpty || !selectedTexts.isEmpty
    }

    func clearSelection() {
        selection = []
        selectedTracks = []
        selectedVias = []
        selectedTexts = []
        selectedHoles = []
    }

    func toggleLockSelection() {
        let parts = selectedParts, texts = selectedTextItems
        guard !parts.isEmpty || !texts.isEmpty else { return }
        let lock = !(parts.allSatisfy(\.locked) && texts.allSatisfy(\.locked))
        let edits = parts.map { DesignEdit.setPartLocked($0.id, lock) } + (texts.isEmpty ? [] : [DesignEdit.setTextsLocked(Set(texts.map(\.id)), lock)])
        perform(DesignEdit(name: lock ? "Lock" : "Unlock") { design in
            for edit in edits { try edit.apply(to: &design) }
        })
    }

    func nudgeSelection(by offset: Point) {
        moveSelection(by: offset)
    }

    /// Moves the selected parts and texts together, as one step.
    func moveSelection(by offset: Point) {
        guard hasMovableSelection else { return }
        perform(onSelection(parts: { .moveParts($0, by: offset) }, texts: { .moveTexts($0, by: offset) }))
    }

    /// One edit making a change to the selected parts and the same change
    /// to the selected texts.
    private func onSelection(parts: (Set<ID<Part>>) -> DesignEdit, texts: (Set<ID<BoardText>>) -> DesignEdit) -> DesignEdit {
        let partEdit = selection.isEmpty ? nil : parts(selection)
        let textEdit = selectedTexts.isEmpty ? nil : texts(selectedTexts)
        let name = partEdit?.name ?? textEdit?.name ?? ""
        return DesignEdit(name: name) { design in
            try partEdit?.apply(to: &design)
            try textEdit?.apply(to: &design)
        }
    }

    var selectedTextItems: [BoardText] {
        design.texts.filter { selectedTexts.contains($0.id) }
    }

    /// Adds `content` as board text with its middle at `position`, on the
    /// side being worked on, and selects it.
    func addText(_ content: String, at position: Point) {
        let text = BoardText(text: content, position: position, side: workingSide)
        if perform(.addText(text)) {
            clearSelection()
            selectedTexts = [text.id]
        }
    }

    /// Whether `part` is a connector whose pins can be labelled: its
    /// reference or footprint says so, or the library files it there.
    func isConnector(_ part: Part) -> Bool {
        Design.looksLikeConnector(part) || library.part(placedAs: part.library, mpn: part.mpn)?.category == .connectors
    }

    /// Prints each pin's net beside the connectors among `parts`.
    func labelConnectorPins(_ parts: Set<ID<Part>>) {
        let library = library
        perform(.labelConnectorPins(parts) { part in
            library.part(placedAs: part.library, mpn: part.mpn)?.category == .connectors
        })
    }

    /// Every part (⌘A, or ⇧⌘A from anywhere), and no copper.
    func selectAll() {
        clearSelection()
        selection = Set(design.parts.map(\.id))
    }

    private func pruneSelection() {
        let design = design
        selection.formIntersection(design.parts.map(\.id))
        selectedTracks.formIntersection(design.tracks.map(\.id))
        selectedVias.formIntersection(design.vias.map(\.id))
        selectedTexts.formIntersection(design.texts.map(\.id))
        selectedHoles.formIntersection(design.board.holes.map(\.id))
    }
}
