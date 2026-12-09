import Foundation
import Testing
@testable import PCBImport

struct DXFReaderTests {
    @Test func readsHeaderAndEntities() throws {
        var sketch = DXFSketch(units: 1)
        sketch.arc(center: (1, 2), radius: 3, from: 10, to: 20, layer: "Edge")
        sketch.lwpolyline([(0, 0, 0.5), (1, 0, 0), (1, 1, -1)], closed: true)
        let document = try DXFReader.read(sketch.data)
        #expect(document.version == "AC1015")
        #expect(document.unit == .inches)
        #expect(document.layers == ["0", "Edge"])
        #expect(document.entities == [
            DXFEntity(layer: "Edge", kind: .arc(center: DXFVector(1, 2), radius: 3, startAngle: 10, endAngle: 20, extrusion: .up)),
            DXFEntity(kind: .polyline(DXFPolyline(
                vertices: [.init(DXFVector(0, 0), bulge: 0.5), .init(DXFVector(1, 0)), .init(DXFVector(1, 1), bulge: -1)],
                isClosed: true
            ))),
        ])
    }

    @Test func readsSplineData() throws {
        var sketch = DXFSketch()
        sketch.spline(degree: 2, knots: [0, 0, 0, 1, 1, 1], controlPoints: [(0, 0), (1, 1), (2, 0)], weights: [1, 2, 1])
        let document = try DXFReader.read(sketch.data)
        #expect(document.entities.first?.kind == .spline(DXFSpline(
            degree: 2,
            knots: [0, 0, 0, 1, 1, 1],
            controlPoints: [DXFVector(0, 0), DXFVector(1, 1), DXFVector(2, 0)],
            weights: [1, 2, 1]
        )))
    }

    @Test func anyLineEnding() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: 0, y: 0, width: 10, height: 5)
        let expected = try DXFReader.read(sketch.data)
        #expect(expected.entities.count == 4)
        for ending in ["\r\n", "\r"] {
            sketch.lineEnding = ending
            #expect(try DXFReader.read(sketch.data) == expected)
        }
    }

    @Test func missingUnitIsUnitless() throws {
        let document = try DXFReader.read(DXFSketch(units: nil).data)
        #expect(document.unit == .unitless)
        #expect(document.unknownUnitCode == nil)
    }

    @Test func unknownUnitCodeIsKept() throws {
        var sketch = DXFSketch(units: 19) // light years
        sketch.rectangle(x: 0, y: 0, width: 10, height: 10)
        let document = try DXFReader.read(sketch.data)
        #expect(document.unit == .unitless)
        #expect(document.unknownUnitCode == 19)
        let result = try DXFBoardImporter.importBoard(from: document)
        #expect(result.warnings == ["The DXF uses an unknown unit (code 19); assuming millimeters."])
    }

    @Test func legacyEncodingIsDecoded() throws {
        // A pre-2007 file with a Windows-1252 "ö" in a layer name.
        var bytes = Data("0\nSECTION\n2\nENTITIES\n0\nLINE\n8\nBohrl".utf8)
        bytes.append(0xF6)
        bytes.append(Data("cher\n10\n0\n20\n0\n11\n1\n21\n1\n0\nENDSEC\n0\nEOF\n".utf8))
        let document = try DXFReader.read(bytes)
        #expect(document.layers == ["Bohrlöcher"])
    }

    @Test func binaryDXFIsRejected() {
        var data = Data("AutoCAD Binary DXF\r\n".utf8)
        data.append(contentsOf: [0x1A, 0x00, 0x00, 0x00])
        #expect(throws: DXFImportError.binaryDXF) {
            try DXFReader.read(data)
        }
        #expect(DXFImportError.binaryDXF.localizedDescription.contains("ASCII DXF"))
    }

    @Test func notADXF() {
        #expect(throws: DXFImportError.notDXF) {
            try DXFReader.read("0\nHELLO\n0\nEOF\n")
        }
        #expect(throws: DXFImportError.malformed(line: 3)) {
            try DXFReader.read("0\nSECTION\nHEADER\n2\n")
        }
    }

    @Test func commentsAndPaperSpaceAreSkipped() throws {
        let text = """
        999
        written by hand
        0
        SECTION
        2
        ENTITIES
        0
        LINE
        8
        0
        67
        1
        10
        0
        20
        0
        11
        5
        21
        5
        0
        CIRCLE
        8
        0
        10
        1
        20
        1
        40
        0.5
        0
        ENDSEC
        0
        EOF
        """
        let document = try DXFReader.read(text)
        #expect(document.entities == [DXFEntity(kind: .circle(center: DXFVector(1, 1), radius: 0.5, extrusion: .up))])
    }
}
