import AppKit
import PrefillBridge
import QuartzCore
import SwiftUI

/// Observable state backing Prefill's unified full-element takeover box (and optional floating card mode).
@MainActor
final class OverlayModel: ObservableObject {
    @Published var isTakeoverBox: Bool = true
    @Published var appControl: AnyView?
    @Published var suggestions: [String] = []
    @Published var index: Int = 0
    @Published var sourceKind: String = ""
    @Published var latencyLabel: String = ""
    @Published var hintText: String = ""
    @Published var fontSize: CGFloat = 14
    @Published var isSingleLineField: Bool = false
    @Published var sampledBackground: SampledFieldColor? = nil
    @Published var cornerRadius: CGFloat = 12
    var onSelect: ((Int) -> Void)?
    var onPrev: (() -> Void)?
    var onNext: (() -> Void)?
    var onAcceptCurrent: (() -> Void)?

    var currentText: String {
        suggestions.indices.contains(index) ? suggestions[index] : ""
    }
}

/// Compact vector logo + latency badge.
private struct SourceLogoBadge: View {
    let source: String
    let latency: String

    var body: some View {
        HStack(spacing: 4) {
            icon
            if !latency.isEmpty {
                Text(latency)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.06)))
        .help(source)
    }

    @ViewBuilder
    private var icon: some View {
        switch source {
        case "anthropic":
            ClaudeStarburstShape()
                .fill(Color.secondary)
                .frame(width: 11, height: 11)
        case "jev":
            JevMarkShape()
                .fill(Color.secondary)
                .frame(width: 11, height: 11)
        case "prewarm":
            Image(systemName: "bolt.fill")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
        case "vision":
            Image(systemName: "eye.fill")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
        case "openrouter":
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
        default:
            Image(systemName: "cpu")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }
}

private struct ClaudeStarburstShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let rays = 10
        let outerR = min(rect.width, rect.height) * 0.5
        let innerR = outerR * 0.24
        for i in 0..<(rays * 2) {
            let angle = (Double(i) * .pi / Double(rays)) - .pi / 2
            let r = i.isMultiple(of: 2) ? outerR : innerR
            let pt = CGPoint(x: c.x + CGFloat(cos(angle)) * r, y: c.y + CGFloat(sin(angle)) * r)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}

private struct JevMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let rx = rect.width * 0.5
        let ry = rect.height * 0.5
        let pinch: CGFloat = 0.28
        path.move(to: CGPoint(x: c.x, y: c.y - ry))
        path.addQuadCurve(to: CGPoint(x: c.x + rx, y: c.y), control: CGPoint(x: c.x + rx * pinch, y: c.y - ry * pinch))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + ry), control: CGPoint(x: c.x + rx * pinch, y: c.y + ry * pinch))
        path.addQuadCurve(to: CGPoint(x: c.x - rx, y: c.y), control: CGPoint(x: c.x - rx * pinch, y: c.y + ry * pinch))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - ry), control: CGPoint(x: c.x - rx * pinch, y: c.y - ry * pinch))
        path.closeSubpath()
        return path
    }
}

private struct PrefillOverlayButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Feedback(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct Feedback: View {
        let label: ButtonStyleConfiguration.Label
        let isPressed: Bool
        @State private var isHovered = false

        var body: some View {
            label
                .background {
                    if isHovered || isPressed {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.primary.opacity(isPressed ? 0.16 : 0.08))
                    }
                }
                .onHover { isHovered = $0 }
        }
    }
}

/// Unified full-element takeover surface: cleanly covers the entire text box container (e.g. Slack's
/// full rounded composer or T3 Code's input card) with the ghost suggestion + blinking end caret +
/// integrated footer controls — zero floating pill overlap, zero double borders, zero double cursors.
private struct OverlayRootView: View {
    @ObservedObject var model: OverlayModel

    private var suggestionForeground: Color {
        if let bg = model.sampledBackground {
            // Crisp, legible ghost tint matched to sampled field luminance.
            return Color(white: bg.ghostTextWhite)
        }
        return Color.primary.opacity(0.68)
    }

    var body: some View {
        Group {
            if model.isTakeoverBox {
                takeoverBoxView
            } else {
                fullCardView
            }
        }
        .background {
            if model.isTakeoverBox, let bg = model.sampledBackground {
                RoundedRectangle(cornerRadius: model.cornerRadius, style: .continuous)
                    .fill(Color(nsColor: NSColor(srgbRed: bg.red, green: bg.green, blue: bg.blue, alpha: 1.0)))
            } else {
                VisualEffectBackground(material: .popover, blendingMode: .behindWindow)
                    .clipShape(RoundedRectangle(cornerRadius: model.isTakeoverBox ? model.cornerRadius : 11, style: .continuous))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: model.isTakeoverBox ? model.cornerRadius : 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: model.isTakeoverBox ? model.cornerRadius : 11, style: .continuous)
                .strokeBorder(
                    model.isTakeoverBox ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.14),
                    lineWidth: model.isTakeoverBox ? 1.25 : 1
                )
        )
    }

    private var takeoverBoxView: some View {
        let display = model.isSingleLineField
            ? model.currentText.replacingOccurrences(of: "\n", with: " ")
            : model.currentText

        return VStack(alignment: .leading, spacing: 0) {
            // Clickable suggestion body with calm blinking end-of-text caret
            Button {
                model.onAcceptCurrent?()
            } label: {
                TimelineView(.periodic(from: .now, by: 0.58)) { timeline in
                    let phaseOn = Int(timeline.date.timeIntervalSinceReferenceDate / 0.58).isMultiple(of: 2)
                    let caretImg = Self.caretImage(
                        height: max(13, model.fontSize * 1.08),
                        color: NSColor.controlAccentColor.withAlphaComponent(phaseOn ? 0.78 : 0.22)
                    )

                    (Text(display)
                        .font(.system(size: model.fontSize, weight: .regular))
                        .foregroundStyle(suggestionForeground)
                     + Text("\u{200A}")
                     + Text(Image(nsImage: caretImg)).baselineOffset(-1.5))
                        .lineLimit(8)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PrefillOverlayButtonStyle())

            Divider()
                .opacity(0.28)

            // Integrated slim footer bar (sits right inside the box — never covers messages above!)
            HStack(spacing: 8) {
                if let control = model.appControl { control }
                if model.suggestions.count > 1 {
                    HStack(spacing: 3) {
                        Button { model.onPrev?() } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 2)
                        }
                        .buttonStyle(PrefillOverlayButtonStyle())

                        Text("\(model.index + 1)/\(model.suggestions.count)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.85))

                        Button { model.onNext?() } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 2)
                        }
                        .buttonStyle(PrefillOverlayButtonStyle())
                    }
                    .foregroundStyle(.secondary)
                }

                if !model.sourceKind.isEmpty {
                    SourceLogoBadge(source: model.sourceKind, latency: model.latencyLabel)
                }

                Spacer(minLength: 8)

                Text(model.hintText)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Button { model.onAcceptCurrent?() } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                }
                .buttonStyle(PrefillOverlayButtonStyle())
            }
            .padding(.horizontal, 12)
            .frame(height: 29)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fullCardView: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(model.suggestions.enumerated()), id: \.offset) { idx, item in
                let selected = idx == model.index
                Button {
                    model.onSelect?(idx)
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(idx + 1)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(selected ? Color(nsColor: .selectedControlTextColor) : Color.secondary)
                            .frame(width: 17, height: 17)
                            .background(
                                Circle().fill(selected ? Color(nsColor: .selectedControlColor) : Color.primary.opacity(0.08))
                            )
                            .padding(.top, 1)

                        Text(item.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.system(size: 13, weight: selected ? .medium : .regular))
                            .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.78))
                            .multilineTextAlignment(.leading)
                            .lineLimit(selected ? 6 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(selected ? Color.accentColor.opacity(0.14) : Color.clear)
                    )
                }
                .buttonStyle(PrefillOverlayButtonStyle())
            }

            Divider()
                .opacity(0.35)
                .padding(.vertical, 2)

            HStack(spacing: 8) {
                if let control = model.appControl { control }
                if !model.sourceKind.isEmpty {
                    SourceLogoBadge(source: model.sourceKind, latency: model.latencyLabel)
                }
                Spacer(minLength: 6)
                Text(model.hintText)
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
        }
        .padding(8)
        .frame(width: 420)
    }

    private static func caretImage(height: CGFloat, color: NSColor) -> NSImage {
        let width: CGFloat = 1.75
        let size = NSSize(width: width, height: height)
        let img = NSImage(size: size)
        img.lockFocus()
        color.setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 0.85, yRadius: 0.85).fill()
        img.unlockFocus()
        return img
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

/// Manages Prefill's single unified non-activating panel:
/// - **Takeover mode (default):** snaps one crisp rounded container directly over the entire focused
///   text box (or composer container in Slack/T3 Code/Messages), embedding both the ghost suggestion
///   and the compact footer controls in one cohesive element.
/// - **Card mode:** optional multi-row floating card near the cursor.
@MainActor
final class Overlay {
    private let panel: NSPanel
    private let model = OverlayModel()
    private let hosting: NSHostingView<OverlayRootView>
    private var caretAnchor: CGRect = .zero
    private var containerAnchor: CGRect?

    var onAcceptAtIndex: ((Int) -> Void)?

    var isVisible: Bool { panel.isVisible }
    var suggestions: [String] { model.suggestions }
    func setAppControl(_ view: AnyView) { model.appControl = view }

    var index: Int { model.index }
    var current: String? { model.suggestions.indices.contains(model.index) ? model.suggestions[model.index] : nil }
    var frame: CGRect { panel.frame }

    init() {
        hosting = NSHostingView(rootView: OverlayRootView(model: model))
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        // Keep the suggestion in the ordinary window stack so another app can cover it.
        panel.level = .normal
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .none
        panel.contentView = hosting

        model.onSelect = { [weak self] idx in
            guard let self else { return }
            self.model.index = idx
            self.onAcceptAtIndex?(idx)
        }
        model.onPrev = { [weak self] in self?.prev() }
        model.onNext = { [weak self] in self?.next() }
        model.onAcceptCurrent = { [weak self] in
            guard let self else { return }
            self.onAcceptAtIndex?(self.model.index)
        }
    }

    func showTakeover(
        _ items: [String],
        caretCocoa: CGRect,
        containerCocoa: CGRect?,
        isSingleLine: Bool,
        sampledBackground: SampledFieldColor?,
        source: String,
        latency: String,
        hint: String
    ) {
        guard !items.isEmpty else { hide(); return }
        model.isTakeoverBox = true
        model.suggestions = items
        model.index = 0
        model.sourceKind = source
        model.latencyLabel = latency
        model.hintText = hint
        model.isSingleLineField = isSingleLine
        model.sampledBackground = sampledBackground
        model.fontSize = inferredFontSize(caret: caretCocoa, container: containerCocoa, isSingleLine: isSingleLine)
        model.cornerRadius = (containerCocoa?.height ?? 0) >= 64 ? 12 : 9
        caretAnchor = caretCocoa
        containerAnchor = containerCocoa
        applyAppearance(for: sampledBackground)

        layoutPanel()
        present()
    }

    func showCard(
        _ items: [String],
        anchorCocoa: CGRect,
        sampledBackground: SampledFieldColor? = nil,
        source: String,
        latency: String,
        hint: String
    ) {
        guard !items.isEmpty else { hide(); return }
        model.isTakeoverBox = false
        model.suggestions = items
        model.index = 0
        model.sourceKind = source
        model.latencyLabel = latency
        model.hintText = hint
        caretAnchor = anchorCocoa
        containerAnchor = nil
        applyAppearance(for: sampledBackground)

        layoutPanel()
        present()
    }

    /// Silently appends newly streamed suggestions (#2, #3...) while #1 is already visible, with zero flicker.
    func updateSuggestions(_ items: [String]) {
        guard isVisible, !items.isEmpty else { return }
        let currentIndex = min(model.index, items.count - 1)
        let currentTextChanged = !model.suggestions.indices.contains(currentIndex)
            || model.suggestions[currentIndex] != items[currentIndex]
        model.suggestions = items
        model.index = max(0, currentIndex)
        if currentTextChanged {
            layoutPanel()
        }
    }

    func next() {
        guard !model.suggestions.isEmpty else { return }
        model.index = (model.index + 1) % model.suggestions.count
        layoutPanel()
    }

    func prev() {
        guard !model.suggestions.isEmpty else { return }
        model.index = (model.index - 1 + model.suggestions.count) % model.suggestions.count
        layoutPanel()
    }

    func hide() {
        panel.alphaValue = 0
        panel.orderOut(nil)
        model.suggestions = []
        model.index = 0
        model.sampledBackground = nil
    }

    private func present() {
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func applyAppearance(for sampled: SampledFieldColor?) {
        guard let sampled else {
            panel.appearance = nil
            return
        }
        panel.appearance = NSAppearance(named: sampled.isLight ? .aqua : .darkAqua)
    }

    private func inferredFontSize(caret: CGRect, container: CGRect?, isSingleLine: Bool) -> CGFloat {
        if caret.width <= 12, caret.height >= 12, caret.height <= 36 {
            return min(max(caret.height * 0.78, 13.5), 18)
        }
        if isSingleLine, let c = container, c.height >= 18, c.height <= 44 {
            return min(max(c.height * 0.44, 13.5), 16)
        }
        return 14.5
    }

    private func layoutPanel() {
        let baseRect = containerAnchor ?? caretAnchor
        let screen = NSScreen.screens.first { $0.frame.intersects(baseRect) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame

        if model.isTakeoverBox {
            let effectiveWidth = min(max(baseRect.width, 320), max(240, vf.width - 16))
            let display = model.isSingleLineField
                ? model.currentText.replacingOccurrences(of: "\n", with: " ")
                : model.currentText
            let font = NSFont.systemFont(ofSize: model.fontSize, weight: .regular)
            let textRect = (display as NSString).boundingRect(
                with: NSSize(width: max(80, effectiveWidth - 36), height: 220),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]
            )
            let targetFrame = ContainerLayout.takeoverFrame(
                containerRect: baseRect,
                measuredTextHeight: textRect.height,
                visibleScreenFrame: vf,
                fullScreenFrame: screen.frame
            )
            panel.setFrame(targetFrame, display: true)
            return
        }

        // Classic floating multi-row Card mode
        hosting.invalidateIntrinsicContentSize()
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let w = max(240, min(440, ceil(size.width)))
        let h = max(56, min(420, ceil(size.height)))
        var origin = NSPoint(x: caretAnchor.minX, y: caretAnchor.minY - 8 - h)
        if origin.y < vf.minY + 4 {
            origin.y = caretAnchor.maxY + 8
        }
        origin.x = min(max(origin.x, vf.minX + 6), vf.maxX - w - 6)
        origin.y = min(max(origin.y, vf.minY + 6), vf.maxY - h - 6)
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: w, height: h)), display: true)
    }
}
