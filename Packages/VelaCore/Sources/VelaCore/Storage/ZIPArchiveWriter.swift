import Foundation

public struct ZIPArchiveWriteSummary: Sendable, Equatable {
    public let entryCount: Int
    public let uncompressedBytes: UInt64
    public let compressedBytes: UInt64
    public let usedZIP64: Bool

    public init(entryCount: Int, uncompressedBytes: UInt64, compressedBytes: UInt64, usedZIP64: Bool) {
        self.entryCount = entryCount
        self.uncompressedBytes = uncompressedBytes
        self.compressedBytes = compressedBytes
        self.usedZIP64 = usedZIP64
    }
}

/// Pure-Swift streaming ZIP/ZIP64 writer preserving symlinks and POSIX modes,
/// compressing eligible files with RFC 1951 raw Deflate in 64 KB chunks.
public struct ZIPArchiveWriter: Sendable {
    private static let chunkSize = 65_536
    private static let zip64Threshold32: UInt64 = 0xFFFF_FFFF
    private static let zip64Threshold16 = 0xFFFF
    private static let utf8Flag: UInt16 = 0x0800
    private static let dosEpochDate: UInt16 = 0x0021
    private static let storedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "car", "zip", "gz", "m4a", "mp4", "woff2",
    ]

    private enum SourceItem {
        case directory(zipPath: String)
        case symlink(zipPath: String, target: String)
        case file(zipPath: String, url: URL, size: UInt64, posixMode: UInt16)
    }

    private struct WrittenEntry {
        let nameBytes: Data
        let method: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
        let externalAttributes: UInt32
    }

    public init() {}

    public func writeArchive(
        from sourceDirectory: URL,
        to outputURL: URL,
        rootPrefix: String? = nil
    ) throws -> ZIPArchiveWriteSummary {
        let fileManager = FileManager.default
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceDirectory.path, isDirectory: &isDir), isDir.boolValue else {
            throw ZIPArchiveError.writeFailed("Source directory does not exist: '\(sourceDirectory.path)'.")
        }

        var items: [SourceItem] = []
        var prefix = ""
        if let rawPrefix = rootPrefix?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !rawPrefix.isEmpty {
            let parts = try SafePath.validatedRelativeComponents(from: rawPrefix)
            for idx in 0..<parts.count {
                items.append(.directory(zipPath: parts[0...idx].joined(separator: "/") + "/"))
            }
            prefix = parts.joined(separator: "/")
        }
        try Self.collectEntries(in: sourceDirectory, relativePrefix: prefix, into: &items, fileManager: fileManager)

        let parentDir = outputURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let tempURL = parentDir.appendingPathComponent(".\(outputURL.lastPathComponent).tmp-\(UUID().uuidString)")

        var committed = false
        defer { if !committed { try? fileManager.removeItem(at: tempURL) } }

        guard fileManager.createFile(atPath: tempURL.path, contents: nil) else {
            throw ZIPArchiveError.writeFailed("Unable to create temporary archive file.")
        }

        let outHandle = try FileHandle(forUpdating: tempURL)
        var handleClosed = false
        defer { if !handleClosed { try? outHandle.close() } }

        var written: [WrittenEntry] = []
        written.reserveCapacity(items.count)
        var totalUncompressed: UInt64 = 0
        var totalCompressed: UInt64 = 0

        for item in items {
            let entry = try Self.writeLocalEntry(item, to: outHandle)
            totalUncompressed += entry.uncompressedSize
            totalCompressed += entry.compressedSize
            written.append(entry)
        }

        let usedZIP64 = try Self.writeCentralDirectoryAndEOCD(entries: written, to: outHandle)
        try outHandle.close()
        handleClosed = true

        if fileManager.fileExists(atPath: outputURL.path) {
            _ = try fileManager.replaceItemAt(outputURL, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: outputURL)
        }
        committed = true

        return ZIPArchiveWriteSummary(
            entryCount: written.count,
            uncompressedBytes: totalUncompressed,
            compressedBytes: totalCompressed,
            usedZIP64: usedZIP64
        )
    }

    private static func collectEntries(
        in dirURL: URL,
        relativePrefix: String,
        into items: inout [SourceItem],
        fileManager: FileManager
    ) throws {
        let names = try fileManager.contentsOfDirectory(atPath: dirURL.path).sorted()
        for name in names where name != ".DS_Store" {
            let childURL = dirURL.appendingPathComponent(name, isDirectory: false)
            let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            let attrs = try fileManager.attributesOfItem(atPath: childURL.path)
            let fileType = attrs[.type] as? FileAttributeType

            if fileType == .typeSymbolicLink {
                let target = try fileManager.destinationOfSymbolicLink(atPath: childURL.path)
                items.append(.symlink(zipPath: relPath, target: target))
            } else if fileType == .typeDirectory {
                items.append(.directory(zipPath: relPath + "/"))
                try collectEntries(in: childURL, relativePrefix: relPath, into: &items, fileManager: fileManager)
            } else if fileType == .typeRegular {
                let mode = (attrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o644
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                items.append(.file(zipPath: relPath, url: childURL, size: size, posixMode: mode))
            }
        }
    }

    private static func writeLocalEntry(_ item: SourceItem, to outHandle: FileHandle) throws -> WrittenEntry {
        let localOffset = try outHandle.offset()

        switch item {
        case let .directory(zipPath):
            let nameBytes = try encodedNameBytes(zipPath)
            let header = buildLocalHeader(nameBytes: nameBytes, method: 0, crc32: 0, comp: 0, uncomp: 0, zip64: false)
            try outHandle.write(contentsOf: header)
            return WrittenEntry(
                nameBytes: nameBytes, method: 0, crc32: 0, compressedSize: 0, uncompressedSize: 0,
                localHeaderOffset: localOffset, externalAttributes: (UInt32(0o040755) << 16) | 0x10
            )

        case let .symlink(zipPath, target):
            let nameBytes = try encodedNameBytes(zipPath)
            let payload = Data(target.utf8)
            let crc = StreamingCRC32.checksum(payload)
            let size = UInt64(payload.count)
            let header = buildLocalHeader(nameBytes: nameBytes, method: 0, crc32: crc, comp: size, uncomp: size, zip64: false)
            try outHandle.write(contentsOf: header)
            try outHandle.write(contentsOf: payload)
            return WrittenEntry(
                nameBytes: nameBytes, method: 0, crc32: crc, compressedSize: size, uncompressedSize: size,
                localHeaderOffset: localOffset, externalAttributes: UInt32(0o120755) << 16
            )

        case let .file(zipPath, fileURL, declaredSize, posixMode):
            let nameBytes = try encodedNameBytes(zipPath)
            let perms = (posixMode & 0o777) == 0 ? UInt16(0o644) : (posixMode & 0o777)
            let extAttrs = UInt32(0o100000 | perms) << 16
            let needsLocalZIP64 = declaredSize >= zip64Threshold32
            let shouldDeflate = declaredSize > 0 && !storedExtensions.contains(fileURL.pathExtension.lowercased())

            try outHandle.write(contentsOf: buildLocalHeader(
                nameBytes: nameBytes, method: shouldDeflate ? 8 : 0,
                crc32: 0, comp: 0, uncomp: 0, zip64: needsLocalZIP64
            ))
            let payloadStart = try outHandle.offset()

            let srcHandle = try FileHandle(forReadingFrom: fileURL)
            defer { try? srcHandle.close() }

            var method: UInt16 = 0
            var crc: UInt32 = 0
            var compSize: UInt64 = 0
            var uncompSize: UInt64 = 0

            if shouldDeflate {
                let res = try ZIPRawDeflateCodec.encodeStream(from: srcHandle, to: outHandle, chunkSize: chunkSize)
                if res.compressedSize < res.uncompressedSize {
                    method = 8
                    crc = res.crc32
                    compSize = res.compressedSize
                    uncompSize = res.uncompressedSize
                } else {
                    try outHandle.truncate(atOffset: payloadStart)
                    try outHandle.seek(toOffset: payloadStart)
                    try srcHandle.seek(toOffset: 0)
                    let stored = try copyStored(from: srcHandle, to: outHandle)
                    crc = stored.crc32
                    compSize = stored.size
                    uncompSize = stored.size
                }
            } else if declaredSize > 0 {
                let stored = try copyStored(from: srcHandle, to: outHandle)
                crc = stored.crc32
                compSize = stored.size
                uncompSize = stored.size
            }

            let payloadEnd = try outHandle.offset()
            try outHandle.seek(toOffset: localOffset)
            try outHandle.write(contentsOf: buildLocalHeader(
                nameBytes: nameBytes, method: method, crc32: crc,
                comp: compSize, uncomp: uncompSize, zip64: needsLocalZIP64
            ))
            try outHandle.seek(toOffset: payloadEnd)

            return WrittenEntry(
                nameBytes: nameBytes, method: method, crc32: crc,
                compressedSize: compSize, uncompressedSize: uncompSize,
                localHeaderOffset: localOffset, externalAttributes: extAttrs
            )
        }
    }

    private static func copyStored(from src: FileHandle, to dst: FileHandle) throws -> (crc32: UInt32, size: UInt64) {
        var crc = StreamingCRC32()
        var total: UInt64 = 0
        while let chunk = try src.read(upToCount: chunkSize), !chunk.isEmpty {
            crc.update(chunk)
            try dst.write(contentsOf: chunk)
            total += UInt64(chunk.count)
        }
        return (crc.finalize(), total)
    }

    private static func writeCentralDirectoryAndEOCD(entries: [WrittenEntry], to outHandle: FileHandle) throws -> Bool {
        let cdOffset = try outHandle.offset()
        var extras: [Data] = []
        extras.reserveCapacity(entries.count)
        var anyEntryZIP64 = false
        var cdSize: UInt64 = 0

        for entry in entries {
            let needUncomp = entry.uncompressedSize >= zip64Threshold32
            let needComp = entry.compressedSize >= zip64Threshold32
            let needOff = entry.localHeaderOffset >= zip64Threshold32
            var extra = Data()
            if needUncomp || needComp || needOff {
                anyEntryZIP64 = true
                var payload = ZIPByteWriter(capacity: 24)
                if needUncomp { payload.write64(entry.uncompressedSize) }
                if needComp { payload.write64(entry.compressedSize) }
                if needOff { payload.write64(entry.localHeaderOffset) }
                var block = ZIPByteWriter(capacity: 4 + payload.data.count)
                block.write16(0x0001)
                block.write16(UInt16(payload.data.count))
                block.write(payload.data)
                extra = block.data
            }
            extras.append(extra)
            cdSize += UInt64(46 + entry.nameBytes.count + extra.count)
        }

        let usedZIP64 = anyEntryZIP64 || entries.count >= zip64Threshold16
            || cdSize >= zip64Threshold32 || cdOffset >= zip64Threshold32
        let versionMadeBy: UInt16 = usedZIP64 ? ((3 << 8) | 45) : ((3 << 8) | 20)

        for (index, entry) in entries.enumerated() {
            let extra = extras[index]
            var cd = ZIPByteWriter(capacity: 46 + entry.nameBytes.count + extra.count)
            cd.write32(0x02014b50)
            cd.write16(versionMadeBy)
            cd.write16(extra.isEmpty ? 20 : 45)
            cd.write16(utf8Flag)
            cd.write16(entry.method)
            cd.write16(0)
            cd.write16(dosEpochDate)
            cd.write32(entry.crc32)
            cd.write32(entry.compressedSize >= zip64Threshold32 ? 0xFFFF_FFFF : UInt32(entry.compressedSize))
            cd.write32(entry.uncompressedSize >= zip64Threshold32 ? 0xFFFF_FFFF : UInt32(entry.uncompressedSize))
            cd.write16(UInt16(entry.nameBytes.count))
            cd.write16(UInt16(extra.count))
            cd.write16(0)
            cd.write16(0)
            cd.write16(0)
            cd.write32(entry.externalAttributes)
            cd.write32(entry.localHeaderOffset >= zip64Threshold32 ? 0xFFFF_FFFF : UInt32(entry.localHeaderOffset))
            cd.write(entry.nameBytes)
            cd.write(extra)
            try outHandle.write(contentsOf: cd.data)
        }

        if usedZIP64 {
            let zip64EOCDOffset = try outHandle.offset()
            var z64 = ZIPByteWriter(capacity: 76)
            z64.write32(0x06064b50); z64.write64(44)
            z64.write16(versionMadeBy); z64.write16(45)
            z64.write32(0); z64.write32(0)
            z64.write64(UInt64(entries.count)); z64.write64(UInt64(entries.count))
            z64.write64(cdSize); z64.write64(cdOffset)
            z64.write32(0x07064b50); z64.write32(0)
            z64.write64(zip64EOCDOffset); z64.write32(1)
            try outHandle.write(contentsOf: z64.data)
        }

        var eocd = ZIPByteWriter(capacity: 22)
        let count16 = entries.count >= zip64Threshold16 ? UInt16(0xFFFF) : UInt16(entries.count)
        eocd.write32(0x06054b50); eocd.write16(0); eocd.write16(0)
        eocd.write16(count16); eocd.write16(count16)
        eocd.write32(cdSize >= zip64Threshold32 ? 0xFFFF_FFFF : UInt32(cdSize))
        eocd.write32(cdOffset >= zip64Threshold32 ? 0xFFFF_FFFF : UInt32(cdOffset))
        eocd.write16(0)
        try outHandle.write(contentsOf: eocd.data)
        return usedZIP64
    }

    private static func buildLocalHeader(
        nameBytes: Data, method: UInt16, crc32: UInt32, comp: UInt64, uncomp: UInt64, zip64: Bool
    ) -> Data {
        var hdr = ZIPByteWriter(capacity: 30 + nameBytes.count + (zip64 ? 20 : 0))
        hdr.write32(0x04034b50)
        hdr.write16(zip64 ? 45 : 20); hdr.write16(utf8Flag); hdr.write16(method)
        hdr.write16(0); hdr.write16(dosEpochDate); hdr.write32(crc32)
        hdr.write32(zip64 ? 0xFFFF_FFFF : UInt32(comp))
        hdr.write32(zip64 ? 0xFFFF_FFFF : UInt32(uncomp))
        hdr.write16(UInt16(nameBytes.count)); hdr.write16(zip64 ? 20 : 0)
        hdr.write(nameBytes)
        if zip64 {
            hdr.write16(0x0001); hdr.write16(16)
            hdr.write64(uncomp); hdr.write64(comp)
        }
        return hdr.data
    }

    private static func encodedNameBytes(_ path: String) throws -> Data {
        let data = Data(path.utf8)
        guard data.count <= Int(UInt16.max) else {
            throw ZIPArchiveError.writeFailed("Archive entry path exceeds 65535 UTF-8 bytes.")
        }
        return data
    }
}
