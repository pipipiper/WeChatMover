import SwiftUI

/// 迁移后「权限重新授权」图文指引。
/// 重签名后系统里旧的微信权限记录会失效，需要「先移除、再重新添加」。
struct GuideView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                IconBadge(
                    symbol: "checkmark.shield.fill",
                    color: DesignTokens.Colors.accent,
                    size: 40,
                    iconFont: .system(size: 18, weight: .semibold)
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("迁移完成，还需重新授权")
                        .font(.headline)
                    Text("重签名后需在系统设置里先移除旧记录、再重新添加微信")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                step(1, "打开 系统设置 → 隐私与安全性 → 屏幕录制（微信的截图功能需要它）")
                step(2, "在列表中选中「微信」，点列表下方的「−」按钮将其移除")
                step(3, "再点「+」按钮，在应用程序文件夹中重新选中「微信」添加回来")
                step(4, "对「麦克风」重复同样的移除再添加（语音/视频通话需要它）")
                step(5, "若通知不显示消息预览，请前往 系统设置 → 通知 → 微信 确认通知与预览已开启")
                step(6, "完全退出微信（⌘Q）再重新打开，权限才会生效")
            }
            .padding(DesignTokens.Spacing.md)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    .fill(DesignTokens.Colors.surfaceSubtle)
            )

            HStack(spacing: 10) {
                Button {
                    PermissionHelper.openScreenRecording()
                } label: {
                    Label("打开屏幕录制设置", systemImage: "rectangle.dashed.badge.record")
                }
                Button {
                    PermissionHelper.openMicrophone()
                } label: {
                    Label("打开麦克风设置", systemImage: "mic.fill")
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(DesignTokens.Colors.info)
                Text("外置盘未连接时请不要启动微信，否则微信会在原位新建空数据目录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("知道了") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(DesignTokens.Colors.accent)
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
}
