import SwiftUI

// The look of the app: black, white and one red. The red is only for what is live or switched on, and for leaving.

extension Color {
    /// Behind white symbols and text.
    static let signal = Color(red: 0.827, green: 0.125, blue: 0.165)
    /// For text and small dots, on white and on black.
    static let readableSignal = Color(uiColor: UIColor { traits in
        return traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.4, blue: 0.42, alpha: 1)
            : UIColor(red: 0.827, green: 0.125, blue: 0.165, alpha: 1)
    })
    static let paper = Color(uiColor: .systemBackground)
}

// MARK: - Logo

/// The two rings from an eye test, joined to a pair of glasses. Apart, they are still coming together.
struct Rings: View {
    var isJoined = true

    /// The measures are those of the app's icon.
    private static let width: CGFloat = 888
    private static let height: CGFloat = 396

    var body: some View {
        GeometryReader { geometry in
            let unit = geometry.size.width / Self.width
            ZStack(alignment: .topLeading) {
                Ring(center: CGPoint(x: 198 * unit, y: 198 * unit), radius: 152 * unit, gap: .zero)
                    .stroke(Color.primary, lineWidth: 92 * unit)
                    .offset(x: self.isJoined ? 0 : -70 * unit)
                Ring(center: CGPoint(x: 690 * unit, y: 198 * unit), radius: 152 * unit, gap: .degrees(180))
                    .stroke(Color.primary, lineWidth: 92 * unit)
                    .offset(x: self.isJoined ? 0 : 70 * unit)
                Rectangle()
                    .fill(Color.signal)
                    .frame(width: 224 * unit, height: 64 * unit)
                    .scaleEffect(x: self.isJoined ? 1 : 0)
                    .offset(x: 332 * unit, y: 166 * unit)
            }
        }
        .aspectRatio(Self.width / Self.height, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private struct Ring: Shape {
        let center: CGPoint
        let radius: CGFloat
        /// Where the opening is.
        let gap: Angle

        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.addArc(
                center: self.center,
                radius: self.radius,
                startAngle: self.gap + .degrees(28.3),
                endAngle: self.gap + .degrees(331.7),
                clockwise: false
            )
            return path
        }
    }
}

// MARK: - Glass

private struct SavesPowerKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Glass over a video has to be drawn again for every picture. Low power mode does without.
    var savesPower: Bool {
        get { return self[SavesPowerKey.self] }
        set { self[SavesPowerKey.self] = newValue }
    }
}

private struct DarkGlass<Outline: Shape>: ViewModifier {
    let outline: Outline

    @Environment(\.savesPower) private var savesPower

    func body(content: Content) -> some View {
        if self.savesPower {
            content.background(Color.black.opacity(0.75), in: self.outline)
        } else if #available(iOS 26.0, *) {
            // Tinted, or white text would be lost over a bright video.
            content.glassEffect(.regular.tint(Color.black.opacity(0.5)), in: self.outline)
        } else {
            content.background {
                self.outline
                    .fill(.ultraThinMaterial)
                    .overlay(self.outline.fill(Color.black.opacity(0.3)))
                    .environment(\.colorScheme, .dark)
            }
        }
    }
}

extension View {
    /// Dark glass for white text and symbols over a picture.
    func darkGlass(in outline: some Shape) -> some View {
        return self.modifier(DarkGlass(outline: outline))
    }
}

/// A round button of glass, for the top of the call.
struct GlassButton: View {
    let title: String
    let image: String
    let action: () -> Void

    init(_ title: String, image: String, action: @escaping () -> Void) {
        self.title = title
        self.image = image
        self.action = action
    }

    var body: some View {
        Button(action: self.action) {
            Image(systemName: self.image)
                .font(.title3.weight(.medium))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .contentShape(Circle())
                .darkGlass(in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(self.title)
    }
}

// MARK: - Buttons and choices

/// The one thing to do on a screen: black on white, or white on black.
struct WideButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WideLabel(configuration: configuration)
    }

    private struct WideLabel: View {
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            self.configuration.label
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.paper)
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(Color.primary, in: Capsule())
                .opacity(self.configuration.isPressed ? 0.7 : self.isEnabled ? 1 : 0.45)
        }
    }
}

struct Choice<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    let explanation: String
    var isLowPower = false

    var id: Value { return self.value }

    init(_ title: String, _ explanation: String, _ value: Value, isLowPower: Bool = false) {
        self.value = value
        self.title = title
        self.explanation = explanation
        self.isLowPower = isLowPower
    }
}

/// A few choices next to each other, or below each other when the text is very large.
struct Segments<Value: Hashable>: View {
    let choices: [Choice<Value>]
    @Binding var selection: Value

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = self.dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))

        layout {
            ForEach(self.choices) { choice in
                let isSelected = choice.value == self.selection
                Button {
                    self.selection = choice.value
                } label: {
                    HStack(spacing: 5) {
                        if choice.isLowPower {
                            Image(systemName: "leaf.fill")
                                .font(.footnote)
                                .accessibilityLabel("Low power")
                        }
                        Text(choice.title)
                    }
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(isSelected ? Color.paper : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(isSelected ? Color.primary : Color.clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

/// A page with choices that need explaining.
struct ChoicePage<Value: Hashable>: View {
    let title: String
    let choices: [Choice<Value>]
    @Binding var selection: Value
    var footer = ""

    var body: some View {
        List {
            Section {
                ForEach(self.choices) { choice in
                    let isSelected = choice.value == self.selection
                    Button {
                        self.selection = choice.value
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(choice.title)
                                        .font(.body.weight(.semibold))
                                    if choice.isLowPower {
                                        Image(systemName: "leaf.fill")
                                            .font(.footnote)
                                            .accessibilityLabel("Low power")
                                    }
                                }
                                Text(choice.explanation)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            } footer: {
                Text(self.footer)
            }
        }
        .navigationTitle(self.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - People and groups

/// The picture of a person or a group from Telegram, filling the space it gets. Until it is there, the first letter.
struct TelegramPhoto: View {
    let telegram: TelegramService
    let id: Int64
    let name: String
    var isLarge = false

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(uiColor: .systemGray5)
                if let image = self.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Text(self.name.prefix(1).uppercased())
                        .font(.system(size: min(geometry.size.width, geometry.size.height) * 0.42, weight: .bold))
                        .foregroundStyle(.primary)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .task(id: self.id) {
            if let path = await self.telegram.photo(of: self.id, isLarge: self.isLarge) {
                self.image = UIImage(contentsOfFile: path)
            }
        }
    }
}

/// Round, with a thick ring while the person speaks.
struct Avatar: View {
    let telegram: TelegramService
    let id: Int64
    let name: String
    let size: CGFloat
    var isSpeaking = false

    var body: some View {
        TelegramPhoto(telegram: self.telegram, id: self.id, name: self.name, isLarge: self.size > 80)
            .frame(width: self.size, height: self.size)
            .clipShape(Circle())
            .overlay {
                if self.isSpeaking {
                    Circle()
                        .stroke(Color.primary, lineWidth: max(self.size * 0.06, 3))
                        .padding(-max(self.size * 0.06, 3))
                }
            }
    }
}

/// A red dot and what is going on.
struct LiveLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Color.readableSignal)
                .frame(width: 9, height: 9)
            Text(self.text)
        }
    }
}
