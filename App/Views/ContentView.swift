import SwiftUI
import ScheduleCore

struct ContentView: View {
    @EnvironmentObject var store: ScheduleStore
    @State private var showFileImporter = false
    @State private var showRecentFilesSheet = false

    var body: some View {
        ZStack(alignment: .bottom) {
            if store.workbook == nil {
                EmptyImportView(onImportTap: { showFileImporter = true })
            } else {
                TabView(selection: $store.selectedTab) {
                    OverviewTabView(
                        onImportTap: { showFileImporter = true },
                        onRecentTap: { showRecentFilesSheet = true }
                    )
                    .tabItem {
                        Label("总览", systemImage: "chart.pie.fill")
                    }
                    .tag(0)

                    StaffTabView()
                        .tabItem {
                            Label("人员", systemImage: "person.2.fill")
                        }
                        .tag(1)

                    FilterTabView()
                        .tabItem {
                            Label("筛选", systemImage: "line.3.horizontal.decrease.circle.fill")
                        }
                        .tag(2)

                    AnomalyTabView()
                        .tabItem {
                            Label("异常", systemImage: "exclamationmark.triangle.fill")
                        }
                        .badge(store.allAnomalies.count)
                        .tag(3)
                }
            }

            if let toast = store.toastMessage {
                ToastBanner(message: toast)
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: ScheduleStore.supportedTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    store.importFile(from: url)
                }
            case .failure(let error):
                store.errorMessage = error.localizedDescription
            }
        }
        .alert("导入失败", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .sheet(isPresented: $showRecentFilesSheet) {
            RecentFilesSheet(onImportTap: {
                showRecentFilesSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    showFileImporter = true
                }
            })
        }
    }
}

private struct RecentFilesSheet: View {
    @EnvironmentObject var store: ScheduleStore
    @Environment(\.dismiss) var dismiss
    let onImportTap: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onImportTap()
                    } label: {
                        Label("导入新的 .xlsx / .csv 表格", systemImage: "doc.badge.plus")
                    }
                    Button {
                        store.loadDemoData()
                        dismiss()
                    } label: {
                        Label("加载演示档期数据", systemImage: "sparkles")
                    }
                }

                if !store.recentFiles.isEmpty {
                    Section("已导入的历史表格") {
                        ForEach(store.recentFiles, id: \.self) { url in
                            Button {
                                store.loadLocalFile(url)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "tablecells")
                                        .foregroundColor(.accentColor)
                                    Text(url.lastPathComponent)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    if store.workbook?.fileName == url.lastPathComponent {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.accentColor)
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                store.deleteRecentFile(store.recentFiles[idx])
                            }
                        }
                    }
                }
            }
            .navigationTitle("切换档期表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
