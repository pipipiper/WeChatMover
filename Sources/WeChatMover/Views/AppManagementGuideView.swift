import SwiftUI
import AppKit

/// 重签名受阻指引：
/// - appManagementDenied：TCC「App 管理」未授权，codesign 报 Operation not permitted；
/// - notWritable：/Applications/WeChat.app 当前用户不可写，引导在终端执行 sudo 兜底命令。
struct AppManagementGuideView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                IconBadge(
                    symbol: vm.resignGuideReason == .notWritable ? "terminal.fill" : "lock.shield.fill",
                    color: DesignTokens.Colors.warning,
                    size: 40,
                    iconFont: .system(size: 18, weight: .semibold)
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.resignGuideReason == .notWritable ? "需要在终端手动重签名" : "需要「App 管理」权限")
                        .font(.headline)
                    Text(vm.resignGuideReason == .notWritable
                         ? "/Applications/WeChat.app 当前用户无写入权限"
                         : "授权 WeChatMover 修改其他 App 签名（只需一次）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if vm.resignGuideReason == .notWritable {
                Text("/Applications/WeChat.app 的所有者不是当前用户，WeChatMover 无法直接重签名。请在「终端」App 里执行以下命令：")
                    .font(.callout)
                commandBlock
            } else {
                Text("重签名由 WeChatMover 直接执行（无需管理员密码），但 macOS 要求显式允许它修改其他 App，否则会被系统拒绝（Operation not permitted）：")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 10) {
                    step(1, "点击下方按钮，打开 系统设置 → 隐私与安全性 → App 管理")
                    step(2, "打开 WeChatMover 的开关（如已存在但失效，请先点「−」移除再点「+」重新添加）")
                    step(3, "回到这里点「重试重签名」")
                }
                .padding(DesignTokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                        .fill(DesignTokens.Colors.surfaceSubtle)
                )

                Button {
                    PermissionHelper.openAppManagement()
                } label: {
                    Label("打开「App 管理」设置", systemImage: "gearshape.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.Colors.accent)

                Divider()

                Text("兜底方案：在「终端」App 里执行以下命令（终端通常已有该权限）：")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                commandBlock
            }

            HStack {
                Button("以后再说") { dismiss() }
                Spacer()
                if vm.resignGuideReason != .notWritable {
                    Button("重试重签名") {
                        dismiss()
                        vm.resignWeChat()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DesignTokens.Colors.accent)
                    .disabled(vm.isResigning)
                }
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(DesignTokens.Colors.accent))
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var commandBlock: some View {
        HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
            Text(CodeSigner.terminalCommand)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(CodeSigner.terminalCommand, forType: .string)
                copied = true
            } label: {
                Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                .fill(DesignTokens.Colors.surfaceSubtle)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                .stroke(DesignTokens.Colors.border, lineWidth: 1)
        )
    }
}
