import SwiftUI

/// 就绪状态横幅：柔光色调卡片 + 圆角图标底托 + 精致胶囊进度条 + 修复/完成快捷动作。
struct ReadinessBanner: View {
    @EnvironmentObject var vm: AppViewModel
    let model: BannerModel

    private var tint: Color { DesignTokens.toneColor(model.tone) }

    var body: some View {
        HStack(alignment: .center, spacing: DesignTokens.Spacing.sm) {
            IconBadge(
                symbol: model.symbol,
                color: tint,
                size: 38,
                iconFont: .system(size: 17, weight: .semibold)
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text(model.title)
                    .font(.system(size: 14, weight: .semibold))
                Text(model.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let progress = model.progress {
                    progressTrack(progress)
                        .padding(.top, 4)
                        .accessibilityValue("\(Int((progress * 100).rounded()))%")
                }

                if case .succeeded = vm.appStatus {
                    successActions
                }
            }

            Spacer(minLength: DesignTokens.Spacing.sm)

            if let fix = model.fix {
                fixButton(fix)
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, 14)
        .frame(minHeight: 68)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                .fill(DesignTokens.Colors.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.09), tint.opacity(0.03)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                .stroke(tint.opacity(0.28), lineWidth: 1)
        )
        .shadow(color: DesignTokens.Colors.cardShadow.opacity(0.04), radius: 8, x: 0, y: 2)
    }

    private func progressTrack(_ value: Double) -> some View {
        let clamped = min(max(value, 0), 1)
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(0.15))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [DesignTokens.Colors.accent, DesignTokens.Colors.info],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(geo.size.width * clamped, clamped > 0 ? 8 : 0))
                    .animation(.easeInOut(duration: 0.2), value: clamped)
            }
        }
        .frame(height: 6)
    }

    /// 成功态的低优先级动作。
    private var successActions: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Button {
                vm.revealExternalData()
            } label: {
                Label("在 Finder 中显示", systemImage: "folder")
            }
            Button {
                vm.copyMigrationReport()
            } label: {
                Label("复制报告", systemImage: "doc.on.doc")
            }
            Button("完成") { vm.dismissOutcome() }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.Colors.accent)
        }
        .controlSize(.small)
        .padding(.top, 4)
    }

    @ViewBuilder
    private func fixButton(_ fix: FixAction) -> some View {
        switch fix {
        case .chooseDestination:
            Button("选择位置…") { vm.chooseTarget() }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.Colors.accent)
                .controlSize(.regular)
        case .openFullDiskAccess:
            Button("打开系统设置") { PermissionHelper.openFullDiskAccess() }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.Colors.warning)
                .controlSize(.regular)
        case .openOfficialDownload:
            Button("打开微信官网") {
                NSWorkspace.shared.open(WeChatDetector.officialDownloadURL)
            }
            .buttonStyle(.borderedProminent)
            .tint(DesignTokens.Colors.accent)
            .controlSize(.regular)
        case .retryMigration:
            Button("重试") { vm.requestMigration() }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.Colors.danger)
                .controlSize(.regular)
        }
    }
}
