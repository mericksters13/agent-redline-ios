#if os(macOS)
import SwiftUI

/// Keep the same neutral contrast hierarchy in both Mac appearances.
extension View {
    func runSurface(radius: CGFloat = 11) -> some View {
        background(.background, in: .rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.1)) }
    }

    func runGroup() -> some View {
        padding(.horizontal, 19).runSurface()
    }

    func runColumn() -> some View {
        frame(maxWidth: 682, alignment: .leading)
            .padding(.horizontal, 32).padding(.vertical, 48)
            .frame(maxWidth: .infinity)
    }

    func runButton(primary: Bool = false) -> some View {
        buttonStyle(RunButtonStyle(primary: primary))
    }
}

struct RunValueStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline) {
            configuration.label.foregroundStyle(.secondary)
            Spacer(minLength: 8)
            configuration.content.fontWeight(.medium).multilineTextAlignment(.trailing)
        }
    }
}

private struct RunButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let foreground = scheme == .dark ? Color.white : Color.black
        let background = scheme == .dark ? Color.black : Color.white
        return configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(primary ? background : foreground.opacity(0.84))
            .padding(.horizontal, 12).frame(minHeight: 32)
            .background(primary ? foreground.opacity(0.93) : Color.clear, in: .rect(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(primary ? 0 : 0.15)) }
            .contentShape(.rect)
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.43)
    }
}

struct RunDetail: View {
    let title: String
    let description: String

    init(_ title: String, _ description: String) {
        self.title = title
        self.description = description
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 14, weight: .medium))
            Text(description).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .padding(.vertical, 4)
    }
}
#endif
