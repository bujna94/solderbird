import SwiftUI

/// What Solderbird hears and does while Talk is on: the words as they're
/// said, and the last few things heard and answered.
struct VoiceBar: View {
    let voice: VoiceTalk

    var body: some View {
        if voice.isOn && !voice.isDictating {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                HStack(spacing: Theme.Spacing.small) {
                    Image(systemName: voice.state == .speaking ? "speaker.wave.2.fill" : "mic.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .symbolEffect(.pulse, isActive: voice.state == .listening)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.callout.weight(.semibold))
                        Text(voice.partial.isEmpty ? hint : voice.partial)
                            .font(.callout)
                            .foregroundStyle(voice.partial.isEmpty ? .secondary : .primary)
                            .lineLimit(2)
                            .contentTransition(.opacity)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if voice.state == .speaking {
                        Button("Skip", systemImage: "forward.fill") { voice.skipSpeaking() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Stop speaking and listen")
                    }
                    Button("Stop Listening", systemImage: "xmark") { voice.stop() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Stop listening")
                }
                let recent = voice.lines.suffix(3)
                if !recent.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(recent) { line in
                            Label {
                                Text(line.text).fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                switch line.kind {
                                case .heard: Image(systemName: "checkmark").foregroundStyle(.green)
                                case .said: Image(systemName: "sparkles").foregroundStyle(.tint)
                                case .problem: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                                }
                            }
                            .font(.callout)
                            .foregroundStyle(line.kind == .problem ? AnyShapeStyle(Color.red) : line.kind == .said ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 520)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .animation(.default, value: voice.lines)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Talk")
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var title: String {
        switch voice.state {
        case .off, .starting: "Starting…"
        case .listening: "Listening"
        case .working: "Working…"
        case .speaking: "Speaking"
        }
    }

    private var hint: String {
        switch voice.state {
        case .listening: "Say what to change: “move U3 two millimetres left”"
        case .working: "Say “stop” to stop it"
        default: " "
        }
    }
}
