import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var session: TradingSession
    @Environment(\.dismiss) private var dismiss

    @State private var apiKey: String = ""
    @State private var apiSecret: String = ""
    @State private var useTestnet = false
    @State private var alertText = ""
    @State private var showAlert = false

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Label(useTestnet ? "Gate 模拟盘" : "Gate 实盘", systemImage: "lock.shield.fill")
                        .font(.headline).foregroundStyle(AppTheme.accentTint)
                    SecureField("API Key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API Secret", text: $apiSecret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("使用模拟盘 Testnet", isOn: $useTestnet)
                }

                Section {
                    Button(action: save) {
                        Label("保存并连接", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)

                    if session.hasCredentials {
                        Button("清除密钥", role: .destructive) {
                            session.clearCredentials()
                            apiKey = ""
                            apiSecret = ""
                            dismiss()
                        }
                    }
                }

                Section {
                    Text("密钥仅保存在本机 Keychain，不会上传。请使用仅开通合约交易权限的 API。")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.bgTop.ignoresSafeArea())
            .tint(AppTheme.accentTint)
            .navigationTitle("连接设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if let c = session.credentials {
                    apiKey = c.apiKey
                    apiSecret = c.apiSecret
                    useTestnet = c.useTestnet
                }
            }
            .alert("提示", isPresented: $showAlert) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(alertText)
            }
        }
    }

    private func save() {
        let creds = GateCredentials(
            apiKey: apiKey,
            apiSecret: apiSecret,
            useTestnet: useTestnet
        )
        guard creds.isReady else {
            alertText = "请填写完整的 API Key 与 Secret"
            showAlert = true
            return
        }
        do {
            try session.saveCredentials(creds)
            dismiss()
        } catch {
            alertText = error.localizedDescription
            showAlert = true
        }
    }
}
