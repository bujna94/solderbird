import PCBCore

/// A minimal ZIP writer: stored entries only, no compression.
///
/// Fabs just need the Gerbers bundled into one upload, and the files are
/// small, so storing them avoids a compression dependency. Entries are
/// written in name order so the same files always give the same archive.
enum ZipArchive {
    static func make(files: [String: Data], modificationDate: Date) -> Data {
        let (time, date) = dosTimestamp(modificationDate)
        var archive = Data()
        var directory = Data()

        let entries = files.sorted { $0.key < $1.key }
        for (name, contents) in entries {
            // Stored entries larger than 4 GiB need ZIP64, which Gerbers
            // never come close to.
            // (Compared as UInt64: UInt32.max doesn't fit a 32-bit Int, as in WebAssembly.)
            precondition(UInt64(contents.count) < UInt64(UInt32.max) && UInt64(archive.count) < UInt64(UInt32.max), "ZIP64 is not supported")
            let nameBytes = Data(name.utf8)
            let crc = crc32(contents)
            let size = UInt32(contents.count)
            // Bit 11 marks the name as UTF-8.
            let flags: UInt16 = name.utf8.allSatisfy { $0 < 0x80 } ? 0 : 0x0800
            let offset = UInt32(archive.count)

            archive.append(le32: 0x0403_4B50)
            archive.append(le16: 10) // version needed: 1.0, stored
            archive.append(le16: flags)
            archive.append(le16: 0) // method: stored
            archive.append(le16: time)
            archive.append(le16: date)
            archive.append(le32: crc)
            archive.append(le32: size) // compressed size
            archive.append(le32: size)
            archive.append(le16: UInt16(nameBytes.count))
            archive.append(le16: 0) // extra field length
            archive.append(nameBytes)
            archive.append(contents)

            directory.append(le32: 0x0201_4B50)
            // Made by Unix, spec 2.0, so the permissions below are honored.
            directory.append(le16: 0x0314)
            directory.append(le16: 10)
            directory.append(le16: flags)
            directory.append(le16: 0)
            directory.append(le16: time)
            directory.append(le16: date)
            directory.append(le32: crc)
            directory.append(le32: size)
            directory.append(le32: size)
            directory.append(le16: UInt16(nameBytes.count))
            directory.append(le16: 0) // extra field length
            directory.append(le16: 0) // comment length
            directory.append(le16: 0) // disk number
            directory.append(le16: 0) // internal attributes
            directory.append(le32: UInt32(0o100644) << 16) // regular file, rw-r--r--
            directory.append(le32: offset)
            directory.append(nameBytes)
        }

        let directoryOffset = UInt32(archive.count)
        archive.append(directory)
        archive.append(le32: 0x0605_4B50)
        archive.append(le16: 0) // this disk
        archive.append(le16: 0) // disk with the directory
        archive.append(le16: UInt16(entries.count))
        archive.append(le16: UInt16(entries.count))
        archive.append(le32: UInt32(directory.count))
        archive.append(le32: directoryOffset)
        archive.append(le16: 0) // comment length
        return archive
    }

    /// MS-DOS time and date in local time, the only timestamp the base ZIP
    /// format has. Clamped to 1980, the earliest it can hold.
    private static func dosTimestamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, parts.year ?? 1980))
        let time = (parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2
        let day = (year - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1)
        return (UInt16(time), UInt16(day))
    }
}

/// CRC-32 as used by ZIP and PNG (IEEE 802.3, reflected, polynomial
/// 0xEDB88320).
func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data {
        crc = crc32Table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
    }
    return crc ^ 0xFFFF_FFFF
}

private let crc32Table: [UInt32] = (0..<256).map { index in
    var value = UInt32(index)
    for _ in 0..<8 {
        value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
    }
    return value
}

extension Data {
    fileprivate mutating func append(le16 value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    fileprivate mutating func append(le32 value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
