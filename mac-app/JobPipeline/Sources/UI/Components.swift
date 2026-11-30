import SwiftUI

// MARK: Surfaces

struct CardModifier: ViewModifier {
    var radius: CGFloat = Theme.cardRadius
    func body(content: Content) -> some View {
        content
            .background(Theme.card, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.line, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
    }
}
extension View {
    func card(radius: CGFloat = Theme.cardRadius) -> some View { modifier(CardModifier(radius: radius)) }
    func tile(radius: CGFloat = Theme.tileRadius) -> some View { background(Theme.fill, in: .rect(cornerRadius: radius)) }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.7).foregroundStyle(Theme.fg2)
    }
}

// MARK: Pills, avatars

struct Pill: View {
    let text: String
    var fg: Color = Theme.mute
    var bg: Color = Theme.muteBg
    var size: CGFloat = 11
    var body: some View {
        Text(text).font(.system(size: size, weight: .semibold)).foregroundStyle(fg)
            .padding(.horizontal, 9).padding(.vertical, 3).background(bg, in: .capsule)
            .lineLimit(1).fixedSize()
    }
}
struct StatusPill: View {
    let kind: StatusKind
    var size: CGFloat = 11
    var body: some View { Pill(text: kind.label, fg: kind.fg, bg: kind.bg, size: size) }
}

struct Avatar: View {
    let name: String
    var size: CGFloat = 36
    var body: some View {
        let t = avatarTint(name)
        Text(String(name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"))
            .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
            .foregroundStyle(t.1)
            .frame(width: size, height: size)
            .background(t.0, in: .rect(cornerRadius: size * 0.3))
            .accessibilityHidden(true)
    }
}

// MARK: Buttons

struct PrimaryButtonStyle: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 16 : 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 28 : 16).padding(.vertical, large ? 15 : 8)
            .background(Theme.sel.opacity(enabled ? 1 : 0.4), in: .capsule)
            .shadow(color: Theme.sel.opacity(enabled ? 0.3 : 0), radius: 8, y: 4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.a(.snappy(duration: 0.18)), value: configuration.isPressed)
    }
}
struct SoftButtonStyle: ButtonStyle {
    var tint: Color = Theme.fg
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint.opacity(enabled ? 1 : 0.4))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Theme.fill.opacity(configuration.isPressed ? 1.6 : 1), in: .capsule)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.a(.snappy(duration: 0.18)), value: configuration.isPressed)
    }
}
extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { .init() }
    static var primaryLarge: PrimaryButtonStyle { .init(large: true) }
}
extension ButtonStyle where Self == SoftButtonStyle {
    static var soft: SoftButtonStyle { .init() }
}

struct Kbd: View {
    let text: String
    var onPrimary = false
    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundStyle(onPrimary ? .white : Theme.fg2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(onPrimary ? Color.white.opacity(0.22) : Theme.fill, in: .rect(cornerRadius: 4))
    }
}

// MARK: Progress ring

struct ProgressRing: View {
    var progress: Double
    var lineWidth: CGFloat = 10
    var tint: Color = Theme.sel
    var body: some View {
        ZStack {
            Circle().stroke(Theme.track, lineWidth: lineWidth)
            Circle().trim(from: 0, to: max(0, min(1, progress)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0.001 ? 1 : 0)
        }
        .animation(Motion.a(.smooth(duration: 0.7)), value: progress)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }
}

// MARK: Banners, empty states

struct Banner: View {
    enum Kind { case info, warning, error, success }
    var kind: Kind
    var symbol: String
    var title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?
    var body: some View {
        let (fg, bg): (Color, Color) = switch kind {
        case .info: (Theme.info, Theme.infoBg); case .warning: (Theme.warn, Theme.warnBg)
        case .error: (Theme.err, Theme.errBg); case .success: (Theme.ok, Theme.okBg)
        }
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(fg)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg)
                // No fixedSize here: when AppKit asks for the window's minimum size it proposes zero width, and a
                // vertically fixed text then wraps word by word into a column taller than the window, which pushed
                // the whole window content up under the toolbar whenever a banner showed.
                if let message { Text(message).font(.system(size: 12)).foregroundStyle(Theme.fg2).lineLimit(3) }
            }
            Spacer(minLength: 8)
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.soft).controlSize(.small) }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(bg, in: .rect(cornerRadius: 14))
        .background(Theme.card, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

struct EmptyState: View {
    var symbol: String
    var title: String
    var message: String
    var tint: Color = Theme.fg2
    var actionTitle: String?
    var action: (() -> Void)?
    var bounce: Bool = false
    /// Fill the space it's given (default) or hug its content.
    var fill: Bool = true
    @State private var appeared = false
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 38, weight: .light)).foregroundStyle(tint)
                .symbolEffect(.bounce, value: bounce ? appeared : false)
                .padding(.bottom, 4)
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.fg)
            Text(message).font(.system(size: 13)).foregroundStyle(Theme.fg2).multilineTextAlignment(.center).frame(maxWidth: 340)
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.soft).padding(.top, 6) }
        }
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil).padding(fill ? 30 : 10)
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
        .onAppear { appeared = true }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Segmented control with sliding lens

struct LensPicker<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var compact = false
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { item in
                let on = item.0 == selection
                Button { animate(Motion.spring) { selection = item.0 } } label: {
                    Text(item.1).font(.system(size: 12.5, weight: on ? .semibold : .medium)).lineLimit(1).fixedSize()
                        .foregroundStyle(on ? Theme.fg : Theme.fg2)
                        .padding(.horizontal, compact ? 10 : 14).padding(.vertical, 5)
                        .background {
                            if on {
                                Capsule().fill(Theme.card).shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "lens", in: ns)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3).background(Theme.fill, in: .capsule)
    }
}

// MARK: Flow layout (chips)

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? 600, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(bounds.width, subviews)
        for (i, p) in r.points.enumerated() { subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
    /// Lays items out left to right, wrapping when a row is full; items are centred vertically within their row.
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        var pts: [CGPoint] = [], heights: [CGFloat] = [], rowStart = 0
        func finishRow(upTo end: Int) {
            for i in rowStart..<end { pts[i].y += (rowH - heights[i]) / 2 }
        }
        for (i, s) in subviews.enumerated() {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > width && x > 0 { finishRow(upTo: i); rowStart = i; x = 0; y += rowH + spacing; rowH = 0 }
            pts.append(CGPoint(x: x, y: y)); heights.append(sz.height)
            x += sz.width + spacing; rowH = max(rowH, sz.height); maxX = max(maxX, x - spacing)
        }
        finishRow(upTo: subviews.count)
        return (CGSize(width: maxX, height: y + rowH), pts)
    }
}

struct Chip: View {
    let text: String
    var onRemove: (() -> Void)?
    var body: some View {
        HStack(spacing: 5) {
            Text(text).font(.system(size: 12.5)).lineLimit(1)
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.fg2).accessibilityLabel("Remove \(text)")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5).background(Theme.fill, in: .capsule)
        .transition(.scale(scale: 0.8).combined(with: .opacity))
    }
}

// MARK: Misc

struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.4)); copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
                .foregroundStyle(copied ? Theme.ok : Theme.fg2).frame(width: 22, height: 22)
        }
        .buttonStyle(.plain).help("Copy").accessibilityLabel("Copy")
        .animation(Motion.a(.snappy), value: copied)
    }
}

struct HRule: View { var body: some View { Rectangle().fill(Theme.line).frame(height: 0.5) } }

struct LinkButton: View {
    let title: String
    let action: () -> Void
    var body: some View { Button(action: action) { Text("\(title) ›") }.buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.acc) }
}

extension View {
    func offlineDisabled(_ online: Bool) -> some View {
        disabled(!online).help(online ? "" : "You're offline")
    }
}
