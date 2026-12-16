import SwiftUI

/// Makes explicitly styled button labels resilient on small phones and with long localized text.
///
/// The label gets two lines first, then scales down to 65% of its size before it
/// is allowed to truncate. Button height remains intrinsic, so a wrapped label
/// also grows the button vertically instead of clipping it.
struct AdaptivePlainButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.trigger()
        } label: {
            adaptiveLabel(configuration.label)
        }
        .buttonStyle(.plain)
    }
}

struct AdaptiveBorderlessButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.trigger()
        } label: {
            adaptiveLabel(configuration.label)
        }
        .buttonStyle(.borderless)
    }
}

struct AdaptiveBorderedButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.trigger()
        } label: {
            adaptiveLabel(configuration.label)
        }
        .buttonStyle(.bordered)
    }
}

struct AdaptiveBorderedProminentButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.trigger()
        } label: {
            adaptiveLabel(configuration.label)
        }
        .buttonStyle(.borderedProminent)
    }
}

@ViewBuilder
private func adaptiveLabel<Content: View>(_ label: Content) -> some View {
    label
        .lineLimit(2)
        .minimumScaleFactor(0.65)
        .multilineTextAlignment(.center)
}

extension PrimitiveButtonStyle where Self == AdaptivePlainButtonStyle {
    static var adaptivePlain: AdaptivePlainButtonStyle { AdaptivePlainButtonStyle() }
}

extension PrimitiveButtonStyle where Self == AdaptiveBorderlessButtonStyle {
    static var adaptiveBorderless: AdaptiveBorderlessButtonStyle { AdaptiveBorderlessButtonStyle() }
}

extension PrimitiveButtonStyle where Self == AdaptiveBorderedButtonStyle {
    static var adaptiveBordered: AdaptiveBorderedButtonStyle { AdaptiveBorderedButtonStyle() }
}

extension PrimitiveButtonStyle where Self == AdaptiveBorderedProminentButtonStyle {
    static var adaptiveBorderedProminent: AdaptiveBorderedProminentButtonStyle {
        AdaptiveBorderedProminentButtonStyle()
    }
}
