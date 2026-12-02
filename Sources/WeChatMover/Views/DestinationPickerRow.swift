import SwiftUI
import AppKit

/// 目标位置选择器：带外置卷格式胶囊、真实磁盘容量进度条、快捷访达入口与精致虚线空状态。
struct DestinationPickerRow: View {
    @EnvironmentObject var vm: AppViewModel
    @State private var emptyHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack {
                Text("目标位置")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let total = vm.targetTotalSpace, let free = vm.targetFreeSpace, total > 0 {
                    Text("可用 \(DiskProbe.formatBytes(free)) / 共 \(DiskProbe.formatBytes(total))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if let base = vm.targetBase {
                selectedRow(base)
            } else {
                emptyRow
            }

            if let problem = inlineProblem {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                    Text(problem)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(vm.isTargetBlocked ? DesignTokens.Colors.danger : DesignTokens.Colors.warning)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                        .fill((vm.isTargetBlocked ? DesignTokens.Colors.danger : DesignTokens.Colors.warning).opacity(0.08))
                )
            }
        }
    }

    /// 已选择：图标底托 + 卷名/格式胶囊 + 路径 + 磁盘容量进度条 + 访达/更改按钮。
    private func selectedRow(_ base: URL) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.sm) {
                IconBadge(
                    symbol: "externaldrive.fill",
                    color: driveAccentColor,
                    size: 40,
                    iconFont: .system(size: 18, weight: .semibold)
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(vm.destinationName)
                            .font(.system(size: 14, weight: .semibold))
                        if let fs = vm.targetFSType {
                            StatusPill(
                                text: vm.targetIsReadOnly ? "\(fs.uppercased()) · 只读" : fs.uppercased(),
                                tone: formatPillTone
                            )
                        } else if vm.targetIsRemoteOrCloud {
                            StatusPill(text: "网络/云盘", tone: .danger)
                        }
                    }

                    Text(base.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(base.path)
                }

                Spacer(minLength: DesignTokens.Spacing.sm)

                if FileManager.default.fileExists(atPath: base.path) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([base])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .controlSize(.regular)
                    .help("在访达中打开目标文件夹")
                }

                Button("更改…") { vm.chooseTarget() }
                    .controlSize(.regular)
                    .disabled(vm.isBusy || vm.isQuittingWeChat)
            }

            if let total = vm.targetTotalSpace, let free = vm.targetFreeSpace, total > 0 {
                capacityBar(total: total, free: free)
            }
        }
        .cardStyle()
    }

    private func capacityBar(total: Int64, free: Int64) -> some View {
        let usedRatio = min(max(Double(total - free) / Double(total), 0), 1)
        let barColor: Color = usedRatio > 0.9
            ? DesignTokens.Colors.danger
            : (usedRatio > 0.78 ? DesignTokens.Colors.warning : DesignTokens.Colors.accent)
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(DesignTokens.Colors.surfaceSubtle)
                Capsule()
                    .fill(barColor.opacity(0.82))
                    .frame(width: max(geo.size.width * usedRatio, usedRatio > 0 ? 6 : 0))
            }
        }
        .frame(height: 5)
    }

    private var driveAccentColor: Color {
        if vm.isTargetBlocked { return DesignTokens.Colors.danger }
        if vm.targetFSType != nil && !vm.isTargetAPFS { return DesignTokens.Colors.warning }
        return DesignTokens.Colors.accent
    }

    private var formatPillTone: StatusTone {
        if vm.targetIsReadOnly || vm.targetIsRemoteOrCloud || vm.targetIsInsideContainer {
            return .danger
        }
        return vm.isTargetAPFS ? .success : .warning
    }

    /// 未选择：精致虚线空状态卡片，悬停高亮。
    private var emptyRow: some View {
        Button { vm.chooseTarget() } label: {
            HStack(spacing: DesignTokens.Spacing.sm) {
                IconBadge(
                    symbol: "externaldrive.badge.plus",
                    color: DesignTokens.Colors.accent,
                    size: 38,
                    iconFont: .system(size: 16, weight: .semibold)
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("选择一个外置硬盘文件夹")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("推荐使用 APFS 格式的本地外置固态硬盘")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("选择…")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DesignTokens.Colors.accent)
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                    .fill(emptyHovered ? DesignTokens.Colors.surfaceElevated : DesignTokens.Colors.surface.opacity(0.7))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                    .stroke(
                        emptyHovered ? DesignTokens.Colors.accent.opacity(0.65) : DesignTokens.Colors.borderHover,
                        style: StrokeStyle(lineWidth: 1.2, dash: [6, 4])
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { emptyHovered = $0 }
        .disabled(vm.isBusy || vm.isQuittingWeChat)
    }

    /// 行内校验提示（与横幅保持一致，不弹连续 Alert）。
    private var inlineProblem: String? {
        guard vm.targetBase != nil else { return nil }
        if vm.targetIsInsideContainer {
            return "目标文件夹不能位于微信数据容器内部，请重新选择外置硬盘上的文件夹。"
        }
        if vm.targetIsRemoteOrCloud {
            return "不支持网络硬盘（NAS/SMB）或云盘同步目录（iCloud/OneDrive），请选择直连 Mac 的本地外置硬盘。"
        }
        if vm.targetIsReadOnly {
            if let fs = vm.targetFSType, fs.lowercased().contains("ntfs") {
                return "目标硬盘为只读状态（macOS 默认无法写入 NTFS）。请在「磁盘工具」中备份后抹掉为 APFS，或更换其他硬盘。"
            }
            return "目标位置当前不可写（只读卷或权限不足），请更换可写的外置硬盘文件夹。"
        }
        if let fs = vm.targetFSType, !vm.isTargetAPFS {
            return "目标磁盘格式为 \(fs)（非 APFS），可能出现空间膨胀或性能下降，强烈建议改用 APFS 格式。"
        }
        if vm.sizesLoaded, !vm.localItems.isEmpty,
           let free = vm.targetFreeSpace, free < vm.totalLocalSize {
            return "空间不足：至少需要 \(DiskProbe.formatBytes(vm.totalLocalSize))，当前可用 \(DiskProbe.formatBytes(free))。"
        }
        if vm.targetIsInternalVolume {
            return "提示：当前所选文件夹位于 Mac 内置盘，迁移至此不会释放 Mac 内置空间。"
        }
        return nil
    }
}
