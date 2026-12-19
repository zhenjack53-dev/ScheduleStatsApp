import SwiftUI
import UIKit
import ScheduleCore

struct AIAssistantSheet: View {
    @EnvironmentObject var store: ScheduleStore
    @Environment(\.dismiss) var dismiss
    @State private var inputText: String = ""
    @State private var showSettings: Bool = false

    private let quickPrompts: [String] = [
        "汇总今天和明天的全部排班安排",
        "列出所有未结清尾款的客人及总金额",
        "生成本月的经营简报和排班建议",
        "帮我写一段温柔专业的明日拍摄提醒话术"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !store.aiConfig.isConfigured {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                        Text("尚未配置大模型 API Key，点右上角「配置」即可开启。")
                            .font(.caption)
                        Spacer()
                        Button("去配置") { showSettings = true }
                            .font(.caption.weight(.semibold))
                    }
                    .padding(12)
                    .background(Color(.secondarySystemBackground))
                }

                // 快捷提问芯片
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickPrompts, id: \.self) { prompt in
                            Button {
                                send(prompt)
                            } label: {
                                Text(prompt)
                                    .font(.caption)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color(.secondarySystemBackground))
                                    .foregroundColor(.primary)
                                    .clipShape(Capsule())
                            }
                            .disabled(store.isAISending)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                Divider()

                // 聊天消息列表
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            if store.aiMessages.isEmpty {
                                VStack(spacing: 8) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 32))
                                        .foregroundColor(.secondary)
                                    Text("直接提问排班、空档、未结清尾款，或让 AI 帮你写微信提醒话术")
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                        .multilineTextAlignment(.center)
                                }
                                .padding(.top, 48)
                                .padding(.horizontal, 28)
                            }

                            ForEach(store.aiMessages) { msg in
                                chatBubble(msg)
                                    .id(msg.id)
                            }

                            if store.isAISending {
                                HStack {
                                    ProgressView()
                                        .scaleEffect(0.85)
                                    Text("思考中...")
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                    Spacer()
                                }
                                .padding(.horizontal, 16)
                                .id("loading")
                            }
                        }
                        .padding(14)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: store.aiMessages.count) { _ in
                        if let last = store.aiMessages.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }

                Divider()

                // 底部输入框
                HStack(spacing: 10) {
                    TextField("例如：这周六谁有空？", text: $inputText)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit { send(inputText) }
                        .disabled(store.isAISending)

                    Button {
                        send(inputText)
                    } label: {
                        Text("发送")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.accentColor)
                            .foregroundColor(Color(.systemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .disabled(store.isAISending || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.systemBackground))
            }
            .navigationTitle("橙月 AI 助理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !store.aiMessages.isEmpty {
                        Button("清空") { store.clearAIChat() }
                    }
                    Button("配置") { showSettings = true }
                }
            }
            .sheet(isPresented: $showSettings) {
                AISettingsSheet()
            }
        }
    }

    @ViewBuilder
    private func chatBubble(_ msg: AIChatMessage) -> some View {
        let isUser = msg.role == "user"
        HStack {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
                Text(msg.content)
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .foregroundColor(isUser ? Color(.systemBackground) : .primary)
                if !isUser {
                    Button {
                        UIPasteboard.general.string = msg.content
                        store.showToast("已复制 AI 回复")
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(12)
            .background(isUser ? Color.accentColor : Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            if !isUser { Spacer(minLength: 24) }
        }
    }

    private func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        inputText = ""
        Task { await store.sendAIChat(q) }
    }
}

struct AISettingsSheet: View {
    @EnvironmentObject var store: ScheduleStore
    @Environment(\.dismiss) var dismiss
    @State private var draft: AIConfig = AIConfig()
    @State private var testing: Bool = false
    @State private var testStatus: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section("一键选择模型厂商") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(AIProviderPreset.allCases) { preset in
                                let active = draft.provider == preset.rawValue
                                Button {
                                    draft.provider = preset.rawValue
                                    if preset != .custom {
                                        draft.baseURL = preset.defaultBaseURL
                                        draft.model = preset.defaultModel
                                    }
                                } label: {
                                    Text(preset.title)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(active ? Color.accentColor : Color(.secondarySystemBackground))
                                        .foregroundColor(active ? Color(.systemBackground) : .primary)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("接口配置（仅存本机）") {
                    TextField("API 地址（如 https://open.bigmodel.cn/api/paas/v4）", text: $draft.baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("模型名称（如 glm-4-flash / deepseek-chat）", text: $draft.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("粘贴完整 API Key", text: $draft.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Button {
                        testing = true
                        testStatus = nil
                        Task {
                            let res = await store.testAIConnection(config: draft)
                            testing = false
                            switch res {
                            case .success(let reply):
                                testStatus = "连接成功：\(reply)"
                            case .failure(let err):
                                testStatus = "连接失败：\(err.localizedDescription)"
                            }
                        }
                    } label: {
                        HStack {
                            if testing { ProgressView().scaleEffect(0.85) }
                            Text(testing ? "正在测试连接..." : "测试连接")
                        }
                    }
                    .disabled(testing)

                    if let status = testStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundColor(status.hasPrefix("连接成功") ? .green : .red)
                    }
                } footer: {
                    Text("推荐使用「智谱（免费）」，文字对话使用 glm-4-flash，聊天截图识别自动调用永久免费的 glm-4v-flash，无需充值即可使用。")
                }
            }
            .navigationTitle("AI 大模型设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        store.saveAIConfig(draft)
                        store.showToast("AI 配置已保存")
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                draft = store.aiConfig
            }
        }
    }
}
