import Foundation
import AppKit

/// 单个候选子目录的迁移状态。
enum ItemState: Equatable, Sendable {
    case missing        // 源不存在（该目录无数据）
    case local          // 源是普通目录，尚未迁移
    case migrated       // 源是有效软链，目标可达
    case brokenSymlink  // 源是软链但目标不可达（外置盘未插入）
    case interrupted    // 迁移中断残留：源位不是软链且存在无标记的 _backup
}

/// 推断某子目录当前状态（纯逻辑，单测用临时目录验证）。
func itemState(at source: URL) -> ItemState {
    let fm = FileManager.default
    if DiskProbe.isSymlink(source) {
        return fm.fileExists(atPath: source.path) ? .migrated : .brokenSymlink
    }
    // 「用外置数据覆盖内置」/「从外置还原」留下的安全网备份带标记，不算中断残留
    let backup = WeChatPaths.backupDirectory(for: source)
    let backupExists = fm.fileExists(atPath: backup.path)
    let interruptedResidue = backupExists && !Migrator.isOverwriteBackup(backup)
    if fm.fileExists(atPath: source.path) {
        return interruptedResidue ? .interrupted : .local
    }
    return interruptedResidue ? .interrupted : .missing
}

struct ItemStatus: Identifiable, Sendable {
    let subdir: String
    let source: URL
    let state: ItemState
    var size: Int64
    var hasBackup: Bool
    var backupSize: Int64
    var id: String { subdir }

    var displayName: String { (subdir as NSString).lastPathComponent }
}

enum DefaultsKey {
    static let targetBasePath = "targetBasePath"
    static let lastSignedVersion = "lastSignedVersion"
}

/// 重签名指引弹窗的触发原因（决定指引文案）。
enum ResignGuideReason {
    case appManagementDenied   // TCC「App 管理」未授权（codesign EPERM）
    case notWritable           // /Applications/WeChat.app 当前用户不可写，走终端 sudo 兜底
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var wechat = WeChatInfo()
    @Published var items: [ItemStatus] = []
    @Published var targetBase: URL? = nil
    @Published var targetFSType: String? = nil
    @Published var targetFreeSpace: Int64? = nil
    @Published var targetTotalSpace: Int64? = nil
    @Published var targetIsReadOnly = false
    @Published var targetIsRemoteOrCloud = false
    @Published var targetIsInsideContainer = false
    @Published var targetIsInternalVolume = false
    @Published var containerReadable = true
    @Published var logs: [String] = []
    @Published var isBusy = false
    @Published var progress: Double = 0
    @Published var progressCopiedBytes: Int64 = 0
    @Published var progressTotalBytes: Int64 = 0
    @Published var progressCurrentItem: String = ""
    @Published var isCancelling = false
    @Published var lastError: String? = nil {
        didSet { if lastError != nil { activeDialog = .error } }
    }
    /// 首次/刷新探测进行中：UI 显示"加载中…"占位，避免把默认值误显示成"未安装"。
    @Published var isLoading = false
    /// 数据大小递归枚举（可能分钟级）是否已完成；未完成时大小字段显示"统计中…"。
    @Published var sizesLoaded = false
    @Published var homeFreeSpace: Int64? = nil
    /// 正在等待微信退出（优雅退出 → 必要时强杀）。
    @Published var isQuittingWeChat = false
    /// 正在等待 codesign 重签名结果。
    @Published var isResigning = false
    /// 重签名受阻指引的触发原因（决定文案）。
    @Published var resignGuideReason: ResignGuideReason = .appManagementDenied
    /// 冲突的目标路径（仅供确认框文案与删除用）。
    @Published var conflictingTargetPaths: [String] = []
    /// 冲突目标的完整性与大小预检结果（避免用户把中断残缺的外置目录当成完整数据直接收养）。
    @Published var conflictExternalSize: Int64 = 0
    @Published var conflictLocalSize: Int64 = 0
    @Published var conflictHasCompleteManifest = false
    /// 外置 WeChatData 占用大小（refresh 慢速统计填充；nil = 未统计）。
    @Published var externalDataSize: Int64? = nil
    /// 中性提示弹窗（非失败，如"数据仍在使用中"、"已取消"）。
    @Published var notice: String? = nil {
        didSet { if notice != nil { activeDialog = .notice } }
    }

    // MARK: - 展示层状态（单一状态源驱动 UI）

    /// 弹窗（Alert/confirmationDialog）单一枚举驱动。
    @Published var activeDialog: ActiveDialog? = nil
    /// 弹层（Sheet）单一枚举驱动。
    @Published var activeSheet: ActiveSheet? = nil
    /// 进行中的操作种类（nil = 空闲）。
    @Published var busyKind: BusyKind? = nil
    /// 最近一次迁移的结果（驱动成功/失败横幅，「完成」或新操作清除）。
    @Published var migrationOutcome: MigrationOutcome? = nil
    /// 还原确认框附加说明（如"外置数据与本地备份一致，可直接使用本地备份"）。
    @Published var restoreNote: String? = nil

    /// 「还原外置」确认后要走的实际路径：true = 强制从外置拷回（外置更新分支）。
    private var pendingRestoreForceExternal = false
    /// 当前运行中的长耗时拷贝取消句柄。
    private var activeCancelFlag: CancellationFlag? = nil
    /// refresh 代际号：忽略被新 refresh 覆盖的旧后台结果，避免竞态回写。
    private var refreshGeneration = 0
    /// 迁移/收养后等待重签名完成再弹权限指引，避免覆盖 App 管理受阻指引。
    private var pendingShowGuideAfterResign = false

    // 兼容既有测试的只读映射（弹窗语义不变）。
    var showExistingTargetConfirm: Bool { activeDialog == .existingTarget }
    var showCleanExternalConfirm: Bool { activeDialog == .cleanExternal }
    var showAppManagementGuide: Bool { activeSheet == .appManagementGuide }

    /// 运行状态探测（测试可注入假实现）。
    var isWeChatRunning: () -> Bool = WeChatDetector.isRunning
    /// 实际执行重签名的闭包（测试可注入假实现）。
    var resignRunner: (@escaping @Sendable (CodeSigner.ResignResult) -> Void) -> Void =
        CodeSigner.resignWeChat
    /// /Applications/WeChat.app 可写性探测（测试可注入假实现）。
    var isAppBundleWritable: () -> Bool = { CodeSigner.isWritableByCurrentUser() }
    /// 签名状态检测（重签名后复核 / 手动检测共用；测试可注入假实现，避免扫真实 App）。
    var signatureVerifier: @Sendable () -> WeChatDetector.SignatureStatus = {
        WeChatDetector.signatureStatus()
    }
    /// 退出微信流程（测试可注入假实现，不触碰真实微信）。
    var wechatQuitter: @Sendable () async -> Bool = { await WeChatQuitter.ensureQuit() }
    /// 偏好存储（测试注入独立 suite，避免并行测试共享 standard 的竞态）。
    var defaults: UserDefaults = .standard

    /// 微信来源展示文案。
    var sourceDescription: String {
        guard wechat.isInstalled else { return "—" }
        return wechat.isAppStoreVersion ? "App Store 版" : "官网 DMG 版"
    }

    /// 容器根目录（测试可注入临时目录 fixture，默认真实路径）。
    var containerRoot = WeChatPaths.defaultContainerRoot

    // MARK: - 派生状态

    var localItems: [ItemStatus] { items.filter { $0.state == .local } }
    var migratedItems: [ItemStatus] { items.filter { $0.state == .migrated } }
    var brokenItems: [ItemStatus] { items.filter { $0.state == .brokenSymlink } }
    var symlinkedItems: [ItemStatus] { items.filter { $0.state == .migrated || $0.state == .brokenSymlink } }
    var interruptedItems: [ItemStatus] { items.filter { $0.state == .interrupted } }
    var backupItems: [ItemStatus] { items.filter { $0.hasBackup } }
    var totalLocalSize: Int64 { localItems.reduce(0) { $0 + $1.size } }
    var totalDataSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var totalBackupSize: Int64 { backupItems.reduce(0) { $0 + $1.backupSize } }

    var modeDescription: String {
        if !migratedItems.isEmpty {
            return backupItems.isEmpty ? "已外置（部分或全部）" : "已外置（本地备份待清理）"
        }
        if !brokenItems.isEmpty { return "已外置（硬盘未连接）" }
        return "内置"
    }

    var isTargetAPFS: Bool {
        guard let fs = targetFSType else { return false }
        return DiskProbe.isAPFS(fsTypeName: fs)
    }

    /// 目标位置是否命中硬性阻塞（容器内部 / 网络或云盘 / 只读卷）。
    var isTargetBlocked: Bool {
        targetIsInsideContainer || targetIsRemoteOrCloud || targetIsReadOnly
    }

    /// 微信版本相对上次签名是否变化（提示需要重签名）。
    var wechatVersionChanged: Bool {
        guard let current = wechat.version else { return false }
        guard let last = defaults.string(forKey: DefaultsKey.lastSignedVersion) else { return false }
        return current != last
    }

    /// 迁移按钮是否可用。微信正在运行不再禁用按钮：
    /// 点击后由 requestMigration() 弹确认框引导退出微信。
    /// 非 APFS 目标卷不禁止（横幅与确认框给强提示），但只读卷/网络盘/云盘/容器内目录必须禁止。
    var canMigrate: Bool {
        wechat.isInstalled && !wechat.isAppStoreVersion
            && !localItems.isEmpty && targetBase != nil && !isTargetBlocked
            && containerReadable && interruptedItems.isEmpty && !isBusy && !isQuittingWeChat
    }

    /// 还原按钮是否可用。微信运行中不再禁用：确认后由 confirmRestore() 先退出微信。
    var canRestore: Bool {
        !migratedItems.isEmpty && !isBusy && !isQuittingWeChat
    }

    var canDeleteBackups: Bool {
        !backupItems.isEmpty && !isBusy
    }

    /// 外置数据根目录：<用户选择的目标文件夹>/WeChatData。
    var externalDataURL: URL? {
        targetBase.map { WeChatPaths.targetRoot(forBase: $0) }
    }

    /// 外置 WeChatData 是否存在（决定「清理外置数据」按钮显隐）。
    var hasExternalData: Bool {
        guard let url = externalDataURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// 清理按钮可用性收紧：只有没有任何软链还指向外置数据（即已还原/恢复）才可点；
    /// 已迁移状态置灰，Tooltip 说明「还原数据到 Mac 后可清理」。删除前的安全校验不变。
    var canCleanExternalData: Bool {
        guard let root = externalDataURL else { return false }
        return hasExternalData && !isBusy
            && !Self.isExternalDataInUse(items: items, dataRoot: root)
    }

    /// 「用外置数据覆盖内置…」可用条件：外置数据存在 + 无软链指向外置（非迁移中）
    /// + 有内置数据可覆盖 + 非 busy。与清理按钮共用 isExternalDataInUse 判断。
    var canOverwriteLocalWithExternal: Bool {
        guard let root = externalDataURL else { return false }
        return hasExternalData && !localItems.isEmpty && !isBusy
            && !Self.isExternalDataInUse(items: items, dataRoot: root)
    }

    /// 本地 _backup 仍在且可还原的项：源位是软链（有效或断链均可——恢复流程不依赖外置盘），
    /// 或源位是本地数据且备份带「覆盖安全网」标记（当前内置数据让位给备份）。
    var restorableBackupItems: [ItemStatus] {
        items.filter { item in
            guard item.hasBackup else { return false }
            switch item.state {
            case .migrated, .brokenSymlink:
                return true
            case .local:
                return Migrator.isOverwriteBackup(WeChatPaths.backupDirectory(for: item.source))
            case .missing, .interrupted:
                return false
            }
        }
    }

    var canRestoreBackups: Bool {
        !restorableBackupItems.isEmpty && !isBusy && !isQuittingWeChat
    }

    /// 仅本地备份有数据：无本地数据、无有效迁移、无中断残留，但 _backup 存在。
    /// 此时「还原内置存储数据到 Mac…」成为主操作。
    var isBackupOnlyState: Bool {
        localItems.isEmpty && migratedItems.isEmpty && interruptedItems.isEmpty
            && !backupItems.isEmpty
    }

    /// 冲突的外置目录是否大概率来自上次迁移中断（缺完整清单，或明显小于本机数据）。
    var isConflictExternalLikelyIncomplete: Bool {
        !conflictHasCompleteManifest
            || (conflictLocalSize > 0 && conflictExternalSize < conflictLocalSize)
    }

    /// 目标冲突弹窗说明文案（显式列出本机与外置大小对比及风险提示）。
    var existingTargetMessage: String {
        let sizeLine = "本机数据：约 \(DiskProbe.formatBytes(conflictLocalSize)) · 外置已有数据：约 \(DiskProbe.formatBytes(conflictExternalSize))"
        let pathList = conflictingTargetPaths.joined(separator: "\n")
        if isConflictExternalLikelyIncomplete {
            return "以下 \(conflictingTargetPaths.count) 个位置已存在数据：\n\(pathList)\n\n\(sizeLine)\n\n⚠️ 外置目录缺少完整迁移清单或数据量小于本机，很可能是上次迁移中断（关机、重启或拔盘）留下的残缺副本！强烈建议选择「删除残留数据并重新迁移」，切勿直接使用残缺的外置数据。"
        }
        return "以下 \(conflictingTargetPaths.count) 个位置已存在完整迁移数据：\n\(pathList)\n\n\(sizeLine)\n\n可直接使用外置已有数据（本机数据会保留为 _backup，无需拷贝），或删除旧数据后重新迁移（删除不可恢复）。"
    }

    /// 断链软链当前指向的路径摘要（帮助用户排查硬盘未挂载或盘符改名）。
    var brokenTargetSummary: String? {
        let targets = brokenItems.compactMap { item -> String? in
            try? FileManager.default.destinationOfSymbolicLink(atPath: item.source.path)
        }
        guard let first = targets.first else { return nil }
        return targets.count == 1 ? first : "\(first) 等 \(targets.count) 处"
    }

    // MARK: - 展示模型（状态 → 横幅/卡片，纯映射，可单测）

    /// 目标磁盘显示名（卷名，取不到用文件夹名）。
    var destinationName: String {
        guard let base = targetBase else { return "" }
        return DiskProbe.volumeName(path: base.path) ?? base.lastPathComponent
    }

    /// 主按钮文案：已有部分数据外置时为「更新迁移」。
    var primaryActionTitle: String {
        migratedItems.isEmpty ? "迁移到外置硬盘" : "更新迁移"
    }

    /// 当前应显示的主操作（同一时刻只有一个）。
    var primaryAction: PrimaryAction {
        if isBackupOnlyState { return .restoreBackups }
        if !localItems.isEmpty { return .migrate }
        if !migratedItems.isEmpty { return .restore }
        return .none
    }

    /// 安全检查待处理项（安全卡片与安全详情共用）。
    var safetyIssues: [String] {
        var issues: [String] = []
        if !wechat.isInstalled { issues.append("未检测到微信") }
        if wechat.isAppStoreVersion { issues.append("App Store 版微信不受支持") }
        if !containerReadable { issues.append("需要完全磁盘访问权限") }
        if !interruptedItems.isEmpty { issues.append("存在迁移中断残留") }
        if targetIsReadOnly { issues.append("目标磁盘为只读状态，无法写入") }
        if targetIsRemoteOrCloud { issues.append("目标位置为网络硬盘或云盘同步目录") }
        if targetIsInsideContainer { issues.append("目标位置不能位于微信数据容器内部") }
        if wechat.signature == .broken { issues.append("应用签名已失效") }
        if wechat.signature == .validOfficial && !migratedItems.isEmpty {
            issues.append("微信已恢复官方签名，需重新签名后才能正常打开")
        }
        if wechatVersionChanged { issues.append("微信已更新，需要重新签名") }
        return issues
    }

    /// 单一状态源。
    var appStatus: AppStatus {
        if isQuittingWeChat { return .busy(.quittingWeChat, progress: nil) }
        if isResigning { return .busy(.resigning, progress: nil) }
        if let busyKind {
            return .busy(busyKind, progress: busyKind.supportsProgress ? progress : nil)
        }
        if let migrationOutcome {
            switch migrationOutcome {
            case .succeeded(let items, let bytes):
                return .succeeded(
                    "已迁移 \(items) 项数据（共 \(DiskProbe.formatBytes(bytes))）到 \(destinationName)。"
                    + "打开微信确认正常后，可在下方清理本地备份释放空间。")
            case .failed(let message):
                return .failed(message)
            }
        }
        if isLoading { return .checking }
        guard wechat.isInstalled else { return .blocked(.notInstalled) }
        guard !wechat.isAppStoreVersion else { return .blocked(.appStoreVersion) }
        guard containerReadable else { return .blocked(.containerUnreadable) }
        guard interruptedItems.isEmpty else { return .blocked(.interruptedResidue) }
        // 仅本地备份有数据（外置未连接/未迁移）：给出恢复入口，优先于"硬盘未连接"警告
        if isBackupOnlyState {
            return .backupOnly(count: backupItems.count, bytes: totalBackupSize)
        }
        guard brokenItems.isEmpty else { return .blocked(.diskDisconnected(detail: brokenTargetSummary)) }
        guard targetBase != nil else { return .blocked(.noDestination) }
        if targetIsInsideContainer { return .blocked(.destinationInsideContainer) }
        if targetIsRemoteOrCloud { return .blocked(.destinationUnsupportedRemote) }
        if targetIsReadOnly { return .blocked(.destinationReadOnly(fsType: targetFSType)) }
        // 非 APFS 不再阻塞：ready 横幅给强提示，由用户自行决定
        if sizesLoaded, !localItems.isEmpty,
           let free = targetFreeSpace, free < totalLocalSize {
            return .blocked(.insufficientSpace(need: totalLocalSize, free: free))
        }
        if localItems.isEmpty, !migratedItems.isEmpty { return .externalized }
        return .ready
    }

    /// 就绪状态横幅展示模型。
    var banner: BannerModel {
        switch appStatus {
        case .checking:
            return BannerModel(
                tone: .neutral, symbol: "magnifyingglass",
                title: "正在检查环境…",
                message: "正在检测微信安装状态、数据目录与目标磁盘。")
        case .ready:
            // 非 APFS：不禁止迁移，但横幅给强提示
            if !isTargetAPFS, let fs = targetFSType {
                return BannerModel(
                    tone: .warning, symbol: "exclamationmark.triangle.fill",
                    title: "目标磁盘不是 APFS 格式",
                    message: "目标磁盘格式为 \(fs)，非 APFS 磁盘可能出现存储膨胀、性能下降等问题，强烈建议改用 APFS 磁盘。仍要继续可直接点击迁移。将迁移 \(localItems.count) 项数据，共 \(DiskProbe.formatBytes(totalLocalSize))。")
            }
            return BannerModel(
                tone: .success, symbol: "checkmark.circle.fill",
                title: "可以开始迁移",
                message: "目标磁盘空间充足，安全检查已通过。将迁移 \(localItems.count) 项数据，共 \(DiskProbe.formatBytes(totalLocalSize))。")
        case .externalized:
            return BannerModel(
                tone: .success, symbol: "checkmark.seal.fill",
                title: "微信数据已在外置硬盘",
                message: "全部数据已迁移到 \(destinationName)。外置盘未连接时请不要打开微信。")
        case .backupOnly(let count, let bytes):
            return BannerModel(
                tone: .info, symbol: "internaldrive",
                title: "检测到本地备份",
                message: "外置硬盘未连接或未迁移，但 Mac 上留有 \(count) 项本地备份（共 \(DiskProbe.formatBytes(bytes))）。可用「还原内置存储数据到 Mac…」回到 Mac 上的旧数据，全程不需要外置硬盘。")
        case .blocked(let blocker):
            return Self.bannerForBlocker(blocker)
        case .busy(let kind, let value):
            return Self.bannerForBusy(kind, progress: value)
        case .succeeded(let summary):
            return BannerModel(
                tone: .success, symbol: "checkmark.seal.fill",
                title: "迁移完成", message: summary)
        case .failed(let message):
            return BannerModel(
                tone: .danger, symbol: "xmark.octagon.fill",
                title: "迁移未完成", message: message, fix: .retryMigration)
        }
    }

    private static func bannerForBlocker(_ blocker: Blocker) -> BannerModel {
        switch blocker {
        case .notInstalled:
            return BannerModel(
                tone: .danger, symbol: "xmark.octagon.fill",
                title: "未检测到微信",
                message: "请先安装微信官网下载版，再使用本工具迁移数据。",
                fix: .openOfficialDownload)
        case .appStoreVersion:
            return BannerModel(
                tone: .danger, symbol: "xmark.octagon.fill",
                title: "暂不支持 App Store 版微信",
                message: "App Store 版受沙盒限制，迁移后软链会失效。请从官网下载 DMG 版覆盖安装（原有记录不会丢失）。",
                fix: .openOfficialDownload)
        case .containerUnreadable:
            return BannerModel(
                tone: .warning, symbol: "lock.shield",
                title: "需要访问微信数据",
                message: "请在 系统设置 → 隐私与安全性 → 完全磁盘访问权限 中允许 WeChatMover，然后重启本 App。",
                fix: .openFullDiskAccess)
        case .interruptedResidue:
            return BannerModel(
                tone: .warning, symbol: "exclamationmark.triangle.fill",
                title: "检测到迁移中断残留",
                message: "上次迁移中途失败留下了 _backup 目录。请手工检查（一般把 _backup 改名回原名即可恢复）后再操作。")
        case .diskDisconnected(let detail):
            let extra = detail.map { "（原链接指向：\($0)）" } ?? ""
            return BannerModel(
                tone: .warning, symbol: "exclamationmark.triangle.fill",
                title: "外置硬盘未连接",
                message: "迁移目标不可达\(extra)。请先确认硬盘已在访达中正常挂载再打开微信；若硬盘改了名或更换了目录，可点下方「更改…」改指到新位置。")
        case .noDestination:
            return BannerModel(
                tone: .info, symbol: "externaldrive",
                title: "选择目标位置",
                message: "在外置硬盘上选择一个文件夹，用于存放迁移后的微信数据。",
                fix: .chooseDestination)
        case .destinationInsideContainer:
            return BannerModel(
                tone: .danger, symbol: "xmark.octagon.fill",
                title: "目标位置无效",
                message: "不能选择微信数据容器内部作为目标文件夹，请改选外置硬盘上的文件夹。",
                fix: .chooseDestination)
        case .destinationUnsupportedRemote:
            return BannerModel(
                tone: .danger, symbol: "xmark.octagon.fill",
                title: "不支持网络硬盘或云盘目录",
                message: "微信数据库需要本地磁盘随机读写，不支持 NAS / SMB 网络挂载盘或 iCloud / OneDrive 等云盘同步目录。请改选直连 Mac 的本地外置硬盘。",
                fix: .chooseDestination)
        case .destinationReadOnly(let fsType):
            let isNTFS = fsType?.lowercased().contains("ntfs") == true
            let msg = isNTFS
                ? "目标硬盘当前为只读状态（macOS 默认无法向 NTFS 格式硬盘写入数据）。请先备份盘内重要文件，在「磁盘工具」中抹掉为 APFS 格式，或更换其他可写硬盘。"
                : "目标磁盘当前为只读卷或当前用户无写入权限，无法迁移数据。请更换可写的外置硬盘文件夹。"
            return BannerModel(
                tone: .danger, symbol: "lock.fill",
                title: isNTFS ? "目标硬盘（NTFS）为只读状态" : "目标位置不可写入",
                message: msg,
                fix: .chooseDestination)
        case .insufficientSpace(let need, let free):
            return BannerModel(
                tone: .warning, symbol: "exclamationmark.triangle.fill",
                title: "目标磁盘空间不足",
                message: "至少需要 \(DiskProbe.formatBytes(need))，当前可用 \(DiskProbe.formatBytes(free))。",
                fix: .chooseDestination)
        }
    }

    private static func bannerForBusy(_ kind: BusyKind, progress: Double?) -> BannerModel {
        let percent = Int(((progress ?? 0) * 100).rounded())
        switch kind {
        case .migrating:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在迁移… \(percent)%",
                message: "迁移期间请不要打开微信或拔出硬盘。",
                progress: progress)
        case .restoring:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在还原外置数据到 Mac… \(percent)%",
                message: "还原期间请不要打开微信或拔出硬盘。",
                progress: progress)
        case .restoringBackups:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在还原内置备份到 Mac…",
                message: "还原期间请不要打开微信。")
        case .comparing:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在比对数据新旧…",
                message: "对比本地备份与外置硬盘上的数据，大目录可能需要几秒。")
        case .inspectingConflict:
            return BannerModel(
                tone: .info, symbol: "magnifyingglass",
                title: "正在检查外置已有数据…",
                message: "核对本机与外置数据大小及迁移清单，确认外置副本是否完整。")
        case .overwriting:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在用外置数据覆盖内置… \(percent)%",
                message: "覆盖期间请不要打开微信或拔出硬盘；原内置数据会保留为 _backup。",
                progress: progress)
        case .deletingBackups:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在清理本地备份…",
                message: "正在逐项确认软链有效后删除备份。")
        case .sizingExternal:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在统计外置数据大小…",
                message: "大目录可能需要一些时间。")
        case .cleaningExternal:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在清理外置数据…",
                message: "删除期间请不要拔出硬盘。")
        case .relocating:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在转移微信数据到新位置… \(percent)%",
                message: "转移期间请不要打开微信或拔出硬盘；完成并校验后原位置数据才会清除。",
                progress: progress)
        case .repointing:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在改指到新位置…",
                message: "仅切换软链指向，不拷贝数据；期间请不要打开微信。")
        case .quittingWeChat:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在退出微信…",
                message: "优先优雅退出，几秒后未退出会强制结束。")
        case .resigning:
            return BannerModel(
                tone: .info, symbol: "arrow.triangle.2.circlepath",
                title: "正在重签名微信…",
                message: "首次需要在「App 管理」中授权 WeChatMover。")
        }
    }

    /// 三张摘要卡片。
    var summaryCards: [StatusCardModel] {
        [dataCard, destinationCard, safetyCard]
    }

    private var dataCard: StatusCardModel {
        let value = sizesLoaded ? DiskProbe.formatBytes(totalDataSize) : "统计中…"
        let detail: String
        let symbol: String
        let tone: StatusTone
        if !brokenItems.isEmpty {
            detail = "已外置 · 硬盘未连接"; symbol = "externaldrive"; tone = .warning
        } else if !migratedItems.isEmpty {
            detail = backupItems.isEmpty ? "已外置" : "已外置 · 本地备份待清理"
            symbol = "externaldrive"; tone = .success
        } else {
            detail = "位于 Mac"; symbol = "internaldrive"; tone = .neutral
        }
        // 已安装时用真实微信图标；未安装降级为绿色消息气泡
        let customIcon: CardIcon? = wechat.isInstalled ? .weChatApp : nil
        return StatusCardModel(id: "data", title: "微信数据", value: value,
                               detail: detail,
                               symbol: wechat.isInstalled ? symbol : "message.circle.fill",
                               tone: wechat.isInstalled ? tone : .neutral,
                               customIcon: customIcon,
                               iconUsesAccent: !wechat.isInstalled)
    }

    private var destinationCard: StatusCardModel {
        guard targetBase != nil else {
            return StatusCardModel(id: "destination", title: "目标磁盘", value: "未选择",
                                   detail: "选择一个外置硬盘文件夹",
                                   symbol: "externaldrive", tone: .neutral,
                                   iconUsesAccent: true)
        }
        let value = targetFreeSpace.map { DiskProbe.formatBytes($0) + " 可用" } ?? "—"
        let suffix = targetIsReadOnly ? " · 只读" : (targetIsRemoteOrCloud ? " · 网络/云盘" : "")
        let detail = "\(destinationName) · \(targetFSType ?? "未知格式")\(suffix)"
        var tone: StatusTone = .neutral
        if isTargetBlocked {
            tone = .danger
        } else if !isTargetAPFS {
            tone = .warning
        } else if sizesLoaded, !localItems.isEmpty,
                  let free = targetFreeSpace, free < totalLocalSize {
            tone = .warning
        }
        return StatusCardModel(id: "destination", title: "目标磁盘", value: value,
                               detail: detail, symbol: "externaldrive.fill", tone: tone,
                               iconUsesAccent: true)
    }

    /// 签名状态展示文案（安全卡片与安全详情共用）。
    var signatureDisplayText: String {
        switch wechat.signature {
        case .some(.adhoc):
            return "应用签名有效"
        case .some(.validOfficial):
            // 官方签名对未迁移用户是正常态；已迁移数据则必须重签才能打开。
            return migratedItems.isEmpty ? "官方签名" : "官方签名 · 需重新签名"
        case .some(.broken):
            return "应用签名已失效"
        case .none:
            return "签名未检测"
        }
    }

    private var safetyCard: StatusCardModel {
        let issues = safetyIssues
        let value = isLoading ? "检查中…" : (issues.isEmpty ? "全部通过" : "\(issues.count) 项待处理")
        let detail = "微信 \(wechat.version ?? "—") · \(signatureDisplayText)"
        return StatusCardModel(
            id: "safety", title: "安全检查", value: value, detail: detail,
            symbol: issues.isEmpty ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
            tone: issues.isEmpty ? .success : .warning)
    }

    /// 迁移确认框摘要（规范 6.3：数据大小、目标路径、提醒）。非 APFS 附加强警示。
    var migrateConfirmMessage: String {
        let names = localItems.map { Copywriting.itemName($0.subdir) }.joined(separator: "、")
        let sizeText = sizesLoaded ? "共 \(DiskProbe.formatBytes(totalLocalSize))" : "开始前将自动统计大小"
        var msg = "将迁移 \(names)（\(sizeText)）到 \(targetBase?.path ?? "")。\n\n"
            + "微信将先退出；迁移期间请不要打开微信或拔出硬盘，过程支持随时取消。"
        if !isTargetAPFS, let fs = targetFSType {
            msg += "\n\n⚠️ 注意：目标磁盘格式为 \(fs)，不是 APFS。非 APFS 磁盘可能出现存储膨胀、性能下降等问题，强烈建议改用 APFS 磁盘。"
        }
        if targetIsInternalVolume {
            msg += "\n\nℹ️ 提示：所选目标位于 Mac 内置盘，迁移至此不会释放 Mac 内置空间。"
        }
        return msg
    }

    // MARK: - 取消当前长操作

    /// 取消正在进行中的拷贝类操作（迁移 / 还原 / 转移 / 覆盖）。
    func cancelCurrentOperation() {
        guard let flag = activeCancelFlag, !isCancelling else { return }
        isCancelling = true
        flag.cancel()
        log("已请求取消当前操作，正在安全停止并清理临时文件…")
    }

    private func beginCopyOperation(kind: BusyKind) -> CancellationFlag {
        let flag = CancellationFlag()
        activeCancelFlag = flag
        isBusy = true
        busyKind = kind
        isCancelling = false
        progress = 0
        progressCopiedBytes = 0
        progressTotalBytes = 0
        progressCurrentItem = ""
        return flag
    }

    private func endCopyOperation() {
        activeCancelFlag = nil
        isBusy = false
        busyKind = nil
        isCancelling = false
        progressCurrentItem = ""
    }

    private func updateProgress(copied: Int64, total: Int64, currentItem: String) {
        progressCopiedBytes = copied
        progressTotalBytes = total
        progressCurrentItem = currentItem
        let denom = max(total, 1)
        progress = min(Double(copied) / Double(denom), 0.99)
    }

    /// 供后台拷贝线程回调主线程更新进度的 Sendable 闭包（避免在 Task.detached 内嵌套捕获 weak var self）。
    private func makeProgressReporter() -> @Sendable (Int64, Int64, String) -> Void {
        { [weak self] copied, total, itemName in
            Task { @MainActor [weak self] in
                self?.updateProgress(copied: copied, total: total, currentItem: itemName)
            }
        }
    }

    // MARK: - 目标卷属性探测

    private struct TargetProbeResult: Sendable {
        var fsType: String?
        var freeSpace: Int64?
        var totalSpace: Int64?
        var isReadOnly: Bool
        var isRemoteOrCloud: Bool
        var isInsideContainer: Bool
        var isInternalVolume: Bool
    }

    private nonisolated static func probeTarget(path: String, containerRoot: URL) -> TargetProbeResult {
        let exists = FileManager.default.fileExists(atPath: path)
        let fsType = exists ? DiskProbe.volumeFSType(path: path) : nil
        let free = exists ? DiskProbe.freeSpace(path: path) : nil
        let total = exists ? DiskProbe.totalSpace(path: path) : nil
        let isReadOnly = exists ? DiskProbe.isVolumeReadOnly(path: path) : false
        let isRemoteOrCloud = DiskProbe.isCloudSyncPath(path) || (exists && DiskProbe.isNetworkVolume(path: path))
        let isInsideContainer = DiskProbe.isPathInside(path, directory: containerRoot)
        let isInternalVolume = exists ? DiskProbe.isSameVolume(path1: path, path2: NSHomeDirectory()) : false
        return TargetProbeResult(
            fsType: fsType,
            freeSpace: free,
            totalSpace: total,
            isReadOnly: isReadOnly,
            isRemoteOrCloud: isRemoteOrCloud,
            isInsideContainer: isInsideContainer,
            isInternalVolume: isInternalVolume
        )
    }

    // MARK: - 刷新（渐进式并行加载 + 代际防竞态）

    /// 每类字段独立后台填充：版本/来源与磁盘余量秒出，数据大小"统计中…"，
    /// 签名校验不在启动路径（默认"未检测"，由用户手动触发或重签名后自动跑）。
    func refresh() {
        refreshGeneration += 1
        let gen = refreshGeneration
        // 仅首次尚未加载出微信信息时显示"检查中…"，避免刷新/重签名后安全卡片闪烁回"检查中…"
        if !wechat.isInstalled && wechat.version == nil {
            isLoading = true
        }
        sizesLoaded = false
        let containerRoot = self.containerRoot
        let savedTarget = defaults.string(forKey: DefaultsKey.targetBasePath)
        if let savedTarget {
            targetBase = URL(fileURLWithPath: savedTarget)
        }

        // 1) 微信本体检测：只读 /Applications/WeChat.app 的 Info.plist，毫秒级。
        Task.detached { [weak self] in
            let info = WeChatDetector.detect()
            await self?.applyWeChat(info, generation: gen)
        }

        // 2) 磁盘余量与目标卷属性：statfs，秒出。
        Task.detached { [weak self] in
            let homeFree = DiskProbe.freeSpace(path: NSHomeDirectory())
            let probe = savedTarget.map { Self.probeTarget(path: $0, containerRoot: containerRoot) }
            await self?.applyDiskInfo(homeFree: homeFree, probe: probe, generation: gen)
        }

        // 3) 容器状态（首次可能触发 TCC 授权弹窗，先出状态不含大小），
        //    随后才做可能分钟级的目录大小枚举。
        Task.detached { [weak self] in
            let readable = PermissionHelper.canReadContainer(path: containerRoot.path)
            let items: [ItemStatus] = WeChatPaths.candidateSubdirs.compactMap { subdir in
                let source = WeChatPaths.sourceDirectory(containerRoot: containerRoot, subdir: subdir)
                let state = itemState(at: source)
                guard state != .missing else { return nil }
                let hasBackup = FileManager.default.fileExists(
                    atPath: WeChatPaths.backupDirectory(for: source).path)
                return ItemStatus(subdir: subdir, source: source, state: state,
                                  size: 0, hasBackup: hasBackup, backupSize: 0)
            }
            await self?.applyItems(items, readable: readable, generation: gen)

            // 慢速：递归统计大小（含备份大小），完成后单独填充。
            var sized = items
            for i in sized.indices {
                switch sized[i].state {
                case .local:
                    sized[i].size = DiskProbe.directorySize(at: sized[i].source)
                case .migrated:
                    sized[i].size = DiskProbe.directorySize(at: Self.resolvingSymlink(sized[i].source))
                case .brokenSymlink, .missing, .interrupted:
                    sized[i].size = 0
                }
                if sized[i].hasBackup {
                    sized[i].backupSize = DiskProbe.directorySize(
                        at: WeChatPaths.backupDirectory(for: sized[i].source))
                }
            }
            await self?.applySizes(sized, generation: gen)

            // 外置 WeChatData 占用（状态面板展示；可能分钟级，放最后）。
            var extSize: Int64? = nil
            if let savedTarget {
                let root = WeChatPaths.targetRoot(forBase: URL(fileURLWithPath: savedTarget))
                if FileManager.default.fileExists(atPath: root.path) {
                    extSize = DiskProbe.directorySize(at: root)
                }
            }
            await self?.applyExternalDataSize(extSize, generation: gen)
        }
    }

    /// 是否在 XCTest 下运行（自动签名检测在测试中跳过，避免扫真实 App）。
    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private func applyWeChat(_ info: WeChatInfo, generation: Int) {
        guard generation == refreshGeneration else { return }
        // 保留已检测过的签名状态（refresh 不清空手动检测结果）
        var info = info
        info.signature = wechat.signature
        wechat = info
        isLoading = false
        // 首次加载或检测到微信已更新时，自动后台复检签名：
        // 更新会恢复官方签名，只验封条会误判"签名有效"，必须看是否仍是 ad-hoc。
        if !Self.isRunningTests, wechat.isInstalled,
           wechat.signature == nil || wechatVersionChanged {
            checkSignatureNow()
        }
    }

    private func applyDiskInfo(homeFree: Int64?, probe: TargetProbeResult?, generation: Int) {
        guard generation == refreshGeneration else { return }
        homeFreeSpace = homeFree
        targetFSType = probe?.fsType
        targetFreeSpace = probe?.freeSpace
        targetTotalSpace = probe?.totalSpace
        targetIsReadOnly = probe?.isReadOnly ?? false
        targetIsRemoteOrCloud = probe?.isRemoteOrCloud ?? false
        targetIsInsideContainer = probe?.isInsideContainer ?? false
        targetIsInternalVolume = probe?.isInternalVolume ?? false
    }

    private func applyItems(_ items: [ItemStatus], readable: Bool, generation: Int) {
        guard generation == refreshGeneration else { return }
        self.items = items
        containerReadable = readable
    }

    private func applySizes(_ sized: [ItemStatus], generation: Int) {
        guard generation == refreshGeneration else { return }
        items = sized
        sizesLoaded = true
    }

    private func applyExternalDataSize(_ size: Int64?, generation: Int) {
        guard generation == refreshGeneration else { return }
        externalDataSize = size
    }

    /// 签名检测是否进行中（防重入：codesign 扫整个 App 较慢，避免刷新叠加多个扫描）。
    private var signatureCheckInFlight = false

    /// 手动触发签名检测（codesign 要扫整个 App，较慢，后台执行）。
    func checkSignatureNow() {
        guard wechat.isInstalled, !signatureCheckInFlight else { return }
        signatureCheckInFlight = true
        wechat.signature = nil
        let verifier = signatureVerifier
        Task.detached { [weak self] in
            let status = verifier()
            await self?.applySignature(status)
        }
    }

    private func applySignature(_ status: WeChatDetector.SignatureStatus) {
        signatureCheckInFlight = false
        wechat.signature = status
    }

    private nonisolated static func resolvingSymlink(_ url: URL) -> URL {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path))
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? url
    }

    func refreshTargetInfo() {
        guard let base = targetBase else {
            targetFSType = nil
            targetFreeSpace = nil
            targetTotalSpace = nil
            targetIsReadOnly = false
            targetIsRemoteOrCloud = false
            targetIsInsideContainer = false
            targetIsInternalVolume = false
            return
        }
        let probe = Self.probeTarget(path: base.path, containerRoot: containerRoot)
        targetFSType = probe.fsType
        targetFreeSpace = probe.freeSpace
        targetTotalSpace = probe.totalSpace
        targetIsReadOnly = probe.isReadOnly
        targetIsRemoteOrCloud = probe.isRemoteOrCloud
        targetIsInsideContainer = probe.isInsideContainer
        targetIsInternalVolume = probe.isInternalVolume
        externalDataSize = nil   // 目标变了，占用大小待下次 refresh 重新统计
    }

    // MARK: - 目标选择

    /// 弹系统级对话框前的统一动作：激活 App。
    /// ad-hoc 手工打包的 App 可能处于未激活状态，此时系统面板/密码框无法前置而假死。
    /// 所有系统对话框入口（NSOpenPanel、osascript 提权/自动化弹窗）都必须先调它。
    func activateApp() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    func chooseTarget() {
        // 已迁移或存在断链软链时点「更改…」= 数据转移/改指流程：先弹第一重确认，不直接弹位置选择框
        guard symlinkedItems.isEmpty else {
            activeDialog = .relocateConfirm
            return
        }
        openTargetPanel()
    }

    private func openTargetPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择外置硬盘上的目标文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        // 先激活 App，再用异步 begin 弹窗（同步 runModal 会假死）。
        activateApp()
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch self.targetPickMode {
                case .relocateTransfer:
                    self.targetPickMode = .initial
                    self.applyRelocateSelection(url)
                case .relocateNoTransfer:
                    self.targetPickMode = .initial
                    self.applyNoTransferSelection(url)
                case .initial:
                    self.applyTargetSelection(url)
                }
            }
        }
    }

    /// 选中目标文件夹后的处理（与弹窗解耦，可单测）。
    func applyTargetSelection(_ url: URL) {
        targetBase = url
        defaults.set(url.path, forKey: DefaultsKey.targetBasePath)
        migrationOutcome = nil
        refreshTargetInfo()
        log("已选择目标位置：\(url.path)")
        if targetIsInsideContainer {
            log("⚠️ 目标位置位于微信容器内部，无法使用")
        } else if targetIsRemoteOrCloud {
            log("⚠️ 目标位置为网络硬盘或云盘同步目录，不支持迁移")
        } else if targetIsReadOnly {
            log("⚠️ 目标位置为只读状态（\(targetFSType ?? "未知格式")），无法写入")
        } else if let fs = targetFSType {
            log("目标卷格式：\(fs)，剩余：\(DiskProbe.formatBytes(targetFreeSpace ?? 0))")
        }
    }

    // MARK: - 转移已迁移数据到新位置

    /// 位置选择框的用途：初次选择 / 转移数据 / 不转移（改指或仅改记录）。
    private enum TargetPickMode {
        case initial, relocateTransfer, relocateNoTransfer
    }
    private var targetPickMode: TargetPickMode = .initial
    /// 第二重确认框展示用的新位置（确认后才生效并持久化）。
    @Published var pendingRelocateBase: URL? = nil
    /// 不转移流程：新位置已存在/缺失数据项数（repointChoice 弹窗文案用）。
    @Published var pendingRepointPresent = 0
    @Published var pendingRepointMissing = 0

    /// 第一重确认「转移数据到新位置…」：进入转移模式并弹位置选择框。
    func confirmRelocateChoose() {
        targetPickMode = .relocateTransfer
        openTargetPanel()
    }

    /// 第一重确认「不转移，只改目标位置…」：进入不转移模式并弹位置选择框。
    func confirmNoTransferChoose() {
        targetPickMode = .relocateNoTransfer
        openTargetPanel()
    }

    /// 转移的新位置是否为非 APFS（第二重确认框附加强警示用）。
    var pendingRelocateNonAPFS: String? = nil

    /// 转移模式下选完新位置：校验（相同位置/容器内/网络云盘/只读/空间）后弹第二重确认；非 APFS 不禁止但记录警示。
    func applyRelocateSelection(_ url: URL) {
        guard let old = targetBase else { return }
        guard url.path != old.path else {
            notice = "新位置与当前位置相同，无需更改。"
            return
        }
        let probe = Self.probeTarget(path: url.path, containerRoot: containerRoot)
        if probe.isInsideContainer {
            lastError = "新位置不能位于微信数据容器内部，请重新选择。"
            return
        }
        if probe.isRemoteOrCloud {
            lastError = "不支持转移到网络硬盘（NAS/SMB）或云盘同步目录（iCloud/OneDrive），请选择本地外置硬盘。"
            return
        }
        if probe.isReadOnly {
            lastError = "新位置为只读磁盘（\(probe.fsType ?? "未知格式")），无法写入数据。请更换可写硬盘或先在磁盘工具中格式化为 APFS。"
            return
        }
        if let need = externalDataSize, need > 0,
           let free = probe.freeSpace, free < need {
            lastError = "新位置空间不足：需要约 \(DiskProbe.formatBytes(need))，当前可用 \(DiskProbe.formatBytes(free))。"
            return
        }
        if let fs = probe.fsType, !DiskProbe.isAPFS(fsTypeName: fs) {
            pendingRelocateNonAPFS = fs
        } else {
            pendingRelocateNonAPFS = nil
        }
        pendingRelocateBase = url
        activeDialog = .relocateExecute
    }

    /// 第二重确认「开始转移」：先确保微信退出，再执行转移。
    func confirmRelocate() {
        quitWeChatIfRunning { [weak self] in self?.startRelocation() }
    }

    // MARK: - 不转移：改指新位置 / 仅改记录

    /// 不转移模式下选完新位置：预检新位置各项数据是否已存在，然后弹「改指 / 只改记录」选择框。
    func applyNoTransferSelection(_ url: URL) {
        guard let old = targetBase else { return }
        guard url.path != old.path else {
            notice = "新位置与当前位置相同，无需更改。"
            return
        }
        var present = 0, missing = 0
        for item in symlinkedItems {
            let t = WeChatPaths.targetDirectory(base: url, subdir: item.subdir)
            if FileManager.default.fileExists(atPath: t.path) { present += 1 } else { missing += 1 }
        }
        pendingRelocateBase = url
        pendingRepointPresent = present
        pendingRepointMissing = missing
        activeDialog = .repointChoice
    }

    /// 「新位置已有数据，直接改指过去」：先确保微信退出，再换软链指向。
    func confirmRepoint() {
        quitWeChatIfRunning { [weak self] in self?.startRepoint() }
    }

    /// 「只更新记录，数据和链接不动」：仅持久化新目标位置，其他一律不碰。
    /// 适用于用户已自行完成数据搬迁和链接调整的情况。
    func confirmRecordOnly() {
        guard let newBase = pendingRelocateBase else { return }
        clearPendingRepoint()
        targetBase = newBase
        defaults.set(newBase.path, forKey: DefaultsKey.targetBasePath)
        refreshTargetInfo()
        log("已更新记录的目标位置：\(newBase.path)（未改动任何数据与链接）")
        log("⚠️ 提示：当前软链仍指向原位置。如新位置与实际数据位置不符，微信将无法正常读取。")
        refresh()
    }

    /// 执行改指：新位置已有数据的项换软链指向（支持修复断链软链）；缺数据的项跳过（保持原指向）。
    /// 全部改指成功才更新记录的目标位置；有跳过/失败则维持原记录，可补齐数据后重试（幂等）。
    func startRepoint() {
        guard let newBase = pendingRelocateBase else { return }
        clearPendingRepoint(keepBase: false)
        wechat.isRunning = isWeChatRunning()
        guard !wechat.isRunning else {
            lastError = "微信正在运行，请先退出微信再改指。"
            log("❌ 改指被拒绝：微信正在运行")
            return
        }
        let todo = symlinkedItems
        guard !todo.isEmpty else { return }
        isBusy = true
        busyKind = .repointing
        log("开始改指到新位置（不拷贝数据）：\(newBase.path) …")

        Task.detached { [weak self] in
            var repointed = 0
            var skipped: [String] = []
            var failed: String? = nil
            for item in todo {
                let newTarget = WeChatPaths.targetDirectory(base: newBase, subdir: item.subdir)
                guard FileManager.default.fileExists(atPath: newTarget.path) else {
                    skipped.append(item.displayName)
                    await self?.log("⏭ 新位置未找到 \(item.displayName)，保持原指向")
                    continue
                }
                do {
                    try Migrator.repointItem(source: item.source, newTarget: newTarget)
                    repointed += 1
                    await self?.log("✅ 已改指：\(item.displayName)")
                } catch {
                    failed = error.localizedDescription
                    break
                }
            }
            await self?.repointFinished(error: failed, repointed: repointed,
                                        skipped: skipped, newBase: newBase)
        }
    }

    private func repointFinished(error: String?, repointed: Int, skipped: [String], newBase: URL) {
        isBusy = false
        busyKind = nil
        let total = repointed + skipped.count + (error == nil ? 0 : 1)
        if error == nil && skipped.isEmpty {
            // 全部改指成功：新位置生效并持久化；旧位置数据保留不动。
            applyTargetSelection(newBase)
            log("全部数据已改指到新位置（未拷贝，旧位置数据保留未删），正在重签名微信…")
            resignWeChat()
            notice = "改指完成：微信已使用新位置 \(newBase.path) 的数据；旧位置数据原样保留，确认无误后可手动清理。"
            refresh()
            return
        }
        var parts: [String] = []
        if repointed > 0 { parts.append("\(repointed) 项已改指新位置") }
        if !skipped.isEmpty { parts.append("\(skipped.count) 项（\(skipped.joined(separator: "、"))）在新位置未找到数据，仍指原位置") }
        if let error { parts.append("1 项失败：\(error)") }
        let summary = parts.joined(separator: "；")
        if error == nil {
            // 部分跳过：记录保持原位置，补齐数据后重跑本流程即可续上（已改指的项自动跳过）。
            notice = "\(summary)。把缺失数据拷到新位置后，重新执行「更改…→ 不转移」即可继续。"
            log("⚠️ 部分改指：\(summary)")
        } else {
            migrationOutcome = .failed("\(error ?? "")\n\(summary)。已改指 \(repointed)/\(total) 项；数据完整未丢失，可重新执行本流程续传。")
            log("❌ 改指未完成：\(summary)")
        }
        refresh()
    }

    /// repointChoice 弹窗正文：说明两种方式 + 新位置数据预检结果。
    var repointChoiceMessage: String {
        let path = pendingRelocateBase?.path ?? ""
        var msg = "新位置：\n\(path)\n\n"
        if pendingRepointMissing == 0 {
            msg += "已在新位置检测到全部 \(pendingRepointPresent) 项微信数据。\n\n"
        } else if pendingRepointPresent > 0 {
            msg += "新位置检测到 \(pendingRepointPresent) 项数据，缺少 \(pendingRepointMissing) 项（缺少的项将保持原指向，可补齐后重跑本流程）。\n\n"
        } else {
            msg += "⚠️ 新位置未检测到微信数据。\n\n"
        }
        msg += "「直接改指」：不拷贝数据，微信立即使用新位置的数据，旧位置数据保留不删（要求新位置的数据完整）。\n"
            + "「只更新记录」：数据和链接都不动，仅更新工具记录的目标位置——仅当你已自行处理好数据和链接时使用。"
        return msg
    }

    /// repointChoice 弹窗取消/关闭：清暂存并关弹窗。
    func cancelRepointChoice() {
        clearPendingRepoint()
        if activeDialog == .repointChoice { activeDialog = nil }
    }

    /// 清理不转移流程的暂存状态。keepBase=false 时也清掉 pendingRelocateBase。
    private func clearPendingRepoint(keepBase: Bool = false) {
        if !keepBase { pendingRelocateBase = nil }
        pendingRepointPresent = 0
        pendingRepointMissing = 0
    }

    /// 执行转移：逐项 拷贝→校验→软链换指向→删旧数据；全部完成后新位置生效。
    func startRelocation() {
        guard let newBase = pendingRelocateBase, let oldBase = targetBase else { return }
        pendingRelocateBase = nil
        pendingRelocateNonAPFS = nil
        wechat.isRunning = isWeChatRunning()
        guard !wechat.isRunning else {
            lastError = "微信正在运行，请先退出微信再转移。"
            log("❌ 转移被拒绝：微信正在运行")
            return
        }
        let todo = migratedItems
        guard !todo.isEmpty else { return }
        let cancelFlag = beginCopyOperation(kind: .relocating)
        let reportProgress = makeProgressReporter()
        log("准备转移 \(todo.count) 个目录到 \(newBase.path) …")

        Task.detached { [weak self] in
            var failed: (any Error)? = nil
            do {
                let itemSizes: [Int64] = todo.map { item in
                    let resolved = Self.resolvingSymlink(item.source)
                    return DiskProbe.directorySize(at: resolved)
                }
                let totalBytes = itemSizes.reduce(0, +)
                await self?.updateProgress(copied: 0, total: totalBytes, currentItem: "")
                await self?.log("开始转移 \(todo.count) 个目录（共 \(DiskProbe.formatBytes(totalBytes))）到 \(newBase.path) …")

                try Migrator.checkSpace(totalBytes: totalBytes, targetPath: newBase.path)

                var completedBytes: Int64 = 0
                for (index, item) in todo.enumerated() {
                    let baseOffset = completedBytes
                    let newTarget = WeChatPaths.targetDirectory(base: newBase, subdir: item.subdir)
                    try Migrator.relocateItem(
                        source: item.source,
                        newTarget: newTarget,
                        cancelFlag: cancelFlag,
                        onProgress: { copiedInItem, fileName in
                            reportProgress(baseOffset + copiedInItem, totalBytes, fileName)
                        }
                    )
                    completedBytes += itemSizes[index]
                    await self?.updateProgress(copied: completedBytes, total: totalBytes, currentItem: item.displayName)
                    await self?.log("✅ 已转移：\(item.displayName)")
                }

                // manifest 跟随数据移动（指纹不变，无需重算）
                let fm = FileManager.default
                let oldRoot = WeChatPaths.targetRoot(forBase: oldBase)
                let newRoot = WeChatPaths.targetRoot(forBase: newBase)
                let oldManifest = oldRoot.appendingPathComponent("manifest.json")
                let newManifest = newRoot.appendingPathComponent("manifest.json")
                if fm.fileExists(atPath: oldManifest.path) {
                    try? fm.removeItem(at: newManifest)
                    try? fm.moveItem(at: oldManifest, to: newManifest)
                }
                // 仅当旧目录已空时清理，非空（用户自放文件）保留
                if let remaining = try? fm.contentsOfDirectory(atPath: oldRoot.path),
                   remaining.filter({ !DirectoryCopier.shouldSkipEntry(named: $0) }).isEmpty {
                    try? DirectoryCopier.removeItemResilient(at: oldRoot)
                }
            } catch {
                failed = error
            }
            await self?.relocateFinished(error: failed, newBase: newBase)
        }
    }

    private func relocateFinished(error: (any Error)?, newBase: URL) {
        endCopyOperation()
        if let error {
            if case MigrationError.cancelled = error {
                handleCancelledOperation(actionName: "转移", newBaseForRelocate: newBase)
                return
            }
            let message = error.localizedDescription
            // 转移是逐项"先复制、校验后删旧"的：失败时逐项盘点实际位置，
            // 给用户准确的安抚信息（数据完整）与下一步（可重试续传）。
            let newRoot = WeChatPaths.targetRoot(forBase: newBase).path
            let movedCount = items.filter { item in
                guard let dest = try? FileManager.default
                    .destinationOfSymbolicLink(atPath: item.source.path) else { return false }
                return dest.hasPrefix(newRoot)
            }.count
            let detail: String
            if movedCount > 0 {
                detail = "\(movedCount) 项已转移到新位置，其余仍在原位置；微信数据完整未丢失。检查硬盘连接后重新执行「更改…」可继续转移（已转移的项会自动跳过）。"
            } else {
                detail = "微信数据仍保留在原位置，未受影响。请检查硬盘连接后重试。"
            }
            migrationOutcome = .failed("\(message)\n\(detail)")
            log("❌ 转移未完成：\(message)")
            log("ℹ️ \(detail)")
            refresh()
            return
        }
        progress = 1
        // 转移成功：新位置生效并持久化
        applyTargetSelection(newBase)
        log("全部数据已转移到新位置，正在重签名微信…")
        resignWeChat()
        notice = "转移完成：微信数据已转移到 \(newBase.path)，原位置数据已清除。"
        refresh()
    }

    // MARK: - 迁移 / 还原

    /// 主按钮入口：弹迁移确认框（微信运行中也可点，确认后会先退出微信）。
    func requestMigration() {
        guard canMigrate else { return }
        activeDialog = .migrateConfirm
    }

    /// 确认框「退出微信并开始迁移」：运行中先优雅退出（必要时强杀），成功后直接开始迁移。
    func confirmMigration() {
        quitWeChatIfRunning { [weak self] in self?.startMigration() }
    }

    /// 「还原外置存储数据到 Mac…」入口：有本地备份时先做新旧判定，再决定弹哪个确认框。
    func requestRestore() {
        guard canRestore else { return }
        restoreNote = nil
        pendingRestoreForceExternal = false
        let withBackup = migratedItems.filter { $0.hasBackup }
        guard !withBackup.isEmpty, let base = targetBase else {
            // 无本地备份：维持现状，直接从外置还原
            activeDialog = .restoreConfirm
            return
        }
        isBusy = true
        busyKind = .comparing
        log("正在比对数据新旧…")
        Task.detached { [weak self] in
            let result = Self.compareExternalWithBackup(items: withBackup, base: base)
            await self?.restoreComparisonFinished(result)
        }
    }

    /// 新旧判定结果。
    enum BackupComparison: Equatable {
        case same                                   // 外置与内置备份一致
        /// 不一致。externalProvenComplete = 有完整迁移清单（manifest 覆盖全部比对项），
        /// 可证明外置是完整迁移产物；缺失清单多半意味着迁移被中断，外置数据可能残缺。
        case differs(externalProvenComplete: Bool)
        case unknown                                // 无法判定（外置不可读等）
    }

    /// 新旧判定：本地备份与外置数据是否一致。
    /// 有 manifest 只重算外置侧（快）；无 manifest（旧迁移）双侧各算一次。
    nonisolated static func compareExternalWithBackup(items: [ItemStatus], base: URL) -> BackupComparison {
        let manifest = Fingerprint.readManifest(base: base)
        // 外置完整性证明：有清单且覆盖全部比对项
        let provenComplete = manifest.map { m in
            items.allSatisfy { m.fingerprint(for: $0.subdir) != nil }
        } ?? false
        let useManifestFingerprint = manifest?.fingerprintVersion == Fingerprint.currentVersion
        for item in items {
            let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
            guard let external = Fingerprint.compute(at: target) else { return .unknown }
            let reference: Fingerprint.Value
            if useManifestFingerprint, let fromManifest = manifest?.fingerprint(for: item.subdir) {
                reference = fromManifest
            } else {
                let backup = WeChatPaths.backupDirectory(for: item.source)
                guard let fp = Fingerprint.compute(at: backup) else { return .unknown }
                reference = fp
            }
            if external != reference { return .differs(externalProvenComplete: provenComplete) }
        }
        return .same
    }

    private func restoreComparisonFinished(_ result: BackupComparison) {
        isBusy = false
        busyKind = nil
        switch result {
        case .same:
            // 一致：提示可直接用内置备份（省拷贝时间），也可仍从外置拷贝
            log("外置数据与内置备份一致，提示可选择内置备份快速还原")
            activeDialog = .restoreSameChoice
        case .differs(let provenComplete):
            // 外置不一致：用户点的就是「还原外置」，直接使用外置数据，不弹新旧选择框
            pendingRestoreForceExternal = true
            if provenComplete {
                restoreNote = "外置数据比内置备份新（迁移后有新聊天记录写入外置盘），本次将使用外置硬盘上的数据还原；内置备份与外置副本均会保留为安全网（确认无误后可手动清理）。"
                log("外置数据有更新，按你的选择使用外置数据还原")
            } else {
                // 无完整迁移清单：外置可能来自中断的迁移（残缺），警告但尊重用户选择
                restoreNote = "⚠️ 外置数据与内置备份不一致，且外置侧缺少完整迁移清单——上次迁移可能被中断，外置数据可能不完整。如不确定，请取消并改用「还原内置存储数据到 Mac…」。"
                log("⚠️ 外置数据不一致且无完整迁移清单，可能来自中断的迁移")
            }
            activeDialog = .restoreConfirm
        case .unknown:
            // 比对失败（外置盘断开等）：回退现有流程
            restoreNote = nil
            log("⚠️ 无法读取外置数据进行比对，按原流程继续")
            activeDialog = .restoreConfirm
        }
    }

    /// 还原外置数据确认框「确认还原」：与迁移一致，运行中先退出微信再还原。
    /// 外置更新的分支里 pendingRestoreForceExternal = true，强制从外置拷回。
    func confirmRestore() {
        let forceExternal = pendingRestoreForceExternal
        pendingRestoreForceExternal = false
        quitWeChatIfRunning { [weak self] in
            forceExternal ? self?.startRestoreFromExternal() : self?.startRestore()
        }
    }

    /// 新旧不一致时「使用外置数据还原」：忽略本地备份，强制从外置盘拷回。
    func confirmRestoreFromExternal() {
        quitWeChatIfRunning { [weak self] in self?.startRestoreFromExternal() }
    }

    /// 「还原内置存储数据到 Mac…」入口：外置可达时先做新旧判定。
    /// 外置更新 → 提示改用外置；一致或无法比对（拔盘）→ 直接走内置备份确认框。
    func requestRestoreBackups() {
        guard canRestoreBackups else { return }
        let todo = restorableBackupItems
        guard let base = targetBase, !todo.isEmpty, hasExternalData else {
            // 拔盘/无外置数据：无法比对，直接用本地备份（不阻塞）
            log("外置盘未连接，跳过新旧比对")
            activeDialog = .backupRestoreConfirm
            return
        }
        isBusy = true
        busyKind = .comparing
        log("正在比对数据新旧…")
        Task.detached { [weak self] in
            let result = Self.compareExternalWithBackup(items: todo, base: base)
            await self?.backupComparisonFinished(result)
        }
    }

    private func backupComparisonFinished(_ result: BackupComparison) {
        isBusy = false
        busyKind = nil
        switch result {
        case .differs(let provenComplete):
            if provenComplete {
                // 有完整迁移清单，外置确实更新：提示改用外置数据还原（用户点的是内置入口，需要提醒）
                log("⚠️ 外置数据比内置备份新（迁移后有新写入）")
                activeDialog = .restoreNewerChoice
            } else {
                // 无完整迁移清单：外置很可能来自中断的迁移（残缺），"外置更新"结论不可信，
                // 反过来推荐内置备份（迁移前本机的完整数据）
                log("⚠️ 外置数据不一致且无完整迁移清单，可能来自中断的迁移，推荐内置备份")
                activeDialog = .restoreUncertainChoice
            }
        case .same:
            // 一致：数据相同无需打扰，直接走内置备份确认框
            log("外置数据与内置备份一致，直接使用内置备份还原")
            activeDialog = .backupRestoreConfirm
        case .unknown:
            log("⚠️ 无法读取外置数据进行比对，按原流程继续")
            activeDialog = .backupRestoreConfirm
        }
    }

    /// 还原内置备份确认框「确认还原」：同样先确保微信已退出。
    func confirmRestoreBackups() {
        quitWeChatIfRunning { [weak self] in self?.startRestoreBackups() }
    }

    /// 微信运行中先退出（优雅 → 必要时强杀），成功后才执行后续操作。
    private func quitWeChatIfRunning(then operation: @escaping @MainActor () -> Void) {
        activateApp()
        wechat.isRunning = isWeChatRunning()
        guard wechat.isRunning else { operation(); return }
        isQuittingWeChat = true
        log("正在退出微信…")
        let quitter = wechatQuitter
        Task.detached { [weak self] in
            let quit = await quitter()
            await self?.quitWeChatFinished(quit, then: operation)
        }
    }

    private func quitWeChatFinished(_ quit: Bool, then operation: @MainActor () -> Void) {
        isQuittingWeChat = false
        wechat.isRunning = isWeChatRunning()
        if quit && !wechat.isRunning {
            log("✅ 微信已退出")
            operation()
        } else {
            lastError = "无法退出微信，请手动退出（⌘Q）后重试。"
            log("❌ 退出微信失败")
        }
    }

    func startMigration() {
        guard let base = targetBase else { return }
        // 兜底：确认框打开期间微信又被启动，拒绝迁移。
        wechat.isRunning = isWeChatRunning()
        guard !wechat.isRunning else {
            lastError = "微信正在运行，请先退出微信再迁移。"
            log("❌ 迁移被拒绝：微信正在运行")
            return
        }
        let todo = localItems
        guard !todo.isEmpty else { return }
        migrationOutcome = nil
        let cancelFlag = beginCopyOperation(kind: .migrating)
        let reportProgress = makeProgressReporter()

        Task.detached { [weak self] in
            var failed: (any Error)? = nil
            var manifestItems: [MigrationManifest.Item] = []
            var actualTotalBytes: Int64 = 0
            do {
                // 在后台实时统计真实源目录大小（彻底修复 refresh 未完成时重试出现"共 0 KB"、进度条归零的问题）
                let itemSizes: [Int64] = todo.map { DiskProbe.directorySize(at: $0.source) }
                actualTotalBytes = itemSizes.reduce(0, +)
                let totalForCallback = actualTotalBytes
                await self?.updateProgress(copied: 0, total: actualTotalBytes, currentItem: "")
                await self?.log("开始迁移 \(todo.count) 个目录，共 \(DiskProbe.formatBytes(actualTotalBytes)) …")

                try Migrator.checkSpace(totalBytes: actualTotalBytes, targetPath: base.path)

                var completedBytes: Int64 = 0
                for (index, item) in todo.enumerated() {
                    let baseOffset = completedBytes
                    let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
                    try Migrator.migrateItem(
                        source: item.source,
                        target: target,
                        cancelFlag: cancelFlag,
                        onProgress: { copiedInItem, fileName in
                            reportProgress(baseOffset + copiedInItem, totalForCallback, fileName)
                        }
                    )
                    completedBytes += itemSizes[index]
                    await self?.updateProgress(copied: completedBytes, total: actualTotalBytes, currentItem: item.displayName)
                    // 迁移时刻的指纹快照（stat 遍历，供还原时新旧判定）
                    if let fp = Fingerprint.compute(at: target) {
                        manifestItems.append(.init(subdir: item.subdir, fingerprint: fp))
                    }
                    await self?.log("✅ 已迁移：\(item.displayName)")
                }
            } catch {
                failed = error
            }
            if failed == nil {
                // 全部成功后合并写入清单（保留增量迁移前的历史记录）；失败只记日志，不影响迁移结果
                do {
                    let version = Bundle.main.object(
                        forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
                    let existing = Fingerprint.readManifest(base: base)
                    let merged = Fingerprint.mergedManifest(
                        existing: existing,
                        newItems: manifestItems,
                        toolVersion: version
                    )
                    try Fingerprint.writeManifest(merged, base: base)
                    await self?.log("已写入迁移清单（manifest.json）")
                } catch {
                    await self?.log("⚠️ 写入迁移清单失败（不影响迁移）：\(error.localizedDescription)")
                }
            }
            await self?.migrationFinished(
                error: failed,
                migratedCount: todo.count,
                migratedBytes: actualTotalBytes
            )
        }
    }

    private func migrationFinished(error: (any Error)?, migratedCount: Int, migratedBytes: Int64) {
        endCopyOperation()
        progress = 1
        if let error {
            if case MigrationError.cancelled = error {
                handleCancelledOperation(actionName: "迁移")
                return
            }
            if case MigrationError.targetAlreadyExists(let path) = error {
                // 目标已存在：一次收集全部冲突项，并在后台核对完整性与大小后再弹窗，
                // 防止用户把上次迁移中断留下的残缺目录误当作完整数据直接收养。
                inspectAndPromptConflicts(initialPath: path)
                return
            } else {
                migrationOutcome = .failed(error.localizedDescription)
                log("❌ 迁移失败：\(error.localizedDescription)")
            }
        } else {
            migrationOutcome = .succeeded(items: migratedCount, bytes: migratedBytes)
            log("全部迁移完成，正在重签名微信…")
            pendingShowGuideAfterResign = true
            resignWeChat()
        }
        refresh()
    }

    /// 收集全部目标冲突项，后台核对 manifest 完整性与两侧大小后再弹 `.existingTarget`。
    private func inspectAndPromptConflicts(initialPath: String) {
        guard let base = targetBase else {
            conflictingTargetPaths = [initialPath]
            conflictExternalSize = 0
            conflictLocalSize = totalLocalSize
            conflictHasCompleteManifest = false
            activeDialog = .existingTarget
            log("⚠️ 目标位置已有数据（1 项），可能来自上次迁移中断或重复迁移：\(initialPath)")
            refresh()
            return
        }

        var allPaths = [initialPath]
        var conflictItems: [ItemStatus] = []
        for item in localItems {
            let t = WeChatPaths.targetDirectory(base: base, subdir: item.subdir).path
            let isSymlink = (try? FileManager.default
                .destinationOfSymbolicLink(atPath: item.source.path)) != nil
            if !isSymlink, FileManager.default.fileExists(atPath: t) {
                conflictItems.append(item)
                if !allPaths.contains(t) {
                    allPaths.append(t)
                }
            }
        }

        isBusy = true
        busyKind = .inspectingConflict
        Task.detached { [weak self] in
            let manifest = Fingerprint.readManifest(base: base)
            let hasCompleteManifest = manifest.map { m in
                !conflictItems.isEmpty && conflictItems.allSatisfy { m.fingerprint(for: $0.subdir) != nil }
            } ?? false
            let extSize = allPaths.reduce(Int64(0)) { sum, p in
                sum + DiskProbe.directorySize(at: URL(fileURLWithPath: p))
            }
            let locSize = conflictItems.reduce(Int64(0)) { sum, item in
                sum + DiskProbe.directorySize(at: item.source)
            }
            await self?.finishConflictInspection(
                paths: allPaths,
                externalSize: extSize,
                localSize: locSize,
                hasCompleteManifest: hasCompleteManifest
            )
        }
    }

    private func finishConflictInspection(
        paths: [String],
        externalSize: Int64,
        localSize: Int64,
        hasCompleteManifest: Bool
    ) {
        isBusy = false
        busyKind = nil
        conflictingTargetPaths = paths
        conflictExternalSize = externalSize
        conflictLocalSize = localSize
        conflictHasCompleteManifest = hasCompleteManifest
        activeDialog = .existingTarget
        let hint = isConflictExternalLikelyIncomplete ? "（疑似上次迁移中断残留）" : "（具备完整迁移清单）"
        log("⚠️ 目标位置已有数据（\(paths.count) 项）\(hint)：本机约 \(DiskProbe.formatBytes(localSize))，外置约 \(DiskProbe.formatBytes(externalSize))；路径：\(paths.joined(separator: "、"))")
        refresh()
    }

    /// 冲突路径必须形如 <base>/WeChatData/<子目录> 才允许删除，防误删（纯逻辑，可单测）。
    nonisolated static func isConflictPathInsideTarget(_ path: String, base: URL) -> Bool {
        path.hasPrefix(base.path + "/WeChatData/")
    }

    /// 确认框「删除旧数据并重新迁移」：删掉全部冲突目标后重跑迁移。
    func removeConflictingTargetAndMigrate() {
        guard !conflictingTargetPaths.isEmpty, let base = targetBase else { return }
        for path in conflictingTargetPaths {
            guard Self.isConflictPathInsideTarget(path, base: base) else {
                conflictingTargetPaths = []
                lastError = "路径不在所选目标目录内，已拒绝删除：\(path)"
                log("❌ 拒绝删除目标目录外的路径：\(path)")
                return
            }
        }
        let paths = conflictingTargetPaths
        conflictingTargetPaths = []
        activeDialog = nil   // 确认后即视为弹窗已关闭（测试环境无 SwiftUI 绑定自动置 nil）
        isBusy = true
        progress = 0
        log("正在删除旧目标数据（\(paths.count) 项）…")
        Task.detached { [weak self] in
            do {
                for path in paths {
                    try DirectoryCopier.removeItemResilient(at: URL(fileURLWithPath: path))
                }
                await self?.log("✅ 已删除旧数据，重新迁移…")
                await self?.startMigration()
            } catch {
                await self?.removeConflictFailed(error.localizedDescription)
            }
        }
    }

    private func removeConflictFailed(_ message: String) {
        isBusy = false
        lastError = "删除旧数据失败：\(message)"
        log("❌ 删除旧数据失败：\(message)")
    }

    /// 确认框「直接使用外置数据」：冲突项不拷贝——本地改名 _backup 并建软链指向外置已有数据；
    /// 其余待迁移项继续正常迁移。
    func adoptExistingTargetsAndMigrate() {
        guard !conflictingTargetPaths.isEmpty, let base = targetBase else { return }
        for path in conflictingTargetPaths {
            guard Self.isConflictPathInsideTarget(path, base: base) else {
                conflictingTargetPaths = []
                lastError = "路径不在所选目标目录内，已拒绝使用：\(path)"
                log("❌ 拒绝使用目标目录外的路径：\(path)")
                return
            }
        }
        let paths = Set(conflictingTargetPaths)
        let adopted = localItems.filter {
            paths.contains(WeChatPaths.targetDirectory(base: base, subdir: $0.subdir).path)
        }
        conflictingTargetPaths = []
        activeDialog = nil
        isBusy = true
        busyKind = .migrating
        progress = 0
        log("直接使用外置已有数据（\(adopted.count) 项），本地数据转为备份 …")
        Task.detached { [weak self] in
            var failed: String? = nil
            var adoptedBytes: Int64 = 0
            do {
                for item in adopted {
                    let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
                    adoptedBytes += DiskProbe.directorySize(at: target)
                    try Migrator.adoptExternalItem(source: item.source, target: target)
                    await self?.log("✅ 已链接外置数据：\(item.displayName)")
                }
            } catch {
                failed = error.localizedDescription
            }
            await self?.adoptFinished(error: failed, adoptedCount: adopted.count,
                                      adoptedBytes: adoptedBytes)
        }
    }

    private func adoptFinished(error: String?, adoptedCount: Int, adoptedBytes: Int64) {
        if let error {
            isBusy = false
            busyKind = nil
            migrationOutcome = .failed(error)
            log("❌ 使用外置数据失败：\(error)")
            refresh()
            return
        }
        // 被收养的项源位已是软链：就地更新状态，避免 startMigration 因目标已存在再次冲突
        items = items.map { item in
            guard item.state == .local, DiskProbe.isSymlink(item.source) else { return item }
            return ItemStatus(subdir: item.subdir, source: item.source, state: .migrated,
                              size: item.size, hasBackup: true, backupSize: item.size)
        }
        if localItems.isEmpty {
            // 全部收养完成，无需迁移：直接收尾（重签名 + 指引）
            isBusy = false
            busyKind = nil
            progress = 1
            migrationOutcome = .succeeded(items: adoptedCount, bytes: adoptedBytes)
            log("全部数据已链接外置副本，正在重签名微信…")
            pendingShowGuideAfterResign = true
            resignWeChat()
            refresh()
        } else {
            // 剩余项继续正常迁移
            log("其余 \(localItems.count) 项继续正常迁移…")
            startMigration()
        }
    }

    func startRestore() {
        guard let base = targetBase else { return }
        // 兜底：确认框打开期间微信又被启动，拒绝还原。
        wechat.isRunning = isWeChatRunning()
        guard !wechat.isRunning else {
            lastError = "微信正在运行，请先退出微信再还原。"
            log("❌ 还原被拒绝：微信正在运行")
            return
        }
        let todo = migratedItems
        guard !todo.isEmpty else { return }
        migrationOutcome = nil
        let cancelFlag = beginCopyOperation(kind: .restoring)
        let reportProgress = makeProgressReporter()
        let containerPath = containerRoot.path
        log("开始还原 \(todo.count) 个目录 …")
        Task.detached { [weak self] in
            var failed: (any Error)? = nil
            do {
                // 仅对无本地 _backup、需要从外置盘拷回的项计算空间与进度
                let fm = FileManager.default
                let copySizes: [Int64] = todo.map { item in
                    let backup = Migrator.backupURL(for: item.source)
                    if fm.fileExists(atPath: backup.path) { return 0 }
                    let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
                    return DiskProbe.directorySize(at: target)
                }
                let totalCopyBytes = copySizes.reduce(0, +)
                if totalCopyBytes > 0 {
                    await self?.updateProgress(copied: 0, total: totalCopyBytes, currentItem: "")
                    await self?.log("需要从外置盘拷回约 \(DiskProbe.formatBytes(totalCopyBytes))，正在校验内置盘剩余空间…")
                    try Migrator.checkSpace(totalBytes: totalCopyBytes, targetPath: containerPath)
                }

                var completedBytes: Int64 = 0
                for (index, item) in todo.enumerated() {
                    let baseOffset = completedBytes
                    let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
                    try Migrator.restoreItem(
                        source: item.source,
                        target: target,
                        cancelFlag: cancelFlag,
                        onProgress: { copiedInItem, fileName in
                            guard totalCopyBytes > 0 else { return }
                            reportProgress(baseOffset + copiedInItem, totalCopyBytes, fileName)
                        }
                    )
                    completedBytes += copySizes[index]
                    if totalCopyBytes > 0 {
                        await self?.updateProgress(copied: completedBytes, total: totalCopyBytes, currentItem: item.displayName)
                    }
                    await self?.log("✅ 已还原：\(item.displayName)")
                }
            } catch {
                failed = error
            }
            await self?.restoreFinished(error: failed)
        }
    }

    private func restoreFinished(error: (any Error)?) {
        endCopyOperation()
        progress = 1
        if let error {
            if case MigrationError.cancelled = error {
                handleCancelledOperation(actionName: "还原")
                return
            }
            lastError = error.localizedDescription
            log("❌ 还原失败：\(error.localizedDescription)")
        } else {
            log("全部还原完成（外置副本保留未删，确认正常后可手动清理），正在重签名微信…")
            resignWeChat()
        }
        refresh()
    }

    /// 强制从外置盘还原（新旧判定不一致、用户选「使用外置数据还原」）：
    /// 忽略本地备份，逐项从外置拷回；旧 _backup 保留并打安全网标记，外置副本也保留（均只能人工清理）。
    func startRestoreFromExternal() {
        guard let base = targetBase else { return }
        // 兜底：确认框打开期间微信又被启动，拒绝还原。
        wechat.isRunning = isWeChatRunning()
        guard !wechat.isRunning else {
            lastError = "微信正在运行，请先退出微信再还原。"
            log("❌ 还原被拒绝：微信正在运行")
            return
        }
        let todo = migratedItems
        guard !todo.isEmpty else { return }
        migrationOutcome = nil
        let cancelFlag = beginCopyOperation(kind: .restoring)
        let reportProgress = makeProgressReporter()
        let containerPath = containerRoot.path
        log("开始从外置硬盘还原 \(todo.count) 个目录（保留本地备份与外置副本作为安全网）…")
        Task.detached { [weak self] in
            var failed: (any Error)? = nil
            do {
                let itemSizes: [Int64] = todo.map { item in
                    let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
                    return DiskProbe.directorySize(at: target)
                }
                let totalBytes = itemSizes.reduce(0, +)
                await self?.updateProgress(copied: 0, total: totalBytes, currentItem: "")
                await self?.log("将从外置盘拷回共 \(DiskProbe.formatBytes(totalBytes))，正在校验内置盘空间…")
                try Migrator.checkSpace(totalBytes: totalBytes, targetPath: containerPath)

                var completedBytes: Int64 = 0
                for (index, item) in todo.enumerated() {
                    let baseOffset = completedBytes
                    let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
                    try Migrator.restoreItemFromExternal(
                        source: item.source,
                        target: target,
                        cancelFlag: cancelFlag,
                        onProgress: { copiedInItem, fileName in
                            reportProgress(baseOffset + copiedInItem, totalBytes, fileName)
                        }
                    )
                    completedBytes += itemSizes[index]
                    await self?.updateProgress(copied: completedBytes, total: totalBytes, currentItem: item.displayName)
                    await self?.log("✅ 已从外置还原：\(item.displayName)")
                }
            } catch {
                failed = error
            }
            await self?.restoreFinished(error: failed)
        }
    }

    // MARK: - 还原内置备份

    /// 仅用本地 _backup 还原：删软链 → 备份改名回原名，完全不访问外置盘（不插盘也能用）。
    func startRestoreBackups() {
        // 兜底：确认框打开期间微信又被启动，拒绝还原。
        wechat.isRunning = isWeChatRunning()
        guard !wechat.isRunning else {
            lastError = "微信正在运行，请先退出微信再还原内置备份。"
            log("❌ 还原内置备份被拒绝：微信正在运行")
            return
        }
        let todo = restorableBackupItems
        guard !todo.isEmpty else { return }
        isBusy = true
        busyKind = .restoringBackups
        migrationOutcome = nil
        log("开始还原内置备份 \(todo.count) 个目录 …")
        Task.detached { [weak self] in
            var failed: String? = nil
            do {
                for item in todo {
                    try Migrator.restoreFromBackup(source: item.source)
                    await self?.log("✅ 已还原内置备份：\(item.displayName)")
                }
            } catch {
                failed = error.localizedDescription
            }
            await self?.restoreBackupsFinished(error: failed)
        }
    }

    private func restoreBackupsFinished(error: String?) {
        isBusy = false
        busyKind = nil
        if let error {
            lastError = error
            log("❌ 还原内置备份失败：\(error)")
        } else {
            log("已还原内置备份，正在重签名微信…")
            resignWeChat()
        }
        refresh()
    }

    // MARK: - 用外置数据覆盖内置

    /// 「用外置数据覆盖内置…」入口：先双侧比对（外置目录 vs 当前内置源目录）。
    func requestOverwriteWithExternal() {
        guard canOverwriteLocalWithExternal, let base = targetBase else { return }
        let todo = localItems
        isBusy = true
        busyKind = .comparing
        log("正在比对数据新旧…")
        Task.detached { [weak self] in
            let same = Self.externalMatchesLocal(items: todo, base: base)
            await self?.overwriteComparisonFinished(same: same)
        }
    }

    /// 比对各迁移项：外置目录 vs 内置源目录。nil = 有一侧不可读。
    nonisolated static func externalMatchesLocal(items: [ItemStatus], base: URL) -> Bool? {
        for item in items {
            let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
            guard let external = Fingerprint.compute(at: target) else { return nil }
            guard let local = Fingerprint.compute(at: item.source) else { return nil }
            if external != local { return false }
        }
        return true
    }

    private func overwriteComparisonFinished(same: Bool?) {
        isBusy = false
        busyKind = nil
        switch same {
        case .some(true):
            notice = "外置与内置数据一致，无需覆盖。"
            log("外置与内置数据一致，无需覆盖")
        case .some(false):
            activeDialog = .overwriteConfirm
        case .none:
            notice = "无法读取外置硬盘数据（可能未连接），无法比对与覆盖。"
            log("⚠️ 无法读取外置数据进行比对")
        }
    }

    /// 覆盖确认框「确认覆盖」：先确保微信已退出。
    func confirmOverwriteWithExternal() {
        quitWeChatIfRunning { [weak self] in self?.startOverwriteWithExternal() }
    }

    func startOverwriteWithExternal() {
        guard let base = targetBase else { return }
        // 兜底：确认框打开期间微信又被启动，拒绝覆盖。
        wechat.isRunning = isWeChatRunning()
        guard !wechat.isRunning else {
            lastError = "微信正在运行，请先退出微信再覆盖。"
            log("❌ 覆盖被拒绝：微信正在运行")
            return
        }
        let todo = localItems
        guard !todo.isEmpty else { return }
        migrationOutcome = nil
        let cancelFlag = beginCopyOperation(kind: .overwriting)
        let reportProgress = makeProgressReporter()
        let containerPath = containerRoot.path
        log("开始用外置数据覆盖内置 \(todo.count) 个目录 …")
        Task.detached { [weak self] in
            var failed: (any Error)? = nil
            do {
                let itemSizes: [Int64] = todo.map { item in
                    let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
                    return DiskProbe.directorySize(at: target)
                }
                let totalBytes = itemSizes.reduce(0, +)
                await self?.updateProgress(copied: 0, total: totalBytes, currentItem: "")
                try Migrator.checkSpace(totalBytes: totalBytes, targetPath: containerPath)

                var completedBytes: Int64 = 0
                for (index, item) in todo.enumerated() {
                    let baseOffset = completedBytes
                    let target = WeChatPaths.targetDirectory(base: base, subdir: item.subdir)
                    try Migrator.overwriteLocalWithExternal(
                        source: item.source,
                        target: target,
                        cancelFlag: cancelFlag,
                        onProgress: { copiedInItem, fileName in
                            reportProgress(baseOffset + copiedInItem, totalBytes, fileName)
                        }
                    )
                    completedBytes += itemSizes[index]
                    await self?.updateProgress(copied: completedBytes, total: totalBytes, currentItem: item.displayName)
                    await self?.log("✅ 已覆盖：\(item.displayName)（原内置数据已保留为 _backup）")
                }
            } catch {
                failed = error
            }
            await self?.overwriteFinished(error: failed)
        }
    }

    private func overwriteFinished(error: (any Error)?) {
        endCopyOperation()
        progress = 1
        if let error {
            if case MigrationError.cancelled = error {
                handleCancelledOperation(actionName: "覆盖")
                return
            }
            lastError = error.localizedDescription
            log("❌ 覆盖失败：\(error.localizedDescription)")
        } else {
            log("覆盖完成。原内置数据已保留为 _backup，确认无误后可用「清理备份…」释放空间。正在重签名微信…")
            resignWeChat()
        }
        refresh()
    }

    private func handleCancelledOperation(actionName: String, newBaseForRelocate: URL? = nil) {
        progress = 0
        progressCopiedBytes = 0
        progressTotalBytes = 0
        var msg = "已取消\(actionName)，临时文件已清理，原有数据完好未受影响。"
        if let newBase = newBaseForRelocate {
            let newRoot = WeChatPaths.targetRoot(forBase: newBase).path
            let movedCount = items.filter { item in
                guard let dest = try? FileManager.default
                    .destinationOfSymbolicLink(atPath: item.source.path) else { return false }
                return dest.hasPrefix(newRoot)
            }.count
            if movedCount > 0 {
                msg = "已取消转移（此前已完成 \(movedCount) 项已保留在新位置，其余仍在原位置，数据完整）。下次重新执行「更改…」可续传。"
            }
        }
        log("ℹ️ \(msg)")
        notice = msg
        refresh()
    }

    /// 直接执行 codesign 重签名（不提权、不弹密码框）。
    /// 包不可写（罕见：所有者不是当前用户）时直接弹终端 sudo 兜底指引。
    func resignWeChat() {
        guard !isResigning else { return }
        activateApp()
        guard isAppBundleWritable() else {
            pendingShowGuideAfterResign = false
            resignGuideReason = .notWritable
            activeSheet = .appManagementGuide
            log("⚠️ \(CodeSigner.wechatAppPath) 当前用户不可写，请按指引在终端执行 sudo 命令")
            return
        }
        isResigning = true
        log("正在重签名微信…")
        resignRunner { [weak self] result in
            Task { @MainActor [weak self] in
                self?.resignFinished(result: result)
            }
        }
    }

    private func resignFinished(result: CodeSigner.ResignResult) {
        isResigning = false
        let shouldShowGuide = pendingShowGuideAfterResign
        pendingShowGuideAfterResign = false
        switch result {
        case .success:
            if let v = wechat.version {
                defaults.set(v, forKey: DefaultsKey.lastSignedVersion)
            }
            log("✅ 微信重签名完成，正在复核签名…")
            if shouldShowGuide, activeSheet == nil {
                activeSheet = .guide
            }
            refresh()
            // 签名后自动复核，结果回日志。
            let verifier = signatureVerifier
            Task.detached { [weak self] in
                let status = verifier()
                await self?.resignVerified(status)
            }
        case .appManagementDenied(let detail):
            // TCC「App 管理」权限缺失：弹授权指引（含终端兜底命令）。
            resignGuideReason = .appManagementDenied
            log("⚠️ 重签名被系统拒绝：缺少「App 管理」权限（\(detail)）")
            activeSheet = .appManagementGuide
            refresh()
        case .failed(let message):
            log("⚠️ 重签名未完成：\(message)")
            refresh()
        }
    }

    private func resignVerified(_ status: WeChatDetector.SignatureStatus) {
        wechat.signature = status
        switch status {
        case .adhoc:
            log("✅ 签名有效（codesign 复核通过，ad-hoc 签名）")
        case .validOfficial:
            log("⚠️ 复核：签名校验通过但仍是官方签名，请重试重签名")
        case .broken:
            log("⚠️ 重签名后复核仍未通过，请重试；或按指引在终端执行兜底命令")
        }
    }

    // MARK: - 删除备份

    /// 一键删除全部本地备份（逐个做安全检查，失败的跳过并记录日志）。
    func deleteAllBackups() {
        let todo = backupItems
        guard !todo.isEmpty else { return }
        isBusy = true
        busyKind = .deletingBackups
        migrationOutcome = nil
        log("开始删除 \(todo.count) 个本地备份 …")
        Task.detached { [weak self] in
            var freed: Int64 = 0
            var failures: [String] = []
            for item in todo {
                do {
                    freed += try Migrator.deleteBackup(source: item.source)
                    await self?.log("✅ 已删除备份：\(item.displayName)_backup")
                } catch {
                    failures.append("\(item.displayName)：\(error.localizedDescription)")
                }
            }
            await self?.deleteBackupsFinished(freed: freed, failures: failures)
        }
    }

    private func deleteBackupsFinished(freed: Int64, failures: [String]) {
        isBusy = false
        busyKind = nil
        log("备份清理完成，释放空间 \(DiskProbe.formatBytes(freed))")
        for failure in failures {
            log("⚠️ 跳过：\(failure)")
        }
        if freed == 0, let first = failures.first {
            lastError = first
        }
        refresh()
    }

    // MARK: - 清理外置数据

    /// 是否仍有迁移项的软链指向 WeChatData 内部（仍在使用，禁止删除）。纯逻辑，可单测。
    nonisolated static func isExternalDataInUse(items: [ItemStatus], dataRoot: URL) -> Bool {
        let prefix = dataRoot.path + "/"
        return items.contains { item in
            guard DiskProbe.isSymlink(item.source),
                  let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: item.source.path)
            else { return false }
            // 本工具建的软链是绝对路径；兜底兼容相对路径
            let resolved = dest.hasPrefix("/") ? dest : URL(
                fileURLWithPath: dest,
                relativeTo: item.source.deletingLastPathComponent()
            ).standardizedFileURL.path
            return resolved == dataRoot.path || resolved.hasPrefix(prefix)
        }
    }

    /// 删除前确认路径形如 <目标文件夹>/WeChatData，防误删（纯逻辑，可单测）。
    nonisolated static func isExternalDataPathValid(_ path: String, base: URL) -> Bool {
        path == WeChatPaths.targetRoot(forBase: base).path
    }

    /// 「清理外置数据…」按钮：安全校验 → 后台统计大小 → 弹二次确认框。
    func requestCleanExternalData() {
        guard let base = targetBase, let root = externalDataURL else { return }
        // 安全校验 1：仍有软链指向其中 → 数据在使用中
        guard !Self.isExternalDataInUse(items: items, dataRoot: root) else {
            notice = "外置数据仍在使用中（存在指向它的符号链接）。如不再需要，请先「一键还原」再清理。"
            log("⚠️ 清理被拒绝：外置数据仍在使用中")
            return
        }
        // 安全校验 2：路径形态必须是 <目标文件夹>/WeChatData
        guard Self.isExternalDataPathValid(root.path, base: base) else {
            lastError = "路径校验失败，已拒绝删除：\(root.path)"
            log("❌ 清理被拒绝：路径形态异常 \(root.path)")
            return
        }
        isBusy = true
        busyKind = .sizingExternal
        log("正在统计外置数据大小…")
        Task.detached { [weak self] in
            let size = DiskProbe.directorySize(at: root)
            await self?.externalDataSized(size)
        }
    }

    private func externalDataSized(_ size: Int64) {
        isBusy = false
        busyKind = nil
        externalDataSize = size
        activeDialog = .cleanExternal
    }

    /// 二次确认「删除」后执行。
    func cleanExternalData() {
        guard let base = targetBase, let root = externalDataURL,
              Self.isExternalDataPathValid(root.path, base: base) else { return }
        // 确认框打开期间状态可能变化，再查一次使用中
        guard !Self.isExternalDataInUse(items: items, dataRoot: root) else {
            notice = "外置数据仍在使用中（存在指向它的符号链接）。如不再需要，请先「一键还原」再清理。"
            log("⚠️ 清理被拒绝：外置数据仍在使用中")
            return
        }
        isBusy = true
        busyKind = .cleaningExternal
        migrationOutcome = nil
        log("正在删除外置数据：\(root.path) …")
        Task.detached { [weak self] in
            var failed: String? = nil
            do {
                try DirectoryCopier.removeItemResilient(at: root)
            } catch {
                failed = error.localizedDescription
            }
            await self?.cleanExternalDataFinished(error: failed)
        }
    }

    private func cleanExternalDataFinished(error: String?) {
        isBusy = false
        busyKind = nil
        if let error {
            lastError = "删除外置数据失败：\(error)"
            log("❌ 删除外置数据失败：\(error)")
        } else {
            log("✅ 已清理外置数据，释放空间 \(DiskProbe.formatBytes(externalDataSize ?? 0))")
            externalDataSize = nil
        }
        refresh()
    }

    // MARK: - 日志与结果动作

    func copyLogs() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(logs.joined(separator: "\n"), forType: .string)
        log("日志已复制到剪贴板")
    }

    func clearLogs() {
        logs.removeAll()
    }

    /// 导出日志到文件（NSSavePanel 同属系统面板，先激活 App）。
    func exportLogs() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "WeChatMover-日志.txt"
        activateApp()
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try self.logs.joined(separator: "\n")
                        .write(to: url, atomically: true, encoding: .utf8)
                    self.log("日志已导出：\(url.path)")
                } catch {
                    self.lastError = "导出日志失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 成功横幅「在 Finder 中显示」。
    func revealExternalData() {
        guard let root = externalDataURL,
              FileManager.default.fileExists(atPath: root.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([root])
    }

    /// 成功横幅「复制报告」。
    func copyMigrationReport() {
        var lines: [String] = ["WeChatMover 迁移报告"]
        if case .succeeded(let summary) = appStatus {
            lines.append(summary)
        }
        lines.append("目标位置：\(targetBase?.path ?? "—")")
        lines.append("")
        lines.append(contentsOf: logs)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        log("迁移报告已复制到剪贴板")
    }

    /// 成功横幅「完成」：清除结果横幅，回到常规状态。
    func dismissOutcome() {
        migrationOutcome = nil
    }

    func log(_ message: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        logs.append("[\(stamp)] \(message)")
    }
}
