#if os(macOS)
import SwiftUI

/// Keep live readings still while controls respond to the user.
struct RunMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) var reduced

    var feedback: Animation { .easeOut(duration: reduced ? 0.08 : 0.11) }
    var change: Animation { reduced ? feedback : .timingCurve(0.2, 0, 0, 1, duration: 0.22) }
    var reveal: AnyTransition {
        .asymmetric(insertion: reduced ? .opacity : .opacity.combined(with: .offset(y: 5)), removal: .identity)
    }
}

/// Animate only the incoming content so two pages never share the same space.
struct RunPageEntrance: ViewModifier {
    var motion = RunMotion()
    @State private var settled = false

    func body(content: Content) -> some View {
        content
            .animation(motion.change) { page in
                page.opacity(settled ? 1 : 0.65)
                    .offset(y: settled || motion.reduced ? 0 : 5)
            }
            .onAppear { settled = true }
    }
}

/// Keep the same neutral contrast hierarchy in both Mac appearances.
extension View {
    func statusHighlight(_ changed: Bool) -> some View {
        background {
            Capsule()
                .fill(.primary.opacity(changed ? 0.12 : 0))
                .padding(.horizontal, -8).padding(.vertical, -4)
                .animation(.easeOut(duration: changed ? 0.12 : 0.26), value: changed)
                .allowsHitTesting(false)
        }
    }

    func runPanelBar(horizontalInset: CGFloat) -> some View {
        padding(.horizontal, horizontalInset).frame(minHeight: 56)
    }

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

/// Give rows that open details a visible target without shifting their contents.
struct RunRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    var motion = RunMotion()

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let hover = enabled && hovering
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(.primary.opacity(pressed ? 0.11 : hover ? 0.06 : 0))
                    .padding(.horizontal, -9).padding(.vertical, 5)
                    .animation(motion.feedback, value: hover)
                    .animation(motion.feedback, value: pressed)
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
            .onHover { hovering = $0 }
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
    var motion = RunMotion()
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let foreground = scheme == .dark ? Color.white : Color.black
        let background = scheme == .dark ? Color.black : Color.white
        let destructive = configuration.role == .destructive
        let label = destructive ? Color.red : foreground.opacity(0.84)
        let border = destructive ? Color.red : Color.primary.opacity(0.15)
        let hover = hovering && enabled
        let pressed = configuration.isPressed && enabled
        return configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(primary ? background : label)
            .padding(.horizontal, 12).frame(minHeight: 32)
            .background(
                foreground.opacity(primary ? (hover ? 1 : 0.93) : (hover ? 0.06 : 0)),
                in: .rect(cornerRadius: 7)
            )
            .animation(motion.feedback, value: hover)
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(primary ? Color.clear : border) }
            .opacity(enabled ? (pressed ? 0.72 : 1) : 0.43)
            .scaleEffect(pressed && !motion.reduced ? 0.97 : 1)
            .animation(pressed ? motion.feedback : motion.change, value: pressed)
            .contentShape(.rect)
            .onHover { hovering = $0 }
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
