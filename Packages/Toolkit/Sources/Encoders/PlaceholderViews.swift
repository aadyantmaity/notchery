import Core
import SwiftUI

struct LoremView: View {
    @ViewState private var unit = Lorem.Unit.paragraphs
    @ViewState private var count = 2
    @ViewState private var startsWithLorem = true
    @ViewState private var seed = UInt64.random(in: .min ... .max)

    private var text: String {
        var generator = SeededGenerator(seed: seed)
        return Lorem.text(count, unit, startsWithLorem: startsWithLorem, using: &generator)
    }

    var body: some View {
        let text = text
        ToolPage("Lorem ipsum") {
            HStack(spacing: 10) {
                CountField(label: "How many", value: $count, range: unit.range)
                Checkbox("Start with “Lorem ipsum”", isOn: $startsWithLorem)
            }
            .padding(.leading, 6)
            TextBox("Placeholder text", text: text, monospaced: false, maxLines: 8)
        } controls: {
            SegmentedChoice("Unit", selection: $unit, options: [(.words, "Words"), (.sentences, "Sentences"), (.paragraphs, "Paragraphs")])
        } footer: {
            StatusLine("\(counted(text.split(whereSeparator: \.isWhitespace).count, "word")), \(counted(text.count, "character"))")
            Button("New") { seed = .random(in: .min ... .max) }.buttonStyle(.notchSecondary)
            CopyButton(text: text)
        }
        .onChange(of: unit) {
            count = switch unit { case .words: 50; case .sentences: 5; case .paragraphs: 2 }
        }
    }
}

struct FakeDataView: View {
    @ViewState private var format = FakeData.Format.json
    @ViewState private var count = 10
    @ViewState private var fields: Set<FakeData.Field> = [.name, .email, .phone, .city]
    @ViewState private var seed = ""
    /// The tool uses this when the seed field is empty.
    @ViewState private var randomSeed = UInt64.random(in: .min ... .max)

    private var text: String {
        var generator = seed.isEmpty ? SeededGenerator(seed: randomSeed) : SeededGenerator(seed: seed)
        return FakeData.text(FakeData.people(count, using: &generator), fields: fields, format: format)
    }

    var body: some View {
        let text = text
        ToolPage("Fake data and names") {
            HStack(spacing: 10) {
                CountField(label: "How many people", value: $count, range: FakeData.counts)
                LineField("Seed", prompt: "Seed, to get the same again", text: $seed)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach([[FakeData.Field.id, .name, .email, .phone], [.company, .city, .birthDate]], id: \.self) { row in
                    HStack(spacing: 14) {
                        ForEach(row, id: \.self) { field in
                            Checkbox(field.title, isOn: Binding { fields.contains(field) } set: {
                                if $0 { fields.insert(field) } else { fields.remove(field) }
                            })
                        }
                    }
                }
            }
            .padding(.leading, 6)
            TextBox("Fake data", text: text, maxLines: 6)
        } controls: {
            SegmentedChoice("Format", selection: $format, options: [(.json, "JSON"), (.csv, "CSV")])
        } footer: {
            if fields.isEmpty {
                StatusLine("Choose at least one column", .failed)
            } else {
                StatusLine("Made up. No email or phone is real.")
            }
            Button("New") { randomSeed = .random(in: .min ... .max) }.buttonStyle(.notchSecondary).disabled(!seed.isEmpty)
                .help(seed.isEmpty ? "Make other people" : "Clear the seed to get other people")
            CopyButton(text: text)
        }
    }
}
