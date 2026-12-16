import SwiftUI

/// Makes explicitly styled button labels resilient on small phones and with long localized text.
/// Let multiline labels use their intrinsic height and preserve their own alignment.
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
        .lineLimit(nil)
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
