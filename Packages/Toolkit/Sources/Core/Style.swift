import SwiftUI

/// The colors and fonts of the design. The panel is always dark, because the notch is always black.
/// Use these values in each tool. Do not use other values.
public enum Style {
    public static let textPrimary = Color.white.opacity(0.95)
    public static let textSecondary = Color.white.opacity(0.7)
    public static let textAccent = Color(red: 0x7D / 255, green: 0xBB / 255, blue: 1)
    public static let textDone = Color(red: 0x66 / 255, green: 0xDD / 255, blue: 0x83 / 255)
    public static let textNeedsYou = Color(red: 1, green: 0xB9 / 255, blue: 0x5C / 255)
    public static let textFailed = Color(red: 1, green: 0x8E / 255, blue: 0x86 / 255)
    public static let fillControl = Color.white.opacity(0.12)
    public static let fillSelected = Color(red: 0x3B / 255, green: 0x94 / 255, blue: 1).opacity(0.28)
    public static let fillAccent = Color(red: 0x0A / 255, green: 0x6F / 255, blue: 0xE8 / 255)
    public static let fillField = Color.black.opacity(0.28)
    public static let separator = Color.white.opacity(0.13)

    /// Names and titles.
    public static let headline = Font.system(size: 13, weight: .semibold)
    public static let body = Font.system(size: 13)
    public static let button = Font.system(size: 13, weight: .medium)
    public static let caption = Font.system(size: 11)
    public static let captionStrong = Font.system(size: 11, weight: .semibold)
    public static let code = Font.system(size: 11.5, design: .monospaced)

    public static let rowHeight: CGFloat = 32
    public static let sectionSpacing: CGFloat = 10
}

extension NotchActivity.Tint {
    public var color: Color {
        switch self {
        case .plain: .white
        case .green: Style.textDone
        case .orange: Style.textNeedsYou
        case .red: Style.textFailed
        case .blue: Style.textAccent
        }
    }
}


/// The two types of button. Show a maximum of one `.notchPrimary` button at a time.
public struct NotchButtonStyle: ButtonStyle {
    let isPrimary: Bool
    @Environment(\.isEnabled) private var isEnabled
    @ViewState private var isHovering = false

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Style.button)
            .labelStyle(CompactLabelStyle())
            .lineLimit(1)
            .foregroundStyle(isPrimary ? .white : Style.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(isPrimary ? Style.fillAccent : Style.fillControl, in: .capsule)
            .overlay { Capsule().fill(.white.opacity(configuration.isPressed ? 0.16 : isHovering ? 0.07 : 0)) }
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovering = $0 }
            .fixedSize()
    }
}

extension ButtonStyle where Self == NotchButtonStyle {
    public static var notchPrimary: NotchButtonStyle { NotchButtonStyle(isPrimary: true) }
    public static var notchSecondary: NotchButtonStyle { NotchButtonStyle(isPrimary: false) }
}

private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 11, weight: .medium))
            configuration.title
        }
    }
}

/// A small number of choices in a capsule, such as Pretty and Minify.
public struct SegmentedChoice<Value: Hashable>: View {
    private let label: String
    @Binding private var selection: Value
    private let options: [(value: Value, title: String)]

    /// VoiceOver reads `label`.
    public init(_ label: String, selection: Binding<Value>, options: [(value: Value, title: String)]) {
        self.label = label
        _selection = selection
        self.options = options
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(Style.button)
                        .foregroundStyle(Style.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 20)
                        .background(isSelected ? Style.fillControl : .clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Style.fillControl, in: .capsule)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

extension View {
    /// The box around text and other content that the user can change.
    public func fieldBox() -> some View {
        background(Style.fillField, in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Style.separator) }
    }
}
