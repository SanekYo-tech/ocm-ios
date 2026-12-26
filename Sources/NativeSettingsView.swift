import SwiftUI
import UIKit
import UserNotifications

struct NativeSettingsView: View {
    @EnvironmentObject var chat: NativeChatStore
    @EnvironmentObject var account: NativeAccountModel
    @AppStorage("ocm.notifications") private var notifications = false
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    var body: some View {
        NavigationStack {
            List {
                Section("Аккаунт") {
                    NavigationLink {
                        AccountView(account: account)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle")
                                .font(.title2)
                                .foregroundStyle(OCTheme.accent)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(account.email ?? "Не выполнен вход")
                                    .font(.subheadline.weight(.medium))
                                Text(account.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(OCTheme.muted)
                            }
                        }
                    }
                }

                Section("Модель") {
                    NavigationLink {
                        ModelPickerView(store: chat, showsCloseButton: false)
                    } label: {
                        HStack {
                            Label("Модель", systemImage: "cpu")
                            Spacer()
                            Text(chat.modelName)
                                .foregroundStyle(OCTheme.muted)
                                .lineLimit(1)
                        }
                    }
                    HStack {
                        Label("Агент", systemImage: "hammer")
                        Spacer()
                        Picker("", selection: Binding(
                            get: { chat.selectedAgent },
                            set: { chat.setAgent($0) }
                        )) {
                            ForEach(chat.agentMenu) { agent in
                                Text(agent.name).tag(agent.name)
                            }
                        }
                        .labelsHidden()
                        .tint(OCTheme.muted)
                    }
                }

                Section("Конфигурация") {
                    NavigationLink {
                        ConfigEditorView()
                    } label: {
                        Label("config.json", systemImage: "curlybraces")
                    }
                    HStack {
                        Label("Рабочая папка", systemImage: "folder")
                        Spacer()
                        Text("На iPhone → OpenCode")
                            .foregroundStyle(OCTheme.muted)
                    }
                }

                Section("Уведомления") {
                    if notificationStatus == .denied {
                        // The toggle cannot grant permission; send the user to the system settings.
                        Button {
                            openSystemSettings()
                        } label: {
                            Label("Уведомления запрещены — открыть Настройки iPhone", systemImage: "bell.slash")
                        }
                    } else {
                        Toggle(isOn: Binding(
                            get: { notifications },
                            set: { value in
                                notifications = value
                                if value { requestNotifications() }
                            }
                        )) {
                            Label("Завершение задач", systemImage: "bell")
                        }
                    }
                }

                Section("Диагностика") {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label("Проверка shell / Python / Git", systemImage: "stethoscope")
                    }
                }

                Section("О приложении") {
                    NavigationLink {
                        AboutView()
                    } label: {
                        Label("OpenCode iOS", systemImage: "info.circle")
                    }
                    Link(destination: URL(string: "https://opencode.ai")!) {
                        Label("opencode.ai", systemImage: "globe")
                    }
                }

                Section {
                    Text("Бесплатные модели OpenCode Zen пробуются автоматически. Если серверная квота исчерпана — войдите в аккаунт или добавьте API-ключ. Git и Python (beta) работают на устройстве.")
                        .font(.caption)
                        .foregroundStyle(OCTheme.muted)
                }
            }
            .scrollContentBackground(.hidden)
            .background(OCTheme.bg)
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(OCTheme.accent)
        .onAppear {
            account.refresh()
            refreshNotificationStatus()
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            UserDefaults.standard.set(granted, forKey: "ocm.notifications")
            Task { @MainActor in
                self.notifications = granted
                self.refreshNotificationStatus()
            }
        }
    }

    private func refreshNotificationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            Task { @MainActor in
                self.notificationStatus = settings.authorizationStatus
            }
        }
    }
}

/// One instance lives on `RootView` and is shared by the chat sheet and Settings;
/// `ZenClient.onAuthEvent` is a single slot, so every extra instance would steal it.
@MainActor
final class NativeAccountModel: ObservableObject {
    @Published var email: String?
    @Published var stage: String = "idle"
    @Published var authURL: String?
    @Published var code: String?
    @Published var error: String?
    @Published var hasKey = false
    private let zen = ZenClient.shared

    init() {
        zen.onAuthEvent = { [weak self] event in
            Task { [weak self] in
                await MainActor.run { self?.handle(event) }
            }
        }
        // Keychain reads set up the securityd connection and are slow: not during the first frame.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    var subtitle: String {
        if let email, !email.isEmpty { return email }
        if hasKey { return "API-ключ" }
        return "Бесплатный режим · вход не требуется"
    }

    func refresh() {
        email = zen.accountEmail
        hasKey = zen.hasKey
    }

    func startLogin() {
        error = nil
        code = nil
        authURL = nil
        stage = "loading"
        zen.startDeviceLogin()
    }

    func cancel() {
        zen.cancelLogin()
        stage = "idle"
    }

    func logout() {
        zen.logout()
        stage = "idle"
        refresh()
        notifyAuthChanged()
    }

    func saveKey(_ value: String) {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        ServerConfig.shared.zenAccess = ""
        ServerConfig.shared.zenRefresh = ""
        ServerConfig.shared.zenEmail = ""
        ServerConfig.shared.zenOrgID = ""
        ServerConfig.shared.zenBase = ""
        ServerConfig.shared.zenKey = key
        refresh()
        error = nil
        notifyAuthChanged()
    }

    /// The selectable models depend on the credential.
    private func notifyAuthChanged() {
        NotificationCenter.default.post(name: .ocmAuthOrConfigChanged, object: self)
    }

    private func handle(_ event: [String: Any]) {
        switch event["stage"] as? String {
        case "url":
            authURL = event["url"] as? String
            code = event["code"] as? String
            stage = "waiting"
            if let authURL, let url = URL(string: authURL) {
                UIApplication.shared.open(url)
            }
        case "done":
            email = event["email"] as? String
            stage = "done"
            refresh()
            error = nil
            notifyAuthChanged()
        case "signed_out", "signedout", "logout":
            stage = "idle"
            refresh()
            notifyAuthChanged()
        case "error":
            error = event["error"] as? String
            stage = "error"
        default:
            break
        }
    }
}

struct AccountView: View {
    @ObservedObject var account: NativeAccountModel
    @State private var key = ""
    @State private var showKey = false
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .title) private var codeSize: CGFloat = 28

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    ZStack {
                        Circle().fill(OCTheme.bg3).frame(width: 52, height: 52)
                        Image(systemName: account.email == nil ? "person" : "person.fill.checkmark")
                            .font(.title2)
                            .foregroundStyle(OCTheme.accent)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.email ?? "Бесплатный режим")
                            .font(.callout.weight(.semibold))
                        Text(account.email == nil ? "Можно войти, чтобы получить личную квоту" : "Квота OpenCode Zen привязана к аккаунту")
                            .font(.caption)
                            .foregroundStyle(OCTheme.muted)
                    }
                }
                .padding(.vertical, 6)
            }

            if account.stage == "waiting" || account.stage == "loading" {
                Section {
                    if let code = account.code {
                        VStack(spacing: 12) {
                            Text("Код входа")
                                .font(.caption)
                                .foregroundStyle(OCTheme.muted)
                            Text(code)
                                .font(.system(size: codeSize, weight: .bold, design: .monospaced))
                                .tracking(3)
                                .foregroundStyle(OCTheme.accent)
                            if let authURL = account.authURL, let url = URL(string: authURL) {
                                Button {
                                    UIApplication.shared.open(url)
                                } label: {
                                    Label("Открыть страницу входа", systemImage: "safari")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(OCTheme.accent)
                            }
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Ожидаем подтверждение в браузере")
                                    .font(.caption)
                                    .foregroundStyle(OCTheme.muted)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    } else {
                        HStack(spacing: 10) {
                            ProgressView().tint(OCTheme.accent)
                            Text("Готовим код входа…").foregroundStyle(OCTheme.muted)
                        }
                    }
                    Button("Отменить", role: .cancel) { account.cancel() }
                }
            } else if account.stage == "done" {
                Section {
                    Label("Вход выполнен", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(OCTheme.green)
                }
            } else {
                Section {
                    Button {
                        account.startLogin()
                    } label: {
                        Label("Войти через Google / GitHub", systemImage: "person.badge.key")
                    }
                    Text("Откроется opencode.ai. Выберите Google или GitHub и подтвердите вход — код уже будет подставлен.")
                        .font(.caption)
                        .foregroundStyle(OCTheme.muted)
                }
                Section("Свой API-ключ OpenCode Console") {
                    if showKey {
                        SecureField("ocp_…", text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Сохранить ключ") {
                            account.saveKey(key)
                            key = ""
                            showKey = false
                        }
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button("Ввести API-ключ") { showKey = true }
                    }
                }
            }

            if let error = account.error {
                Section {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(OCTheme.red)
                }
            }

            if account.email != nil || account.hasKey {
                Section {
                    Button("Выйти", role: .destructive) {
                        account.logout()
                    }
                }
            }

            Section {
                Text("Бесплатные модели работают через анонимный режим OpenCode. Серверная квота может быть исчерпана — это не ошибка приложения. Вход или ключ дают личный лимит.")
                    .font(.caption)
                    .foregroundStyle(OCTheme.muted)
            }
        }
        .scrollContentBackground(.hidden)
        .background(OCTheme.bg)
        .navigationTitle("Аккаунт opencode")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { account.refresh() }
    }
}

struct ConfigEditorView: View {
    @State private var text = ""
    @State private var original = ""
    /// Modification time of config.json as it was loaded or saved.
    @State private var modified: Date?
    @State private var loaded = false
    @State private var error: String?
    @State private var saved = false
    @State private var externallyChanged = false
    @State private var confirmOverwrite = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private static let defaultText = "{\n  \"$schema\": \"https://opencode.ai/config.json\",\n  \"model\": \"opencode/big-pickle\"\n}\n"

    private var changed: Bool { text != original }

    var body: some View {
        ZStack {
            OCTheme.bg.ignoresSafeArea()
            if loaded {
                TextEditor(text: $text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(OCTheme.text)
                    .scrollContentBackground(.hidden)
                    .background(OCTheme.bg)
                    .padding(.horizontal, 10)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } else {
                ProgressView().tint(OCTheme.accent)
            }
        }
        .navigationTitle("config.json")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Сохранить") { save() }
                    .fontWeight(.semibold)
            }
        }
        .alert("Ошибка", isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { error = nil } }
        )) {
            Button("Закрыть", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .alert("Файл изменён извне", isPresented: $externallyChanged) {
            Button("Перезагрузить") { Task { await load() } }
            Button("Оставить мои правки", role: .cancel) {}
        } message: {
            Text("Файл изменён извне — перезагрузить? Несохранённые правки будут потеряны.")
        }
        .confirmationDialog("Сохранить изменения?", isPresented: $confirmOverwrite, titleVisibility: .visible) {
            Button("Перезаписать", role: .destructive) { write() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("config.json изменён извне после того, как он был открыт. Перезапись сотрёт эти изменения.")
        }
        .overlay(alignment: .top) {
            if saved {
                Text("Сохранено")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(OCTheme.green)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassSurface(cornerRadius: 14)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        .interactiveDismissDisabled(changed)
        .task { await load() }
        .onChange(of: scenePhase) { _, phase in
            // The Files app or the agent may have edited config.json in place.
            if phase == .active { checkExternalChange() }
        }
    }

    @MainActor
    private func load() async {
        let target = AgentPaths.userConfigFile
        do {
            let contents = try await EditorFileIO.read(target)
            text = contents.isText ? contents.text : Self.defaultText
            modified = contents.modified
        } catch {
            text = Self.defaultText
            modified = nil
        }
        original = text
        externallyChanged = false
        loaded = true
    }

    private func checkExternalChange() {
        guard loaded else { return }
        if let modified, EditorFileIO.modificationDate(AgentPaths.userConfigFile) != modified {
            externallyChanged = true
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard let data = stripJSONC(text).data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data)) != nil else {
            error = "Неверный JSON"
            return false
        }
        if let modified, EditorFileIO.modificationDate(AgentPaths.userConfigFile) != modified {
            confirmOverwrite = true
            return false
        }
        return write()
    }

    @discardableResult
    private func write() -> Bool {
        do {
            try EditorFileIO.write(text, to: AgentPaths.userConfigFile)
        } catch {
            self.error = error.localizedDescription
            return false
        }
        modified = EditorFileIO.modificationDate(AgentPaths.userConfigFile)
        original = text
        externallyChanged = false
        AgentEngine.shared.reloadConfig()
        // Models, agents and the API key may have changed.
        NotificationCenter.default.post(name: .ocmAuthOrConfigChanged, object: nil)
        saved = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { saved = false }
        return true
    }
}

struct DiagnosticsView: View {
    @State private var output = ""
    @State private var busy = false

    private var requestInfo: String {
        let zen = ZenClient.shared
        let mode: String
        if zen.isLoggedIn { mode = "аккаунт OpenCode" }
        else if zen.hasKey { mode = "API-ключ" }
        else { mode = "анонимный public" }
        return "Модельных запросов с запуска: \(zen.modelRequestCount)\nРежим: \(mode)\nПоследний: \(zen.lastRequestInfo)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Проверка локального окружения. Python загружается динамически: если рантайм не подходит устройству, вы получите ошибку, а не вылет.")
                    .font(.caption)
                    .foregroundStyle(OCTheme.muted)

                Text(requestInfo)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(OCTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(OCTheme.bg2, in: RoundedRectangle(cornerRadius: 10))

                VStack(spacing: 8) {
                    diagButton("Проверить бесплатный доступ (1 запрос)", command: "__probe__")
                    diagButton("Shell: pwd + ls", command: "pwd; echo ---; ls -la")
                    diagButton("Python: 6 × 7 (beta)", command: "python3 -c \"print(6*7)\"")
                    diagButton("Python: версия (beta)", command: "python3 -c \"import sys; print(sys.version)\"")
                    diagButton("Git: --version", command: "git --version")
                }

                if busy {
                    HStack(spacing: 8) {
                        ProgressView().tint(OCTheme.accent)
                        Text("Выполняется…").foregroundStyle(OCTheme.muted)
                    }
                }

                Text(output.isEmpty ? "Результат появится здесь" : output)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(OCTheme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(OCTheme.code, in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(14)
        }
        .background(OCTheme.bg)
        .navigationTitle("Диагностика")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func diagButton(_ title: String, command: String) -> some View {
        Button {
            run(command)
        } label: {
            HStack {
                Text(title)
                    .font(.footnote.weight(.medium))
                Spacer()
                Image(systemName: "play.fill")
                    .font(.caption2)
                    .foregroundStyle(OCTheme.accent)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(OCTheme.text)
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .background(OCTheme.bg2, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(OCTheme.line, lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private func run(_ command: String) {
        guard !busy else { return }
        busy = true
        if command == "__probe__" {
            output += "\n> проверка OpenCode Zen (реальный запрос, 1 токен)\n"
            Task {
                let result = await ZenClient.shared.probeFreeAccess()
                await MainActor.run {
                    output += result + "\n"
                    busy = false
                }
            }
            return
        }
        output += "\n$ \(command)\n"
        Task.detached(priority: .userInitiated) {
            let result = await ShellRunner.shared.run(command, cwd: AgentPaths.workspace.path, timeout: 60)
            await MainActor.run {
                output += result.output
                if !result.output.hasSuffix("\n") { output += "\n" }
                if result.code != 0 { output += "[код \(result.code)]\n" }
                busy = false
            }
        }
    }
}

struct AboutView: View {
    /// Bundled by the build; nil when the resource is missing.
    private static let licenses: String? = {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text
    }()

    private var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    OpenCodeMark(size: 48)
                        .accessibilityHidden(true)
                    Text("OpenCode iOS")
                        .font(.title3.weight(.semibold))
                    Text("v\(version) · агент на устройстве")
                        .font(.caption)
                        .foregroundStyle(OCTheme.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            Section {
                Text("Локальная рабочая папка, AI-агент, Unix-терминал ios_system, git через libgit2 и Python 3.13. Всё работает на iPhone; компьютер нужен только для подписи IPA.")
                    .font(.footnote)
            }
            Section("Ограничения iOS") {
                Text("Нет Node.js/npm и компиляторов. Python beta без pip, ssl/sqlite3 включены. Git поддерживает init/status/add/commit/log/diff/branch/checkout; pull/push пока нет.")
                    .font(.caption)
                    .foregroundStyle(OCTheme.muted)
            }
            Section {
                Link("OpenCode", destination: URL(string: "https://opencode.ai")!)
                Link("ios_system / a-Shell", destination: URL(string: "https://github.com/holzschu/ios_system")!)
            }
            if let text = Self.licenses {
                Section {
                    NavigationLink {
                        LicensesView(text: text)
                    } label: {
                        Label("Сторонние библиотеки", systemImage: "doc.text")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(OCTheme.bg)
        .navigationTitle("О приложении")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LicensesView: View {
    let text: String
    @State private var attributed: AttributedString?

    var body: some View {
        ScrollView {
            Group {
                if let attributed {
                    Text(attributed)
                } else {
                    Text(text)
                }
            }
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(OCTheme.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .background(OCTheme.bg)
        .navigationTitle("Сторонние библиотеки")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            attributed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .full))
        }
    }
}
