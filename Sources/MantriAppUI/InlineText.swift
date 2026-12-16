import AppKit
import SwiftUI

/// Marks characters that stay together on one line. See `InlineText`.
enum KeptOnOneLine: AttributedStringKey {
    typealias Value = Bool
    static let name = "MantriKeptOnOneLine"
}

/// Text with inline formatting, drawn so that a flag in code is never split
/// between two lines.
///
/// SwiftUI's `Text` breaks a line after any hyphen, and only other characters
/// would stop it, which would spoil the text for copying. TextKit can be told
/// where not to break, so text with a flag in it is drawn by TextKit.
struct InlineText: View {
    var text: AttributedString
    var style: NSFont.TextStyle
    var isSemibold: Bool
    /// TextKit cannot see the foreground style around this view, so it is told here.
    var isSecondary: Bool
    var isSelectable: Bool
    @Environment(\.backgroundProminence) private var backgroundProminence

    init(
        _ text: AttributedString, style: NSFont.TextStyle = .body, isSemibold: Bool = false, isSecondary: Bool = false,
        isSelectable: Bool = true
    ) {
        self.text = text
        self.style = style
        self.isSemibold = isSemibold
        self.isSecondary = isSecondary
        self.isSelectable = isSelectable
    }

    var body: some View {
        if text.runs.contains(where: { $0[KeptOnOneLine.self] == true }) {
            let drawn = drawnText
            let baseline = TextKitText.measure(drawn, width: nil, lineLimit: nil).baseline
            TextKitText(text: drawn, isSelectable: isSelectable)
                .alignmentGuide(.firstTextBaseline) { _ in baseline }
                .allowsHitTesting(isSelectable)
        } else {
            Text(text)
                .font(isSemibold ? font.weight(.semibold) : font)
        }
    }

    private var font: Font {
        switch style {
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        default: .body
        }
    }

    private var color: NSColor {
        if backgroundProminence == .increased {
            return .alternateSelectedControlTextColor.withAlphaComponent(isSecondary ? 0.75 : 1)
        }
        return isSecondary ? .secondaryLabelColor : .labelColor
    }

    private var drawnText: NSAttributedString {
        let base = NSFont.preferredFont(forTextStyle: style)
        let weight: NSFont.Weight = style == .headline ? .bold : isSemibold ? .semibold : .regular
        let result = NSMutableAttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            let runWeight = intent.contains(.stronglyEmphasized) ? .bold : weight
            var font =
                intent.contains(.code)
                ? NSFont.monospacedSystemFont(ofSize: base.pointSize, weight: runWeight)
                : NSFont.systemFont(ofSize: base.pointSize, weight: runWeight)
            if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            if run[KeptOnOneLine.self] == true { attributes[.keptOnOneLine] = true }
            result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return result
    }
}

extension NSAttributedString.Key {
    fileprivate static let keptOnOneLine = NSAttributedString.Key(KeptOnOneLine.name)
}

private struct TextKitText: NSViewRepresentable {
    var text: NSAttributedString
    var isSelectable: Bool

    func makeCoordinator() -> LineBreaks { LineBreaks() }

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textLayoutManager?.delegate = context.coordinator
        view.setAccessibilityRole(.staticText)
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        view.isSelectable = isSelectable
        if let container = view.textContainer { Self.limit(container, to: context.environment.lineLimit) }
        if view.textStorage?.isEqual(to: text) != true { view.textStorage?.setAttributedString(text) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        Self.measure(text, width: proposal.width, lineLimit: context.environment.lineLimit).size
    }

    /// The space the text takes at a width, and how far down its first baseline is.
    static func measure(_ text: NSAttributedString, width: CGFloat?, lineLimit: Int?) -> (size: CGSize, baseline: CGFloat) {
        let storage = NSTextContentStorage()
        let manager = NSTextLayoutManager()
        let breaks = LineBreaks()
        let container = NSTextContainer(size: CGSize(width: min(max(width ?? .infinity, 1), 1_000_000), height: 0))
        container.lineFragmentPadding = 0
        limit(container, to: lineLimit)
        manager.delegate = breaks
        manager.textContainer = container
        storage.addTextLayoutManager(manager)
        storage.attributedString = text
        manager.ensureLayout(for: manager.documentRange)
        let used = manager.usageBoundsForTextContainer
        let first = manager.textLayoutFragment(for: manager.documentRange.location)?.textLineFragments.first
        return (CGSize(width: used.maxX.rounded(.up), height: used.maxY.rounded(.up)), first?.glyphOrigin.y ?? 0)
    }

    private static func limit(_ container: NSTextContainer, to lines: Int?) {
        container.maximumNumberOfLines = lines ?? 0
        container.lineBreakMode = lines == nil ? .byWordWrapping : .byTruncatingTail
    }
}

/// Refuses a line break between two characters marked to be kept on one line.
private final class LineBreaks: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(
        _ manager: NSTextLayoutManager, shouldBreakLineBefore location: any NSTextLocation, hyphenating: Bool
    ) -> Bool {
        guard let text = (manager.textContentManager as? NSTextContentStorage)?.attributedString else { return true }
        let offset = manager.offset(from: manager.documentRange.location, to: location)
        guard offset > 0, offset < text.length else { return true }
        return text.attribute(.keptOnOneLine, at: offset - 1, effectiveRange: nil) == nil
            || text.attribute(.keptOnOneLine, at: offset, effectiveRange: nil) == nil
    }
}
