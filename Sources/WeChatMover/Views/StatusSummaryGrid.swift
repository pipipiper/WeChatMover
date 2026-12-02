import SwiftUI
import AppKit

/// 三张摘要卡片：微信数据 / 目标磁盘 / 安全检查。
/// 窄窗口时由 ViewThatFits 自动从三列退化为单列。
struct StatusSummaryGrid: View {
    @EnvironmentObject var vm: AppViewModel
    @State private var showSafetyDetails = false
    @State private var safetyHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DesignTokens.Spacing.sm) { cards }
                VStack(spacing: DesignTokens.Spacing.sm) { cards }
            }

            if showSafetyDetails {
                safetyDetails
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .top)),
                        removal: .opacity
                    ))
            }
        }
    }

    @ViewBuilder
    private var cards: some View {
        ForEach(vm.summaryCards) { card in
            if card.id == "safety" {
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        showSafetyDetails.toggle()
                    }
                } label: {
                    StatusCard(
                        model: card,
                        hovered: safetyHovered,
                        expandIndicator: showSafetyDetails
                    )
                }
                .buttonStyle(.plain)
                .onHover { safetyHovered = $0 }
                .help(showSafetyDetails ? "点击收起安全检查详情" : "点击展开安全检查与重签名详情")
            } else {
                StatusCard(model: card)
            }
        }
    }

    /// 安全检查卡片点开的技术详情：分组行 + 状态胶囊 + 重签名快捷操作。
    private var safetyDetails: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("安全检查详情", systemImage: "shield.lefthalf.filled")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if vm.wechat.signature == nil && vm.wechat.isInstalled {
                    Button("检测签名") { vm.checkSignatureNow() }
                        .controlSize(.small)
                }
                if vm.wechat.isInstalled {
                    Button {
                        vm.resignWeChat()
                    } label: {
                        Label("重新签名微信", systemImage: "signature")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DesignTokens.Colors.accent)
                    .controlSize(.small)
                    .disabled(vm.isBusy || vm.isResigning)
                    .help("微信或 macOS 更新后微信无法打开时，点此重新签名修复")
                }
            }
            .padding(.bottom, DesignTokens.Spacing.sm)

            Divider()

            VStack(spacing: 0) {
                detailRow("微信来源") {
                    StatusPill(
                        text: Copywriting.sourceName(isAppStoreVersion: vm.wechat.isAppStoreVersion),
                        tone: vm.wechat.isAppStoreVersion ? .danger : .success
                    )
                }
                Divider().padding(.leading, 4)
                detailRow("微信版本") {
                    Text(vm.wechat.version ?? "未安装")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                }
                Divider().padding(.leading, 4)
                detailRow("应用签名") {
                    StatusPill(
                        text: vm.signatureDisplayText,
                        tone: signatureTone
                    )
                }
                Divider().padding(.leading, 4)
                detailRow("目标磁盘格式") {
                    Text(vm.targetFSType?.uppercased() ?? "未选择")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                }
                Divider().padding(.leading, 4)
                detailRow("内置盘剩余") {
                    Text(vm.homeFreeSpace.map(DiskProbe.formatBytes) ?? "—")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                }
            }

            if !vm.safetyIssues.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(vm.safetyIssues, id: \.self) { issue in
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.Colors.warning)
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.sm)
                .padding(.vertical, DesignTokens.Spacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                        .fill(DesignTokens.Colors.warning.opacity(0.09))
                )
                .padding(.top, DesignTokens.Spacing.sm)
            }
        }
        .cardStyle()
    }

    private var signatureTone: StatusTone {
        switch vm.wechat.signature {
        case .some(.adhoc): return .success
        case .some(.validOfficial): return vm.migratedItems.isEmpty ? .neutral : .warning
        case .some(.broken): return .danger
        case .none: return .neutral
        }
    }

    private func detailRow<Content: View>(_ title: String, @ViewBuilder trailing: () -> Content) -> some View {
        HStack {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            trailing()
        }
        .padding(.vertical, 8)
    }
}

/// 单张摘要卡片：等高、带柔光图标底托、大号等宽数字与可选展开指示器。
struct StatusCard: View {
    let model: StatusCardModel
    var hovered: Bool = false
    var expandIndicator: Bool? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(alignment: .center) {
                HStack(spacing: 5) {
                    Text(model.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    if let expanded = expandIndicator {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                }
                Spacer()
                icon
            }

            Spacer(minLength: 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(model.value)
                    .font(.system(size: 20, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text(model.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        .cardStyle(padding: 15, hovered: hovered)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        if model.customIcon == .weChatApp {
            Image(nsImage: NSWorkspace.shared.icon(forFile: CodeSigner.wechatAppPath))
                .resizable()
                .frame(width: 30, height: 30)
                .shadow(color: .black.opacity(0.08), radius: 3, x: 0, y: 1)
        } else {
            IconBadge(
                symbol: model.symbol,
                color: iconColor,
                size: 32,
                iconFont: .system(size: 14, weight: .semibold)
            )
        }
    }

    private var iconColor: Color {
        if model.iconUsesAccent, model.tone == .neutral || model.tone == .info {
            return DesignTokens.Colors.accent
        }
        return DesignTokens.toneColor(model.tone)
    }
}
