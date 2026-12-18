import SwiftUI

struct EmptyImportView: View {
    @EnvironmentObject var store: ScheduleStore
    let onImportTap: () -> Void
    let onCloudTap: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer()

                Image(systemName: "tablecells.badge.ellipsis")
                    .font(.system(size: 62))
                    .foregroundStyle(.tint)

                VStack(spacing: 8) {
                    Text("橙月 · 档期统计")
                        .font(.title.weight(.bold))
                    Text("支持对接腾讯文档在线表格与本地 Excel/CSV\n模糊一句话快录自动写入云文档，实时统计营收与尾款")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)

                VStack(spacing: 12) {
                    Button(action: onCloudTap) {
                        Label("连接腾讯文档在线表格", systemImage: "icloud.and.arrow.down.fill")
                            .font(.headline)
                            .foregroundStyle(Color(.systemBackground))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button(action: onImportTap) {
                        Label("从本机文件导入表格 (.xlsx / .csv)", systemImage: "folder.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.bordered)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button {
                        store.loadDemoData()
                    } label: {
                        Label("先用演示数据体验（含模糊快录）", systemImage: "sparkles")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                }
                .padding(.horizontal, 32)

                VStack(alignment: .leading, spacing: 6) {
                    Label("也支持在微信 / 文件 App 中直接打开表格", systemImage: "square.and.arrow.up")
                    Text("点击表格右上角「···」→「用其他应用打开」→ 选择「档期统计」即可自动导入。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .font(.caption.weight(.medium))
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 24)

                Spacer()
            }
            .background(Color(.systemGroupedBackground))
        }
    }
}
