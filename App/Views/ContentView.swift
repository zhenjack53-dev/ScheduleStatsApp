import SwiftUI
import ScheduleCore

struct ContentView: View {
    @EnvironmentObject var store: ScheduleStore
    @State private var showDocumentPicker = false
    @State private var showRecentFilesSheet = false
    @State private var showCloudSettings = false
    @State private var showAIAssistant = false
    @State private var showAISettings = false

    var body: some View {
        ZStack(alignment: .bottom) {
            if store.workbook == nil {
                EmptyImportView(
                    onImportTap: { showDocumentPicker = true },
                    onCloudTap: { showCloudSettings = true }
                )
            } else {
                TabView(selection: $store.selectedTab) {
                    OverviewTabView(
                        onImportTap: { showDocumentPicker = true },
                        onRecentTap: { showRecentFilesSheet = true },
                        onCloudSettingsTap: { showCloudSettings = true },
                        onAIAssistantTap: { showAIAssistant = true },
                        onAISettingsTap: { showAISettings = true }
                    )
                    .tabItem {
                        Label("总览", systemImage: "chart.pie.fill")
                    }
                    .tag(0)

                    QuickAddTabView(
                        onOpenCloudSettings: { showCloudSettings = true },
                        onOpenAIAssistant: { showAIAssistant = true },
                        onOpenAISettings: { showAISettings = true }
                    )
                        .tabItem {
                            Label("快录", systemImage: "plus.circle.fill")
                        }
                        .tag(1)

                    StaffTabView()
                        .tabItem {
                            Label("人员", systemImage: "person.2.fill")
                        }
                        .tag(2)

                    FilterTabView()
                        .tabItem {
                            Label("筛选", systemImage: "line.3.horizontal.decrease.circle.fill")
                        }
                        .tag(3)

                    AnomalyTabView()
                        .tabItem {
                            Label("异常", systemImage: "exclamationmark.triangle.fill")
                        }
                        .badge(store.allAnomalies.count)
                        .tag(4)
                }
            }

            if let toast = store.toastMessage {
                ToastBanner(message: toast)
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showDocumentPicker) {
            DocumentPicker { url in
                store.importFile(from: url)
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showCloudSettings) {
            TencentDocsSettingsSheet()
        }
        .sheet(isPresented: $showAIAssistant) {
            AIAssistantSheet()
        }
        .sheet(isPresented: $showAISettings) {
            AISettingsSheet()
        }
        .sheet(isPresented: $showRecentFilesSheet) {
            RecentFilesSheet(
                onImportTap: {
                    showRecentFilesSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showDocumentPicker = true
                    }
                },
                onCloudTap: {
                    showRecentFilesSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showCloudSettings = true
                    }
                }
            )
        }
        .alert("提示", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }
}

private struct RecentFilesSheet: View {
    @EnvironmentObject var store: ScheduleStore
    @Environment(\.dismiss) var dismiss
    let onImportTap: () -> Void
    let onCloudTap: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("腾讯文档云端数据源") {
                    Button {
                        onCloudTap()
                    } label: {
                        Label(
                            store.tencentConfig.isConfigured ? "腾讯文档设置（已绑定）" : "绑定腾讯文档在线表格",
                            systemImage: "icloud.and.arrow.down"
                        )
                    }

                    if store.tencentConfig.isConfigured {
                        Button {
                            dismiss()
                            Task {
                                await store.syncFromTencentDocs(silentOnError: false)
                            }
                        } label: {
                            Label("立即从腾讯文档同步最新数据", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                }

                Section("本地表格") {
                    Button {
                        onImportTap()
                    } label: {
                        Label("从本机文件导入 .xlsx / .csv", systemImage: "doc.badge.plus")
                    }
                    Button {
                        store.loadDemoData()
                        dismiss()
                    } label: {
                        Label("加载演示档期数据", systemImage: "sparkles")
                    }
                }

                if !store.recentFiles.isEmpty {
                    Section("已导入的历史本地表格") {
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
                                    if !store.isUsingCloudSource && store.workbook?.fileName == url.lastPathComponent {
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
            .navigationTitle("切换数据源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
