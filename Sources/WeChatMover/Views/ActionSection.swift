import SwiftUI

/// 操作区：拷贝类长操作中是带进度细节与取消键的卡片；平时是居中微信绿渐变主按钮。
struct ActionSection: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        if let kind = vm.busyKind, kind.supportsProgress {
            progressPanel(kind: kind)
        } else if vm.primaryAction != .none {
            primaryButton
                .padding(.vertical, 2)
        }
    }

    /// 长耗时拷贝进度面板：图标 + 当前阶段/已拷贝大小/当前文件名 + 「取消」按钮。
    private func progressPanel(kind: BusyKind) -> some View {
        HStack(alignment: .center, spacing: DesignTokens.Spacing.md) {
            IconBadge(
                symbol: "arrow.triangle.2.circlepath",
                color: DesignTokens.Colors.info,
                size: 38,
                iconFont: .system(size: 16, weight: .semibold)
            )
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(panelTitle(for: kind))
                        .font(.system(size: 14, weight: .semibold))
                    StatusPill(
                        text: "\(Int((vm.progress * 100).rounded()))%",
                        tone: .info
                    )
                }
                if vm.progressTotalBytes > 0 {
                    Text(progressDetailText)
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(panelHint(for: kind))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: DesignTokens.Spacing.sm)
            if kind.isCancellable {
                Button(vm.isCancelling ? "正在取消…" : "取消") {
                    vm.cancelCurrentOperation()
                }
                .controlSize(.regular)
                .disabled(vm.isCancelling)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var progressDetailText: String {
        let copied = DiskProbe.formatBytes(min(vm.progressCopiedBytes, vm.progressTotalBytes))
        let total = DiskProbe.formatBytes(vm.progressTotalBytes)
        if vm.progressCurrentItem.isEmpty {
            return "已拷贝 \(copied) / \(total)"
        }
        return "已拷贝 \(copied) / \(total) · \(vm.progressCurrentItem)"
    }

    private func panelTitle(for kind: BusyKind) -> String {
        switch kind {
        case .migrating: return "正在拷贝微信数据到外置硬盘"
        case .restoring: return "正在从外置硬盘还原微信数据"
        case .relocating: return "正在转移微信数据到新位置"
        case .overwriting: return "正在用外置数据覆盖 Mac 内置数据"
        default: return "正在处理微信数据"
        }
    }

    private func panelHint(for kind: BusyKind) -> String {
        switch kind {
        case .migrating:
            return "迁移期间请不要打开微信或拔出硬盘；随时可点右侧「取消」安全中止。"
        case .restoring:
            return "还原期间请不要打开微信或拔出硬盘；外置数据与本地备份均不会被自动删除。"
        case .relocating:
            return "转移期间请不要打开微信或拔出硬盘；校验通过前原位置数据不会清除。"
        case .overwriting:
            return "覆盖期间请不要打开微信或拔出硬盘；校验通过后原内置数据会先保留为 _backup。"
        default:
            return "处理期间请不要打开微信或拔出硬盘。"
        }
    }

    /// 居中的单一主按钮（微信绿渐变 + 柔和投影 + 图标）。
    @ViewBuilder
    private var primaryButton: some View {
        HStack {
            Spacer()
            switch vm.primaryAction {
            case .migrate:
                Button {
                    vm.requestMigration()
                } label: {
                    Label(vm.primaryActionTitle, systemImage: "externaldrive.fill.badge.plus")
                }
                .buttonStyle(ProminentWeChatButtonStyle())
                .disabled(!vm.canMigrate)
                .keyboardShortcut(.defaultAction)
            case .restore:
                Button {
                    vm.requestRestore()
                } label: {
                    Label("还原外置存储数据到 Mac…", systemImage: "arrow.uturn.backward.circle.fill")
                }
                .buttonStyle(ProminentWeChatButtonStyle())
                .disabled(!vm.canRestore)
            case .restoreBackups:
                Button {
                    vm.requestRestoreBackups()
                } label: {
                    Label("还原内置存储数据到 Mac…", systemImage: "internaldrive")
                }
                .buttonStyle(ProminentWeChatButtonStyle())
                .disabled(!vm.canRestoreBackups)
            case .none:
                EmptyView()
            }
            Spacer()
        }
    }
}

/// 数据管理分组卡片（macOS 系统设置风格分组行 + 柔光图标底托 + 分割线）。
struct ManageSection: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        if showRestoreRow || !vm.backupItems.isEmpty || vm.hasExternalData {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Text("数据与备份管理")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                VStack(spacing: 0) {
                    if showRestoreRow {
                        manageRow(
                            symbol: "arrow.uturn.backward",
                            color: DesignTokens.Colors.info,
                            title: "部分数据已外置",
                            subtitle: "可将已外置的数据完整还原回 Mac 内置盘"
                        ) {
                            Button("还原外置存储数据到 Mac…") { vm.requestRestore() }
                                .controlSize(.small)
                                .disabled(!vm.canRestore)
                        }
                        if !vm.backupItems.isEmpty || vm.hasExternalData {
                            Divider().padding(.leading, 44)
                        }
                    }

                    if !vm.backupItems.isEmpty {
                        manageRow(
                            symbol: "internaldrive",
                            color: DesignTokens.Colors.warning,
                            title: "本地备份（_backup）",
                            subtitle: "占用 \(vm.sizesLoaded ? DiskProbe.formatBytes(vm.totalBackupSize) : "统计中…") · 确认微信正常后清理即可释放 Mac 空间"
                        ) {
                            if showRestoreBackupsButton {
                                Button("还原内置备份…") { vm.requestRestoreBackups() }
                                    .controlSize(.small)
                                    .disabled(!vm.canRestoreBackups)
                                    .help("从本地备份还原：放弃迁移，回到 Mac 上的旧数据（不需要外置硬盘）")
                            }
                            Button("清理备份…") { vm.activeDialog = .backupConfirm }
                                .controlSize(.small)
                                .disabled(!vm.canDeleteBackups)
                        }
                        if vm.hasExternalData {
                            Divider().padding(.leading, 44)
                        }
                    }

                    if vm.hasExternalData {
                        manageRow(
                            symbol: "externaldrive",
                            color: DesignTokens.Colors.accent,
                            title: "外置硬盘数据（WeChatData）",
                            subtitle: "占用 \(vm.externalDataSize.map(DiskProbe.formatBytes) ?? "统计中…")"
                                + (vm.canCleanExternalData || vm.isBusy ? "" : " · 还原数据到 Mac 后可清理")
                        ) {
                            Button("用外置覆盖内置…") { vm.requestOverwriteWithExternal() }
                                .controlSize(.small)
                                .disabled(!vm.canOverwriteLocalWithExternal)
                                .help(vm.canOverwriteLocalWithExternal
                                      ? "用外置硬盘上的数据覆盖 Mac 内置盘现有数据（先备份为 _backup）"
                                      : "还原数据到 Mac 后可用")
                            Button("清理外置数据…") { vm.requestCleanExternalData() }
                                .controlSize(.small)
                                .disabled(!vm.canCleanExternalData)
                                .help(vm.canCleanExternalData
                                      ? "删除外置硬盘上的 WeChatData"
                                      : "还原数据到 Mac 后可清理")
                        }
                    }
                }
                .cardStyle(padding: 0)
            }
        }
    }

    private func manageRow<Actions: View>(
        symbol: String,
        color: Color,
        title: String,
        subtitle: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .center, spacing: DesignTokens.Spacing.sm) {
            IconBadge(
                symbol: symbol,
                color: color,
                size: 32,
                iconFont: .system(size: 14, weight: .semibold)
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: DesignTokens.Spacing.sm)
            HStack(spacing: 6) {
                actions()
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, 12)
    }

    /// 「还原内置存储数据到 Mac…」是中央主按钮时（backupOnly 状态），行内不重复显示。
    private var showRestoreBackupsButton: Bool {
        !vm.restorableBackupItems.isEmpty && vm.primaryAction != .restoreBackups
    }

    /// 部分外置（还有待迁移）时主按钮是「更新迁移」，还原降级到管理行。
    private var showRestoreRow: Bool {
        !vm.migratedItems.isEmpty && vm.primaryAction != .restore
    }
}
