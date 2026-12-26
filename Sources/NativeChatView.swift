import SwiftUI

/// Position of the transcript's bottom anchor in window coordinates.
private struct ChatBottomAnchorKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

/// Top edge of the composer, i.e. the visible bottom of the transcript.
private struct ComposerTopKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

struct NativeChatView: View {
    @EnvironmentObject var store: NativeChatStore
    @EnvironmentObject var account: NativeAccountModel
    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var showError = false
    @State private var showAccount = false
    @State private var anchorY: CGFloat?
    @State private var composerY: CGFloat?
    @State private var nearBottom = true

    /// Follow the stream only while the user is already at the end of the transcript.
    private var isNearBottom: Bool {
        guard let anchorY, let composerY else { return true }
        return anchorY - composerY < 120
    }

    var body: some View {
        NavigationStack {
            ZStack {
                OCTheme.bg.ignoresSafeArea()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if store.messages.isEmpty {
                                emptyState
                            } else {
                                ForEach(store.messages) { message in
                                    MessageView(message: message,
                                                permissions: store.permissions.filter { $0.messageID == message.id })
                                        .equatable()
                                }
                                // A permission whose tool call is not in the transcript asks at the end of it.
                                ForEach(store.orphanPermissions) { item in
                                    PermissionCardView(permission: item)
                                }
                            }
                            Color.clear.frame(height: 1).id("bottom")
                                .background(
                                    GeometryReader { geo in
                                        Color.clear.preference(key: ChatBottomAnchorKey.self,
                                                               value: geo.frame(in: .global).minY)
                                    }
                                )
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 8)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: store.scrollTick) {
                        if isNearBottom {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: store.currentSessionID) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !nearBottom {
                            Button {
                                proxy.scrollTo("bottom", anchor: .bottom)
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(OCTheme.text)
                                    .frame(width: 36, height: 36)
                                    .background(OCTheme.bg3, in: Circle())
                                    .overlay(Circle().strokeBorder(OCTheme.line, lineWidth: 0.7))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Вниз")
                            .padding(.trailing, 14)
                            .padding(.bottom, 12)
                        }
                    }
                }
            }
            .onPreferenceChange(ChatBottomAnchorKey.self) { value in
                anchorY = value
                nearBottom = isNearBottom
            }
            .onPreferenceChange(ComposerTopKey.self) { value in
                composerY = value
                nearBottom = isNearBottom
            }
            .navigationTitle(store.currentTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        store.showingSessions = true
                    } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .tint(OCTheme.text)
                    .accessibilityLabel("Сессии")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if store.isRunning {
                            ProgressView().controlSize(.small).tint(OCTheme.accent)
                                .accessibilityLabel("Агент работает")
                        }
                        Button {
                            store.newSession()
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .tint(OCTheme.accent)
                        .accessibilityLabel("Новая сессия")
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                composer
            }
            .sheet(isPresented: $store.showingSessions) {
                SessionListView(store: store)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $store.showingModels) {
                NavigationStack {
                    ModelPickerView(store: store)
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .alert(quotaError ? "Нужен вход" : "Ошибка", isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )) {
                if quotaError {
                    Button("Войти") {
                        store.errorMessage = nil
                        showAccount = true
                    }
                }
                Button("Закрыть", role: .cancel) { store.errorMessage = nil }
            } message: {
                Text(store.errorMessage ?? "")
            }
            .sheet(isPresented: $showAccount) {
                NavigationStack {
                    AccountView(account: account)
                }
            }
            .task { await store.bootstrap() }
        }
        .tint(OCTheme.accent)
        .onChange(of: store.draft) { _, value in
            // A link or a handed-over file put text into the composer of a new session.
            guard !value.isEmpty else { return }
            text = value
            store.draft = ""
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 70)
            OpenCodeMark(size: 54)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text("OpenCode")
                .font(.title.weight(.semibold))
                .foregroundStyle(OCTheme.text)
            Text("На iPhone → OpenCode")
                .font(.caption2)
                .foregroundStyle(OCTheme.muted)
                .padding(.horizontal, 30)
            Text("Опишите задачу — агент прочитает файлы, выполнит команды и покажет изменения. Git и Python (beta) работают локально.")
                .font(.subheadline)
                .foregroundStyle(OCTheme.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            VStack(spacing: 8) {
                suggestion("Посмотри проект и предложи улучшения")
                suggestion("Создай новый файл и напиши небольшую программу")
                suggestion("Сделай git status и объясни изменения")
            }
            .padding(.top, 6)
            Spacer(minLength: 30)
        }
        .frame(maxWidth: .infinity)
    }

    private func suggestion(_ title: String) -> some View {
        Button {
            text = title
            focused = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(OCTheme.accent)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(OCTheme.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 360)
            .background(OCTheme.bg2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(OCTheme.line, lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
    }

    private var composer: some View {
        VStack(spacing: 0) {
            if store.canContinue {
                Button {
                    store.continueTask()
                } label: {
                    Label("Продолжить", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(OCTheme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(OCTheme.accent.opacity(0.18), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 8)
                .accessibilityHint("Отправляет «продолжай»: агент продолжит с того места, где остановился")
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    ForEach(store.agentMenu) { agent in
                        Button {
                            store.setAgent(agent.name)
                        } label: {
                            if store.selectedAgent == agent.name {
                                Label(agent.name, systemImage: "checkmark")
                            } else {
                                Text(agent.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "hammer")
                            .font(.caption2.weight(.semibold))
                        Text(store.selectedAgent)
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(OCTheme.muted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(OCTheme.bg3, in: Capsule())
                }
                .accessibilityLabel("Агент: \(store.selectedAgent)")

                TextField("Спросите что угодно…", text: $text, axis: .vertical)
                    .font(.subheadline)
                    .foregroundStyle(OCTheme.text)
                    .lineLimit(1...8)
                    .focused($focused)
                    .padding(.vertical, 4)

                Button {
                    if store.isRunning {
                        store.abort()
                    } else {
                        let value = text
                        text = ""
                        focused = false
                        store.send(value)
                    }
                } label: {
                    Image(systemName: store.isRunning ? "stop.fill" : "arrow.up")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(store.isRunning ? Color.white : Color.black)
                        .frame(width: 32, height: 32)
                        .background(store.isRunning ? OCTheme.red : OCTheme.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.isRunning ? "Остановить" : "Отправить")
                .accessibilityHint(store.awaitingPermission ? "Остановка отклоняет запрос на подтверждение" : "")
                .disabled(!store.isRunning && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(!store.isRunning && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .glassSurface(cornerRadius: 20)

            HStack(spacing: 8) {
                Button {
                    store.showingModels = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "cpu")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                        Text(store.modelName)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(OCTheme.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Модель: \(store.modelName)")

                Spacer()

                if !store.todos.isEmpty {
                    let done = store.todos.filter { ($0["status"] as? String) == "completed" }.count
                    Text("\(done)/\(store.todos.count) задач")
                        .font(.caption2)
                        .foregroundStyle(OCTheme.muted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 5)
            .padding(.bottom, 6)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: ComposerTopKey.self, value: geo.frame(in: .global).minY)
            }
        )
    }

    /// Login or an API key gets the user past quota and 401 errors.
    private var quotaError: Bool {
        let text = (store.errorMessage ?? "").lowercased()
        return text.contains("квот") || text.contains("quota") || text.contains("лимит")
            || text.contains("нужен вход") || text.contains("api-ключ")
    }
}

struct SessionListView: View {
    @ObservedObject var store: NativeChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var renameItem: NativeSession?
    @State private var renameText = ""

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    var body: some View {
        NavigationStack {
            Group {
                if store.sessions.isEmpty {
                    ContentUnavailableView {
                        Label("Пока нет сессий", systemImage: "bubble.left.and.bubble.right")
                            .foregroundStyle(OCTheme.muted)
                    } description: {
                        Text("Сессия создаётся вместе с первым сообщением")
                            .foregroundStyle(OCTheme.muted)
                    }
                } else {
                    List {
                        ForEach(store.sessions) { session in
                            Button {
                                store.openSession(session.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: session.id == store.currentSessionID ? "circle.inset.filled" : "circle")
                                        .foregroundStyle(session.id == store.currentSessionID ? OCTheme.accent : OCTheme.muted)
                                        .font(.footnote)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(session.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(OCTheme.text)
                                            .lineLimit(1)
                                        Text(dateText(session.updated))
                                            .font(.caption2)
                                            .foregroundStyle(OCTheme.muted)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    store.deleteSession(session.id)
                                } label: {
                                    Label("Удалить", systemImage: "trash")
                                }
                                Button {
                                    renameItem = session
                                    renameText = session.title
                                } label: {
                                    Label("Имя", systemImage: "pencil")
                                }
                                .tint(OCTheme.blue)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(OCTheme.bg)
            .navigationTitle("Сессии")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.newSession()
                        dismiss()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Новая сессия")
                }
            }
            .alert("Переименовать", isPresented: Binding(
                get: { renameItem != nil },
                set: { if !$0 { renameItem = nil } }
            )) {
                TextField("Название", text: $renameText)
                Button("Отмена", role: .cancel) { renameItem = nil }
                Button("Сохранить") {
                    if let item = renameItem {
                        store.renameSession(item.id, title: renameText)
                    }
                    renameItem = nil
                }
            }
        }
        .tint(OCTheme.accent)
    }

    private func dateText(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        return Self.relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}

struct ModelPickerView: View {
    @ObservedObject var store: NativeChatStore
    /// Sheets get a «Закрыть» button; when Settings pushes this view its back button does that.
    var showsCloseButton = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if store.models.isEmpty {
                HStack {
                    ProgressView()
                    Text("Загружаем модели…").foregroundStyle(OCTheme.muted)
                }
            } else {
                Section {
                    defaultRow
                }
                let free = store.models.filter(\.free)
                let paid = store.models.filter { !$0.free }
                if !free.isEmpty {
                    Section("Бесплатные") {
                        ForEach(free, id: \.id) { model in row(model) }
                    }
                }
                if !paid.isEmpty {
                    Section("Платные / по ключу") {
                        ForEach(paid, id: \.id) { model in row(model) }
                    }
                }
                Section {
                    Text("Бесплатные модели идут через точный Bun/BoringSSL TLS-стек OpenCode. Если Console всё равно вернёт 429, попробуйте новый чат или платную модель.")
                        .font(.caption)
                        .foregroundStyle(OCTheme.muted)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(OCTheme.bg)
        .navigationTitle("Модель")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await store.refreshCatalog() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Обновить")
            }
        }
        .tint(OCTheme.accent)
    }

    /// The choice is a per-agent override: without one config.json decides.
    private var defaultRow: some View {
        Button {
            store.clearModelOverride()
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Как в config.json")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(OCTheme.text)
                    Text(defaultModelText)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(OCTheme.muted)
                        .lineLimit(1)
                }
                Spacer()
                if store.selectedModel.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(OCTheme.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var defaultModelText: String {
        let id = store.configAgentModels[store.selectedAgent] ?? store.configModel
        return id.isEmpty ? "модель по умолчанию" : id
    }

    private func row(_ model: ZenModel) -> some View {
        Button {
            store.setModel(model.id)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(OCTheme.text)
                    Text("\(model.id) · \(contextText(model.context))")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(OCTheme.muted)
                        .lineLimit(1)
                }
                Spacer()
                if model.free {
                    Text("бесплатно")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(OCTheme.green)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(OCTheme.green.opacity(0.12), in: Capsule())
                }
                if store.selectedModel == model.id {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(OCTheme.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func contextText(_ value: Int) -> String {
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1000 { return "\(value / 1000)k" }
        return "\(value)"
    }
}

extension NativeChatStore {
    var currentTitle: String {
        sessions.first(where: { $0.id == currentSessionID })?.title ?? "OpenCode"
    }
}
