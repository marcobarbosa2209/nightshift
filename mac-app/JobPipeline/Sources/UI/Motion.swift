import SwiftUI
import AppKit

enum Motion {
    @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    @MainActor static func a(_ a: Animation) -> Animation? { reduced ? nil : a }
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.84)
}

/// `withAnimation` that respects Reduce Motion.
@MainActor @discardableResult
func animate<R>(_ animation: Animation = .smooth, _ body: () throws -> R) rethrows -> R {
    try withAnimation(Motion.a(animation), body)
}

struct Shimmer: ViewModifier {
    var active: Bool
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content
            .redacted(reason: active ? .placeholder : [])
            .overlay {
                if active && !reduce {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, .white.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.6)
                            .offset(x: phase * geo.size.width * 1.6)
                            .blendMode(.plusLighter)
                    }
                    .mask(content.redacted(reason: .placeholder))
                    .allowsHitTesting(false)
                    .onAppear { withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 } }
                }
            }
            .allowsHitTesting(!active)
            .accessibilityHidden(active)
    }
}

extension View {
    /// Redacted placeholder with a soft shimmer while `loading`.
    func skeleton(_ loading: Bool) -> some View { modifier(Shimmer(active: loading)) }
}
