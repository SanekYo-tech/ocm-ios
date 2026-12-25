import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct FileItem: Identifiable, Hashable {
    let url: URL
    let isDirectory: Bool
    /// Size and modification time are read once per listing, not once per row render.
    let size: Int
    let modified: Date?
    var id: String { url.path }
}

struct EditorTarget: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// Text file IO shared by the workspace editor and the config editor.
enum EditorFileIO {
    struct Contents: Sendable {
        var text: String
        var modified: Date?
        /// False for binary files and files above the size limit.
        var isText: Bool
    }

    static func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Reads off the main thread.
    static func read(_ url: URL) async throws -> Contents {
        try await Task.detached(priority: .userInitiated) {
            let date = modificationDate(url)
            let data = try Data(contentsOf: url)
            if data.count < 2_000_000, let value = String(data: data, encoding: .utf8) {
                return Contents(text: value, modified: date, isText: true)
            }
            return Contents(text: "", modified: date, isText: false)
        }.value
    }

    /// Replaces the file through the file coordinator, so the Files app and the agent
    /// observe one coherent change instead of a half-written file.
    static func write(_ text: String, to url: URL) throws {
        let data = Data(text.utf8)
        // The accessor runs synchronously; the box carries its result out of the closure.
        final class Outcome { var error: Error? }
        let outcome = Outcome()
        var coordinationError: NSError?
        do {
            try NSFileCoordinator(filePresenter: nil).coordinate(
                writingItemAt: url, options: .forReplacing, error: &coordinationError
            ) { destination in
                do {
                    try data.write(to: destination, options: .atomic)
                } catch {
                    outcome.error = error
                }
            }
        } catch {
            outcome.error = error
        }
        if let failure = outcome.error { throw failure }
        if let coordinationError { throw coordinationError }
    }
}

struct NativeFilesView: View {
    @State private var path: [URL] = []
    @State private var editorFile: EditorTarget?

    var body: some View {
        NavigationStack(path: $path) {
            FileBrowserView(directory: AgentPaths.workspace, onOpen: { editorFile = EditorTarget(url: $0) })
                .navigationDestination(for: URL.self) { dir in
                    FileBrowserView(directory: dir, onOpen: { editorFile = EditorTarget(url: $0) })
                }
                .navigationTitle("Файлы")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            path = []
                        } label: {
                            Image(systemName: "house")
                        }
                        .tint(OCTheme.accent)
                        .accessibilityLabel("Домой")
                    }
                }
        }
        .tint(OCTheme.accent)
        .sheet(item: $editorFile) { target in
            FileEditorView(url: target.url)
        }
    }
}

struct FileBrowserView: View {
    let directory: URL
    let onOpen: (URL) -> Void

    @State private var items: [FileItem] = []
    @State private var refresh = 0
    @State private var showNew = false
    @State private var newName = ""
    @State private var newIsDirectory = false
    @State private var error: String?
    @State private var loadError: String?
    @State private var loading = false
    @State private var pendingDelete: FileItem?
    @Environment(\.scenePhase) private var scenePhase

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        Group {
            if let loadError, items.isEmpty {
                ContentUnavailableView {
                    Label("Не удалось открыть папку", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(OCTheme.muted)
                } description: {
                    Text(loadError)
                        .foregroundStyle(OCTheme.muted)
                } actions: {
                    Button("Повторить") { reload() }
                }
            } else if items.isEmpty {
                if loading {
                    ProgressView().tint(OCTheme.accent)
                } else {
                    ContentUnavailableView {
                        Label("Пусто", systemImage: "folder")
                            .foregroundStyle(OCTheme.muted)
                    } description: {
                        Text("Здесь пока нет файлов")
                            .foregroundStyle(OCTheme.muted)
                    } actions: {
                        Button("Создать файл") { beginNew(directory: false) }
                    }
                }
            } else {
                List {
                    ForEach(items) { item in
                        Group {
                            if item.isDirectory {
                                NavigationLink(value: item.url) {
                                    row(item)
                                }
                            } else {
                                Button {
                                    onOpen(item.url)
                                } label: {
                                    row(item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDelete = item
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(OCTheme.bg)
        .navigationTitle(directory.lastPathComponent.isEmpty ? "OpenCode" : directory.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        beginNew(directory: false)
                    } label: {
                        Label("Новый файл", systemImage: "doc.badge.plus")
                    }
                    Button {
                        beginNew(directory: true)
                    } label: {
                        Label("Новая папка", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .tint(OCTheme.accent)
                .accessibilityLabel("Создать")
            }
        }
        .alert("Новое имя", isPresented: $showNew) {
            TextField(newIsDirectory ? "Папка" : "файл.txt", text: $newName)
            Button("Отмена", role: .cancel) {}
            Button("Создать") { create() }
        } message: {
            Text(newIsDirectory ? "Название новой папки" : "Название нового файла")
        }
        .alert("Ошибка", isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { error = nil } }
        )) {
            Button("Закрыть", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let item = pendingDelete { delete(item) }
                pendingDelete = nil
            }
            Button("Отмена", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDelete?.isDirectory == true
                 ? "Папка и всё её содержимое будут удалены."
                 : "Файл будет удалён из папки OpenCode.")
        }
        .task(id: directory) { await load() }
        .onChange(of: refresh) { reload() }
        .onChange(of: scenePhase) { _, phase in
            // The Files app or the agent may have changed the folder while we were away.
            if phase == .active { reload() }
        }
    }

    private var deleteTitle: String {
        "Удалить «\(pendingDelete?.url.lastPathComponent ?? "")»?"
    }

    private func row(_ item: FileItem) -> some View {
        HStack(spacing: 11) {
            Image(systemName: item.isDirectory ? "folder.fill" : icon(item.url))
                .font(.callout)
                .foregroundStyle(item.isDirectory ? OCTheme.accent : OCTheme.blue)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent)
                    .font(.subheadline)
                    .foregroundStyle(OCTheme.text)
                    .lineLimit(1)
                if !item.isDirectory {
                    Text(detail(item))
                        .font(.caption2)
                        .foregroundStyle(OCTheme.muted)
                }
            }
            Spacer()
        }
        .padding(.vertical, 3)
    }

    private func icon(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "swift": return "swift"
        case "py": return "chevron.left.forwardslash.chevron.right"
        case "js", "ts", "tsx", "jsx": return "curlybraces"
        case "json", "jsonc": return "curlybraces.square"
        case "md": return "text.document"
        case "png", "jpg", "jpeg", "gif", "webp": return "photo"
        case "zip", "gz", "tar": return "archivebox"
        default: return "doc.text"
        }
    }

    private func detail(_ item: FileItem) -> String {
        let size = Self.byteFormatter.string(fromByteCount: Int64(item.size))
        if let date = item.modified {
            return "\(size) · \(Self.dateFormatter.string(from: date))"
        }
        return size
    }

    private func reload() {
        Task { await load() }
    }

    /// Lists the directory off the main thread; failures are shown instead of «Пусто».
    @MainActor
    private func load() async {
        let target = directory
        loading = true
        do {
            items = try await Task.detached(priority: .userInitiated) { try Self.list(target) }.value
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        loading = false
    }

    private static func list(_ directory: URL) throws -> [FileItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )
        return urls.compactMap { url -> FileItem? in
            if url.lastPathComponent == ".opencode" || url.lastPathComponent == ".git" { return nil }
            let values = try? url.resourceValues(forKeys: keys)
            let isDir = values?.isDirectory ?? false
            return FileItem(url: url,
                            isDirectory: isDir,
                            size: isDir ? 0 : (values?.fileSize ?? 0),
                            modified: values?.contentModificationDate)
        }
        .sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.url.lastPathComponent.localizedCaseInsensitiveCompare($1.url.lastPathComponent) == .orderedAscending
        }
    }

    private func beginNew(directory isDirectory: Bool) {
        newIsDirectory = isDirectory
        newName = ""
        showNew = true
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
            error = "Введите имя файла или папки без «/», «.» и «..»"
            return
        }
        let url = directory.appendingPathComponent(name)
        // createFile replaces an existing file silently; never truncate what is already there.
        if FileManager.default.fileExists(atPath: url.path) {
            error = "«\(name)» уже существует"
            return
        }
        do {
            if newIsDirectory {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } else if !FileManager.default.createFile(atPath: url.path, contents: Data()) {
                throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                              userInfo: [NSLocalizedDescriptionKey: "Не удалось создать «\(name)»"])
            }
            reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ item: FileItem) {
        // Resolve by id: the listing may have been refreshed since the swipe.
        let target = items.first(where: { $0.id == item.id }) ?? item
        let fm = FileManager.default
        do {
            // Trash keeps a way back when the volume supports it.
            var trashed: NSURL?
            try fm.trashItem(at: target.url, resultingItemURL: &trashed)
            _ = trashed
        } catch {
            do {
                try fm.removeItem(at: target.url)
            } catch {
                self.error = error.localizedDescription
            }
        }
        reload()
    }
}

struct FileEditorView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var text = ""
    @State private var original = ""
    /// Modification time of the file as it was loaded or last saved.
    @State private var modified: Date?
    @State private var loaded = false
    @State private var editable = false
    @State private var error: String?
    @State private var copied = false
    @State private var externallyChanged = false
    @State private var confirmClose = false
    @State private var confirmOverwrite = false

    private var changed: Bool { text != original }

    var body: some View {
        NavigationStack {
            ZStack {
                OCTheme.bg.ignoresSafeArea()
                if !loaded {
                    ProgressView().tint(OCTheme.accent)
                } else if !editable {
                    ContentUnavailableView {
                        Label("Файл нельзя открыть", systemImage: "doc")
                            .foregroundStyle(OCTheme.muted)
                    } description: {
                        Text(error ?? "Файл слишком большой или бинарный")
                            .foregroundStyle(OCTheme.muted)
                    }
                } else {
                    TextEditor(text: $text)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(OCTheme.text)
                        .scrollContentBackground(.hidden)
                        .background(OCTheme.bg)
                        .padding(.horizontal, 10)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Закрыть") { close() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = text
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        }
                        .accessibilityLabel("Копировать")
                        Button("Сохранить") { save() }
                            .fontWeight(.semibold)
                            .disabled(!changed)
                    }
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
                Text("Файл изменён извне после того, как он был открыт. Перезапись сотрёт эти изменения.")
            }
            .confirmationDialog("Закрыть без сохранения?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("Закрыть без сохранения", role: .destructive) { dismiss() }
                Button("Сохранить") {
                    if save() { dismiss() }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("В файле есть несохранённые правки.")
            }
            .interactiveDismissDisabled(changed)
            .task { await load() }
            .onChange(of: scenePhase) { _, phase in
                // Back from the Files app or the agent: the file may have changed on disk.
                if phase == .active { checkExternalChange() }
            }
        }
        .tint(OCTheme.accent)
    }

    @MainActor
    private func load() async {
        let target = url
        do {
            let contents = try await EditorFileIO.read(target)
            modified = contents.modified
            editable = contents.isText
            text = contents.text
            original = contents.text
            externallyChanged = false
        } catch {
            editable = false
            self.error = error.localizedDescription
        }
        loaded = true
    }

    private func checkExternalChange() {
        guard loaded else { return }
        if let modified, EditorFileIO.modificationDate(url) != modified {
            externallyChanged = true
        }
    }

    @discardableResult
    private func save() -> Bool {
        // Someone else (the Files app, the agent) changed the file since it was loaded or saved.
        if let modified, EditorFileIO.modificationDate(url) != modified {
            confirmOverwrite = true
            return false
        }
        return write()
    }

    @discardableResult
    private func write() -> Bool {
        do {
            try EditorFileIO.write(text, to: url)
        } catch {
            self.error = error.localizedDescription
            return false
        }
        original = text
        modified = EditorFileIO.modificationDate(url)
        externallyChanged = false
        if url.lastPathComponent == "config.json",
           url.deletingLastPathComponent().standardizedFileURL.path == AgentPaths.workspace.standardizedFileURL.path {
            configChanged()
        }
        return true
    }

    private func close() {
        if changed {
            confirmClose = true
        } else {
            dismiss()
        }
    }
}

/// The agent picks up a changed config.json; the model and agent lists may change too.
private func configChanged() {
    AgentEngine.shared.reloadConfig()
    NotificationCenter.default.post(name: .ocmAuthOrConfigChanged, object: nil)
}
