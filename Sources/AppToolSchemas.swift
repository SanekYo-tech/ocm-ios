import Foundation

/// The app's own tool schemas: what the paid models are offered, in the request's layout.
/// A function of its arguments only, so it lives apart from the engine.
extension AgentEngine {
    /// The schemas, collected in the request's layout.
    private struct ToolList {
        /// One parameter of a tool, and whether the call must carry it.
        struct Prop {
            let name: String
            let schema: WireJSON
            let required: Bool

            init(_ name: String, _ schema: WireJSON, required: Bool = false) {
                self.name = name
                self.schema = schema
                self.required = required
            }
        }

        var items: [WireJSON] = []

        mutating func add(_ name: String, _ description: String, _ props: Prop...) {
            let properties: [(String, WireJSON)] = props.map { ($0.name, $0.schema) }
            let requiredNames: [WireJSON] = props.filter { $0.required }.map { .string($0.name) }
            let fields: [(String, WireJSON)] = [
                ("type", WireJSON.schema("object")),
                ("properties", .object(properties)),
                ("required", .array(requiredNames))
            ]
            items.append(ZenWire.lowerTool(name: name, description: description, parameters: .object(fields)))
        }
    }

    /// The app's own tools, in the layout the request carries.
    func toolSchemas(readOnly: Bool, disabled: Set<String>) -> [WireJSON] {
        let str = WireJSON.schema("string")
        let int = WireJSON.schema("integer")
        let bool = WireJSON.schema("boolean")
        let todos = WireJSON.listOf(WireJSON.schema("object"))
        let bashDescription = "Выполнить Unix-команду в рабочей папке. Доступны ls, cat, grep, sed, awk, find, sort, uniq, wc, diff, cp, mv, rm, mkdir, tar, curl, nc, dig, host, ping, git (init/status/add/reset/commit/log/diff/branch/checkout/switch/rev-parse/remote/config/clone/fetch/pull/push) и python3 с pip (чистые Python-пакеты). Нет node, npm и компиляторов. timeout — лимит выполнения в миллисекундах (от 5 секунд до 10 минут)."
        let globDescription = "Найти файлы по glob-шаблону (например " + "**/" + "*.swift" + ")."
        var tools = ToolList()
        if !readOnly {
            tools.add("bash", bashDescription, .init("command", str, required: true), .init("workdir", str), .init("timeout", int))
        }
        tools.add("read", "Прочитать текстовый файл. offset/limit — номера строк.",
                  .init("filePath", str, required: true), .init("offset", int), .init("limit", int))
        tools.add("list", "Показать содержимое папки.", .init("path", str))
        tools.add("grep", "Найти regex в текстовых файлах.", .init("pattern", str, required: true), .init("path", str))
        tools.add("glob", globDescription, .init("pattern", str, required: true))
        tools.add("webfetch", "Загрузить текст по URL.", .init("url", str, required: true))
        tools.add("todowrite", "Обновить список задач сессии.", .init("todos", todos, required: true))
        if !readOnly {
            tools.add("write", "Создать или полностью перезаписать файл.",
                      .init("filePath", str, required: true), .init("content", str, required: true))
            tools.add("edit", "Заменить точную строку oldString на newString в файле.",
                      .init("filePath", str, required: true), .init("oldString", str, required: true),
                      .init("newString", str, required: true), .init("replaceAll", bool))
            tools.add("delete", "Удалить файл или папку внутри workspace.", .init("filePath", str, required: true))
            tools.add("move", "Переместить/переименовать файл.", .init("from", str, required: true), .init("to", str, required: true))
            tools.add("mkdir", "Создать папку.", .init("path", str, required: true))
        }
        return tools.items.filter { tool in
            guard let function = tool["function"], let name = function["name"]?.stringValue else { return true }
            return !disabled.contains(name)
        }
    }
}
