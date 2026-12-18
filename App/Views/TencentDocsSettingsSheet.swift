import SwiftUI
import ScheduleCore

struct TencentDocsSettingsSheet: View {
    @EnvironmentObject var store: ScheduleStore
    @Environment(\.dismiss) var dismiss

    @State private var clientId: String = ""
    @State private var clientSecret: String = ""
    @State private var accessToken: String = ""
    @State private var refreshToken: String = ""
    @State private var openId: String = ""
    @State private var documentInput: String = ""
    @State private var displayTitle: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("表格名称（如 2027档期）", text: $displayTitle)
                    TextField("粘贴腾讯文档表格链接或 FileID", text: $documentInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("绑定腾讯文档表格")
                } footer: {
                    Text("支持直接粘贴腾讯文档分享链接（如 https://docs.qq.com/sheet/Dxxx），App 会自动调用接口转换为 FileID。")
                }

                Section {
                    TextField("Client-Id（应用 ID）", text: $clientId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Client-Secret（选填，用于自动续期）", text: $clientSecret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Open-Id（用户 OpenID）", text: $openId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Access-Token（用户访问令牌）", text: $accessToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Refresh-Token（选填，1年自动续期）", text: $refreshToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("腾讯文档开放平台授权凭证")
                } footer: {
                    Text("凭证仅保存在本机设备中，用于请求腾讯文档官方 OpenAPI v3 读写你授权的在线表格。")
                }

                Section {
                    Button {
                        saveAndSync()
                    } label: {
                        HStack {
                            Spacer()
                            if store.isSyncingCloud {
                                ProgressView()
                                    .padding(.trailing, 6)
                                Text("正在连接并同步数据...")
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath.icloud.fill")
                                Text("保存并同步腾讯文档数据")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .disabled(store.isSyncingCloud || !isFormValid)
                }

                Section("如何获取授权凭证？") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. 登录腾讯文档开放平台（docs.qq.com/open）创建应用，申请表格读写权限（scope.sheet / scope.drive.readonly），获取 Client-Id 和 Client-Secret。")
                        Text("2. 完成 OAuth2 授权后获取当前账号的 Access-Token 与 Open-Id。")
                        Text("3. 复制你的 2027档期 在线表格链接粘贴到上方，点「保存并同步」即可。")
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
            }
            .navigationTitle("腾讯文档对接设置")
            .navigationBarTitleDisplayMode(.inline)
            .keyboardDismissible()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                clientId = store.tencentConfig.clientId
                clientSecret = store.tencentConfig.clientSecret
                accessToken = store.tencentConfig.accessToken
                refreshToken = store.tencentConfig.refreshToken
                openId = store.tencentConfig.openId
                documentInput = store.tencentConfig.documentInput.isEmpty ? store.tencentConfig.resolvedFileId : store.tencentConfig.documentInput
                displayTitle = store.tencentConfig.displayTitle
            }
        }
    }

    private var isFormValid: Bool {
        !clientId.trimmingCharacters(in: .whitespaces).isEmpty
            && !accessToken.trimmingCharacters(in: .whitespaces).isEmpty
            && !openId.trimmingCharacters(in: .whitespaces).isEmpty
            && !documentInput.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func saveAndSync() {
        let cfg = TencentDocsConfig(
            clientId: clientId.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines),
            accessToken: accessToken.trimmingCharacters(in: .whitespacesAndNewlines),
            refreshToken: refreshToken.trimmingCharacters(in: .whitespacesAndNewlines),
            openId: openId.trimmingCharacters(in: .whitespacesAndNewlines),
            documentInput: documentInput.trimmingCharacters(in: .whitespacesAndNewlines),
            resolvedFileId: "",
            displayTitle: displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "腾讯文档档期表"
                : displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        store.saveTencentConfig(cfg)
        Task {
            await store.syncFromTencentDocs(silentOnError: false)
            if store.errorMessage == nil {
                dismiss()
            }
        }
    }
}
