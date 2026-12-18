import SwiftUI

struct EmptyImportView: View {
    @EnvironmentObject var store: ScheduleStore
    let onImportTap: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                Image(systemName: "tablecells.badge.ellipsis")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)

                VStack(spacing: 8) {
                    Text("档期自动统计")
                        .font(.title.weight(.bold))
                    Text("丢入 2027档期.xlsx 或 CSV 表格\n自动统计各月营收、摄影师/化妆师接单与异常尾款")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)

                VStack(spacing: 12) {
                    Button(action: onImportTap) {
                        Label("从文件导入表格 (.xlsx / .csv)", systemImage: "folder.badge.plus")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button {
                        store.loadDemoData()
                    } label: {
                        Label("先用演示数据体验", systemImage: "sparkles")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
