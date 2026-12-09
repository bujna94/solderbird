import Foundation
import PCBCore
@testable import PCBExport
import Testing

struct PCBWayUploadTests {
    @Test func uploadCarriesTheBoardAndItsFiles() throws {
        let design = Fixture.design(layerCount: 4)
        let archive = try PCBWayUpload.archive(for: design, name: "Robot")
        let request = PCBWayUpload.request(archive: archive, name: "Robot", design: design, boundary: "B")

        #expect(request.url == PCBWayUpload.endpoint)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        let body = try #require(request.httpBody)
        let text = String(decoding: body, as: UTF8.self)
        let bounds = design.board.bounds
        #expect(text.contains("name=\"boardWidth\"\r\n\r\n\(String(format: "%.2f", bounds.width.millimeters))\r\n"))
        #expect(text.contains("name=\"boardLayer\"\r\n\r\n4\r\n"))
        #expect(text.contains("name=\"upload[file]\"; filename=\"Robot.zip\""))
        #expect(body.range(of: archive) != nil)
        #expect(text.hasSuffix("\r\n--B--\r\n"))
    }

    @Test func archiveHasEverythingForFabricationAndAssembly() throws {
        let archive = try PCBWayUpload.archive(for: Fixture.design(), name: "Robot")
        let names = String(decoding: archive, as: UTF8.self)
        #expect(names.contains("Robot-bom.csv"))
        #expect(names.contains("Robot-cpl.csv"))
        #expect(names.contains(".gbr") || names.contains(".GTL") || names.contains("-F_Cu"))
    }

    @Test func bareBoardsGoWithoutTheBOMAndPlacement() throws {
        let archive = try PCBWayUpload.archive(for: Fixture.design(), name: "Robot", assembled: false)
        let names = String(decoding: archive, as: UTF8.self)
        #expect(!names.contains("Robot-bom.csv"))
        #expect(!names.contains("Robot-cpl.csv"))
        #expect(names.contains("Robot-PTH.drl"))
        #expect(names.contains(".gbr"))
    }

    @Test func readsTheOrderPage() throws {
        let url = try PCBWayUpload.orderPage(from: Data(#"{"redirect":"https://www.pcbway.com/orderonline.aspx?x=1"}"#.utf8))
        #expect(url.absoluteString == "https://www.pcbway.com/orderonline.aspx?x=1")
        #expect(throws: PCBWayUpload.Failure.self) { try PCBWayUpload.orderPage(from: Data("<html>error</html>".utf8)) }
        #expect(throws: PCBWayUpload.Failure.self) { try PCBWayUpload.orderPage(from: Data(#"{"redirect":"javascript:alert(1)"}"#.utf8)) }
    }

    @Test func fileNamesCantBreakTheUpload() {
        #expect(PCBWayUpload.safeFileName("Robot v2") == "Robot v2")
        #expect(PCBWayUpload.safeFileName("A\"\r\nContent-Type: x\\y") == "A---Content-Type- x-y")
        #expect(PCBWayUpload.safeFileName("Čip/řadič") == "-ip--adi-")
        #expect(PCBWayUpload.safeFileName("...") == "board")
    }
}
