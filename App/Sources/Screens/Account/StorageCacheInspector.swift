import Foundation
import VelaCore
import VelaDesignSystem
import VelaGuests

struct StorageRecoveryBanner: Equatable {
    enum Message: Equatable {
        case localized(LocalizedStringResource)
        case verbatim(String)
    }

    let message: Message
    let tone: VelaStatusTone
}

struct StorageCacheContainerInput: Sendable {
    let appName: String
    let isHidden: Bool
    let container: GuestContainer
}

enum StorageCacheInspector: Sendable {
    static func measureCacheEntries(
        rootDirectory: URL,
        containerInputs: [StorageCacheContainerInput]
    ) -> ([CacheCleanupItem], [UUID: String]) {
        let fm = FileManager.default
        let cachesURL = rootDirectory.appendingPathComponent("Caches", isDirectory: true)
        var items: [CacheCleanupItem] = []
        var paths: [UUID: String] = [:]

        for entry in containerInputs {
            let relPath = "Caches/Containers/\(entry.container.id.uuidString)"
            let url = rootDirectory.appendingPathComponent(relPath, isDirectory: true)
            let bytes = directoryByteSize(at: url, fileManager: fm)
            paths[entry.container.id] = relPath
            items.append(
                CacheCleanupItem(
                    id: entry.container.id,
                    containerName: "\(entry.appName) · \(entry.container.name)",
                    recoverableBytes: bytes,
                    isActiveSession: entry.container.isLockedByActiveSession,
                    isExternalFolderAccessible: !entry.container.storageLocation.isExternal,
                    isHiddenApp: entry.isHidden
                )
            )
        }

        if let children = try? fm.contentsOfDirectory(
            at: cachesURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children where child.lastPathComponent != "Containers" {
                let bytes = directoryByteSize(at: child, fileManager: fm)
                let itemID = UUID()
                paths[itemID] = "Caches/\(child.lastPathComponent)"
                items.append(
                    CacheCleanupItem(
                        id: itemID,
                        containerName: child.lastPathComponent,
                        recoverableBytes: bytes,
                        isActiveSession: false,
                        isExternalFolderAccessible: true,
                        isHiddenApp: false
                    )
                )
            }
        }
        return (items, paths)
    }

    private static func directoryByteSize(at url: URL, fileManager: FileManager) -> Int64 {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            return Int64(values?.fileSize ?? 0)
        }
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }
}
