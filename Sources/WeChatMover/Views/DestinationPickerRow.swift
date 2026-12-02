import SwiftUI

/// 目标位置整行选择器（规范 5.4）：路径只读、中间截断、悬停显示完整路径；
/// 未选择时显示虚线空状态；校验失败行内提示（横幅同步说明）。
struct DestinationPickerRow: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            Text("目标位置")
                .font(.headline)

            if let base = vm.targetBase {
                selectedRow(base)
            } else {
                emptyRow
            }

            if let problem = inlineProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.Colors.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 已选择：卷名 + 只读路径 + 格式/余量 + 更改按钮。
    private func selectedRow(_ base: URL) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "externaldrive.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text(vm.destinationName)
                    .font(.body.weight(.medium))
                Text(base.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(base.path)
                Text("\(vm.targetFSType ?? "未知格式") · 可用 \(vm.targetFreeSpace.map(DiskProbe.formatBytes) ?? "—")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer()

            Button("更改…") { vm.chooseTarget() }
                .disabled(vm.isBusy || vm.isQuittingWeChat)
        }
        .cardStyle()
    }

    /// 未选择：虚线空状态，整行可点。
    private var emptyRow: some View {
        Button { vm.chooseTarget() } label: {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Image(systemName: "externaldrive")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: 32)
                Text("选择一个外置硬盘文件夹")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("选择…")
                    .foregroundStyle(DesignTokens.Colors.accent)
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
                    .stroke(DesignTokens.Colors.separator,
                            style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
            )
        }
        .buttonStyle(.plain)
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
