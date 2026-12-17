import Core
import Foundation
import SwiftUI

/// A full number that the user types or changes in steps. It stays in `range`.
struct CountField: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        let clamped = Binding { value } set: { value = min(max($0, range.lowerBound), range.upperBound) }
        HStack(spacing: 4) {
            TextField(label, value: clamped, format: .number.grouping(.never))
                .textFieldStyle(.plain)
                .font(Style.code)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Style.textPrimary)
                .padding(.horizontal, 8)
                .frame(width: 52, height: 24)
                .fieldBox()
            Stepper(label, value: clamped, in: range).labelsHidden()
        }
    }
}

/// A secret that the user can only read. The user cannot select it, because a copy of selected text has no concealed
/// marker. Then the clipboard history would keep it. The copy button adds the marker.
struct SecretText: View {
    let label: String
    let text: String

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? " " : text)
                .font(Style.code)
                .foregroundStyle(Style.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: text.count > 100 ? 80 : text.count > 45 ? 48 : 32)
        .fieldBox()
        .accessibilityLabel(label)
    }
}
