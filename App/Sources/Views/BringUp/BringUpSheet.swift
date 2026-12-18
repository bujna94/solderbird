import PCBCore
import PCBRules
import SwiftUI

extension EditorModel {
    /// Opens the bring-up check, once the board is finished.
    func openBringUpCheck() {
        guard bringUpBlocked == nil else { return }
        clearSelection()
        bringUpCheck.refresh()
        showsBringUp = true
    }
}

/// The bring-up check: before a newly made board is powered for the first
/// time, a multimeter check, step by step. Each step shows the board in 3D
/// with the pads to touch lit and the probes on them, the meter set as it
/// should be with the reading to expect, and asks whether it read like that.
struct BringUpSheet: View {
    let editor: EditorModel
    let check: BringUpCheck
    @Environment(\.dismiss) private var dismiss

    /// The side of the board the 3D view is showing, as the user turns it.
    @State private var seen = BoardSide.top
    @State private var recenter = 0
    @State private var turnOver = 0
    @State private var confirmsStartOver = false
    @State private var keys: Any?
    /// The sheet's size, which decides how it's laid out.
    @State private var size = CGSize.zero
    /// The list of steps, where it has no column of its own.
    @State private var showsSteps = false
    @State private var keyboardUp = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// How the list of steps, the board and the step share the sheet.
    private enum Layout {
        /// Side by side: the Mac's window, and an iPad's full width.
        case columns
        /// The board beside the step, the list behind a button: an iPad's
        /// sheet, a phone on its side.
        case pair
        /// The board over the step, the list behind a button: a phone.
        case stack
    }

    private var layout: Layout {
        #if os(macOS)
        .columns
        #else
        // Until it's measured, by the kind of screen.
        let width = size.width > 0 ? size.width : sizeClass == .compact ? 400 : 800
        return width >= 1000 ? .columns : width >= 640 ? .pair : .stack
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
                .overlay(alignment: .leading) { progress }
            content
        }
        #if os(macOS)
        .frame(minWidth: 1100, idealWidth: 1320, maxWidth: .infinity, minHeight: 720, idealHeight: 860, maxHeight: .infinity)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(.easeOut(duration: 0.25)) { keyboardUp = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.25)) { keyboardUp = false }
        }
        .sheet(isPresented: $showsSteps) { stepsSheet }
        #endif
        .onChange(of: editor.document.revision, initial: true) { check.refresh() }
        .onAppear(perform: watchKeys)
        .onDisappear(perform: stopWatchingKeys)
        #if os(iOS)
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            check.go(to: check.position + (press.key == .rightArrow ? 1 : -1))
            return .handled
        }
        #endif
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: Theme.Spacing.regular) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.14))
                MeterIcon().foregroundStyle(.tint)
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("Bring-Up Check").font(.headline)
                Text("\(editor.documentName) · before you power it the first time")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let plan = check.plan, plan.ready, !plan.steps.isEmpty {
                if layout == .columns {
                    startOver
                } else {
                    Button("Steps", systemImage: "list.bullet") { showsSteps = true }
                        .labelStyle(.iconOnly)
                        .help("Every step, and how each one went")
                }
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.borderedProminent)
                .help("Back to the editor (Esc)")
        }
        .padding(.horizontal, Theme.Spacing.large)
        .padding(.vertical, Theme.Spacing.regular)
    }

    private var startOver: some View {
        Button("Start Over", systemImage: "arrow.counterclockwise") { confirmsStartOver = true }
            .disabled(check.answers.isEmpty)
            .help("Clear the answers and start from the first step")
            .confirmationDialog("Clear every answer?", isPresented: $confirmsStartOver) {
                Button("Clear Answers", role: .destructive) { check.startOver() }
            } message: {
                Text("The check starts again from the first step.")
            }
    }

    #if os(iOS)
    /// The list of steps as a sheet of its own. Choosing a step goes there.
    @ViewBuilder
    private var stepsSheet: some View {
        if let plan = check.plan {
            NavigationStack {
                BringUpStepList(check: check, plan: plan)
                    .navigationTitle("Steps")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { startOver }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsSteps = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .onChange(of: check.position) { showsSteps = false }
        }
    }
    #endif

    @ViewBuilder
    private var progress: some View {
        if let plan = check.plan, !plan.steps.isEmpty {
            let done = Double(plan.steps.filter { check.answers[$0.id] != nil }.count) / Double(plan.steps.count)
            GeometryReader { proxy in
                Capsule()
                    .fill(.tint)
                    .frame(width: proxy.size.width * done, height: 3)
                    .animation(.easeOut(duration: 0.5), value: done)
            }
            .frame(height: 3)
            .accessibilityElement()
            .accessibilityLabel("Steps answered")
            .accessibilityValue("\(Int((done * 100).rounded())) percent")
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let failure = check.failure {
            message(icon: "exclamationmark.octagon.fill", tint: .red, title: "The check couldn’t be worked out", text: failure)
        } else if let plan = check.plan {
            if !plan.ready || plan.steps.isEmpty {
                message(icon: "exclamationmark.triangle.fill", tint: .orange, title: "Not ready for a bring-up check", text: plan.blocked ?? "There’s nothing to check on this board yet.")
            } else {
                // One arrangement turned on its side rather than three
                // views: the board in 3D stays the same view when a phone
                // is turned, and isn't built again.
                let stacked = layout == .stack
                let arrangement = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                arrangement {
                    if layout == .columns {
                        BringUpStepList(check: check, plan: plan)
                            .frame(width: 260)
                        Divider()
                    }
                    // Over the step on a phone, and out of the keyboard's
                    // way while a note is typed.
                    board
                        .frame(height: stacked ? (keyboardUp ? 96 : min(max(size.height * 0.36, 190), 360)) : nil)
                    Divider()
                    step(in: plan)
                        .frame(width: stacked ? nil : layout == .columns ? 440 : min(400, size.width * 0.5))
                }
            }
        } else {
            HStack(spacing: Theme.Spacing.small) {
                ProgressView().controlSize(.small)
                Text("Working out what to check…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The step being done, or the summary, over Back and Next.
    private func step(in plan: BringUpPlan) -> some View {
        let margin = layout == .stack ? Theme.Spacing.large : Theme.Spacing.large + 4
        return VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    Group {
                        switch check.page {
                        case .step(let index)?:
                            BringUpStepView(editor: editor, check: check, step: plan.steps[index])
                                .id(plan.steps[index].id)
                        case .summary?:
                            BringUpSummary(check: check)
                        case nil:
                            EmptyView()
                        }
                    }
                    .padding(margin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Each step starts from its top.
                .id(check.position)
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                // The keyboard leaves little of a phone: the note being
                // typed goes to the top of what's left, whole.
                .onChange(of: keyboardUp) {
                    guard keyboardUp else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        withAnimation { reader.scrollTo(BringUpTrouble.noteID, anchor: .top) }
                    }
                }
                #endif
            }
            // While a note is typed the room is the note's: Back and Next
            // come back with the keyboard gone.
            if !keyboardUp {
                Divider()
                footer
                    .padding(.horizontal, margin)
                    .padding(.vertical, Theme.Spacing.regular)
            }
        }
    }

    private func message(icon: String, tint: Color, title: String, text: String) -> some View {
        VStack(spacing: Theme.Spacing.regular) {
            Image(systemName: icon)
                .font(.system(size: 30))
                .foregroundStyle(tint)
            Text(title).font(.title3.weight(.semibold))
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .padding(.horizontal, Theme.Spacing.large)
            Button("Back to the Editor") { dismiss() }
                .controlSize(.large)
                .padding(.top, Theme.Spacing.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - The board

    private var board: some View {
        let step = check.currentStep
        // Without the Mac's width, the note and the buttons under the
        // board don't fit in a row with their names.
        let tight = layout != .columns
        return ZStack {
            BringUpBoardView(editor: editor, target: target(for: step), recenter: recenter, turnOver: turnOver, seen: $seen)
            if let step, step.red != nil || step.black != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if let red = step.red { ProbeChip(lead: .red, text: red.label) }
                    if let black = step.black { ProbeChip(lead: .black, text: black.label) }
                }
                .padding(Theme.Spacing.regular)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if let note = sideNote(for: step) {
                Text(note)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    .padding(tight ? .all : .bottom, Theme.Spacing.regular)
                    .padding(.trailing, tight ? 96 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: tight ? .bottomLeading : .bottom)
                    .allowsHitTesting(false)
            }
            if step != nil {
                HStack(spacing: tight ? 10 : 2) {
                    Button("Turn Over", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") { turnOver += 1 }
                        .help("See the other side")
                    Button("Re-center", systemImage: "scope") { recenter += 1 }
                        .help("Back to this step’s view (or double-click the board)")
                }
                .labelStyle(BoardButtonLabel(iconOnly: tight))
                .buttonStyle(.borderless)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(Theme.Spacing.regular)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The parts a step is about, its probes and where to look from.
    private func target(for step: BringUpPlan.Step?) -> BringUpTarget {
        guard let step else { return BringUpTarget(key: "summary") }
        let design = editor.design
        let references = Set(step.highlight + [step.red?.part, step.black?.part].compactMap { $0 })
        let parts = design.parts.filter { references.contains($0.reference) }
        let pads = design.padInstances()
        let probes: [ProbeSpot] = [(ProbeSpot.Lead.red, step.red), (.black, step.black)].compactMap { lead, probe in
            guard let probe else { return nil }
            let side: BoardSide = probe.side == "bottom" ? .bottom : .top
            let part = parts.first { $0.reference == probe.part }
            let layer = side == .top ? CopperLayer.top : CopperLayer.bottom(of: design.board.stackup)
            let candidates = pads.filter { $0.part == part?.id && $0.pad.number == probe.pad }
            let pad = candidates.first { $0.layers.contains(layer) } ?? candidates.first
            return ProbeSpot(lead: lead, point: .mm(probe.x, probe.y), side: side, pad: pad?.contour)
        }
        let points = probes.isEmpty
            ? parts.flatMap { part -> [Point] in
                guard let box = design.courtyard(of: part)?.bounds else { return [part.placement.position] }
                return [box.min, box.max]
            }
            : probes.map(\.point)
        let side = probes.first?.side ?? (!parts.isEmpty && parts.allSatisfy { $0.placement.side == .bottom } ? .bottom : .top)
        return BringUpTarget(spotlight: parts.isEmpty ? nil : Set(parts.map(\.id)), probes: probes, points: points, side: side, key: step.id)
    }

    /// What the view can't show from where it is: a probe on the other side.
    private func sideNote(for step: BringUpPlan.Step?) -> String? {
        guard let step else { return seen == .bottom ? "Underneath the board" : nil }
        let seenName = seen == .bottom ? "bottom" : "top"
        let hidden = [("red", step.red), ("black", step.black)].filter { $0.1 != nil && $0.1?.side != seenName }
        if hidden.isEmpty { return seen == .bottom ? "Underneath the board" : nil }
        if hidden.count == 2 || step.red == nil || step.black == nil {
            return "\(seen == .bottom ? "On top of" : "Underneath") the board: turn it over"
        }
        return "The \(hidden[0].0) probe goes \(seen == .bottom ? "on top" : "underneath")"
    }

    // MARK: - Footer

    private var footer: some View {
        let pages = check.pages
        let position = check.position
        let page = check.page
        let last = position >= pages.count - 1
        let summary = pages.firstIndex(of: .summary) ?? pages.count - 1
        let answered = check.currentStep.map { check.answers[$0.id] != nil } ?? false
        // After the last step, back to the summary.
        let next = last && check.currentStep != nil ? summary : position + 1
        let label: String? = switch page {
        case .summary?: last ? nil : "First Power-Up"
        case .step?: last ? "Finish" : !answered ? (check.currentStep?.optional == true ? "Skip" : "Skip for Now") : "Next"
        case nil: nil
        }
        let prominent = answered || (page == .summary && check.readyToPower)
        return HStack {
            Button {
                check.go(to: position - 1)
            } label: {
                Label("Back", systemImage: "chevron.left")
            }
            .disabled(position == 0)
            .help("The step before (←)")
            Spacer()
            if let label {
                Button {
                    check.go(to: next)
                } label: {
                    HStack(spacing: 4) {
                        Text(label)
                        Image(systemName: "chevron.right")
                    }
                    .frame(minWidth: 110)
                }
                .buttonStyle(ProminentIf(prominent))
                .help("The next step (→)")
            }
        }
        .controlSize(.large)
    }

    // MARK: - Keys

    /// ← and → go back and on, except while typing.
    private func watchKeys() {
        #if os(macOS)
        let check = check
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  !(event.window?.firstResponder is NSText),
                  event.specialKey == .leftArrow || event.specialKey == .rightArrow
            else { return event }
            check.go(to: check.position + (event.specialKey == .rightArrow ? 1 : -1))
            return nil
        }
        #endif
    }

    private func stopWatchingKeys() {
        #if os(macOS)
        if let keys { NSEvent.removeMonitor(keys) }
        #endif
        keys = nil
    }
}

/// The buttons over the board: named, or only their icons on a phone.
private struct BoardButtonLabel: LabelStyle {
    let iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            Label(configuration).labelStyle(.iconOnly).font(.title3)
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}

/// Bordered, or prominent once there's a clear way on.
private struct ProminentIf: PrimitiveButtonStyle {
    let prominent: Bool
    init(_ prominent: Bool) { self.prominent = prominent }

    func makeBody(configuration: Configuration) -> some View {
        if prominent {
            Button(configuration).buttonStyle(.borderedProminent)
        } else {
            Button(configuration).buttonStyle(.bordered)
        }
    }
}

// MARK: - Probes

struct ProbeDot: View {
    let lead: ProbeSpot.Lead

    var body: some View {
        Circle()
            .fill(lead == .red ? Color(.sRGB, red: 0.88, green: 0.14, blue: 0.25) : Color(.sRGB, red: 0.12, green: 0.11, blue: 0.13))
            .frame(width: 14, height: 14)
            .padding(3)
            .background(Circle().fill(lead == .red ? Color(.sRGB, red: 1, green: 0.83, blue: 0.85) : Color(.sRGB, red: 0.86, green: 0.84, blue: 0.87)))
            .accessibilityHidden(true)
    }
}

private struct ProbeChip: View {
    let lead: ProbeSpot.Lead
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            ProbeDot(lead: lead)
            Text(lead == .red ? "Red" : "Black").fontWeight(.semibold)
            Text(text).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.callout)
        .padding(.leading, 4)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
    }
}

// MARK: - The list of steps

private struct BringUpStepList: View {
    let check: BringUpCheck
    let plan: BringUpPlan

    #if os(macOS)
    private static let rowFont = Font.callout
    private static let rowPadding: CGFloat = 5
    #else
    // Rows a finger taps.
    private static let rowFont = Font.body
    private static let rowPadding: CGFloat = 10
    #endif

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    let pages = check.pages
                    ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                        row(page, at: index, pages: pages)
                            .id(index)
                    }
                }
                .padding(Theme.Spacing.small)
            }
            .onChange(of: check.position, initial: true) { _, position in
                withAnimation { reader.scrollTo(position) }
            }
        }
        .background(.background.secondary)
    }

    @ViewBuilder
    private func row(_ page: BringUpCheck.Page, at index: Int, pages: [BringUpCheck.Page]) -> some View {
        let here = index == check.position
        switch page {
        case .summary:
            Button { check.go(to: index) } label: {
                Label("Ready to power up?", systemImage: "sparkles")
                    .font(.callout.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background {
                        RoundedRectangle(cornerRadius: Theme.Radius.control)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(here ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
                            .background(here ? Color.accentColor.opacity(0.1) : .clear, in: .rect(cornerRadius: Theme.Radius.control))
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.vertical, 6)
        case .step(let number):
            let step = plan.steps[number]
            let previous = index > 0 ? pages[index - 1] : nil
            let previousSection: String? = if case .step(let other)? = previous { plan.steps[other].section } else { nil }
            VStack(alignment: .leading, spacing: 2) {
                if previousSection != step.section, let section = check.section(of: step) {
                    Text(section.title.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.top, index == 0 ? 2 : 12)
                        .padding(.bottom, 2)
                }
                Button { check.go(to: index) } label: {
                    HStack(spacing: 8) {
                        StepStatusIcon(answer: check.answers[step.id], current: here, number: number + 1)
                        Text(step.title)
                            .fontWeight(here ? .semibold : .regular)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if step.optional == true {
                            Text("Optional").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .font(Self.rowFont)
                    .padding(.horizontal, 10)
                    .padding(.vertical, Self.rowPadding)
                    .background(here ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: Theme.Radius.control))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(here ? .isSelected : [])
            }
        }
    }
}

private struct StepStatusIcon: View {
    let answer: BringUpCheck.Answer?
    let current: Bool
    let number: Int

    var body: some View {
        ZStack {
            switch answer?.result {
            case .yes?:
                Circle().fill(.green)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            case .no?:
                Circle().fill(.red)
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            case .other?:
                Circle().fill(.orange)
                Image(systemName: "questionmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            case nil:
                Circle().fill(current ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.08)))
                Text("\(number)").font(.system(size: 10, weight: .semibold)).foregroundStyle(current ? .white : .secondary)
            }
        }
        .frame(width: 22, height: 22)
    }
}

// MARK: - A step

private struct BringUpStepView: View {
    let editor: EditorModel
    let check: BringUpCheck
    let step: BringUpPlan.Step
    @State private var advance: Task<Void, Never>?

    private var mode: MeterMode { MeterMode(step.mode) }

    var body: some View {
        let section = check.section(of: step)
        let sections = check.plan?.sections ?? []
        let firstOfSection = check.steps.first { $0.section == step.section }?.id == step.id
        let answer = check.answers[step.id]
        let off = mode == .look
        VStack(alignment: .leading, spacing: Theme.Spacing.regular) {
            if firstOfSection, let section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\((sections.firstIndex { $0.id == section.id } ?? 0) + 1) · \(section.title)".uppercased())
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tint)
                    Text(section.intro)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Theme.Spacing.regular)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: Theme.Radius.panel))
            }
            if !firstOfSection || step.optional == true {
                HStack(spacing: 6) {
                    if !firstOfSection, let section { Text(section.title) }
                    if step.optional == true {
                        Text("Optional")
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.07), in: .capsule)
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(step.title)
                    .font(.title2.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(step.instruction)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .top, spacing: Theme.Spacing.regular) {
                Multimeter(mode: mode, display: step.expect.display, unit: step.expect.unit, beep: step.expect.beep)
                    .frame(width: 130)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 6)
                VStack(alignment: .leading, spacing: 4) {
                    Text(off ? "METER" : "DIAL").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                    Text(off ? "Not needed: look closely" : mode.name).font(.headline)
                    if !off {
                        Text("SHOULD READ").font(.caption2.weight(.bold)).foregroundStyle(.secondary).padding(.top, 8)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(step.expect.display.isEmpty ? "—" : step.expect.display)
                                .font(.system(size: 28, weight: .bold).monospacedDigit())
                            if let unit = step.expect.unit {
                                Text(unit).font(.headline).foregroundStyle(.secondary)
                            }
                        }
                        if let beep = step.expect.beep {
                            Label(beep ? "Beeps" : "No beep", systemImage: beep ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(beep ? Color.green.opacity(0.15) : Color.primary.opacity(0.07), in: .capsule)
                                .foregroundStyle(beep ? Color.green : Color.secondary)
                        }
                    }
                    Text(step.expect.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
            }
            .padding(Theme.Spacing.regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: Theme.Radius.panel + 4))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel + 4).strokeBorder(.separator))

            Label {
                Text(step.why).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Text(off ? "Does it look like this?" : "Did it read like this?").font(.headline)
                HStack(spacing: Theme.Spacing.small) {
                    choice(.yes, "Yes", systemImage: "checkmark", tint: .green, answer: answer)
                    choice(.no, "No", systemImage: "xmark", tint: .red, answer: answer)
                    choice(.other, "Other", systemImage: nil, tint: .orange, answer: answer)
                }
                if let answer, answer.result != .yes {
                    BringUpTrouble(editor: editor, check: check, step: step, answer: answer)
                }
            }
            .padding(.top, Theme.Spacing.small)
        }
        .onDisappear { advance?.cancel() }
    }

    private func choice(_ result: BringUpCheck.Answer.Result, _ title: String, systemImage: String?, tint: Color, answer: BringUpCheck.Answer?) -> some View {
        let chosen = answer?.result == result
        return Button {
            choose(result, keeping: answer)
        } label: {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage).fontWeight(.bold) }
                Text(title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .foregroundStyle(chosen ? tint : .primary)
            .background(chosen ? tint.opacity(0.12) : Color.primary.opacity(0.04), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(chosen ? tint : Color.primary.opacity(0.15), lineWidth: chosen ? 1.5 : 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func choose(_ result: BringUpCheck.Answer.Result, keeping answer: BringUpCheck.Answer?) {
        advance?.cancel()
        check.answer(step.id, BringUpCheck.Answer(result: result, note: result == .yes ? nil : answer?.note, at: .now))
        // As expected: on to the next step, after a moment to see it ticked.
        guard result == .yes else { return }
        let position = check.position
        advance = Task {
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, check.position == position else { return }
            check.go(to: position + 1)
        }
    }
}

// MARK: - When it didn't read as expected

private struct BringUpTrouble: View {
    let editor: EditorModel
    let check: BringUpCheck
    let step: BringUpPlan.Step
    let answer: BringUpCheck.Answer
    @FocusState private var editingNote: Bool

    private var assistant: String { AISettings.shared.assistantName }

    /// The note and its question, to scroll to while it's typed.
    static let noteID = "bring-up-note"

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.regular) {
            VStack(alignment: .leading, spacing: 4) {
                Text(answer.result == .other ? "What happened?" : "What did it read? (optional)")
                    .font(.callout.weight(.semibold))
                TextField(
                    "Note",
                    text: Binding(
                        get: { answer.note ?? "" },
                        set: { note in check.answer(step.id, BringUpCheck.Answer(result: answer.result, note: note, at: .now)) }
                    ),
                    prompt: Text(answer.result == .other ? "For example: it beeped for a second, then read 1.2 kΩ" : "For example: 0.3 Ω and a steady beep"),
                    axis: .vertical
                )
                .labelsHidden()
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .focused($editingNote)
            }
            .id(Self.noteID)
            .onAppear {
                if answer.result == .other && (answer.note ?? "").isEmpty { editingNote = true }
            }

            if !step.ifNot.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("What to look at", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.orange)
                    ForEach(Array(step.ifNot.enumerated()), id: \.offset) { _, hint in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(.orange).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                            Text(hint).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.callout)
                    }
                }
                .padding(Theme.Spacing.regular)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: .rect(cornerRadius: Theme.Radius.panel))
            }

            askBox
                .padding(Theme.Spacing.regular)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.07), in: .rect(cornerRadius: Theme.Radius.panel))
        }
    }

    /// The question in the conversation, and what came back for it. Kept
    /// by the check, so it's still found after going to another step.
    private var exchange: (asked: Bool, reply: ChatEntry?, thinking: Bool) {
        guard let question = check.question(for: step.id) else { return (false, nil, false) }
        let conversation = editor.conversation
        let sent = conversation.indices.first { $0 >= question.from && conversation[$0].role == .user && conversation[$0].text == question.shown }
        let answered = sent.flatMap { index in conversation[(index + 1)...].first { $0.role == .claude || $0.role == .problem } }
        // Stopped isn't an answer: the question can be asked again.
        let reply = answered.flatMap { $0.role == .problem && $0.text.hasPrefix("Stopped") ? nil : $0 }
        return (true, reply, sent != nil && answered == nil && editor.aiActivity != nil)
    }

    @ViewBuilder
    private var askBox: some View {
        let exchange = exchange
        if exchange.thinking, let activity = editor.aiActivity {
            HStack(alignment: .top, spacing: Theme.Spacing.small) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(assistant) is looking into it…").font(.callout.weight(.semibold))
                    if !activity.detail.isEmpty {
                        Text(activity.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                Button("Stop", systemImage: "stop.fill") { editor.cancelStart() }
                    .controlSize(.small)
            }
        } else if let reply = exchange.reply {
            VStack(alignment: .leading, spacing: 6) {
                Label("\(assistant) says", systemImage: "sparkles")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.tint)
                Text(reply.text)
                    .foregroundStyle(reply.role == .problem ? Color.red : Color.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let footnote = reply.footnote {
                    Divider()
                    Text(footnote).font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Text("Still stuck? \(assistant) knows this board: tell it what you saw and it suggests what could cause it and what to check. It won’t change the board.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if AISettings.shared.canUseAI {
                    Button(action: ask) {
                        Label("Ask \(assistant) About This", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .disabled(editor.aiActivity != nil)
                    .help(editor.aiActivity != nil ? "\(assistant) is busy with another job" : "Uses your API key, as other AI features do")
                } else {
                    AIAccessPrompt(purpose: "ask the AI")
                }
            }
        }
    }

    private func ask() {
        let saw = answer.note?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? (answer.result == .no ? "it didn’t read like that" : "something else happened")
        let shown = "Bring-up check, “\(step.title)”: \(saw)"
        let from = editor.conversation.count
        if editor.askClaude(Self.question(step, answer), shown: shown, remember: false) {
            check.asked(step.id, BringUpCheck.Question(from: from, shown: shown))
        }
    }

    /// What to say to the AI: a question, not a change.
    static func question(_ step: BringUpPlan.Step, _ answer: BringUpCheck.Answer) -> String {
        func probe(_ name: String, _ spot: BringUpPlan.Probe?) -> String? {
            spot.map { "\(name) probe on \($0.label) (net \($0.net))" }
        }
        let mode = MeterMode(step.mode)
        let setup = [mode == .look ? "a visual inspection, no meter" : "meter on \(mode.name.lowercased())", probe("red", step.red), probe("black", step.black)]
            .compactMap { $0 }.joined(separator: "; ")
        let reading = step.expect.display.isEmpty ? nil : step.expect.display + (step.expect.unit.map { " \($0)" } ?? "")
        let beep: String? = switch step.expect.beep {
        case true?: "beeps"
        case false?: "no beep"
        case nil: nil
        }
        let expected = [reading, beep].compactMap { $0 }.joined(separator: ", ")
        let saw = answer.note?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? (answer.result == .no ? "It didn't read like that." : "Something else happened.")
        return [
            "A question during the bring-up check, not a change: please answer it and leave the board as it is.",
            "I'm checking my newly made board with a multimeter before powering it for the first time.",
            "Step: \"\(step.title)\". \(step.instruction) (\(setup)).",
            "Expected: \(expected.isEmpty ? "" : "\(expected). ")\(step.expect.text)",
            "What I saw: \(saw)",
            "What could cause this on this board, and what should I check, in order?",
        ].joined(separator: "\n")
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - The summary

private struct BringUpSummary: View {
    let check: BringUpCheck

    private struct Verdict {
        let icon: String
        let tint: Color
        let title: String
        let text: String
    }

    var body: some View {
        let steps = check.steps
        let answers = check.answers
        let before = steps.filter { $0.section != "power" }
        let power = steps.filter { $0.section == "power" }
        let advice = check.plan?.sections.first { $0.id == "power" }
        let trouble = steps.filter { answers[$0.id].map { $0.result != .yes } ?? false }
        let troubleBefore = trouble.filter { $0.section != "power" }
        let missing = before.filter { $0.optional != true && answers[$0.id] == nil }
        let poweredUp = !power.isEmpty && power.allSatisfy { answers[$0.id]?.result == .yes }
        let verdict: Verdict = if !troubleBefore.isEmpty {
            Verdict(icon: "exclamationmark.octagon.fill", tint: .red, title: "Not yet: sort these out first", text: "\(troubleBefore.count == 1 ? "One check" : "\(troubleBefore.count) checks") didn’t read as expected. Powering the board now could damage it.")
        } else if !missing.isEmpty {
            Verdict(icon: "checklist", tint: .orange, title: "Almost there", text: "\(missing.count == 1 ? "One check is" : "\(missing.count) checks are") still to do before powering it.")
        } else if poweredUp && trouble.isEmpty {
            Verdict(icon: "checkmark.circle.fill", tint: .green, title: "Your board is up and running", text: "Every check read as expected, powered and unpowered.")
        } else {
            Verdict(icon: "checkmark.circle.fill", tint: .green, title: "Ready to power up", text: "Every check read as expected. Nothing is shorted, and the parts measure right.")
        }

        VStack(alignment: .leading, spacing: Theme.Spacing.regular) {
            Image(systemName: verdict.icon)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(verdict.tint)
                .frame(width: 54, height: 54)
                .background(verdict.tint.opacity(0.13), in: .rect(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 6) {
                Text(verdict.title).font(.title2.weight(.bold))
                Text(verdict.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if !trouble.isEmpty {
                VStack(spacing: Theme.Spacing.small) {
                    ForEach(trouble, id: \.id) { step in
                        troubleRow(step, answer: answers[step.id]!)
                    }
                }
            }

            if troubleBefore.isEmpty && !missing.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(missing.prefix(8), id: \.id) { step in
                        Button { check.go(toStep: step.id) } label: {
                            HStack(spacing: 8) {
                                Circle().fill(.orange).frame(width: 7, height: 7)
                                Text(step.title).frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    if missing.count > 8 {
                        Text("and \(missing.count - 8) more").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 6)
                    }
                }
            }

            if troubleBefore.isEmpty && missing.isEmpty, let advice, !poweredUp {
                VStack(alignment: .leading, spacing: 6) {
                    Text(advice.title).font(.callout.weight(.semibold)).foregroundStyle(.green)
                    Text(advice.intro).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if let first = power.first {
                        Button {
                            check.go(toStep: first.id)
                        } label: {
                            Label("Guide Me Through It", systemImage: "chevron.right")
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(.top, 4)
                    }
                }
                .padding(Theme.Spacing.regular)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08), in: .rect(cornerRadius: Theme.Radius.panel))
            }
        }
    }

    private func troubleRow(_ step: BringUpPlan.Step, answer: BringUpCheck.Answer) -> some View {
        let (label, tint): (String, Color) = switch answer.result {
        case .yes: ("As expected", .green)
        case .no: ("Didn’t read like that", .red)
        case .other: ("Something else", .orange)
        }
        return Button { check.go(toStep: step.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(step.title).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(tint.opacity(0.13), in: .capsule)
                }
                if let note = answer.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                    Text("“\(note)”").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if let hint = step.ifNot.first {
                    Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Theme.Spacing.regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: Theme.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(.separator))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
