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

                GitTokenSection()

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

/// Git token for `fetch` / `pull` / `push` over HTTPS. The stored value is never shown: the field
/// stays empty and only the placeholder says whether a token is set.
private struct GitTokenSection: View {
    @State private var input = ""
    @State private var stored = false
    @State private var error: String?

    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section {
            SecureField(stored ? "Токен сохранён — введите новый, чтобы заменить" : "ghp_… или github_pat_…", text: $input)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !trimmed.isEmpty {
                Button("Сохранить токен") { save() }
            }
            if stored {
                Button("Удалить токен", role: .destructive) { remove() }
            }
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(OCTheme.red)
            }
        } header: {
            Text("Git")
        } footer: {
            Text("Токен нужен для git fetch, pull и push в приватные репозитории по HTTPS. На GitHub создайте его в Settings → Developer settings → Personal access tokens: классический токен со scope `repo` или fine-grained токен с доступом Contents: Read and write. GitLab и Gitea тоже поддерживаются.")
        }
        .onAppear { stored = !ServerConfig.shared.gitToken.isEmpty }
    }

    /// An empty field changes nothing.
    private func save() {
        let token = trimmed
        guard !token.isEmpty else { return }
        ServerConfig.shared.gitToken = token
        error = ServerConfig.shared.lastKeychainError
        stored = !ServerConfig.shared.gitToken.isEmpty
        if error == nil { input = "" }
    }

    private func remove() {
        ServerConfig.shared.gitToken = ""
        error = ServerConfig.shared.lastKeychainError
        stored = !ServerConfig.shared.gitToken.isEmpty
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
    @StateObject private var model = DiagnosticsModel()
    @State private var crash: CrashSummary?
    @State private var runTask: Task<Void, Never>?
    @State private var quickTask: Task<Void, Never>?
    @State private var quickOutput = ""
    @State private var quickBusy = false
    @State private var copied = false

    private static let crashDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy, HH:mm:ss"
        return formatter
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                fullCheck
                if !model.report.isEmpty { reportCard }
                lastCrash
                quickChecks
            }
            .padding(14)
        }
        .background(OCTheme.bg)
        .navigationTitle("Диагностика")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Started at launch as well (see CrashReporter); a second start does nothing.
            CrashReporter.start()
            crash = CrashReporter.latest()
        }
        .onDisappear {
            // The checks stop at their next await; the report keeps what finished.
            runTask?.cancel()
            quickTask?.cancel()
        }
    }

    // MARK: header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("OpenCode iOS \(model.facts.version) (\(model.facts.build))")
                .font(.headline)
                .foregroundStyle(OCTheme.text)
            Text("iOS \(model.facts.system) · \(model.facts.model) · работает \(Int(model.facts.uptime)) с")
                .font(.subheadline)
                .foregroundStyle(OCTheme.muted)
            Text("Полная проверка по очереди проверяет всё, что нужно агенту: бандл, Python, shell, git, сеть, Связку ключей и хранилище. Это занимает до минуты и не трогает ваши файлы. Скопируйте отчёт и отправьте его разработчику.")
                .font(.footnote)
                .foregroundStyle(OCTheme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassSurface(cornerRadius: 16)
    }

    // MARK: full check

    private var fullCheck: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                startFullCheck()
            } label: {
                HStack(spacing: 8) {
                    if model.running {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "checklist")
                            .accessibilityHidden(true)
                    }
                    Text(model.running ? "Идёт проверка…" : "Полная проверка")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(OCTheme.accent)
            .disabled(model.running)
            .accessibilityLabel(model.running ? "Идёт полная проверка" : "Запустить полную проверку")

            ForEach(model.results) { result in
                CheckRow(result: result)
                    .transition(.opacity)
            }
            if model.results.isEmpty && !model.running {
                Text("Ещё не запускалась. Строки появляются по мере завершения проверок; коснитесь строки, чтобы увидеть подробности.")
                    .font(.caption)
                    .foregroundStyle(OCTheme.muted)
            }
        }
    }

    private func startFullCheck() {
        runTask = Task { @MainActor in
            await model.runAll()
            crash = CrashReporter.latest()
        }
    }

    /// One finished check: the verdict, the title, the time it took, and the detail on tap.
    private struct CheckRow: View {
        let result: CheckResult
        @State private var expanded = false

        private var verdict: String { result.ok ? "пройдено" : "сбой" }

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(.snappy(duration: 0.18)) { expanded.toggle() }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: result.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(result.ok ? OCTheme.green : OCTheme.red)
                            .accessibilityHidden(true)
                        Text(result.title)
                            .font(.subheadline)
                            .foregroundStyle(OCTheme.text)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Text("\(result.milliseconds) мс")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(OCTheme.muted)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(OCTheme.muted)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(verdict): \(result.title)")
                .accessibilityValue("\(result.milliseconds) миллисекунд, \(result.detail)")

                if expanded {
                    Text(result.detail)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(OCTheme.muted)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 26)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .ocCard(cornerRadius: 12)
        }
    }

    // MARK: report

    private var reportCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Отчёт")
                .font(.headline)
                .foregroundStyle(OCTheme.text)
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = model.report
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Label(copied ? "Скопировано" : "Скопировать отчёт", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(OCTheme.accent)
                ShareLink(item: model.report) {
                    Label("Отправить", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(OCTheme.accent)
                .accessibilityLabel("Поделиться отчётом")
            }
            Text(model.report)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(OCTheme.muted)
                .lineLimit(14)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .ocCard()
    }

    // MARK: last crash

    private var lastCrash: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Последний краш")
                .font(.headline)
                .foregroundStyle(OCTheme.text)
            if let crash {
                Text("\(Self.crashDate.string(from: crash.date)) · \(Self.crashKind(crash.kind))")
                    .font(.caption)
                    .foregroundStyle(OCTheme.muted)
                Text(crash.headline)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(OCTheme.red)
                    .textSelection(.enabled)
                if !crash.frames.isEmpty {
                    Text(crash.frames.prefix(10).joined(separator: "\n"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(OCTheme.muted)
                        .textSelection(.enabled)
                }
            } else {
                Text("Крашей не зафиксировано.")
                    .font(.subheadline)
                    .foregroundStyle(OCTheme.green)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .ocCard()
    }

    private static func crashKind(_ kind: String) -> String {
        switch kind {
        case "crash": return "краш"
        case "hang": return "зависание"
        case "diskWriteException": return "исключение записи на диск"
        case "exception": return "непойманное исключение"
        default: return kind
        }
    }

    // MARK: quick checks

    private var quickChecks: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Быстрые проверки")
                .font(.headline)
                .foregroundStyle(OCTheme.text)
            VStack(spacing: 8) {
                quickButton("Shell: pwd", command: "pwd")
                quickButton("Python: 6 × 7", command: "python3 -c \"print(6*7)\"")
                quickButton("Git: --version", command: "git --version")
                quickButton("Доступ к OpenCode Zen (1 запрос)", command: nil)
            }
            if quickBusy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(OCTheme.accent)
                    Text("Выполняется…").font(.caption).foregroundStyle(OCTheme.muted)
                }
            }
            Text(quickOutput.isEmpty ? "Результат появится здесь" : quickOutput)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(OCTheme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(OCTheme.code, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func quickButton(_ title: String, command: String?) -> some View {
        Button {
            runQuick(title, command: command)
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
        .disabled(quickBusy || model.running)
    }

    /// One command through the real shell, or the Zen probe when `command` is nil.
    private func runQuick(_ title: String, command: String?) {
        guard !quickBusy, !model.running else { return }
        quickBusy = true
        let heading = command ?? "запрос к OpenCode Zen"
        quickOutput += "\n$ \(heading)\n"
        quickTask = Task { @MainActor in
            var text: String
            if let command {
                let result = await ShellRunner.shared.run(command, cwd: AgentPaths.workspace.path, timeout: 60)
                text = result.output
                if !text.hasSuffix("\n") { text += "\n" }
                if result.code != 0 { text += "[код \(result.code)]\n" }
            } else {
                text = await ZenClient.shared.probeFreeAccess() + "\n"
            }
            guard !Task.isCancelled else { return }
            quickOutput += text
            quickBusy = false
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
        let short = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        return "\(short) (\(build))"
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
                Text("Нет Node.js/npm и компиляторов. Python 3.13 с pip (чистые Python-пакеты), ssl/sqlite3 включены. Git поддерживает init/status/add/reset/commit/log/diff/branch/checkout/clone/fetch/pull/push.")
                    .font(.caption)
                    .foregroundStyle(OCTheme.muted)
            }
            Section {
                NavigationLink {
                    DiagnosticsView()
                } label: {
                    Label("Диагностика и отчёт", systemImage: "stethoscope")
                }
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
