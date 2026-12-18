import Compression
import Foundation
import VelaCore

enum CoreTestFixtures {
    struct ZIPEntrySpec: Sendable {
        let path: String
        let data: Data
        let deflate: Bool
        let isSymlink: Bool
        let spoofedUncompressedSize: UInt32?

        init(
            path: String,
            data: Data,
            deflate: Bool = false,
            isSymlink: Bool = false,
            spoofedUncompressedSize: UInt32? = nil
        ) {
            self.path = path
            self.data = data
            self.deflate = deflate
            self.isSymlink = isSymlink
            self.spoofedUncompressedSize = spoofedUncompressedSize
        }
    }

    static func makeThinMachO64(
        cpuType: UInt32 = 0x0100_000C,
        cpuSubtype: UInt32 = 0,
        cryptID: UInt32 = 0,
        minOSMajor: UInt32 = 27,
        minOSMinor: UInt32 = 0
    ) -> Data {
        var commands = Data()

        // LC_ENCRYPTION_INFO_64 (0x2C), size 24
        appendUInt32LE(0x2C, to: &commands)
        appendUInt32LE(24, to: &commands)
        appendUInt32LE(0x4000, to: &commands) // cryptoff
        appendUInt32LE(0x4000, to: &commands) // cryptsize
        appendUInt32LE(cryptID, to: &commands) // cryptid
        appendUInt32LE(0, to: &commands) // pad

        // LC_BUILD_VERSION (0x32), size 24
        appendUInt32LE(0x32, to: &commands)
        appendUInt32LE(24, to: &commands)
        appendUInt32LE(2, to: &commands) // PLATFORM_IOS
        appendUInt32LE((minOSMajor << 16) | (minOSMinor << 8), to: &commands)
        appendUInt32LE((minOSMajor << 16) | (minOSMinor << 8), to: &commands)
        appendUInt32LE(0, to: &commands) // ntools

        var binary = Data()
        appendUInt32LE(0xFEEDFACF, to: &binary) // MH_MAGIC_64
        appendUInt32LE(cpuType, to: &binary)
        appendUInt32LE(cpuSubtype, to: &binary)
        appendUInt32LE(2, to: &binary) // MH_EXECUTE
        appendUInt32LE(2, to: &binary) // ncmds
        appendUInt32LE(UInt32(commands.count), to: &binary)
        appendUInt32LE(0, to: &binary) // flags
        appendUInt32LE(0, to: &binary) // reserved
        binary.append(commands)
        binary.append(Data(repeating: 0x90, count: 64))
        return binary
    }

    static func makeFat64MachO(slice: Data) -> Data {
        var data = Data()
        appendUInt32BE(0xCAFEBABF, to: &data) // FAT_MAGIC_64
        appendUInt32BE(1, to: &data) // nfat_arch
        // fat_arch_64 (32 bytes): header is 8 + 32 = 40
        let sliceOffset: UInt64 = 40
        appendUInt32BE(0x0100_000C, to: &data) // arm64
        appendUInt32BE(2, to: &data) // arm64e
        appendUInt64BE(sliceOffset, to: &data)
        appendUInt64BE(UInt64(slice.count), to: &data)
        appendUInt32BE(14, to: &data) // align
        appendUInt32BE(0, to: &data) // reserved
        data.append(slice)
        return data
    }

    static func makeJavaClassFile() -> Data {
        var data = Data()
        appendUInt32BE(0xCAFEBABE, to: &data)
        appendUInt16BE(0, to: &data) // minor version
        appendUInt16BE(65, to: &data) // major version (Java 21)
        data.append(Data(repeating: 0, count: 64))
        return data
    }

    static func makeInfoPlist(
        bundleID: String = "com.example.reader",
        displayName: String = "Reader",
        executable: String = "Reader",
        version: String = "2.4",
        build: String = "83",
        minOS: String = "27.0"
    ) throws -> Data {
        let dict: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleDisplayName": displayName,
            "CFBundleExecutable": executable,
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build,
            "MinimumOSVersion": minOS,
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    static func makeZIP(entries: [ZIPEntrySpec]) -> Data {
        var archive = Data()
        var centralDir = Data()

        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let localOffset = UInt32(archive.count)
            let payload: Data
            let method: UInt16
            if entry.deflate, let deflated = rawDeflate(entry.data) {
                payload = deflated
                method = 8
            } else {
                payload = entry.data
                method = 0
            }
            let compSize = UInt32(payload.count)
            let uncompSize = entry.spoofedUncompressedSize ?? UInt32(entry.data.count)

            // Local file header (30 bytes)
            appendUInt32LE(0x04034b50, to: &archive)
            appendUInt16LE(20, to: &archive)
            appendUInt16LE(0, to: &archive)
            appendUInt16LE(method, to: &archive)
            appendUInt16LE(0, to: &archive)
            appendUInt16LE(0, to: &archive)
            appendUInt32LE(0, to: &archive) // crc32
            appendUInt32LE(compSize, to: &archive)
            appendUInt32LE(uncompSize, to: &archive)
            appendUInt16LE(UInt16(nameData.count), to: &archive)
            appendUInt16LE(0, to: &archive)
            archive.append(nameData)
            archive.append(payload)

            // Central directory header (46 bytes)
            let unixMode: UInt32 = entry.isSymlink ? (0o120777 << 16) : (0o100644 << 16)
            appendUInt32LE(0x02014b50, to: &centralDir)
            appendUInt16LE((3 << 8) | 20, to: &centralDir) // UNIX creator
            appendUInt16LE(20, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(method, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt32LE(0, to: &centralDir)
            appendUInt32LE(compSize, to: &centralDir)
            appendUInt32LE(uncompSize, to: &centralDir)
            appendUInt16LE(UInt16(nameData.count), to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt32LE(unixMode, to: &centralDir)
            appendUInt32LE(localOffset, to: &centralDir)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        archive.append(centralDir)

        // End of Central Directory (22 bytes)
        appendUInt32LE(0x06054b50, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(UInt16(entries.count), to: &archive)
        appendUInt16LE(UInt16(entries.count), to: &archive)
        appendUInt32LE(UInt32(centralDir.count), to: &archive)
        appendUInt32LE(cdOffset, to: &archive)
        appendUInt16LE(0, to: &archive)
        return archive
    }

    static func makeZIP64SingleEntry(path: String, payload: Data) -> Data {
        let name = Data(path.utf8)
        var archive = Data()
        appendUInt32LE(0x04034b50, to: &archive)
        appendUInt16LE(45, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt32LE(0, to: &archive)
        appendUInt32LE(UInt32(payload.count), to: &archive)
        appendUInt32LE(UInt32(payload.count), to: &archive)
        appendUInt16LE(UInt16(name.count), to: &archive)
        appendUInt16LE(0, to: &archive)
        archive.append(name)
        archive.append(payload)

        var z64Extra = Data()
        appendUInt16LE(0x0001, to: &z64Extra)
        appendUInt16LE(24, to: &z64Extra)
        for v in [UInt64(payload.count), UInt64(payload.count), UInt64(0)] {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { z64Extra.append(contentsOf: $0) }
        }
        var cd = Data()
        appendUInt32LE(0x02014b50, to: &cd)
        appendUInt16LE((3 << 8) | 45, to: &cd)
        appendUInt16LE(45, to: &cd)
        appendUInt16LE(0, to: &cd)
        appendUInt16LE(0, to: &cd)
        appendUInt16LE(0, to: &cd)
        appendUInt16LE(0, to: &cd)
        appendUInt32LE(0, to: &cd)
        appendUInt32LE(0xFFFF_FFFF, to: &cd)
        appendUInt32LE(0xFFFF_FFFF, to: &cd)
        appendUInt16LE(UInt16(name.count), to: &cd)
        appendUInt16LE(UInt16(z64Extra.count), to: &cd)
        appendUInt16LE(0, to: &cd)
        appendUInt16LE(0, to: &cd)
        appendUInt16LE(0, to: &cd)
        appendUInt32LE(0o100644 << 16, to: &cd)
        appendUInt32LE(0xFFFF_FFFF, to: &cd)
        cd.append(name)
        cd.append(z64Extra)

        let cdOff = UInt32(archive.count)
        archive.append(cd)
        appendUInt32LE(0x06054b50, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(1, to: &archive)
        appendUInt16LE(1, to: &archive)
        appendUInt32LE(UInt32(cd.count), to: &archive)
        appendUInt32LE(cdOff, to: &archive)
        appendUInt16LE(0, to: &archive)
        return archive
    }

    /// Creates a `Data` slice with a guaranteed non-zero `startIndex` to verify slice safety.
    static func makeOffsetSlice(of payload: Data, prefixBytes: Int = 17) -> Data {
        var padded = Data(repeating: 0xAA, count: prefixBytes)
        padded.append(payload)
        return padded[prefixBytes..<(prefixBytes + payload.count)]
    }

    private static func rawDeflate(_ source: Data) -> Data? {
        guard !source.isEmpty else { return Data() }
        let dstCapacity = max(source.count + 256, 1024)
        var dst = Data(count: dstCapacity)
        let encodedCount: Int = dst.withUnsafeMutableBytes { dstRaw in
            source.withUnsafeBytes { srcRaw in
                guard let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress,
                      let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_encode_buffer(
                    dstPtr,
                    dstCapacity,
                    srcPtr,
                    source.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard encodedCount > 0 else { return nil }
        return Data(dst.prefix(encodedCount))
    }

    static func appendUInt16LE(_ v: UInt16, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    static func appendUInt32LE(_ v: UInt32, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    static func appendUInt16BE(_ v: UInt16, to data: inout Data) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    static func appendUInt32BE(_ v: UInt32, to data: inout Data) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    static func appendUInt64BE(_ v: UInt64, to data: inout Data) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}
