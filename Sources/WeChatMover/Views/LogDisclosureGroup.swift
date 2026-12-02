import SwiftUI

/// 详细信息与日志控制台：整张可折叠卡片，折叠态显示日志计数胶囊与最新一条摘要，
/// 展开态提供带复制/导出/清空工具栏的等宽日志面板。
struct LogDisclosureGroup: View {
    @EnvironmentObject var vm: AppViewModel
    @State private var expanded = false
    @State private var headerHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 14)

                    Image(systemName: "terminal")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)

                    Text("运行日志")
                        .font(.callout.weight(.semibold))

                    if !vm.logs.isEmpty {
                        StatusPill(text: "\(vm.logs.count)", tone: .neutral)
                    }

                    if !expanded, let last = vm.logs.last {
                        let parsed = LogPresentation.parse(last)
                        Spacer(minLength: 12)
                        HStack(spacing: 5) {
                            Image(systemName: parsed.symbol)
                                .font(.caption2)
                                .foregroundStyle(DesignTokens.toneColor(parsed.tone))
                            Text(parsed.text.replacingOccurrences(of: "\n", with: " · "))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } else {
                        Spacer()
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { headerHovered = $0 }

            if expanded {
                Divider()
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Button {
                            vm.copyLogs()
                        } label: {
                            Label("复制日志", systemImage: "doc.on.doc")
                        }
                        Button {
                            vm.exportLogs()
                        } label: {
                            Label("导出…", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            vm.clearLogs()
                        } label: {
                            Label("清空显示", systemImage: "trash")
                        }
                        Spacer()
                    }
                    .controlSize(.small)

                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                if vm.logs.isEmpty {
                                    Text("暂无日志记录")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                        .padding(.vertical, 28)
                                } else {
                                    ForEach(Array(vm.logs.enumerated()), id: \.offset) { index, line in
                                        LogLineView(model: LogPresentation.parse(line))
                                            .id(index)
                                    }
                                }
                            }
                            .padding(DesignTokens.Spacing.sm)
                        }
                        .frame(minHeight: 160, maxHeight: 230)
                        .background(
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                                .fill(DesignTokens.Colors.surfaceSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                                .stroke(DesignTokens.Colors.border.opacity(0.7), lineWidth: 1)
                        )
                        .onChange(of: vm.logs.count) { _ in
                            if let last = vm.logs.indices.last {
                                proxy.scrollTo(last, anchor: .bottom)
                            }
                        }
                    }
                }
                .padding(DesignTokens.Spacing.md)
            }
        }
        .cardStyle(padding: 0, hovered: headerHovered && !expanded)
    }
}

private struct LogLineView: View {
    let model: LogLineModel

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: model.symbol)
                .font(.system(size: 11))
                .foregroundStyle(DesignTokens.toneColor(model.tone))
                .frame(width: 14, height: 16)
            Text(model.text)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11.5, design: .monospaced))
    }
}
