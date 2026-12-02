import Foundation

enum MigrationError: Error, LocalizedError, Equatable {
    case sourceMissing(String)
    case sourceIsSymlink(String)
    case targetAlreadyExists(String)
    case backupAlreadyExists(String)
    case backupMissing(String)
    case unsafeToDeleteBackup(String)
    case notMigrated(String)
    case verifyFailed(String)
    case insufficientSpace(need: Int64, free: Int64)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .sourceMissing(let p): return "源目录不存在：\(p)"
        case .sourceIsSymlink(let p): return "源位置已是符号链接，无需迁移：\(p)"
        case .targetAlreadyExists(let p): return "目标位置已存在数据：\(p)"
        case .backupAlreadyExists(let p):
            return "检测到上次迁移中断的残留备份：\(p)。请手工检查（可把 _backup 改名回原名恢复）后重试。"
        case .backupMissing(let p): return "备份不存在：\(p)"
        case .unsafeToDeleteBackup(let p):
            return "软链不存在或目标不可达，删除备份不安全，已拒绝：\(p)"
        case .notMigrated(let p): return "该目录尚未迁移，无法还原：\(p)"
        case .verifyFailed(let p): return "拷贝校验失败（文件数或大小不一致）：\(p)"
        case .insufficientSpace(let need, let free):
            return "目标盘空间不足：需要 \(DiskProbe.formatBytes(need))，仅剩 \(DiskProbe.formatBytes(free))"
        case .cancelled:
            return "操作已取消，原数据未受影响。"
        }
    }
}

/// 迁移/还原核心：拷贝 → 校验（文件数+总字节数）→ 源改名 _backup → 建软链（失败或取消自动回滚）。
/// 备份与外置副本均保留在原地，确认微信正常后由用户手动清理，绝不静默删除。
/// 全部为同步实现，由调用方放到后台线程执行。
enum Migrator {

    static func backupURL(for source: URL) -> URL {
        WeChatPaths.backupDirectory(for: source)
    }

    private static func stagingURL(for source: URL, suffix: String = "_staging") -> URL {
        source.deletingLastPathComponent()
            .appendingPathComponent(source.lastPathComponent + suffix, isDirectory: true)
    }

    // MARK: - 迁移

    /// 把 source 迁移到 target（target 必须不存在）。
    /// 完成后：source 是指向 target 的软链，原数据保留在同级的 `<原名>_backup`。
    static func migrateItem(
        source: URL,
        target: URL,
        cancelFlag: CancellationFlag? = nil,
        onProgress: (@Sendable (Int64, String) -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { throw MigrationError.sourceMissing(source.path) }
        guard !DiskProbe.isSymlink(source) else { throw MigrationError.sourceIsSymlink(source.path) }
        guard !fm.fileExists(atPath: target.path) else { throw MigrationError.targetAlreadyExists(target.path) }
        let backup = backupURL(for: source)
        // 上次迁移中断的残留：源位不是软链但 _backup 已存在，拒绝继续，避免覆盖备份。
        guard !fm.fileExists(atPath: backup.path) else {
            throw MigrationError.backupAlreadyExists(backup.path)
        }

        let expectedStats = DiskProbe.directoryStats(at: source)

        // 1. 抗异常拷贝（支持进度、取消、.DS_Store 跳过与只读目录兼容）
        do {
            try DirectoryCopier.copyDirectory(
                from: source,
                to: target,
                cancelFlag: cancelFlag,
                onProgress: onProgress
            )
        } catch {
            try? DirectoryCopier.removeItemResilient(at: target)
            throw error
        }

        if cancelFlag?.isCancelled == true {
            try? DirectoryCopier.removeItemResilient(at: target)
            throw MigrationError.cancelled
        }

        // 2. 校验（文件数与总字节数双校验）
        guard DiskProbe.directoryStats(at: target) == expectedStats else {
            try? DirectoryCopier.removeItemResilient(at: target)
            throw MigrationError.verifyFailed(target.path)
        }

        // 3. 源改名为 _backup（不删除），再建软链；任一步失败可回滚
        do {
            try fm.moveItem(at: source, to: backup)
            try fm.createSymbolicLink(at: source, withDestinationURL: target)
        } catch {
            try? DirectoryCopier.removeItemResilient(at: source)
            try? fm.moveItem(at: backup, to: source)
            try? DirectoryCopier.removeItemResilient(at: target)
            throw error
        }

        // 4. 确认软链可达；异常则整体回滚
        guard fm.fileExists(atPath: source.path) else {
            try? DirectoryCopier.removeItemResilient(at: source)
            try? fm.moveItem(at: backup, to: source)
            try? DirectoryCopier.removeItemResilient(at: target)
            throw MigrationError.verifyFailed("软链创建后目标不可达")
        }
    }

    // MARK: - 删除备份

    /// 删除迁移后保留的本地备份，返回释放的字节数。
    /// 安全检查：已迁移项仅当软链目标可达时才允许删除；
    /// 非软链项仅允许删除带标记的「覆盖安全网」备份（无标记的可能是迁移中断残留）。
    static func deleteBackup(source: URL) throws -> Int64 {
        let fm = FileManager.default
        let backup = backupURL(for: source)
        guard fm.fileExists(atPath: backup.path) else { throw MigrationError.backupMissing(backup.path) }
        if DiskProbe.isSymlink(source) {
            guard fm.fileExists(atPath: source.path) else {
                throw MigrationError.unsafeToDeleteBackup(backup.path)
            }
        } else {
            guard isOverwriteBackup(backup) else {
                throw MigrationError.unsafeToDeleteBackup(backup.path)
            }
        }
        let size = DiskProbe.directorySize(at: backup)
        try DirectoryCopier.removeItemResilient(at: backup)
        return size
    }

    // MARK: - 还原

    /// 把已迁移的目录还原：
    /// - 本地 _backup 仍在 → 删软链 + 备份改名回原名（秒还原，外置盘副本保留不动）；
    /// - _backup 已删 → 先拷入临时暂存目录 → 双校验 → 删软链并原子改名回原位（外置盘副本保留不动，确认无误后可手动清理）。
    static func restoreItem(
        source: URL,
        target: URL,
        cancelFlag: CancellationFlag? = nil,
        onProgress: (@Sendable (Int64, String) -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        guard DiskProbe.isSymlink(source) else { throw MigrationError.notMigrated(source.path) }

        let backup = backupURL(for: source)
        if fm.fileExists(atPath: backup.path) {
            // 秒还原：仅做改名，失败则恢复软链
            try fm.removeItem(at: source)
            do {
                try fm.moveItem(at: backup, to: source)
            } catch {
                try? fm.removeItem(at: source)
                try? fm.createSymbolicLink(at: source, withDestinationURL: target)
                throw error
            }
            return
        }

        try restoreByCopyingFromExternal(
            source: source,
            target: target,
            markExistingBackup: false,
            cancelFlag: cancelFlag,
            onProgress: onProgress
        )
    }

    // MARK: - 用外置数据覆盖内置

    /// 用外置数据覆盖内置：先拷入临时暂存目录并校验，通过后才把当前内置数据改名 _backup（安全网）
    /// 并把暂存目录改名回原位。拷贝中途失败或取消时，原内置数据全程未动；外置数据全程不动。
    static func overwriteLocalWithExternal(
        source: URL,
        target: URL,
        cancelFlag: CancellationFlag? = nil,
        onProgress: (@Sendable (Int64, String) -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        // 双保险：可用条件在 UI 层已挡，这里再拒绝
        guard !DiskProbe.isSymlink(source) else { throw MigrationError.sourceIsSymlink(source.path) }
        let backup = backupURL(for: source)
        // 不静默销毁旧快照：提示先清理/还原已有备份
        guard !fm.fileExists(atPath: backup.path) else {
            throw MigrationError.backupAlreadyExists(backup.path)
        }
        guard fm.fileExists(atPath: target.path) else { throw MigrationError.sourceMissing(target.path) }
        guard fm.fileExists(atPath: source.path) else { throw MigrationError.sourceMissing(source.path) }

        let expectedStats = DiskProbe.directoryStats(at: target)
        let staging = stagingURL(for: source, suffix: "_overwriting")
        try? DirectoryCopier.removeItemResilient(at: staging)

        // 1. 先拷入暂存目录；失败或取消时原内置数据完全未动
        do {
            try DirectoryCopier.copyDirectory(
                from: target,
                to: staging,
                cancelFlag: cancelFlag,
                onProgress: onProgress
            )
        } catch {
            try? DirectoryCopier.removeItemResilient(at: staging)
            throw error
        }

        if cancelFlag?.isCancelled == true {
            try? DirectoryCopier.removeItemResilient(at: staging)
            throw MigrationError.cancelled
        }

        // 2. 双校验；失败清理暂存并报错
        guard DiskProbe.directoryStats(at: staging) == expectedStats else {
            try? DirectoryCopier.removeItemResilient(at: staging)
            throw MigrationError.verifyFailed(staging.path)
        }

        // 3. 原子切换：原内置 → _backup，暂存 → 原位；任一步失败回滚
        try fm.moveItem(at: source, to: backup)
        do {
            try fm.moveItem(at: staging, to: source)
        } catch {
            try? DirectoryCopier.removeItemResilient(at: source)
            try? fm.moveItem(at: backup, to: source)
            try? DirectoryCopier.removeItemResilient(at: staging)
            throw error
        }

        // 4. 给安全网备份打标记（区别于"迁移中断残留"，后续可正常还原/清理）
        fm.createFile(atPath: backup.appendingPathComponent(Self.overwriteBackupMarker).path,
                      contents: Data())
    }

    /// 覆盖安全网备份内的标记文件名（隐藏文件，指纹/大小统计均跳过）。
    static let overwriteBackupMarker = ".wcm_overwrite_backup"

    /// 该 _backup 是否为「用外置数据覆盖内置」或「从外置还原」留下的安全网备份。
    static func isOverwriteBackup(_ backup: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: backup.appendingPathComponent(overwriteBackupMarker).path)
    }

    // MARK: - 强制从外置盘还原

    /// 强制从外置盘还原（外置数据比本地备份新时）：先拷入暂存 → 双校验 → 原子换回原位。
    /// 本地 _backup 与外置副本均绝不静默删除（由用户确认微信正常后手动清理）；
    /// 本地 _backup 保留并打「覆盖安全网」标记，避免被误判为「迁移中断残留」。
    static func restoreItemFromExternal(
        source: URL,
        target: URL,
        cancelFlag: CancellationFlag? = nil,
        onProgress: (@Sendable (Int64, String) -> Void)? = nil
    ) throws {
        try restoreByCopyingFromExternal(
            source: source,
            target: target,
            markExistingBackup: true,
            cancelFlag: cancelFlag,
            onProgress: onProgress
        )
    }

    /// 从外置盘拷贝还原的统一实现（暂存目录原子切换，失败/取消时原软链不受影响，外置副本保留不动）。
    private static func restoreByCopyingFromExternal(
        source: URL,
        target: URL,
        markExistingBackup: Bool,
        cancelFlag: CancellationFlag?,
        onProgress: (@Sendable (Int64, String) -> Void)?
    ) throws {
        let fm = FileManager.default
        guard DiskProbe.isSymlink(source) else { throw MigrationError.notMigrated(source.path) }
        guard fm.fileExists(atPath: target.path) else { throw MigrationError.sourceMissing(target.path) }

        let backup = backupURL(for: source)
        let expectedStats = DiskProbe.directoryStats(at: target)
        let staging = stagingURL(for: source, suffix: "_restoring")
        try? DirectoryCopier.removeItemResilient(at: staging)

        // 1. 先拷入同级暂存目录（此时原软链完全不动，取消或失败零损伤）
        do {
            try DirectoryCopier.copyDirectory(
                from: target,
                to: staging,
                cancelFlag: cancelFlag,
                onProgress: onProgress
            )
        } catch {
            try? DirectoryCopier.removeItemResilient(at: staging)
            throw error
        }

        if cancelFlag?.isCancelled == true {
            try? DirectoryCopier.removeItemResilient(at: staging)
            throw MigrationError.cancelled
        }

        // 2. 双校验
        guard DiskProbe.directoryStats(at: staging) == expectedStats else {
            try? DirectoryCopier.removeItemResilient(at: staging)
            throw MigrationError.verifyFailed(staging.path)
        }

        // 3. 删软链并把暂存改名回原位（同卷原子改名）；失败恢复软链
        let dest = try? fm.destinationOfSymbolicLink(atPath: source.path)
        try fm.removeItem(at: source)
        do {
            try fm.moveItem(at: staging, to: source)
        } catch {
            try? DirectoryCopier.removeItemResilient(at: source)
            if let dest {
                try? fm.createSymbolicLink(atPath: source.path, withDestinationPath: dest)
            } else {
                try? fm.createSymbolicLink(at: source, withDestinationURL: target)
            }
            try? DirectoryCopier.removeItemResilient(at: staging)
            throw error
        }

        // 4. 外置副本保留不动（安全设计）；若本地 _backup 仍在，打「覆盖安全网」标记以便后续清理或反悔还原
        if markExistingBackup, fm.fileExists(atPath: backup.path) {
            fm.createFile(atPath: backup.appendingPathComponent(Self.overwriteBackupMarker).path,
                          contents: Data())
        }
    }

    // MARK: - 还原内置备份

    /// 仅用本地 _backup 还原：删软链 + 备份改名回原名。
    /// 完全不访问外置盘（不插盘也能用）；备份不存在时拒绝（改用完整还原）。
    /// 带标记的「覆盖安全网」备份（源位不是软链）：当前内置数据让位给备份。
    static func restoreFromBackup(source: URL) throws {
        let fm = FileManager.default
        let backup = backupURL(for: source)
        let backupExists = fm.fileExists(atPath: backup.path)

        guard DiskProbe.isSymlink(source) else {
            // 非软链：无备份按未迁移拒绝（旧语义）；
            // 仅带标记的「覆盖安全网」备份可还原：当前内置数据让位给备份。
            guard backupExists, isOverwriteBackup(backup) else {
                throw MigrationError.notMigrated(source.path)
            }
            guard fm.fileExists(atPath: source.path) else {
                try fm.moveItem(at: backup, to: source)
                return
            }
            // 当前内置数据（外置拷入的）暂存，备份回位后删除；失败回滚
            let staging = stagingURL(for: source, suffix: "_restoring")
            try? DirectoryCopier.removeItemResilient(at: staging)
            try fm.moveItem(at: source, to: staging)
            do {
                try fm.moveItem(at: backup, to: source)
            } catch {
                try? fm.moveItem(at: staging, to: source)
                throw error
            }
            // 备份已回位，移除安全网标记文件（恢复干净目录）
            try? fm.removeItem(at: source.appendingPathComponent(Self.overwriteBackupMarker))
            try? DirectoryCopier.removeItemResilient(at: staging)
            return
        }

        guard backupExists else { throw MigrationError.backupMissing(backup.path) }
        // 先记下软链目标用于失败回滚（只读，不访问目标本身）
        let dest = try? fm.destinationOfSymbolicLink(atPath: source.path)
        try fm.removeItem(at: source)
        do {
            try fm.moveItem(at: backup, to: source)
        } catch {
            try? fm.removeItem(at: source)
            if let dest { try? fm.createSymbolicLink(atPath: source.path, withDestinationPath: dest) }
            throw error
        }
        try? fm.removeItem(at: source.appendingPathComponent(Self.overwriteBackupMarker))
    }

    // MARK: - 转移已迁移数据到新位置

    /// 已迁移状态下更改目标位置：把数据从旧位置（当前软链指向）转移到 newTarget，
    /// 然后把软链换指向新位置。拷贝 → 校验 → 换指向 → 删旧数据；失败或取消自动回滚。
    static func relocateItem(
        source: URL,
        newTarget: URL,
        cancelFlag: CancellationFlag? = nil,
        onProgress: (@Sendable (Int64, String) -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        guard DiskProbe.isSymlink(source) else { throw MigrationError.notMigrated(source.path) }
        let dest = try fm.destinationOfSymbolicLink(atPath: source.path)
        let oldTarget = URL(fileURLWithPath: dest, isDirectory: true)
        // 幂等：上次部分完成后的重试，已指向新位置的项直接跳过
        if oldTarget.path == newTarget.path { return }
        guard !fm.fileExists(atPath: newTarget.path) else {
            throw MigrationError.targetAlreadyExists(newTarget.path)
        }
        guard fm.fileExists(atPath: oldTarget.path) else {
            throw MigrationError.sourceMissing(oldTarget.path)
        }
        let expectedStats = DiskProbe.directoryStats(at: oldTarget)

        // 1. 拷贝到新位置
        do {
            try DirectoryCopier.copyDirectory(
                from: oldTarget,
                to: newTarget,
                cancelFlag: cancelFlag,
                onProgress: onProgress
            )
        } catch {
            try? DirectoryCopier.removeItemResilient(at: newTarget)
            throw error
        }

        if cancelFlag?.isCancelled == true {
            try? DirectoryCopier.removeItemResilient(at: newTarget)
            throw MigrationError.cancelled
        }

        // 2. 双校验
        guard DiskProbe.directoryStats(at: newTarget) == expectedStats else {
            try? DirectoryCopier.removeItemResilient(at: newTarget)
            throw MigrationError.verifyFailed(newTarget.path)
        }

        // 3. 软链换指向新位置；失败回滚（指回旧位置、删新副本）
        do {
            try fm.removeItem(at: source)
            try fm.createSymbolicLink(at: source, withDestinationURL: newTarget)
        } catch {
            try? fm.removeItem(at: source)
            try? fm.createSymbolicLink(at: source, withDestinationURL: oldTarget)
            try? DirectoryCopier.removeItemResilient(at: newTarget)
            throw error
        }

        // 4. 确认新指向可达；异常回滚
        guard fm.fileExists(atPath: source.path) else {
            try? fm.removeItem(at: source)
            try? fm.createSymbolicLink(at: source, withDestinationURL: oldTarget)
            try? DirectoryCopier.removeItemResilient(at: newTarget)
            throw MigrationError.verifyFailed("软链换指向后目标不可达")
        }

        // 5. 校验通过后删除旧位置数据
        try? DirectoryCopier.removeItemResilient(at: oldTarget)
    }

    // MARK: - 不转移改指（新位置已有数据，仅换软链指向）

    /// 不拷贝、不删除，仅把软链改指到新位置（要求新位置已有完整数据；旧位置数据保留不动）。
    /// 失败回滚（指回原位置）。幂等：已指向新位置则跳过。
    static func repointItem(source: URL, newTarget: URL) throws {
        let fm = FileManager.default
        guard DiskProbe.isSymlink(source) else { throw MigrationError.notMigrated(source.path) }
        let dest = try fm.destinationOfSymbolicLink(atPath: source.path)
        let oldTarget = URL(fileURLWithPath: dest, isDirectory: true)
        // 幂等：已指向新位置则跳过
        if oldTarget.path == newTarget.path { return }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: newTarget.path, isDirectory: &isDir), isDir.boolValue,
              !DiskProbe.isSymlink(newTarget) else {
            throw MigrationError.sourceMissing(newTarget.path)
        }
        do {
            try fm.removeItem(at: source)
            try fm.createSymbolicLink(at: source, withDestinationURL: newTarget)
        } catch {
            try? fm.removeItem(at: source)
            try? fm.createSymbolicLink(at: source, withDestinationURL: oldTarget)
            throw error
        }
        // 确认新指向可达；异常回滚
        guard fm.fileExists(atPath: source.path) else {
            try? fm.removeItem(at: source)
            try? fm.createSymbolicLink(at: source, withDestinationURL: oldTarget)
            throw MigrationError.verifyFailed("软链改指后目标不可达")
        }
    }

    // MARK: - 前置检查

    /// 检查目标卷剩余空间是否装得下这些数据。
    static func checkSpace(totalBytes: Int64, targetPath: String) throws {
        if let free = DiskProbe.freeSpace(path: targetPath), free < totalBytes {
            throw MigrationError.insufficientSpace(need: totalBytes, free: free)
        }
    }

    // MARK: - 直接使用外置已有数据（收养）

    /// 不拷贝，直接采用外置已有数据：本地源改名 _backup（安全网），建软链指向 target。
    /// 失败回滚（_backup 改回原名）。源位/目标已是软链、_backup 已存在、目标不存在时拒绝。
    static func adoptExternalItem(source: URL, target: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue,
              !DiskProbe.isSymlink(target) else {
            throw MigrationError.sourceMissing(target.path)
        }
        guard fm.fileExists(atPath: source.path) else { throw MigrationError.sourceMissing(source.path) }
        guard !DiskProbe.isSymlink(source) else { throw MigrationError.sourceIsSymlink(source.path) }
        let backup = backupURL(for: source)
        guard !fm.fileExists(atPath: backup.path) else {
            throw MigrationError.backupAlreadyExists(backup.path)
        }

        do {
            try fm.moveItem(at: source, to: backup)
            try fm.createSymbolicLink(at: source, withDestinationURL: target)
        } catch {
            try? fm.removeItem(at: source)
            try? fm.moveItem(at: backup, to: source)
            throw error
        }

        // 确认软链可达；异常则整体回滚
        guard fm.fileExists(atPath: source.path) else {
            try? fm.removeItem(at: source)
            try? fm.moveItem(at: backup, to: source)
            throw MigrationError.verifyFailed("软链创建后目标不可达")
        }
    }
}
