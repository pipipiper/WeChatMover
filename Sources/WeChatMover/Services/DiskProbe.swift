import Foundation
import Darwin

/// 卷属性与目录统计探测。
enum DiskProbe {
    struct DirectoryStats: Equatable, Sendable {
        var fileCount: Int64
        var totalBytes: Int64
    }

    /// 纯逻辑：根据 statfs 的文件系统类型名判断是否 APFS。
    static func isAPFS(fsTypeName: String) -> Bool {
        fsTypeName.lowercased() == "apfs"
    }

    /// 纯逻辑：常见网络文件系统类型名（不支持微信数据库随机读写）。
    static func isNetworkFSType(_ fsTypeName: String) -> Bool {
        let lower = fsTypeName.lowercased()
        return ["smbfs", "afpfs", "nfs", "webdav", "cifs", "ftp", "fusefs_sshfs"].contains(lower)
    }

    /// 纯逻辑：是否为 iCloud Drive / OneDrive 等云盘同步目录。
    static func isCloudSyncPath(_ path: String) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return standardized.contains("/Library/Mobile Documents")
            || standardized.contains("/Library/CloudStorage")
    }

    /// 纯逻辑：判断路径是否位于指定目录内部（或与其相同），防止选到微信容器内部引发递归/自毁。
    static func isPathInside(_ path: String, directory: URL) -> Bool {
        let targetPath = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        let dirPath = directory.standardizedFileURL.resolvingSymlinksInPath().path
        return targetPath == dirPath || targetPath.hasPrefix(dirPath + "/")
    }

    /// 读取路径所在卷的文件系统类型名（如 "apfs"、"exfat"、"ntfs"、"smbfs"）。
    static func volumeFSType(path: String) -> String? {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return nil }
        return withUnsafeBytes(of: &s.f_fstypename) { raw in
            String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
    }

    /// 路径所在卷是否为只读挂载或当前用户不可写（如 macOS 默认只读挂载的 NTFS 硬盘）。
    static func isVolumeReadOnly(path: String) -> Bool {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return false }
        if (s.f_flags & UInt32(MNT_RDONLY)) != 0 {
            return true
        }
        return !FileManager.default.isWritableFile(atPath: path)
    }

    /// 路径所在卷是否为网络卷（SMB / AFP / NFS / WebDAV 等非本地挂载卷）。
    static func isNetworkVolume(path: String) -> Bool {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return false }
        if (s.f_flags & UInt32(MNT_LOCAL)) == 0 {
            return true
        }
        if let fs = volumeFSType(path: path), isNetworkFSType(fs) {
            return true
        }
        return false
    }

    /// 两个路径是否位于同一块卷上（用于提醒用户：目标位于 Mac 内置盘时不会释放内置空间）。
    static func isSameVolume(path1: String, path2: String) -> Bool {
        var s1 = statfs()
        var s2 = statfs()
        guard statfs(path1, &s1) == 0, statfs(path2, &s2) == 0 else { return false }
        return s1.f_fsid.val.0 == s2.f_fsid.val.0 && s1.f_fsid.val.1 == s2.f_fsid.val.1
    }

    /// 路径所在卷的剩余空间（字节）。
    static func freeSpace(path: String) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path),
              let free = attrs[.systemFreeSize] as? Int64 else { return nil }
        return free
    }

    /// 路径所在卷的总容量（字节，用于磁盘容量进度条展示）。
    static func totalSpace(path: String) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path),
              let total = attrs[.systemSize] as? Int64 else { return nil }
        return total
    }

    /// 递归统计目录内普通文件数与总字节数（不跟随符号链接，跳过隐藏文件）。
    static func directoryStats(at url: URL) -> DirectoryStats {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return DirectoryStats(fileCount: 0, totalBytes: 0) }
        var count: Int64 = 0
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            count += 1
            total += Int64(values.fileSize ?? 0)
        }
        return DirectoryStats(fileCount: count, totalBytes: total)
    }

    /// 递归统计目录大小（不跟随符号链接）。
    static func directorySize(at url: URL) -> Int64 {
        directoryStats(at: url).totalBytes
    }

    /// 路径是否为符号链接。
    static func isSymlink(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType else { return false }
        return type == .typeSymbolicLink
    }

    /// 路径所在卷的卷名（仅 UI 展示用，只读）。
    static func volumeName(path: String) -> String? {
        try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.volumeNameKey]).volumeName
    }

    /// 格式化字节数为可读字符串。
    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
