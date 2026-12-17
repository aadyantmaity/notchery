import Core
import SwiftUI

struct PasswordView: View {
    private enum Mode: Hashable { case make, check }
    @ViewState private var mode = Mode.make

    var body: some View {
        switch mode {
        case .make: PasswordMaker { choice }
        case .check: PasswordChecker { choice }
        }
    }

    private var choice: some View {
        SegmentedChoice("Task", selection: $mode, options: [(.make, "Generate"), (.check, "Check")])
    }
}

private struct PasswordMaker<Controls: View>: View {
    @ViewBuilder let controls: Controls
    @ViewState private var recipe = PasswordRecipe()
    @ViewState private var password = ""

    var body: some View {
        ToolPage("Passwords") {
            SecretText(label: "Password", text: password)
            LengthSlider(length: $recipe.length, range: PasswordRecipe.lengths)
            HStack(spacing: 12) {
                Checkbox("A–Z", isOn: $recipe.hasUppercase)
                Checkbox("a–z", isOn: $recipe.hasLowercase)
                Checkbox("0–9", isOn: $recipe.hasDigits)
                Checkbox("!@#", isOn: $recipe.hasSymbols)
                Checkbox("No lookalikes", isOn: $recipe.avoidsLookalikes).help("Leaves out I, l, 1, |, O, 0 and o")
            }
            .padding(.leading, 6)
        } controls: {
            controls
        } footer: {
            if recipe.kinds.isEmpty {
                StatusLine("Choose at least one kind of character", .failed)
            } else {
                StatusLine(SecretNote.text(bits: recipe.bits), SecretNote.kind(bits: recipe.bits))
            }
            Button("New") { generate() }.buttonStyle(.notchSecondary).disabled(recipe.kinds.isEmpty)
            CopyButton(text: password, concealed: true)
        }
        .onChange(of: recipe, initial: true) { generate() }
    }

    private func generate() {
        var generator = SystemRandomNumberGenerator()
        password = recipe.password(using: &generator) ?? ""
    }
}

private struct PasswordChecker<Controls: View>: View {
    @ViewBuilder let controls: Controls
    @ViewState private var password = ""
    @ViewState private var isShown = false

    var body: some View {
        let strength = PasswordStrength(of: password)
        ToolPage("Passwords") {
            HStack(spacing: 6) {
                // The user cannot copy from a secure field. Thus the password cannot go into the clipboard history.
                SecureField("Password to check", text: $password, prompt: Text("Type a password").foregroundStyle(Style.textSecondary))
                    .textFieldStyle(.plain)
                    .font(Style.code)
                    .foregroundStyle(Style.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .fieldBox()
                Button(isShown ? "Hide" : "Show") { isShown.toggle() }.buttonStyle(.notchSecondary).disabled(password.isEmpty)
            }
            if isShown, !password.isEmpty { SecretText(label: "Password", text: password) }
            if !password.isEmpty {
                ProgressBar(value: strength.bits / 100).padding(.horizontal, 6).accessibilityLabel("Estimated strength")
                StatusLine(strength.summary, strength.level <= .weak ? .failed : .plain)
            }
        } controls: {
            controls
        } footer: {
            StatusLine(password.isEmpty ? "It stays on this Mac and is never saved." : PasswordStrength.caveat)
        }
    }
}

struct RandomStringView: View {
    private struct Recipe: Equatable {
        var alphabet = RandomString.Alphabet.alphanumeric
        var custom = "abcdef123456"
        var length = 32
        var characters: [Character] { alphabet.characters(custom: custom) }
    }
    @ViewState private var recipe = Recipe()
    @ViewState private var text = ""

    var body: some View {
        let characters = recipe.characters
        let bits = RandomString.bits(length: recipe.length, characters: characters.count)
        ToolPage("Random string generator") {
            SecretText(label: "Random string", text: text)
            SegmentedChoice("Characters", selection: $recipe.alphabet, options: [
                (.alphanumeric, "Letters and digits"), (.hex, "Hex"), (.digits, "Digits"), (.custom, "Custom"),
            ])
            if recipe.alphabet == .custom {
                LineField("Characters to use", prompt: "Characters to use", text: $recipe.custom)
            }
        } controls: {
            CountField(label: "Length", value: $recipe.length, range: RandomString.lengths)
        } footer: {
            if characters.count < 2 {
                StatusLine("Type at least two different characters", .failed)
            } else {
                StatusLine(SecretNote.text(bits: bits), SecretNote.kind(bits: bits))
            }
            Button("New") { generate() }.buttonStyle(.notchSecondary).disabled(characters.count < 2)
            CopyButton(text: text, concealed: true)
        }
        .onChange(of: recipe, initial: true) { generate() }
    }

    private func generate() {
        var generator = SystemRandomNumberGenerator()
        let characters = recipe.characters
        text = characters.count < 2 ? "" : RandomString.make(length: recipe.length, from: characters, using: &generator)
    }
}

/// The text for a secret from this tool, where the strength is known and is not an estimate.
enum SecretNote {
    static func text(bits: Double) -> String {
        let whole = "\(Int(bits.rounded(.down))) random bits"
        return switch PasswordStrength.level(bits: bits) {
        case .veryWeak, .weak: "\(whole), too few for a password"
        case .fair: "\(whole), fine for most sign-ins"
        case .strong: "\(whole), very hard to guess"
        }
    }

    static func kind(bits: Double) -> StatusLine.Kind { PasswordStrength.level(bits: bits) <= .weak ? .failed : .plain }
}

private struct LengthSlider: View {
    @Binding var length: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 10) {
            Text("Length").font(Style.caption).foregroundStyle(Style.textSecondary).accessibilityHidden(true)
            Slider(value: Binding { Double(length) } set: { length = Int($0.rounded()) },
                   in: Double(range.lowerBound)...Double(range.upperBound)) { Text("Length") }
                .labelsHidden()
                .controlSize(.small)
                .tint(Style.fillAccent)
                .accessibilityValue(String(length))
            Text(String(length)).font(Style.code).foregroundStyle(Style.textPrimary).frame(width: 22, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 6)
    }
}
