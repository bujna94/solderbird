// Uploading needs URLSession, which the browser build doesn't have; the
// web app uploads through its server.
#if !os(WASI)
import PCBCore

/// Hands a board to PCBWay in one step: the manufacturing files go up in one
/// request, and PCBWay answers with a link to an order page already filled
/// in, where the user reviews the quote and checks out. It's the same
/// exchange as PCBWay's own KiCad plug-in (MIT licensed).
public enum PCBWayUpload {
    public static let endpoint = URL(string: "https://www.pcbway.com/Common/KiCadUpFile/")!

    /// PCBWay's Advanced PCB order, the only one with pink solder mask. The
    /// upload can't open it, so a pink board's files are uploaded there by
    /// hand.
    public static let advancedOrderPage = URL(string: "https://www.pcbway.com/HighQualityOrderOnline.aspx")!

    public struct Failure: LocalizedError, Equatable {
        public var errorDescription: String?

        public init(errorDescription: String) {
            self.errorDescription = errorDescription
        }
    }

    /// What PCBWay gets, in one zip: the gerbers and drill files, and for
    /// an assembled order also the BOM (with MPNs, which PCBWay sources by)
    /// and pick-and-place. Bare boards go without them, so the order is
    /// plainly for boards alone.
    public static func archive(for design: Design, name: String, assembled: Bool = true) throws -> Data {
        var options = ExportOptions()
        options.baseName = name
        options.bomFormat = .generic
        var files = try ManufacturingExport.files(for: design, options: options)
        if !assembled {
            files = files.filter { ManufacturingExport.isFabricationFile($0.key) }
        }
        return ManufacturingExport.zipArchive(files: files)
    }

    /// The upload request: the zip plus the board's size and layer count,
    /// which PCBWay uses to start the quote.
    public static func request(archive: Data, name: String, design: Design, boundary: String = "simplePCB-\(UUID().uuidString)") -> URLRequest {
        let bounds = design.board.bounds
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("boardWidth", String(format: "%.2f", bounds.width.millimeters))
        field("boardHeight", String(format: "%.2f", bounds.height.millimeters))
        field("boardLayer", String(design.board.stackup.copperLayerCount))
        let fileName = safeFileName(name) + ".zip"
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"upload[file]\"; filename=\"\(fileName)\"\r\nContent-Type: application/zip\r\n\r\n".utf8))
        body.append(archive)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 120
        return request
    }

    /// A document name made safe for a multipart header: letters, digits,
    /// spaces, dashes, underscores and dots; anything else becomes a dash.
    static func safeFileName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        let cleaned = String(name.unicodeScalars.map { allowed.contains($0) && $0.isASCII ? Character($0) : "-" })
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return cleaned.isEmpty ? "board" : String(cleaned.prefix(80))
    }

    /// The order page from PCBWay's answer: `{"redirect": "https://…"}`.
    public static func orderPage(from response: Data) throws -> URL {
        guard let json = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              let link = json["redirect"] as? String, let url = URL(string: link), url.scheme == "https"
        else {
            throw Failure(errorDescription: "PCBWay didn't return an order page.")
        }
        return url
    }
}
#endif
