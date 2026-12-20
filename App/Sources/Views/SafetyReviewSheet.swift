import PCBCore
import PCBRules
import SwiftUI

/// Before an AI-designed board is exported or ordered: what to confirm,
/// from the hazards found on the board. The assistant's engineering review
/// answers the points it can check on the board; those are set aside, and
/// only what's left for a person is ticked off, one checkbox each.
struct SafetyReviewSheet: View {
    let editor: EditorModel
    /// Whether the assistant can be asked to check the points: it has a key.
    let assistantAvailable: Bool
    /// The board's hazards as the sheet opened: known from the start, so
    /// the sheet opens at the size of what it shows.
    @State private var hazards: [SafetyReview.Hazard]
    @State private var confirmed: Set<String> = []
    @State private var showsVerified = false

    init(editor: EditorModel, assistantAvailable: Bool = SafetyReviewSheet.assistantIsSetUp) {
        self.editor = editor
        self.assistantAvailable = assistantAvailable
        _hazards = State(initialValue: SafetyReview.hazards(in: editor.design))
    }

    private static var assistantIsSetUp: Bool {
        #if DEBUG
        // `-offer YES` shows the offer without a key, for screenshots.
        if UserDefaults.standard.bool(forKey: "offer") { return true }
        #endif
        return AISettings.shared.client() != nil
    }

    /// What the assistant's review made of each point, for the board as it
    /// is: a change to the board empties them.
    private var answers: [String: PointCheck] {
        Dictionary(editor.design.intent.pointChecks.map { ($0.point, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var allChecks: [String] { hazards.flatMap { hazard in hazard.checks.map { SafetyReview.key(hazard, $0) } } }

    var body: some View {
        let answers = answers
        let mine = allChecks.filter { answers[$0]?.verdict != .verified }
        let verified = hazards.flatMap { hazard in
            hazard.checks.compactMap { check in
                answers[SafetyReview.key(hazard, check)].flatMap { $0.verdict == .verified ? Verified(check: check, note: $0.note) : nil }
            }
        }
        let state = Progress(mine: mine.count, ticked: mine.count(where: confirmed.contains), verified: verified.count)
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            header(state)
                .padding(Theme.Spacing.large)
            Divider()
            ScrollView {
                checklist(answers: answers, verified: verified)
                    .padding(Theme.Spacing.large)
            }
            Divider()
            footer(state)
                .padding(Theme.Spacing.large)
        }
        .frame(width: 560)
        // Shorter once the assistant has taken most of the points: about
        // the height of the ones left, each some two lines with its note.
        .frame(minHeight: verified.isEmpty ? 420 : 320, idealHeight: verified.isEmpty ? 640 : min(640, 330 + CGFloat(mine.count) * 50 + CGFloat(sections(answers)) * 40), maxHeight: 760)
        #else
        // A sheet as wide as the screen: the heading scrolls with the list,
        // and the button that finishes stays in reach at the bottom.
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.large + Theme.Spacing.tight) {
                    header(state)
                    checklist(answers: answers, verified: verified)
                }
                .padding(.horizontal, Theme.Spacing.large)
                .padding(.bottom, Theme.Spacing.large)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { footer(state) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { editor.cancelSafetyReview() }
                }
            }
        }
        #endif
    }

    /// How far the review is: the points left to the user and how many of
    /// them are ticked, and the points the assistant verified.
    private struct Progress {
        var mine: Int, ticked: Int, verified: Int
        var done: Bool { mine + verified > 0 && ticked == mine }
    }

    fileprivate struct Verified: Hashable {
        var check: SafetyReview.Check
        var note: String
    }

    private var assistant: String { AISettings.shared.assistantName }

    /// A hazard whose points the assistant all verified has nothing to
    /// show among the user's; its points are under "Checked by".
    private func isShown(_ hazard: SafetyReview.Hazard, _ answers: [String: PointCheck]) -> Bool {
        hazard.checks.contains { answers[SafetyReview.key(hazard, $0)]?.verdict != .verified }
    }

    private func sections(_ answers: [String: PointCheck]) -> Int {
        hazards.count { isShown($0, answers) }
    }

    private func checklist(answers: [String: PointCheck], verified: [Verified]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.large) {
            if answers.isEmpty, assistantAvailable {
                offer
            }
            ForEach(hazards) { hazard in
                if isShown(hazard, answers) {
                    HazardSection(hazard: hazard, answers: answers, confirmed: $confirmed)
                }
            }
            if !verified.isEmpty {
                VerifiedSection(assistant: assistant, points: verified, isOpen: $showsVerified)
            }
            Text("Solderbird is free software and comes with no warranty. You're responsible for the board you have made.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// With no answers from the assistant for the board as it is: it can
    /// check the points, leaving the user the few it can't.
    private var offer: some View {
        let title = Text("Let \(assistant) check these")
            .font(.headline)
        let detail = Text("It checks each point against the board and its datasheets, fixes what it can, and leaves you only what it can't know. It takes a few minutes.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        let button = Button { editor.checkPointsWithAssistant() } label: {
            Label("Check with \(assistant)", systemImage: "sparkles")
                #if os(iOS)
                .frame(maxWidth: .infinity)
                #endif
        }
        .disabled(editor.aiActivity != nil)
        .accessibilityIdentifier("review-with-assistant")
        #if os(macOS)
        return HStack(alignment: .center, spacing: Theme.Spacing.regular) {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                title
                detail
            }
            Spacer(minLength: Theme.Spacing.small)
            button
        }
        .padding(Theme.Spacing.regular)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        #else
        return VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            title
            detail
            button
                .buttonStyle(.bordered)
                .controlSize(.large)
                .padding(.top, Theme.Spacing.tight)
        }
        .padding(Theme.Spacing.regular + Theme.Spacing.tight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        #endif
    }

    private func header(_ state: Progress) -> some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: Theme.Spacing.regular) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text("Review Before Manufacturing")
                    .font(.title2.weight(.semibold))
                Text(introduction(state))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #else
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 34))
                .foregroundStyle(.tint)
                .padding(.bottom, Theme.Spacing.tight)
            Text("Review Before Manufacturing")
                .font(.title2.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            Text(introduction(state))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        #endif
    }

    private func introduction(_ state: Progress) -> String {
        if state.verified == 0 {
            return "AI designed parts of this board. The checks catch shorts and broken design rules, but not a wrong circuit. Confirm each point; the board house builds exactly what you send."
        }
        if state.mine == 0 {
            return "\(assistant) checked the board against its datasheets and verified every point. Mark it as reviewed when you're ready; the board house builds exactly what you send."
        }
        return "\(assistant) checked the board against its datasheets and verified \(state.verified) of \(state.verified + state.mine) points. The other \(state.mine == 1 ? "one is" : "\(state.mine) are") yours to confirm; the board house builds exactly what you send."
    }

    private func progress(_ state: Progress) -> some View {
        Text(state.mine == 0 ? "\(assistant) verified every point" : "\(state.ticked) of \(state.mine) confirmed")
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    private func footer(_ state: Progress) -> some View {
        #if os(macOS)
        HStack {
            progress(state)
            Spacer()
            Button("Cancel") { editor.cancelSafetyReview() }
                .keyboardShortcut(.cancelAction)
            Button(continueTitle) { editor.finishSafetyReview() }
                .keyboardShortcut(.defaultAction)
                .disabled(!state.done)
        }
        #else
        VStack(spacing: Theme.Spacing.small) {
            progress(state)
            Button { editor.finishSafetyReview() } label: {
                Text(continueTitle)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!state.done)
        }
        .padding(.horizontal, Theme.Spacing.large)
        .padding(.vertical, Theme.Spacing.regular)
        .frame(maxWidth: .infinity)
        .background(.bar)
        #endif
    }

    private var continueTitle: String {
        switch editor.pendingRelease {
        case .export?: "Mark as Reviewed and Export"
        case .order?: "Mark as Reviewed and Order"
        case nil: "Mark as Reviewed"
        }
    }
}

/// The points the assistant verified, folded away under one line: what it
/// checked is a tap away, and nothing in it waits for the user.
private struct VerifiedSection: View {
    let assistant: String
    let points: [SafetyReviewSheet.Verified]
    @Binding var isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: Self.iconSpacing) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                        .frame(width: Theme.checkColumn)
                    Text("Checked by \(assistant)")
                        .font(.headline)
                    Text("\(points.count) \(points.count == 1 ? "point" : "points")")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: Theme.Spacing.small)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("review-verified")
            .accessibilityValue(isOpen ? "Shown" : "Hidden")
            if isOpen {
                ForEach(points, id: \.self) { point in
                    HStack(alignment: .firstTextBaseline, spacing: Self.iconSpacing) {
                        Image(systemName: "checkmark")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.green)
                            .frame(width: Theme.checkColumn)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(point.check.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(point.note)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    #if os(macOS)
    private static let rowSpacing = Theme.Spacing.small
    private static let iconSpacing = Theme.Spacing.small
    #else
    private static let rowSpacing = Theme.Spacing.regular + 2
    private static let iconSpacing = Theme.Spacing.regular
    #endif
}

/// One hazard's points that are left to the user.
private struct HazardSection: View {
    let hazard: SafetyReview.Hazard
    let answers: [String: PointCheck]
    @Binding var confirmed: Set<String>

    /// The points the assistant didn't verify, each with what it said.
    private var points: [(key: String, check: SafetyReview.Check, answer: PointCheck?)] {
        hazard.checks.compactMap { check in
            let key = SafetyReview.key(hazard, check)
            let answer = answers[key]
            return answer?.verdict == .verified ? nil : (key, check, answer)
        }
    }

    /// Whether the assistant's review looked at this hazard: what it says
    /// of each point then stands in for the guesses from the parts' names.
    private var reviewed: Bool {
        hazard.checks.contains { answers[SafetyReview.key(hazard, $0)] != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            title
            if !reviewed {
                ForEach(hazard.missing, id: \.self) { missing in
                    Label(missing, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, Self.indent)
                }
            }
            ForEach(points, id: \.key) { point in
                Toggle(isOn: Binding(
                    get: { confirmed.contains(point.key) },
                    set: { on in
                        if on { confirmed.insert(point.key) } else { confirmed.remove(point.key) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(point.check.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if let answer = point.answer, !answer.note.isEmpty {
                            note(answer)
                        }
                    }
                }
                .checkboxToggleStyle()
                // For the tests of the phone's screens to find the points.
                .accessibilityIdentifier("review-point")
                .padding(.leading, Self.indent)
            }
        }
    }

    /// What the assistant said of a point it left to the user: what to
    /// look at on this board, or what it found wrong.
    @ViewBuilder
    private func note(_ answer: PointCheck) -> some View {
        if answer.verdict == .problem {
            Label(answer.note, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(answer.note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    #if os(macOS)
    /// Under the title, past its icon.
    private static let indent: CGFloat = 28
    private static let rowSpacing = Theme.Spacing.small
    #else
    /// A phone has no width to spare for an indent, and rows a finger taps
    /// want more room between them.
    private static let indent: CGFloat = 0
    private static let rowSpacing = Theme.Spacing.regular + 2
    #endif

    private var title: some View {
        #if os(macOS)
        HStack(spacing: Theme.Spacing.small) {
            titleIcon
            Text(hazard.title)
                .font(.headline)
            if !hazard.found.isEmpty {
                Text(hazard.found)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        #else
        // Where it was found goes under the title, where it has the width.
        // The icon takes the column the circles below it do.
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.regular) {
            titleIcon
            VStack(alignment: .leading, spacing: 2) {
                Text(hazard.title)
                    .font(.headline)
                if !hazard.found.isEmpty {
                    Text(hazard.found)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        #endif
    }

    private var titleIcon: some View {
        Image(systemName: icon)
            .foregroundStyle(hazard.kind == .general ? Color.secondary : Color.orange)
            .frame(width: Theme.checkColumn)
    }

    private var icon: String {
        switch hazard.kind {
        case .mains: "powerplug.fill"
        case .lithium: "battery.100percent.bolt"
        case .highVoltage: "bolt.fill"
        case .motor: "gearshape.2.fill"
        case .general: "checklist"
        }
    }
}
