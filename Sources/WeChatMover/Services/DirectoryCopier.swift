import Foundation
import Darwin

/// 线程安全的取消标记（跨主线程与后台拷贝线程共享）。
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCancelled = false

    var isCancelled: Bool {
        lock.withLock { _isCancelled }
    }

    func cancel() {
        lock.withLock { _isCancelled = true }
    }
}

/// 面向微信大数据目录的抗异常拷贝器：
/// 1. 1MB 分块 POSIX I/O 拷贝，支持大文件毫秒级取消、平滑字节级实时进度、EINTR 自动重试；
/// 2. 跳过 `.DS_Store`、`._*` AppleDouble 与 `.wcm_overwrite_backup`，彻底避免 Finder/Spotlight 竞态导致的同名冲突失败；
/// 3. 跳过瞬态 Unix socket / FIFO，避免微信残留管道中断迁移；
/// 4. 创建目标目录时先赋予所有者 rwx（解决微信只读附件目录 0o555/opendata 导致 `FileManager.copyItem` 报 EACCES 的问题），拷贝完成后恢复 mtime；
/// 5. 拷贝后的文件确保所有者可读写并清除 uchg 标记，再精确恢复 mtime（保证指纹比对完全一致）；
/// 6. 提供抗只读目录的 `removeItemResilient`，清理或回滚时自动解除 uchg 并补齐所有者写权限。
enum DirectoryCopier {
    private static let bufferSize = 1024 * 1024   // 1 MiB

    /// 跳过会导致 Finder 竞态或无意义的隐藏杂项文件。
    static func shouldSkipEntry(named name: String) -> Bool {
        name == ".DS_Store"
            || name.hasPrefix("._")
            || name == Migrator.overwriteBackupMarker
    }

    /// 将源目录完整拷贝到尚不存在的目标路径。
    /// - Parameters:
    ///   - source: 源目录（必须为真实目录）
    ///   - target: 目标目录（必须尚不存在，父目录会自动创建）
    ///   - cancelFlag: 可选取消标记；取消时立即中断并抛出 `MigrationError.cancelled`
    ///   - onProgress: 可选进度回调（参数：已拷贝字节数、当前文件名；内部节流）
    static func copyDirectory(
        from source: URL,
        to target: URL,
        cancelFlag: CancellationFlag? = nil,
        onProgress: (@Sendable (Int64, String) -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)

        let tracker = ProgressTracker(onProgress: onProgress)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 4096)
        defer { buffer.deallocate() }

        try copyDirectoryRecursive(
            from: source,
            to: target,
            buffer: buffer,
            cancelFlag: cancelFlag,
            tracker: tracker
        )
        tracker.flush()
    }

    /// 抗只读/锁定的安全删除：常规 removeItem 失败时，先清除 uchg 并为目录/文件补齐所有者写权限再删。
    /// 若目标为符号链接，仅删除链接本身（绝不跟随目标）。
    static func removeItemResilient(at url: URL) throws {
        let fm = FileManager.default
        if DiskProbe.isSymlink(url) {
            try fm.removeItem(at: url)
            return
        }
        guard fm.fileExists(atPath: url.path) else { return }
        do {
            try fm.removeItem(at: url)
        } catch {
            makeTreeWritable(at: url)
            try fm.removeItem(at: url)
        }
    }

    // MARK: - 内部实现

    private final class ProgressTracker: @unchecked Sendable {
        private let onProgress: (@Sendable (Int64, String) -> Void)?
        private var copiedBytes: Int64 = 0
        private var lastReportTime: TimeInterval = 0
        private var lastItemName: String = ""

        init(onProgress: (@Sendable (Int64, String) -> Void)?) {
            self.onProgress = onProgress
        }

        func advance(by delta: Int64, itemName: String) {
            copiedBytes += delta
            lastItemName = itemName
            guard let onProgress else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastReportTime >= 0.12 {
                lastReportTime = now
                onProgress(copiedBytes, itemName)
            }
        }

        func flush() {
            onProgress?(copiedBytes, lastItemName)
        }
    }

    private static func copyDirectoryRecursive(
        from sourceDir: URL,
        to targetDir: URL,
        buffer: UnsafeMutableRawPointer,
        cancelFlag: CancellationFlag?,
        tracker: ProgressTracker
    ) throws {
        if cancelFlag?.isCancelled == true { throw MigrationError.cancelled }

        var srcStat = stat()
        guard lstat(sourceDir.path, &srcStat) == 0 else {
            throw posixError(errno, path: sourceDir.path)
        }

        // 先用所有者可写权限 (0o755) 创建目标目录，避免原目录为 0o555/0o500 时子文件写入报 EACCES。
        let fm = FileManager.default
        try fm.createDirectory(
            at: targetDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )

        let entries = try fm.contentsOfDirectory(atPath: sourceDir.path)
        for name in entries {
            if cancelFlag?.isCancelled == true { throw MigrationError.cancelled }
            if shouldSkipEntry(named: name) { continue }

            let srcChild = sourceDir.appendingPathComponent(name)
            let dstChild = targetDir.appendingPathComponent(name)

            var st = stat()
            guard lstat(srcChild.path, &st) == 0 else {
                throw posixError(errno, path: srcChild.path)
            }

            let fileType = st.st_mode & S_IFMT
            switch fileType {
            case S_IFDIR:
                try copyDirectoryRecursive(
                    from: srcChild,
                    to: dstChild,
                    buffer: buffer,
                    cancelFlag: cancelFlag,
                    tracker: tracker
                )

            case S_IFREG:
                try copyRegularFile(
                    from: srcChild,
                    to: dstChild,
                    srcStat: st,
                    buffer: buffer,
                    cancelFlag: cancelFlag,
                    tracker: tracker
                )

            case S_IFLNK:
                try copySymlink(
                    from: srcChild,
                    to: dstChild,
                    buffer: buffer,
                    cancelFlag: cancelFlag,
                    tracker: tracker
                )

            case S_IFSOCK, S_IFIFO, S_IFBLK, S_IFCHR:
                // 跳过瞬态 socket / FIFO / 设备文件，避免中断迁移。
                continue

            default:
                continue
            }
        }

        // 所有子项拷完后，确保目标目录所有者具备 rwx（防止后续访问/清理失败）并恢复原始 mtime。
        let safeDirMode = (srcStat.st_mode & 0o777) | 0o700
        _ = chmod(targetDir.path, safeDirMode)
        restoreTimestamps(of: targetDir.path, from: srcStat)
    }

    private static func copyRegularFile(
        from source: URL,
        to target: URL,
        srcStat: stat,
        buffer: UnsafeMutableRawPointer,
        cancelFlag: CancellationFlag?,
        tracker: ProgressTracker
    ) throws {
        if cancelFlag?.isCancelled == true { throw MigrationError.cancelled }

        let srcFD = open(source.path, O_RDONLY)
        guard srcFD >= 0 else {
            throw posixError(errno, path: source.path)
        }
        defer { close(srcFD) }

        // 若目标位置意外存在同名残留（例如竞态），先移除再新建
        _ = unlink(target.path)
        let safeFileMode = (srcStat.st_mode & 0o777) | 0o600
        let dstFD = open(target.path, O_WRONLY | O_CREAT | O_TRUNC, safeFileMode)
        guard dstFD >= 0 else {
            throw posixError(errno, path: target.path)
        }

        let itemName = source.lastPathComponent
        var copyError: Error? = nil

        while true {
            if cancelFlag?.isCancelled == true {
                copyError = MigrationError.cancelled
                break
            }

            let bytesRead = read(srcFD, buffer, bufferSize)
            if bytesRead == 0 {
                break
            }
            if bytesRead < 0 {
                let err = errno
                if err == EINTR { continue }
                copyError = posixError(err, path: source.path)
                break
            }

            var writtenTotal = 0
            while writtenTotal < bytesRead {
                if cancelFlag?.isCancelled == true {
                    copyError = MigrationError.cancelled
                    break
                }
                let ptr = buffer.advanced(by: writtenTotal)
                let written = write(dstFD, ptr, bytesRead - writtenTotal)
                if written < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    copyError = posixError(err, path: target.path)
                    break
                }
                writtenTotal += written
            }
            if copyError != nil { break }

            tracker.advance(by: Int64(bytesRead), itemName: itemName)
        }

        if copyError == nil {
            _ = fchmod(dstFD, safeFileMode)
            var times = [srcStat.st_atimespec, srcStat.st_mtimespec]
            _ = futimens(dstFD, &times)
        }

        close(dstFD)

        if let copyError {
            _ = unlink(target.path)
            throw copyError
        }

        // 确保空文件也更新最后项名
        if srcStat.st_size == 0 {
            tracker.advance(by: 0, itemName: itemName)
        }
    }

    private static func copySymlink(
        from source: URL,
        to target: URL,
        buffer: UnsafeMutableRawPointer,
        cancelFlag: CancellationFlag?,
        tracker: ProgressTracker
    ) throws {
        let fm = FileManager.default
        let dest = try fm.destinationOfSymbolicLink(atPath: source.path)
        if DiskProbe.isSymlink(target) || fm.fileExists(atPath: target.path) {
            try? fm.removeItem(at: target)
        }
        do {
            try fm.createSymbolicLink(atPath: target.path, withDestinationPath: dest)
        } catch let error as NSError {
            // exFAT 等文件系统不支持在目标盘内创建符号链接时，若软链指向真实普通文件则改为拷贝实体文件。
            let isUnsupported = (error.domain == NSPOSIXErrorDomain
                                 && (error.code == Int(ENOTSUP) || error.code == Int(EOPNOTSUPP)))
                || (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteUnknownError)
            if isUnsupported {
                let resolved = dest.hasPrefix("/")
                    ? URL(fileURLWithPath: dest)
                    : URL(fileURLWithPath: dest, relativeTo: source.deletingLastPathComponent()).standardizedFileURL
                var st = stat()
                if lstat(resolved.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                    try copyRegularFile(
                        from: resolved,
                        to: target,
                        srcStat: st,
                        buffer: buffer,
                        cancelFlag: cancelFlag,
                        tracker: tracker
                    )
                    return
                }
            }
            throw error
        }
    }

    private static func restoreTimestamps(of path: String, from srcStat: stat) {
        var times = [srcStat.st_atimespec, srcStat.st_mtimespec]
        _ = utimensat(AT_FDCWD, path, &times, AT_SYMLINK_NOFOLLOW)
    }

    /// 递归为目录树解除 uchg 并补齐所有者写权限，供清理/回滚使用（不跟随符号链接）。
    private static func makeTreeWritable(at url: URL) {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return }
        if (st.st_flags & UInt32(UF_IMMUTABLE)) != 0 {
            _ = chflags(url.path, st.st_flags & ~UInt32(UF_IMMUTABLE))
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFDIR {
            _ = chmod(url.path, (st.st_mode & 0o777) | 0o700)
            if let children = try? FileManager.default.contentsOfDirectory(atPath: url.path) {
                for child in children {
                    makeTreeWritable(at: url.appendingPathComponent(child))
                }
            }
        } else if fileType == S_IFREG {
            _ = chmod(url.path, (st.st_mode & 0o777) | 0o600)
        }
    }

    private static func posixError(_ code: Int32, path: String) -> NSError {
        let reason = String(cString: strerror(code))
        return NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [
                NSFilePathErrorKey: path,
                NSLocalizedDescriptionKey: "\(reason)（\((path as NSString).lastPathComponent)）"
            ]
        )
    }
}
