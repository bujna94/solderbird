import SwiftUI

/// "Describe your board": the first step of a new design, at the top of the
/// inspector. The user writes what the board should be; Claude plans the
/// board and its parts. Once the board has parts it asks what to change
/// instead, and Claude edits the board as it is; starting over from the
/// description stays a click away.
struct DescribePanel: View {
    let editor: EditorModel
    @State private var text = ""
    @State private var startingOver = false
    /// What's typed for the other mode (a change, or the description to
    /// start over from), kept while the field shows this one.
    @State private var setAside = ""
    @State private var settings = AISettings.shared
    @FocusState private var isEditing: Bool

    private static let examples: [(title: String, text: String)] = [
        ("Sensor node", "A small board, about 60 × 40 mm, with an ESP32-C3 module, USB-C for power and programming, a 3.3 V regulator, a BME280 temperature and humidity sensor, a status LED, BOOT and RESET buttons, and a 4-pin header for I²C."),
        ("Motor controller", "Board 200×100 mm, 4 mounting holes 3 mm, 10 mm from the edges in the corners. In the middle a Raspberry Pi CM5. 2× TMC2208 modules connected to GPIO, connectors for 2 NEMA 17 motors, battery management for 4S 18650, RGB LED, USB-C charging port."),
        ("Pico breakout", "A Raspberry Pi Pico carrier with two 1×8 headers for sensors, a WS2812B LED, a buzzer header and a power switch."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.regular) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(changing ? "Change your board" : "Describe your board")
                        .font(.headline)
                    Text(changing
                        ? "Tell \(settings.assistantName) what to change. It keeps the rest of the board, and ⌘Z undoes it."
                        : startingOver
                            ? "Creating the board again replaces the one you have."
                            : "Say what it should do, how big it is and what goes on it. You can move everything afterwards.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button {
                    editor.showsDescribePanel = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(editor.design.parts.isEmpty ? "Close and start with an empty board" : "Close")
                .accessibilityLabel("Close")
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($isEditing)
                    .returnToSubmit(send)
                    .disabled(editor.aiActivity != nil)
                if text.isEmpty {
                    Text(changing
                        ? "For example: put the RGB LED and the big button on the other side, and make the board as small as it can be…"
                        : "For example: a 60 × 40 mm board with an ESP32-S3, USB-C, a LiPo charger and three status LEDs…")
                        .foregroundStyle(.tertiary)
                        .padding(.top, 1)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(Theme.Spacing.small)
            .frame(minHeight: 110, maxHeight: 200)
            .background(.background.opacity(0.6), in: .rect(cornerRadius: Theme.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(.separator))

            if changing {
                Button("Start over from your description…") {
                    startingOver = true
                    (text, setAside) = (setAside.isEmpty ? editor.design.intent.description : setAside, text)
                    isEditing = true
                }
                .linkButtonStyle()
                .disabled(editor.aiActivity != nil)
            } else if startingOver {
                Button("Back to changing this board") {
                    startingOver = false
                    (text, setAside) = (setAside, text)
                    isEditing = true
                }
                .linkButtonStyle()
                .disabled(editor.aiActivity != nil)
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("Try an example:")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    // Two rows when the three don't fit in one.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Theme.Spacing.small) { exampleButtons(Self.examples[...]) }
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            HStack(spacing: Theme.Spacing.small) { exampleButtons(Self.examples.prefix(2)) }
                            HStack(spacing: Theme.Spacing.small) { exampleButtons(Self.examples.dropFirst(2)) }
                        }
                    }
                }
                .disabled(editor.aiActivity != nil)
            }

            footer
        }
        .padding(Theme.Spacing.regular)
        .onAppear {
            if text.isEmpty && !changing { text = editor.design.intent.description }
            // Ready to type on the Mac; on iPad and iPhone the keyboard
            // would cover the board, so it waits for a tap.
            #if os(macOS)
            isEditing = true
            #endif
        }
    }

    private func exampleButtons(_ examples: ArraySlice<(title: String, text: String)>) -> some View {
        ForEach(examples, id: \.title) { example in
            Button(example.title) { text = example.text }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let activity = editor.aiActivity {
            HStack(spacing: Theme.Spacing.regular) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(activity.title)
                        .font(.callout.weight(.medium))
                    if !activity.detail.isEmpty {
                        Text(activity.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .contentTransition(.opacity)
                            .animation(.default, value: activity.detail)
                    }
                }
                Spacer()
            }
        } else if !settings.canUseAI {
            AIAccessPrompt(purpose: "plan boards with AI")
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Button(action: send) {
                    Label(changing ? "Change Board" : startingOver ? "Create Board Again" : "Create Board", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .help(changing
                    ? "Return sends the change to \(settings.assistantName); Shift-Return starts a new line"
                    : "Return creates the board; Shift-Return starts a new line")
                Text("Uses \(settings.designModel.displayName). Your description and the parts library are sent to \(settings.designModel.provider.company). The AI can make mistakes: check the board before you order it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The board has parts: what's written is a change, not a new board.
    private var changing: Bool {
        !editor.design.parts.isEmpty && !startingOver
    }

    private var canSend: Bool {
        editor.aiActivity == nil && settings.canUseAI
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        if changing {
            // Not sent: what was typed stays.
            guard editor.askClaude(text) else { return }
            text = ""
            editor.showsDescribePanel = false
        } else {
            editor.planBoard(from: text)
        }
    }
}
