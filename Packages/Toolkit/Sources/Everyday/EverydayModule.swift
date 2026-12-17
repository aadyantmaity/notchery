import Core
import SwiftUI

public enum EverydayModule: ToolModule {
    public static var tools: [Tool] {
        [
            Tool(
                id: "calculator", name: "Calculator and percentages", summary: "Sums and percentages", inputLabel: "Calculation",
                symbol: "plus.forwardslash.minus", category: .everyday,
                keywords: ["math", "maths", "percent", "sum", "add", "multiply", "divide", "discount", "tip", "tax"],
                match: { Suggestion.calculator($0) },
                makeView: { AnyView(CalculatorView(input: $0.text ?? "")) }
            ),
            Tool(
                id: "unit-converter", name: "Unit converter", summary: "Length, weight, data and more", inputLabel: "Measurement",
                symbol: "ruler", category: .everyday,
                keywords: ["convert", "length", "distance", "mass", "weight", "temperature", "volume", "area", "speed", "time", "data", "pressure",
                           "energy", "power", "angle", "fuel", "miles", "kilometers", "pounds", "kilograms", "celsius", "fahrenheit", "cooking",
                           "gigabytes", "metric", "imperial"],
                match: { Suggestion.units($0) },
                makeView: { AnyView(UnitView(input: $0.text ?? "")) }
            ),
            Tool(
                id: "days-between", name: "Days between dates and age", summary: "Count days, or work out an age", inputLabel: "Dates",
                symbol: "calendar", category: .everyday,
                keywords: ["date", "birthday", "born", "weeks", "months", "duration", "difference", "until", "since", "countdown"],
                match: { Suggestion.days($0) },
                makeView: { AnyView(DaysView(input: $0.text ?? "")) }
            ),
            Tool(
                id: "word-counter", name: "Word counter", summary: "Words, lines and reading time", inputLabel: "Text",
                symbol: "text.word.spacing", category: .everyday,
                keywords: ["count", "characters", "letters", "lines", "length", "reading time", "essay"],
                match: { Suggestion.words($0) },
                makeView: { AnyView(WordCountView(text: $0.text ?? "")) }
            ),
            // This tool does not use input. Thus the clipboard never suggests it.
            Tool(
                id: "coin-dice", name: "Coin flip and dice", summary: "Heads or tails, d4 to d100",
                symbol: "dice", category: .everyday,
                keywords: ["random", "toss", "roll", "die", "heads", "tails", "d20", "chance", "pick"],
                makeView: { _ in AnyView(ChanceView()) }
            ),
        ]
    }
}
