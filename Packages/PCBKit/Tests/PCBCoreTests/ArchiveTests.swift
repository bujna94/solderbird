import Foundation
import Testing
@testable import PCBCore

struct DesignArchiveTests {
    /// The CM5 example plus one of everything else, so every model type is
    /// covered by the round trip.
    func fullDesign() -> Design {
        var design = Design.Examples.cm5MotorController
        let part = Part(
            reference: "U1",
            library: LibraryReference(footprint: "Module:RaspberryPi_CM5", symbol: "Module:CM5", model3D: "RaspberryPi_CM5.usdz"),
            mpn: "CM5104032",
            placement: Placement(position: .mm(100, 50), rotation: .degrees(90), side: .top),
            locked: true
        )
        let capacitor = Part(
            reference: "C1",
            library: LibraryReference(footprint: "Capacitor_SMD:C_0402_1005Metric"),
            value: "100nF",
            placement: Placement(position: .mm(80.25, 40.125), rotation: .degrees(12.5), side: .bottom),
            origin: .ai,
            reason: "Decoupling for VDD per datasheet"
        )
        let net = Net(name: "+5V", netClass: .power, pins: [PinReference(part: part.id, pad: "77"), PinReference(part: capacitor.id, pad: "1")])
        design.parts = [part, capacitor]
        design.nets = [net]
        design.tracks = [Track(net: net.id, layer: .top, start: .mm(80, 40), end: .mm(90, 40), width: .mm(0.5), origin: .ai)]
        design.vias = [Via(net: net.id, position: .mm(90, 40), drill: .mm(0.3), diameter: .mm(0.6), span: .top ... .bottom(of: design.board.stackup))]
        design.board.cutouts = [.circle(center: .mm(150, 50), radius: .mm(5))]
        return design
    }

    @Test func roundTrip() throws {
        let design = fullDesign()
        #expect(try DesignArchive.decode(DesignArchive.encode(design)) == design)
    }

    /// The conversation with Claude is saved beside the design; a design
    /// without one, or with one that can't be read, still opens.
    @Test func conversationIsSavedWithTheDesign() throws {
        let design = fullDesign()
        let conversation = [
            ConversationEntry(role: .user, text: "Move the USB-C connector to the left edge.", date: Date(timeIntervalSince1970: 1_800_000_000)),
            ConversationEntry(role: .claude, text: "Moved J1.", footnote: "Claude Opus 5.5 · $0.08", date: Date(timeIntervalSince1970: 1_800_000_060)),
        ]
        let wrapper = try DesignArchive.fileWrapper(for: design, conversation: conversation)
        let contents = try DesignArchive.contents(of: wrapper)
        #expect(contents.design == design && contents.conversation == conversation)

        let without = try DesignArchive.contents(of: DesignArchive.fileWrapper(for: design))
        #expect(without.conversation.isEmpty && without.design == design)
        #expect(try DesignArchive.encode(design)["conversation.json"] == nil)

        var files = try DesignArchive.encode(design, conversation: conversation)
        files["conversation.json"] = Data("not json".utf8)
        #expect(try DesignArchive.decode(files) == design)
        #expect(DesignArchive.conversation(from: files).isEmpty)
    }

    @Test func fileWrapperRoundTrip() throws {
        let design = fullDesign()
        let wrapper = try DesignArchive.fileWrapper(for: design, generator: "tests")
        #expect(Set(try #require(wrapper.fileWrappers).keys) == ["manifest.json", "design.json"])
        #expect(try DesignArchive.design(from: wrapper) == design)
    }

    @Test func roundTripThroughDisk() throws {
        let design = fullDesign()
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).spcb")
        defer { try? FileManager.default.removeItem(at: url) }
        try DesignArchive.fileWrapper(for: design).write(to: url, options: .atomic, originalContentsURL: nil)
        let reread = try FileWrapper(url: url)
        #expect(try DesignArchive.design(from: reread) == design)
    }

    @Test func outputIsDeterministicAndReadable() throws {
        let design = fullDesign()
        let first = try DesignArchive.encode(design)
        let second = try DesignArchive.encode(design)
        #expect(first == second)

        let json = String(decoding: try #require(first["design.json"]), as: UTF8.self)
        #expect(json.contains("\"width\" : 200"))
        #expect(json.contains("\"diameter\" : 3.2"))
    }

    @Test func rejectsNewerFormat() throws {
        var files = try DesignArchive.encode(Design())
        files["manifest.json"] = Data(#"{"formatVersion": 99, "generator": "future"}"#.utf8)
        #expect(throws: DesignArchive.Error.unsupportedFormatVersion(99)) {
            try DesignArchive.decode(files)
        }
    }

    @Test func reportsMissingFiles() throws {
        var files = try DesignArchive.encode(Design())
        files["design.json"] = nil
        #expect(throws: DesignArchive.Error.missingFile("design.json")) {
            try DesignArchive.decode(files)
        }
        #expect(throws: DesignArchive.Error.notAPackage) {
            try DesignArchive.design(from: FileWrapper(regularFileWithContents: Data()))
        }
    }
}
