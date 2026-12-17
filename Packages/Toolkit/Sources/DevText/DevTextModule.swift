import Core
import SwiftUI

public enum DevTextModule: ToolModule {
    public static var tools: [Tool] {
        [
            Tool(
                id: "json-formatter", name: "JSON formatter", summary: "Tidy or find the error", inputLabel: "JSON",
                symbol: "curlybraces", category: .devText,
                keywords: ["validate", "validator", "pretty", "minify", "beautify", "lint", "check"],
                match: Detect.json,
                makeView: { AnyView(JSONFormatView(text: $0.text ?? "")) }
            ),
            Tool(
                id: "json-to-csv", name: "JSON to CSV", summary: "Turn objects into rows", inputLabel: "JSON",
                symbol: "tablecells", category: .devText,
                keywords: ["convert", "table", "spreadsheet", "excel", "numbers", "export"],
                match: Detect.jsonObjects,
                makeView: { AnyView(JSONToCSVView(text: $0.text ?? "")) }
            ),
            Tool(
                id: "yaml-to-json", name: "YAML to JSON", summary: "Convert a config file", inputLabel: "YAML",
                symbol: "list.bullet.indent", category: .devText,
                keywords: ["yml", "convert", "kubernetes", "docker", "compose"],
                match: Detect.yaml,
                makeView: { AnyView(YAMLToJSONView(text: $0.text ?? "")) }
            ),
            Tool(
                id: "sql-formatter", name: "SQL formatter", summary: "Lay out a query", inputLabel: "SQL",
                symbol: "cylinder.split.1x2", category: .devText,
                keywords: ["query", "database", "postgres", "mysql", "sqlite", "pretty", "beautify"],
                match: Detect.sql,
                makeView: { AnyView(SQLFormatView(text: $0.text ?? "")) }
            ),
            Tool(
                id: "diff-viewer", name: "Diff viewer", summary: "Compare two texts", inputLabel: "Text",
                symbol: "plus.forwardslash.minus", category: .devText,
                keywords: ["compare", "difference", "changes", "side by side", "inline"],
                makeView: { AnyView(DiffView(old: $0.text ?? "")) }
            ),
            Tool(
                id: "regex-tester", name: "Regex tester", summary: "Try a Swift regex", inputLabel: "Text",
                symbol: "asterisk", category: .devText,
                keywords: ["regular expression", "pattern", "match", "groups", "regexp"],
                makeView: { AnyView(RegexView(text: $0.text ?? "")) }
            ),
        ]
    }
}
