import PCBCore
import PCBLibrary
import PCBRules
import SwiftUI

/// What the phone's sheet shows: the conversation, or the settings.
enum SheetTab { case claude, settings }

struct ContentView: View {
    @State private var editor: EditorModel
    // On iPhone and iPad the cards start closed and open on appearing when
    // there's room: open from the start, a phone's sheet flashed up first.
    #if os(iOS)
    @State private var showsLibrary = false
    @State private var showsInspector = false
    #else
    @State private var showsLibrary = true
    @State private var showsInspector = true
    #endif
    @State private var sheetTab = SheetTab.settings
    @Environment(\.undoManager) private var undoManager
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// On iPhone, the microphone is in the Ask bar, for dictation.
    private var talkInAskBar: Bool { sizeClass == .compact }
    /// A phone: the bottom bar does the describing, and the inspector is
    /// a sheet.
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private let talkInAskBar = false
    private let isCompact = false
    #endif
    #if os(iOS)
    private static let toolsInMenu = true
    #else
    private static let toolsInMenu = false
    #endif
    let fileURL: URL?

    init(document: PCBDocument, fileURL: URL? = nil, viewMode: EditorModel.ViewMode? = nil) {
        let editor = EditorModel(document: document)
        if let viewMode { editor.viewMode = viewMode }
        _editor = State(initialValue: editor)
        self.fileURL = fileURL
    }

    var body: some View {
        EditorView(editor: editor, showsLibrary: $showsLibrary, showsInspector: $showsInspector, sheetTab: $sheetTab)
            .toolbar { toolbar }
            .focusedSceneValue(\.editor, editor)
            #if DEBUG && os(iOS)
            // `-sheet claude`, `settings`, `review` or `bringup` opens that
            // sheet on the phone, for screenshots.
            .task {
                guard let tab = UserDefaults.standard.string(forKey: "sheet") else { return }
                try? await Task.sleep(for: .seconds(1))
                switch tab {
                case "review": editor.showsSafetyReview = true
                case "bringup":
                    // `-step 4` goes to that page, `-answer no` answers it.
                    editor.openBringUpCheck()
                    try? await Task.sleep(for: .seconds(2))
                    let check = editor.bringUpCheck
                    if UserDefaults.standard.object(forKey: "step") != nil {
                        check.go(to: UserDefaults.standard.integer(forKey: "step"))
                    }
                    if let step = check.currentStep, let result = UserDefaults.standard.string(forKey: "answer").flatMap(BringUpCheck.Answer.Result.init(rawValue:)) {
                        check.answer(step.id, BringUpCheck.Answer(result: result, note: nil, at: .now))
                    }
                default:
                    sheetTab = tab == "claude" ? .claude : .settings
                    showsInspector = true
                }
            }
            #endif
            .sheet(isPresented: $editor.showsSafetyReview, onDismiss: { editor.pendingRelease = nil }) {
                SafetyReviewSheet(editor: editor)
            }
            .sheet(isPresented: $editor.showsBringUp) {
                BringUpSheet(editor: editor, check: editor.bringUpCheck)
                    #if os(iOS)
                    // On an iPad, a sheet with room for the board in 3D.
                    .presentationSizing(.page)
                    #endif
            }
            .onAppear {
                editor.undoManager = undoManager
                editor.documentName = fileURL?.deletingPathExtension().lastPathComponent ?? "Board"
                editor.fileURL = fileURL
            }
            .onChange(of: fileURL) { _, url in
                editor.documentName = url?.deletingPathExtension().lastPathComponent ?? "Board"
                editor.fileURL = url
            }
            .onChange(of: undoManager) { _, newValue in editor.undoManager = newValue }
            #if os(macOS)
            // An unsaved board takes its plan's title, which Save suggests.
            .onChange(of: editor.design.intent.title, initial: true) { _, title in
                guard let title, !title.isEmpty, fileURL == nil, let undoManager,
                      let document = NSDocumentController.shared.documents.first(where: { $0.undoManager === undoManager })
                else { return }
                document.displayName = title
            }
            #endif
            // Said back while Talk is on: how the job a sentence started went.
            .onChange(of: editor.aiActivity == nil) { _, done in
                if done { editor.voice.jobEnded() }
            }
            // Listening ends with the window.
            .onDisappear { editor.stopTalking() }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { showsLibrary.toggle() } label: { RoundIcon("Library", systemImage: "sidebar.leading") }
                .help("Show or hide the parts library")
        }
        ToolbarItemGroup(placement: .navigation) {
            // On iPad and iPhone the toolbar is shared with the system's
            // buttons; one menu keeps the tools readable.
            if Self.toolsInMenu {
                Menu {
                    Picker("Tool", selection: $editor.tool) { toolChoices }
                        .pickerStyle(.inline)
                } label: {
                    Label("Tool", systemImage: editor.tool.systemImage)
                }
            } else {
                Picker("Tool", selection: $editor.tool) { toolChoices }
                    .pickerStyle(.segmented)
                    .labelStyle(.iconOnly)
                    .help("Select and move parts (Esc), draw tracks (X), set exact distances (D), or print text on the board (T)")
            }
            // A menu sized to the current side keeps its name centered; a
            // pop-up button is as wide as its longest choice.
            Menu {
                Picker("Layer", selection: $editor.activeLayer) {
                    let stackup = editor.design.board.stackup
                    ForEach(0..<stackup.copperLayerCount, id: \.self) { index in
                        let layer = CopperLayer(index: index)
                        Text(Theme.Board.layerName(layer, of: stackup)).tag(layer)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(Theme.Board.layerName(editor.activeLayer, of: editor.design.board.stackup))
                    .padding(.horizontal, 6)
            }
            .fixedSize()
            .accessibilityLabel("Layer")
            .help("The side you're working on: new tracks and parts go here, and the other side is faded (in 3D, the board turns over)")
        }
        if !talkInAskBar { ToolbarItem(placement: .primaryAction) {
            let listening = editor.voice.isOn
            Button { editor.voice.toggle() } label: { RoundIcon(listening ? "Listening" : "Talk", systemImage: listening ? "mic.fill" : "mic") }
                .tint(listening ? .accentColor : nil)
                .help(listening ? "Stop listening" : "Talk to \(AISettings.shared.assistantName): say what to change, as you'd type it")
        } }
        if isCompact {
            // The board's settings (or the selection's) and Claude's
            // questions, in a sheet.
            ToolbarItem(placement: .primaryAction) {
                Button {
                    sheetTab = .settings
                    showsInspector.toggle()
                } label: { RoundIcon("Settings", systemImage: "slider.horizontal.3") }
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Button { editor.showsDescribePanel.toggle() } label: { RoundIcon("Describe", systemImage: "text.bubble") }
                    .help(editor.design.parts.isEmpty ? "Describe the board and let \(AISettings.shared.assistantName) plan it" : "Tell \(AISettings.shared.assistantName) what to change on the board")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                editor.start()
            } label: {
                Label("Start", systemImage: "sparkles")
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!editor.canStart)
            .help("Let \(AISettings.shared.assistantName) complete the circuit, add ground pours and route the board")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Rotate", systemImage: "rotate.left") { editor.rotateSelection() }
                .disabled(!editor.hasMovableSelection)
                .help("Rotate the selection 90° (R)")
            Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { editor.flipSelection() }
                .disabled(!editor.hasMovableSelection)
                .help("Move the selection to the other side of the board (F)")
            Button {
                editor.zoomToFit()
            } label: {
                Label { Text("Zoom to Fit") } icon: { ZoomToFitIcon() }
            }
            .disabled(editor.showsWholeBoard)
            .help("Show the whole board (0 or ⌘0)")
            if editor.design.needsReview {
                Button("Review", systemImage: "exclamationmark.shield") { editor.showsSafetyReview = true }
                    .tint(.orange)
                    .help("AI changed this board. Review it before exporting or ordering.")
            }
            Button {
                editor.openBringUpCheck()
            } label: {
                Label { Text("Bring-Up Check") } icon: { MeterIcon() }
            }
            .disabled(editor.bringUpBlocked != nil)
            .help(editor.bringUpBlocked ?? "Bring-up check: test the made board with a multimeter, step by step, before powering it")
            Button("Order", systemImage: "shippingbox") { editor.orderFromPCBWay() }
                .disabled(editor.isUploadingOrder)
                .help("Send the board to PCBWay and open the order page")
        }
        if !isCompact {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Button { showsInspector.toggle() } label: { RoundIcon("Inspector", systemImage: "sidebar.trailing") }
                    .help("Show or hide the inspector")
            }
        }
    }
}

extension ContentView {
    @ViewBuilder
    fileprivate var toolChoices: some View {
        ForEach([EditorModel.Tool.select, .route, .dimension, .text], id: \.self) { tool in
            Label(tool.title, systemImage: tool.systemImage).tag(tool)
        }
    }
}

extension EditorModel.Tool {
    var title: String {
        switch self {
        case .select: "Select"
        case .route: "Route"
        case .dimension: "Dimension"
        case .text: "Text"
        }
    }

    var systemImage: String {
        switch self {
        case .select: "cursorarrow"
        case .route: "point.topleft.down.to.point.bottomright.curvepath"
        case .dimension: "ruler"
        case .text: "textformat"
        }
    }
}

/// A toolbar button's icon in a square, so a button on its own is a circle
/// whatever the symbol's proportions.
private struct RoundIcon: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .frame(width: 20, height: 20)
        }
        .labelStyle(.iconOnly)
    }
}

/// One design window: the board fills it, and the library and inspector
/// float over it as cards.
struct EditorView: View {
    let editor: EditorModel
    @Binding var showsLibrary: Bool
    @Binding var showsInspector: Bool
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// An iPhone, or an iPad app in a narrow split: the board fills the
    /// screen and the library and inspector come up as sheets.
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private let isCompact = false
    #endif
    /// A library part being dragged over the 2D board.
    @State private var draggedPart: LibraryPart?
    /// How far the view switcher and the controls along the bottom reach
    /// over the board, so it's fitted between them.
    @State private var topControlsHeight: CGFloat = 0
    /// The notice under the view switcher, 0 when there's none.
    @State private var noticeHeight: CGFloat = 0
    @State private var bottomControlsHeight: CGFloat = 0
    @Binding var sheetTab: SheetTab
    #if os(iOS)
    @State private var librarySheetSize = Self.sheetTall
    @State private var inspectorSheetSize = Self.sheetTall
    #endif

    static let libraryWidth: CGFloat = 280
    static let inspectorWidth: CGFloat = 310
    private static let margin = Theme.Spacing.small + 2

    var body: some View {
        GeometryReader { proxy in
            let insets = boardInsets(top: proxy.safeAreaInsets.top, bottom: proxy.safeAreaInsets.bottom)
            ZStack {
                canvas(insets: insets, pillDock: pillDock(top: proxy.safeAreaInsets.top, insets: insets))
                    .ignoresSafeArea()
                HStack(alignment: .top, spacing: Self.margin) {
                    if showsLibrary && !isCompact {
                        FloatingCard {
                            LibrarySidebar(editor: editor)
                        }
                        .frame(width: Self.libraryWidth)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    middle
                    if showsInspector && !isCompact {
                        FloatingCard {
                            GeometryReader { card in
                                VStack(spacing: 0) {
                                    if editor.showsDescribePanel {
                                        DescribePanel(editor: editor)
                                            .transition(.move(edge: .top).combined(with: .opacity))
                                        Divider()
                                    }
                                    // Claude takes three quarters; the settings
                                    // scroll in the rest.
                                    if showsConversation {
                                        ClaudeConversationPanel(editor: editor)
                                            .frame(height: (card.size.height * 0.75).rounded())
                                        Divider()
                                    }
                                    inspector
                                }
                            }
                            .animation(.spring(duration: 0.3), value: editor.showsDescribePanel)
                        }
                        .frame(width: Self.inspectorWidth)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, Self.margin)
                .padding(.bottom, Self.margin)
                .padding(.top, Theme.Spacing.tight)
            }
            .animation(.spring(duration: 0.35), value: showsLibrary)
            .animation(.spring(duration: 0.35), value: showsInspector)
            // The description lives in the inspector.
            .onChange(of: editor.showsDescribePanel, initial: true) { _, shows in
                // On a phone the bottom bar describes; no sheet for it.
                if shows && !isCompact { showsInspector = true }
            }
            // Something the user should read in the conversation.
            .onChange(of: editor.opensConversation) { _, opens in
                guard opens else { return }
                editor.opensConversation = false
                if isCompact { sheetTab = .claude }
                showsInspector = true
            }
            // On a phone the conversation is on screen only under the
            // sheet's Claude tab.
            .onChange(of: conversationOnScreen, initial: true) { _, shows in
                editor.showsConversation = shows
            }
            .onChange(of: isCompact, initial: true) { _, compact in
                editor.repliesAsBadge = compact
            }
            #if os(iOS)
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { editor.appIsActive(false) }
                if phase == .active { editor.appIsActive(true) }
            }
            .onAppear {
                // A phone starts on the board alone; an iPad with both
                // cards, or without room for both, with the inspector.
                guard !isCompact else { return }
                showsInspector = true
                showsLibrary = roomForBothCards(proxy.size.width)
            }
            .onChange(of: showsLibrary) { _, shows in
                if shows && !isCompact && !roomForBothCards(proxy.size.width) { showsInspector = false }
            }
            .onChange(of: showsInspector) { _, shows in
                if shows && !isCompact && !roomForBothCards(proxy.size.width) { showsLibrary = false }
            }
            // Claude's questions about a new plan live in the inspector,
            // which on a phone is a sheet: bring it up, half height, so
            // they're seen.
            .onChange(of: editor.design.intent.decisions.map(\.id)) { old, new in
                if isCompact && !new.isEmpty && new != old && editor.aiActivity == nil {
                    sheetTab = .claude
                    showsInspector = true
                }
            }
            // Each time a sheet comes up, it's three quarters tall; half
            // is a swipe down.
            .onChange(of: showsLibrary) { _, shows in if shows { librarySheetSize = Self.sheetTall } }
            .onChange(of: showsInspector) { _, shows in if shows { inspectorSheetSize = Self.sheetTall } }
            // A size chosen before the sheet is up is ignored, so the
            // conversation goes full height once it's up.
            .task(id: isCompact && showsInspector) {
                guard isCompact && showsInspector else { return }
                try? await Task.sleep(for: .milliseconds(450))
                let wanted = inspectorSheetOpenSize
                guard wanted != Self.sheetTall else { return }
                inspectorSheetSize = Self.sheetTall
                try? await Task.sleep(for: .milliseconds(30))
                inspectorSheetSize = wanted
            }
            // The conversation takes the whole height its text needs: a new
            // reply, or a switch to it, brings the sheet up full.
            .onChange(of: sheetTab) { if showsInspector { inspectorSheetSize = inspectorSheetOpenSize } }
            .onChange(of: editor.conversation.count) { if isCompact && showsInspector && sheetTab == .claude { inspectorSheetSize = .large } }
            // A part placed from the library sheet shows on the board.
            .onChange(of: editor.design.parts.count) { old, new in
                if isCompact && new > old { showsLibrary = false }
            }
            .sheet(isPresented: Binding(get: { isCompact && showsLibrary }, set: { showsLibrary = $0 })) {
                LibrarySidebar(editor: editor)
                    .presentationDetents([.medium, Self.sheetTall], selection: $librarySheetSize)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    // A swipe down shrinks the sheet before it scrolls.
                    .presentationContentInteraction(.resizes)
            }
            .sheet(isPresented: Binding(get: { isCompact && showsInspector }, set: { showsInspector = $0 })) {
                compactInspector
                    .presentationDetents([.medium, Self.sheetTall, .large], selection: $inspectorSheetSize)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    // A swipe down shrinks the sheet before it scrolls.
                    .presentationContentInteraction(.resizes)
            }
            #endif
        }
        #if os(macOS)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
    }

    /// The part of the window the cards and toolbar leave clear, where
    /// fitting puts the board: clear of the controls above and below it, as
    /// far from the top as from the bottom so it sits in the middle.
    private func boardInsets(top: CGFloat, bottom: CGFloat) -> EdgeInsets {
        let vertical = max(
            top + Theme.Spacing.tight + topControlsHeight + Theme.Spacing.small,
            bottom + Self.margin + bottomControlsHeight + Theme.Spacing.small
        )
        return EdgeInsets(
            top: vertical,
            leading: showsLibrary && !isCompact ? Self.libraryWidth + 2 * Self.margin : 0,
            bottom: vertical,
            trailing: showsInspector && !isCompact ? Self.inspectorWidth + 2 * Self.margin : 0
        )
    }

    /// Whether both cards fit with a useful amount of board between them.
    private func roomForBothCards(_ width: CGFloat) -> Bool {
        width >= Self.libraryWidth + Self.inspectorWidth + 480
    }

    /// The inspector card's contents as a sheet: the description or the
    /// conversation, then the selection's settings.
    /// On a phone the bar along the bottom describes the board, so the
    /// sheet has the conversation (with Claude's questions), once there is
    /// one, over the settings.
    private var compactInspector: some View {
        let talking = !editor.conversation.isEmpty || !editor.design.intent.decisions.isEmpty
        return VStack(spacing: 0) {
            // Each with the whole sheet: a phone has no room for both.
            if talking {
                Picker("Show", selection: $sheetTab) {
                    Text(AISettings.shared.assistantName).tag(SheetTab.claude)
                    Text("Settings").tag(SheetTab.settings)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, Theme.Spacing.regular)
                .padding(.top, Theme.Spacing.large)
                .padding(.bottom, Theme.Spacing.small)
            }
            if talking && sheetTab == .claude {
                ClaudeConversationPanel(editor: editor, showsTitle: false, showsTalk: true)
                    .frame(maxHeight: .infinity)
            } else {
                inspector
                    .frame(maxHeight: .infinity)
            }
        }
    }

    #if os(iOS)
    /// The sheets' tall size: three quarters, leaving the board in view.
    private static let sheetTall = PresentationDetent.fraction(0.75)

    /// The inspector sheet as it opens: full height for the conversation,
    /// whose replies run long, three quarters for settings.
    private var inspectorSheetOpenSize: PresentationDetent {
        let talking = !editor.conversation.isEmpty || !editor.design.intent.decisions.isEmpty
        return talking && sheetTab == .claude ? .large : Self.sheetTall
    }
    #endif

    /// On iPhone and iPad the re-route pill sits just under the view
    /// switcher, a small gap below it, clear of the Undo buttons.
    private func pillDock(top: CGFloat, insets: EdgeInsets) -> PillDock? {
        #if os(iOS)
        PillDock(
            top: top + Theme.Spacing.tight + topControlsHeight + Theme.Spacing.small
                + (noticeHeight > 0 ? noticeHeight + Theme.Spacing.small : 0),
            leading: max(insets.leading, Self.margin),
            trailing: max(insets.trailing, Self.margin),
            covered: UndoButtons.width + Theme.Spacing.small
        )
        #else
        nil
        #endif
    }

    private func canvas(insets: EdgeInsets, pillDock: PillDock?) -> some View {
        ZStack {
            switch editor.viewMode {
            case .board2D:
                BoardCanvas(editor: editor, insets: insets, pillDock: pillDock)
                    .onDrop(of: [.plainText], delegate: LibraryDropOnCanvas(editor: editor, part: $draggedPart))
            case .board3D:
                Board3DView(editor: editor, insets: insets, pillDock: pillDock)
            case .schematic:
                SchematicView(editor: editor, insets: insets)
            }
        }
        // While Claude works on the board, edits would be overwritten.
        // The 3D view still turns and zooms, and changes nothing.
        .allowsHitTesting(editor.aiActivity == nil || editor.viewMode == .board3D)
    }

    /// Below the view switcher and any notice under it, with a small gap.
    private var belowTopControls: CGFloat {
        topControlsHeight + Theme.Spacing.small + (noticeHeight > 0 ? noticeHeight + Theme.Spacing.small : 0)
    }

    /// The open space between the cards, holding what floats over the board.
    private var middle: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                VStack(spacing: Theme.Spacing.small) {
                    ViewModeSwitcher(editor: editor)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topControlsHeight = $0 }
                    NoticeBanner(editor: editor, onOpen: conversationOpener)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { noticeHeight = $0 }
                }
            }
            .overlay(alignment: .bottom) {
                bottomControls
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomControlsHeight = $0 }
            }
            #if os(iOS)
            // Without a keyboard there's no ⌘Z: Undo and Redo on the board.
            .overlay(alignment: .topLeading) {
                UndoButtons(editor: editor)
                    .padding(.top, belowTopControls)
            }
            // Rotating the selection without opening a menu.
            .overlay(alignment: .topTrailing) {
                Group {
                    if editor.hasMovableSelection && editor.viewMode != .schematic {
                        Button { editor.rotateSelection() } label: {
                            Image(systemName: "rotate.left")
                                .font(.body.weight(.medium))
                                .frame(width: 44, height: 44)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("Rotate 90°")
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                }
                .padding(.top, belowTopControls)
                .animation(.spring(duration: 0.3), value: editor.hasMovableSelection)
            }
            #endif
            .animation(.spring(duration: 0.35), value: editor.aiActivity == nil)
    }

    /// Along the bottom: the problems, and in the middle what Claude is doing
    /// or the bar to ask it for a change. In a narrow space the bar goes
    /// above the problems instead of beside them.
    private var bottomControls: some View {
        VStack(spacing: Theme.Spacing.small) {
            VoiceBar(voice: editor.voice)
            OffBoardBanner(editor: editor)
            RouteStatusBanner(editor: editor)
            ViewThatFits(in: .horizontal) {
                ZStack(alignment: .bottom) {
                    HStack {
                        ProblemsBadge(editor: editor)
                        Spacer(minLength: 0)
                        RouteButton(editor: editor)
                    }
                    claudeBar
                        .frame(minWidth: 320, maxWidth: 520)
                        .padding(.horizontal, 170)
                }
                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    HStack(spacing: Theme.Spacing.small) {
                        ProblemsBadge(editor: editor)
                        Spacer(minLength: 0)
                        RouteButton(editor: editor)
                    }
                    claudeBar
                }
            }
        }
        .animation(.spring(duration: 0.3), value: editor.partsOffBoard.isEmpty)
        .animation(.spring(duration: 0.3), value: editor.voice.isOn)
    }

    /// On a phone, once there's a conversation: opens it, whole, in the
    /// sheet.
    private var conversationOpener: (() -> Void)? {
        guard isCompact, !editor.conversation.isEmpty else { return nil }
        let tab = $sheetTab, inspector = $showsInspector
        return {
            tab.wrappedValue = .claude
            inspector.wrappedValue = true
        }
    }

    /// Always, unless the conversation beside the board has its own
    /// field. While Claude works it takes more for the same request.
    private var showsAskBar: Bool {
        isCompact || !(showsInspector && showsConversation)
    }

    @ViewBuilder
    private var claudeBar: some View {
        VStack(spacing: Theme.Spacing.small) {
            if editor.aiActivity != nil {
                AIActivityBar(editor: editor, describeCardShowing: editor.showsDescribePanel && showsInspector, onOpen: conversationOpener)
            }
            if showsAskBar {
                AskClaudeBar(editor: editor, showsTalk: isCompact, onShowConversation: conversationOpener)
                    .transition(.opacity)
            }
        }
    }

    /// The conversation with Claude, at the top of the sidebar, once
    /// there's a board to talk about. It holds the questions and the field
    /// for the next request, so the one over the board steps aside.
    private var conversationOnScreen: Bool {
        guard isCompact else { return showsInspector && showsConversation }
        let talking = !editor.conversation.isEmpty || !editor.design.intent.decisions.isEmpty
        return showsInspector && talking && sheetTab == .claude
    }

    private var showsConversation: Bool {
        !editor.showsDescribePanel && (!editor.design.parts.isEmpty || !editor.conversation.isEmpty || !editor.design.intent.decisions.isEmpty)
    }

    @ViewBuilder
    private var inspector: some View {
        let selected = editor.selectedParts
        if selected.count == 1, let part = selected.first {
            // A new inspector for each part (and each copper selection
            // below): what's typed in a field belongs to the one it was
            // typed for, and must not land on the next one selected.
            PartInspector(editor: editor, part: part)
                .id(part.id)
        } else if selected.count > 1 {
            MultiPartInspector(editor: editor)
        } else if !editor.selectedTexts.isEmpty {
            TextInspector(editor: editor)
                .id(editor.selectedTexts)
        } else if !editor.selectedTracks.isEmpty || !editor.selectedVias.isEmpty {
            CopperInspector(editor: editor)
                .id([AnyHashable(editor.selectedTracks), AnyHashable(editor.selectedVias)])
        } else {
            BoardInspector(editor: editor)
        }
    }
}

/// A rounded glass panel floating over the board.
private struct FloatingCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxHeight: .infinity, alignment: .top)
            .clipShape(.rect(cornerRadius: Theme.Radius.card))
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.card))
    }
}

/// 2D, 3D or schematic, floating at the top of the editor.
#if os(iOS)
/// Undo and Redo, floating at the board's corner while there's something
/// to undo or redo.
private struct UndoButtons: View {
    static let width: CGFloat = 40

    let editor: EditorModel
    /// Bumped when the undo stack changes, which isn't observable.
    @State private var changes = 0

    var body: some View {
        let _ = changes
        let _ = editor.design
        let manager = editor.undoManager
        let canUndo = manager?.canUndo ?? false, canRedo = manager?.canRedo ?? false
        Group {
            if canUndo || canRedo {
                VStack(spacing: 0) {
                    Button { manager?.undo() } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .frame(width: Self.width, height: 38)
                            .contentShape(.rect)
                    }
                    .disabled(!canUndo)
                    .accessibilityLabel(manager.map { $0.undoActionName.isEmpty ? "Undo" : "Undo \($0.undoActionName)" } ?? "Undo")
                    Divider().frame(width: 22)
                    Button { manager?.redo() } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .frame(width: Self.width, height: 38)
                            .contentShape(.rect)
                    }
                    .disabled(!canRedo)
                    .accessibilityLabel("Redo")
                }
                .font(.body.weight(.medium))
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .glassEffect(.regular.interactive(), in: .capsule)
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: canUndo || canRedo)
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup)) { _ in changes += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)) { _ in changes += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)) { _ in changes += 1 }
    }
}
#endif

private struct ViewModeSwitcher: View {
    @Bindable var editor: EditorModel
    @Namespace private var highlight

    /// Even padding keeps the highlight's capsule concentric with the glass.
    private static let inset: CGFloat = 4

    var body: some View {
        HStack(spacing: 2) {
            ForEach(EditorModel.ViewMode.allCases) { mode in
                let selected = editor.viewMode == mode
                Button {
                    withAnimation(.spring(duration: 0.3)) { editor.viewMode = mode }
                } label: {
                    Text(mode.title)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 5)
                        .frame(minWidth: 58)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Color.primary.opacity(0.1))
                                    .matchedGeometryEffect(id: "selection", in: highlight)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(Self.inset)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
        .help("Switch between the 2D editor (⌘1), the 3D view (⌘2) and the schematic (⌘3)")
    }
}

/// A short message floating over the canvas, e.g. why an edit was refused.
/// Disappears on its own; nothing needs dismissing. Its time to be read
/// runs only while the app is on screen: one that arrives in the
/// background (routing finishing there) waits to be seen.
private struct NoticeBanner: View {
    let editor: EditorModel
    @Environment(\.scenePhase) private var scenePhase
    /// Opens the conversation the notice came from, on a phone, where it
    /// isn't on screen.
    var onOpen: (() -> Void)?

    var body: some View {
        if let notice = editor.notice {
            let words = notice.message.split(separator: " ").count
            VStack(alignment: .leading, spacing: 2) {
                Label(notice.message, systemImage: "exclamationmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .lineLimit(onOpen == nil ? nil : 3)
                if onOpen != nil {
                    Text("Tap to read the conversation")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .contentShape(.rect)
            .onTapGesture {
                guard let onOpen else { return }
                withAnimation { editor.notice = nil }
                onOpen()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .id(notice.id)
            .task(id: NoticeTimer(notice: notice.id, onScreen: scenePhase == .active)) {
                guard scenePhase == .active else { return }
                // Long enough to read: about three words a second.
                do { try await Task.sleep(for: .seconds(min(max(4, Double(words) / 3), 12))) } catch { return }
                withAnimation { editor.notice = nil }
            }
            .accessibilityAddTraits(onOpen == nil ? .isStaticText : .isButton)
        }
    }
}

private struct NoticeTimer: Equatable {
    let notice: UUID
    let onScreen: Bool
}

/// Routes the board, once it has parts: an unwired board is wired first
/// (Start), a wired one has what's left routed.
private struct RouteButton: View {
    let editor: EditorModel

    var body: some View {
        if editor.aiActivity == nil, editor.design.parts.count > 1 {
            let wired = !editor.design.nets.isEmpty
            if !wired || editor.analysis.unroutedCount > 0 {
                Button {
                    if wired { editor.autoroute() } else { editor.start() }
                } label: {
                    Label(wired ? "Route" : "Wire & Route", systemImage: wired ? "point.topleft.down.to.point.bottomright.curvepath" : "sparkles")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(!wired && !editor.canStart)
                .help(wired ? "Route the connections that aren't routed yet" : "\(AISettings.shared.assistantName) completes the circuit, then the board is routed")
                .transition(.opacity)
            }
        }
    }
}

/// Shows whether the design has problems; click to list them and select the
/// parts involved.
private struct ProblemsBadge: View {
    @Bindable var editor: EditorModel
    /// The list's height, so on a phone the sheet is as tall as it needs.
    @State private var listHeight: CGFloat = 120

    var body: some View {
        let problems = editor.analysis.problems
        let blocking = problems.filter { $0.severity != .todo }
        let todo = problems.first { $0.severity == .todo }
        Button {
            editor.showsProblemList.toggle()
        } label: {
            HStack(spacing: Theme.Spacing.small) {
                if blocking.isEmpty {
                    Label("No problems", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label(blocking.count == 1 ? "1 problem" : "\(blocking.count) problems", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(blocking.contains { $0.severity == .error } ? Color.red : Color.orange)
                }
                if todo != nil {
                    Label("\(editor.analysis.unroutedCount) unrouted", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .disabled(problems.isEmpty)
        #if DEBUG
        // `-problems YES` opens the list, for screenshots.
        .task {
            guard UserDefaults.standard.bool(forKey: "problems") else { return }
            try? await Task.sleep(for: .seconds(2))
            editor.showsProblemList = true
        }
        #endif
        .popover(isPresented: $editor.showsProblemList, arrowEdge: .top) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(problems) { problem in
                        ProblemRow(
                            problem: problem,
                            icon: icon(for: problem.severity),
                            show: {
                                editor.showsProblemList = false
                                editor.focus(on: problem)
                            },
                            fix: fix(problem),
                            fixHelp: problem.text != nil ? "Move it to the nearest clear spot" : problem.reroutes ? "Route these tracks again, clear of the other net" : "Ask \(AISettings.shared.assistantName) to fix it",
                            canFix: editor.aiActivity == nil
                        )
                    }
                }
                .padding(10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            #if os(macOS)
            .frame(width: 380)
            .frame(maxHeight: 420)
            #else
            // On a phone, a sheet just tall enough for the list.
            .padding(.top, Theme.Spacing.regular)
            .presentationCompactAdaptation(.sheet)
            .presentationDetents([.height(min(listHeight + 44, 560))])
            .presentationDragIndicator(.visible)
            #endif
        }
    }

    /// A text the fab would spoil the app moves clear itself, and copper too
    /// close to another net the router routes again; anything else but
    /// what routing does goes to the assistant, as a request.
    private func fix(_ problem: DesignAnalysis.Problem) -> (() -> Void)? {
        if let text = problem.text { return { editor.moveTextClear(text) } }
        guard problem.severity != .todo else { return nil }
        if problem.reroutes {
            return {
                editor.showsProblemList = false
                editor.rerouteCrowdedCopper()
            }
        }
        return {
            editor.showsProblemList = false
            editor.fixWithAssistant(problem.message)
        }
    }

    private func icon(for severity: DesignAnalysis.Problem.Severity) -> String {
        switch severity {
        case .error: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .todo: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }
}

/// One problem in the list: clicking it selects its parts and shows where
/// it is. A problem with no place on the board (the outline is open, say)
/// can't be shown.
private struct ProblemRow: View {
    let problem: DesignAnalysis.Problem
    let icon: String
    let show: () -> Void
    /// Puts it right: the app itself, or the assistant.
    var fix: (() -> Void)?
    var fixHelp = ""
    /// False while the assistant or the router is busy.
    var canFix = true
    @State private var isHovered = false

    private var canShow: Bool { !problem.parts.isEmpty || problem.location != nil }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
            Button(action: show) {
                Label(problem.message, systemImage: icon)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(isHovered && canShow ? Color.primary.opacity(0.07) : .clear, in: .rect(cornerRadius: Theme.Radius.control))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canShow)
            .onHover { isHovered = $0 }
            .help(canShow ? "Show where it is" : "")
            if let fix {
                Button("Fix", action: fix)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(fixHelp)
                    .disabled(!canFix)
            }
        }
    }
}

/// Instructions while a track is being drawn.
private struct RouteStatusBanner: View {
    let editor: EditorModel

    var body: some View {
        if let status = editor.routeStatus {
            Text(status)
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, Theme.Spacing.regular)
        } else if editor.tool == .route {
            Text("Click a pad to start a track. Press X or Esc to stop routing.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, Theme.Spacing.regular)
        }
    }
}

/// A magnifying glass framing a square: zoom to the whole board. (Two
/// arrows would read as "enter full screen".)
struct ZoomToFitIcon: View {
    var body: some View {
        Image(systemName: "magnifyingglass")
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    let side = proxy.size.width
                    RoundedRectangle(cornerRadius: side * 0.035)
                        .stroke(lineWidth: side * 0.065)
                        .frame(width: side * 0.27, height: side * 0.27)
                        .position(x: side * 0.415, y: proxy.size.height * 0.415)
                }
            }
    }
}
