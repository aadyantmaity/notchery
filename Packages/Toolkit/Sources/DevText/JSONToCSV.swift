import Core
import Foundation

/// Changes JSON objects into CSV rows.
///
/// - Objects in objects become columns such as `address.city`.
/// - Lists in a row stay in one cell, as JSON.
/// - A missing key and null make an empty cell. Empty text makes an empty cell with quotes.
enum JSONToCSV {
    static let maximumCells = 20_000_000

    static func result(_ text: String) -> TextToolResult {
        do {
            return try convert(JSONValue(parsing: text))
        } catch {
            let problem = JSONFormat.explain(error, in: text)
            return .failure(problem.message, line: problem.line)
        }
    }

    static func convert(_ root: JSONValue) -> TextToolResult {
        var source = ""
        var rows: [JSONValue]
        switch root {
        case .array(let values):
            rows = values
        case .object(let members):
            rows = [root]
            // For {"total": 2, "items": [{…}, {…}]}, the rows are the items.
            let lists = members.filter { isListOfObjects($0.value) }
            if lists.count == 1, let values = lists[0].value.arrayValue {
                rows = values
                source = "From \(JSONFormat.quoted(lists[0].key))"
                let others = members.map(\.key).filter { $0 != lists[0].key }
                if !others.isEmpty {
                    let names = others.prefix(2).map(JSONFormat.quoted).joined(separator: ", ")
                    source += ", leaving out \(names)" + (others.count > 2 ? " and \(others.count - 2) more" : "")
                }
                source += ". "
            }
        default:
            return .failure("This is a single value. CSV needs an object or a list of objects.")
        }
        guard !rows.isEmpty else { return .failure("The list is empty, so there are no rows to make.") }

        if rows.allSatisfy({ $0.arrayValue != nil }) { return listsAsRows(rows, source: source) }

        var table = Table()
        let cells = rows.map { row in
            var cells: [(Int, JSONValue)] = []
            table.collect(row, parent: Table.root, into: &cells)
            return cells
        }
        let names = table.uniqueNames()
        guard !names.isEmpty else { return .failure("The objects are empty, so there are no columns to make.") }
        guard names.count * rows.count <= maximumCells else {
            return .failure("This would make \(counted(names.count, "column")) for \(counted(rows.count, "row")), which is too much for CSV. The objects have too few keys in common.")
        }

        var hasLists = false
        var output = CSV.row(names.map { CSV.field($0) })
        var line = [String](repeating: "", count: names.count)
        for row in cells {
            for (column, value) in row {
                if value.arrayValue != nil { hasLists = true }
                line[column] = cell(value)
            }
            output += "\r\n"
            output += CSV.row(line)
            for (column, _) in row { line[column] = "" }
        }
        var note = source + "\(counted(rows.count, "row")), \(counted(names.count, "column"))"
        if hasLists { note += ". Lists inside a row stay in one cell, as JSON" }
        if table.hasRepeats { note += ". A key is used twice in the same object, so some values may be missing" }
        return .success(output, note: note)
    }

    private static func listsAsRows(_ rows: [JSONValue], source: String) -> TextToolResult {
        let width = rows.map { $0.arrayValue?.count ?? 0 }.max() ?? 0
        guard width > 0, width * rows.count <= maximumCells else {
            return .failure(width == 0 ? "The lists are empty, so there are no rows to make." : "This is too much for CSV. The lists are too uneven.")
        }
        let lines = rows.map { row in
            let values = row.arrayValue ?? []
            return CSV.row(values.map(cell) + Array(repeating: "", count: width - values.count))
        }
        return .success(lines.joined(separator: "\r\n"), note: source + "\(counted(rows.count, "row")), \(counted(width, "column")). No header, because the rows are lists")
    }

    private static func isListOfObjects(_ value: JSONValue) -> Bool {
        guard let values = value.arrayValue, !values.isEmpty else { return false }
        return values.allSatisfy { $0.members != nil }
    }

    private static func cell(_ value: JSONValue) -> String {
        switch value {
        case .null: ""
        case .string(let text): text.isEmpty ? "\"\"" : CSV.field(text)
        case .number(let digits): digits
        case .bool(let flag): flag ? "true" : "false"
        case .array, .object: CSV.field(value.serialized(indent: nil))
        }
    }

    /// The columns, in the sequence in which they first occur. The path identifies a column, not the name. Thus
    /// {"a.b": 1} and {"a": {"b": 1}} never use the same column.
    private struct Table {
        /// The key is in bytes, because Swift says that the two forms of é are equal.
        struct Step: Hashable { let parent: Int; let key: [UInt8] }
        static let root = 0
        private var nodes: [Step: Int] = [:]
        private var paths: [String] = [""]
        private var columnOfNode: [Int: Int] = [:]
        private var names: [String] = []
        /// An object contains the same key two times.
        private(set) var hasRepeats = false

        mutating func collect(_ value: JSONValue, parent: Int, into cells: inout [(Int, JSONValue)]) {
            if let members = value.members, !members.isEmpty {
                if members.count > 1, Set(members.map { Array($0.key.utf8) }).count < members.count { hasRepeats = true }
                for member in members {
                    collect(member.value, parent: node(member.key, under: parent), into: &cells)
                }
                return
            }
            // An empty object at the top level is an empty row.
            if parent == Self.root, value.members != nil { return }
            let column = columnOfNode[parent] ?? {
                names.append(parent == Self.root ? "value" : paths[parent])
                columnOfNode[parent] = names.count - 1
                return names.count - 1
            }()
            cells.append((column, value))
        }

        private mutating func node(_ key: String, under parent: Int) -> Int {
            let step = Step(parent: parent, key: Array(key.utf8))
            if let node = nodes[step] { return node }
            paths.append(parent == Self.root ? key : paths[parent] + "." + key)
            nodes[step] = paths.count - 1
            return paths.count - 1
        }

        func uniqueNames() -> [String] {
            var taken = Set(names)
            var used = Set<String>()
            return names.map { name in
                if used.insert(name).inserted { return name }
                var number = 2
                while !taken.insert("\(name) (\(number))").inserted { number += 1 }
                used.insert("\(name) (\(number))")
                return "\(name) (\(number))"
            }
        }
    }
}
