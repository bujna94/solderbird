import Foundation
import PCBCore
import Testing
@testable import PCBExport

struct ZipArchiveTests {
    @Test func crc32MatchesTheStandardCheckValue() {
        #expect(crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(crc32(Data()) == 0)
    }

    @Test func centralDirectoryListsEveryFile() throws {
        let files = ["b.txt": Data("bravo".utf8), "a.gbr": Data("alpha\n".utf8), "empty": Data()]
        let zip = [UInt8](ManufacturingExport.zipArchive(files: files))

        func u16(_ offset: Int) -> Int { Int(zip[offset]) | Int(zip[offset + 1]) << 8 }
        func u32(_ offset: Int) -> Int { u16(offset) | u16(offset + 2) << 16 }

        let end = zip.count - 22
        #expect(u32(end) == 0x0605_4B50)
        #expect(u16(end + 10) == 3)
        var offset = u32(end + 16)
        var names: [String] = []
        for _ in 0..<3 {
            #expect(u32(offset) == 0x0201_4B50)
            let size = u32(offset + 24)
            let nameLength = u16(offset + 28)
            let local = u32(offset + 42)
            let name = String(decoding: zip[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)
            names.append(name)

            // The local header leads to the stored bytes, which match the CRC.
            #expect(u32(local) == 0x0403_4B50)
            let dataStart = local + 30 + u16(local + 26) + u16(local + 28)
            let contents = Data(zip[dataStart..<(dataStart + size)])
            #expect(contents == files[name])
            #expect(UInt32(u32(offset + 16)) == crc32(contents))
            offset += 46 + nameLength
        }
        #expect(names == ["a.gbr", "b.txt", "empty"])
    }

    // Runs /usr/bin/unzip, so only where processes can be started.
    #if os(macOS) || os(Linux)
    @Test func unzipAcceptsTheArchive() throws {
        let unzip = URL(fileURLWithPath: "/usr/bin/unzip")
        guard FileManager.default.isExecutableFile(atPath: unzip.path) else { return }

        let files = try ManufacturingExport.files(for: Fixture.design(), options: Fixture.options)
            .filter { ManufacturingExport.isFabricationFile($0.key) }
        #expect(files.count == 11)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PCBExportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("gerbers.zip")
        try ManufacturingExport.zipArchive(files: files).write(to: archive)

        let process = Process()
        process.executableURL = unzip
        process.arguments = ["-t", archive.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let report = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(report)")
        #expect(report.contains("No errors detected"))
    }
    #endif
}
