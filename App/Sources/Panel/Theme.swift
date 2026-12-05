import SwiftUI
import AppKit
import CoreText

/// App-drawn surfaces only. Main/settings retain the system window chrome and shadow.
enum Theme {
    static let inkLight = NSColor(srgbRed: 17/255,green: 17/255,blue: 17/255,alpha: 1)
    static let inkDark = NSColor(srgbRed: 242/255,green: 242/255,blue: 242/255,alpha: 1)
    static let paperLight = NSColor(srgbRed: 1,green: 1,blue: 1,alpha: 1)
    static let paperDark = inkLight
    static let mutedLight = NSColor(srgbRed: 107/255,green: 107/255,blue: 107/255,alpha: 1)
    static let mutedDark = NSColor(srgbRed: 154/255,green: 154/255,blue: 154/255,alpha: 1)
    static let accentNS = NSColor(srgbRed: 1,green: 225/255,blue: 77/255,alpha: 1)
    static func adaptive(_ light: NSColor,_ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua,.darkAqua]) == .darkAqua ? dark : light }
    }
    static let inkNS = adaptive(inkLight,inkDark), paperNS = adaptive(paperLight,paperDark), mutedNS = adaptive(mutedLight,mutedDark)
    static let ink = Color(nsColor: inkNS), paper = Color(nsColor: paperNS), muted = Color(nsColor: mutedNS)
    static let accent = Color(nsColor: accentNS), accentText = Color(nsColor: inkLight)
    static let border: CGFloat = 2, hairline: CGFloat = 1, separatorOpacity = 0.2, radius: CGFloat = 0
    static let search: CGFloat = 15, body: CGFloat = 14, caption: CGFloat = 11, section: CGFloat = 11
    static let word: CGFloat = 30, translation: CGFloat = 15, phonetic: CGFloat = 13, control: CGFloat = 13
    static let captionOriginal: CGFloat = 13, captionTranslation: CGFloat = 18
    static let shortcut: CGFloat = 12, mark: CGFloat = 18, smallSwitch: CGFloat = 11
    static let padding: CGFloat = 14, compact: CGFloat = 10, tagInset: CGFloat = 5
    static let recentHeight: CGFloat = 30
    static let searchHeight: CGFloat = 48, cellHeight: CGFloat = 40, featureHeight: CGFloat = 88
    static let switchWidth: CGFloat = 66, switchHeight: CGFloat = 28
    static let selectionSize: CGFloat = 24, statusSize: CGFloat = 18, editorHeight: CGFloat = 90
    static let captureHint: CGFloat = 20, captureDimOpacity: CGFloat = 0.35
    static let settingsWidth: CGFloat = 520, settingsHeight: CGFloat = 600
    static let sectionTracking: CGFloat = 1, wordTracking: CGFloat = -0.5
    static func font(_ size: CGFloat,weight: Font.Weight = .regular) -> Font { .system(size: size,weight: weight) }
    static func mono(_ size: CGFloat,weight: Font.Weight = .regular) -> Font { .system(size: size,weight: weight,design: .monospaced) }
    static func lineSpacing(_ size: CGFloat) -> CGFloat { size * 0.4 }
    static func selectionAttributes() -> [NSAttributedString.Key: Any] { [.backgroundColor: inkNS,.foregroundColor: paperNS] }

    @MainActor private static var inputAppearanceObserver: NSObjectProtocol?
    @MainActor static func installInputAppearance() {
        guard inputAppearanceObserver == nil else { return }
        inputAppearanceObserver = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification,object: nil,queue: .main) { notification in
            guard let view = notification.object as? NSTextView else { return }
            view.selectedTextAttributes = selectionAttributes(); view.insertionPointColor = inkNS
        }
    }

    /// Template image, two bitmap representations: viewfinder corners (top-left and bottom-right)
    /// around a monospaced "EN". Matches the app icon (Tools/MakeAppIcon.swift).
    @MainActor static func statusItemImage() -> NSImage {
        let image = NSImage(size: NSSize(width: statusSize,height: statusSize))
        for scale in [1,2] {
            let pixels = Int(statusSize)*scale
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,pixelsWide: pixels,pixelsHigh: pixels,bitsPerSample: 8,samplesPerPixel: 4,hasAlpha: true,isPlanar: false,colorSpaceName: .deviceRGB,bytesPerRow: 0,bitsPerPixel: 0),let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { continue }
            let context = graphics.cgContext
            context.scaleBy(x: CGFloat(scale),y: CGFloat(scale))
            let side = statusSize, inset: CGFloat = 1.5, length: CGFloat = 5
            context.setStrokeColor(inkLight.cgColor); context.setLineWidth(1.5); context.setLineCap(.square)
            context.move(to: CGPoint(x: inset,y: side-inset-length)); context.addLine(to: CGPoint(x: inset,y: side-inset)); context.addLine(to: CGPoint(x: inset+length,y: side-inset))
            context.move(to: CGPoint(x: side-inset,y: inset+length)); context.addLine(to: CGPoint(x: side-inset,y: inset)); context.addLine(to: CGPoint(x: side-inset-length,y: inset))
            context.strokePath()
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "EN",attributes: [.font: NSFont.monospacedSystemFont(ofSize: 8.5,weight: .bold),.foregroundColor: inkLight]))
            let bounds = CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: (side-bounds.width)/2-bounds.minX,y: (side-bounds.height)/2-bounds.minY)
            CTLineDraw(line,context)
            bitmap.size = image.size; image.addRepresentation(bitmap)
        }
        image.isTemplate = true; image.accessibilityDescription = "Mac Translator"
        return image
    }
}

@MainActor final class BrutalInteraction: ObservableObject {
    @Published var hovered = false
    @Published var expanded = false
    @Published var focused = false
}

private enum BrutalTone { case normal, inverse, pressed }
private struct BrutalToneKey: EnvironmentKey { static let defaultValue = BrutalTone.normal }
private extension EnvironmentValues { var brutalTone: BrutalTone { get { self[BrutalToneKey.self] } set { self[BrutalToneKey.self] = newValue } } }
struct MutedText: View {
    let text: String
    var monospaced = false
    @Environment(\.brutalTone) private var tone
    init(_ text: String,monospaced: Bool = false) { self.text = text; self.monospaced = monospaced }
    var body: some View { Text(text).font(monospaced ? Theme.mono(Theme.caption) : Theme.font(Theme.caption)).foregroundStyle(tone == .pressed ? Theme.accentText : tone == .inverse ? Theme.paper : Theme.muted) }
}
struct BrutalButtonStyle: ButtonStyle {
    var bordered = false
    var selected = false
    func makeBody(configuration: Configuration) -> some View { Surface(configuration: configuration,bordered: bordered,selected: selected).textSelection(.disabled) }
    private struct Surface: View {
        let configuration: ButtonStyle.Configuration
        let bordered: Bool, selected: Bool
        @StateObject private var state = BrutalInteraction()
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        private var inverse: Bool { enabled && (state.hovered || selected) }
        private var pressed: Bool { enabled && configuration.isPressed }
        var body: some View {
            configuration.label
                .foregroundStyle(!enabled ? Theme.muted : pressed ? Theme.accentText : inverse ? Theme.paper : Theme.ink)
                .environment(\.brutalTone,pressed ? .pressed : inverse ? .inverse : .normal)
                .background(pressed ? Theme.accent : inverse ? Theme.ink : Theme.paper)
                .overlay { if bordered { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border).allowsHitTesting(false) } }
                .overlay { if focused { Rectangle().strokeBorder(Theme.accent,lineWidth: Theme.border).allowsHitTesting(false) } }
                .contentShape(Rectangle()).focusEffectDisabled().onHover { state.hovered = $0 }
        }
    }
}
struct BrutalRule: View {
    var thin = false
    var body: some View { Rectangle().fill(Theme.ink.opacity(thin ? Theme.separatorOpacity : 1)).frame(height: thin ? Theme.hairline : Theme.border).accessibilityHidden(true) }
}
struct BrutalCellRow<Content: View>: View {
    let count: Int
    @ViewBuilder var cell: (Int) -> Content
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<count,id: \.self) { index in
                cell(index).frame(maxWidth: .infinity).resultFrame("cell.\(count).\(index)")
                    .overlay(alignment: .leading) { if index > 0 { Rectangle().fill(Theme.ink).frame(width: Theme.border).allowsHitTesting(false) } }
            }
        }.overlay(alignment: .top) { BrutalRule() }.overlay(alignment: .bottom) { BrutalRule() }
    }
}
struct SegmentedSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: { Face(isOn: isOn) }
            .buttonStyle(BrutalButtonStyle())
            // Not accessibilityRepresentation: the substituted Toggle got its own, wider frame that
            // stuck out past the settings window, so clicks aimed at it missed the switch.
            .accessibilityLabel(title)
            .accessibilityValue(isOn ? "1" : "0")
            .accessibilityAddTraits(.isToggle)
    }
    private struct Face: View {
        let isOn: Bool
        @Environment(\.brutalTone) private var tone
        @Environment(\.isEnabled) private var enabled
        private func background(_ on: Bool) -> Color {
            if !enabled { return Theme.paper }
            if tone == .pressed { return Theme.accent }
            if tone == .inverse { return Theme.ink }
            return isOn == on ? (on ? Theme.accent : Theme.ink) : Theme.paper
        }
        private func foreground(_ on: Bool) -> Color {
            if !enabled { return Theme.muted }
            if tone == .pressed { return Theme.accentText }
            if tone == .inverse { return Theme.paper }
            return isOn == on ? (on ? Theme.accentText : Theme.paper) : Theme.muted
        }
        var body: some View {
            HStack(spacing: 0) {
                Text("开").frame(maxWidth: .infinity,maxHeight: .infinity).background(background(true)).foregroundStyle(foreground(true))
                Text("关").frame(maxWidth: .infinity,maxHeight: .infinity).background(background(false)).foregroundStyle(foreground(false))
            }.font(Theme.mono(Theme.smallSwitch)).frame(width: Theme.switchWidth,height: Theme.switchHeight)
                .overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border) }
                .overlay { Rectangle().fill(Theme.ink).frame(width: Theme.border) }
        }
    }
}
struct InverseTag: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(Theme.mono(Theme.caption)).foregroundStyle(Theme.paper).padding(.horizontal,Theme.tagInset).padding(.vertical,2).background(Theme.ink) }
}
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(Theme.mono(Theme.section)).tracking(Theme.sectionTracking).foregroundStyle(Theme.muted) }
}
struct ExpandRow<Content: View>: View {
    #if DEBUG
    @Environment(\.expandedDiagnosticSections) private var diagnosticSections
    #endif
    let title: String
    @ViewBuilder var content: () -> Content
    @StateObject private var state = BrutalInteraction()
    init(_ title: String,@ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }
    var body: some View {
        VStack(spacing: 0) {
            BrutalRule()
            Button { state.expanded.toggle() } label: {
                HStack { Text(title).font(Theme.font(Theme.body)); Spacer(); Text(state.expanded ? "收起 ↑" : "展开 ↓").font(Theme.mono(Theme.caption)) }.resultFrame("expand."+title).padding(Theme.padding).frame(maxWidth: .infinity)
            }.buttonStyle(BrutalButtonStyle())
            if state.expanded { content().font(Theme.font(Theme.body)).lineSpacing(Theme.lineSpacing(Theme.body)).padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading) }
        }.padding(.top,-Theme.border)
        #if DEBUG
        .onAppear { if diagnosticSections.contains(title) { state.expanded = true } }
        #endif
    }
}
struct BrutalFieldBorder: ViewModifier {
    var focused = false
    func body(content: Content) -> some View {
        content.padding(Theme.compact).background(Theme.paper).overlay { Rectangle().strokeBorder(focused ? Theme.accent : Theme.ink,lineWidth: Theme.border).allowsHitTesting(false) }
    }
}
extension View {
    func brutalField(focused: Bool = false) -> some View { modifier(BrutalFieldBorder(focused: focused)) }
    func brutalCellLabel() -> some View { frame(maxWidth: .infinity,minHeight: Theme.cellHeight).contentShape(Rectangle()) }
}

/// Hosting view for the settings and main windows. SwiftUI's default hosting view ignores the
/// first click on a window that is not yet key, so the first click on a custom-styled control
/// (for example a SegmentedSwitch right after the settings window opens) could be swallowed.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

#if !APP_STORE
/// Structured display of a system Oxford dictionary entry (see OxfordFormatter).
struct OxfordView: View {
    let raw: String
    var exampleLimit = OxfordFormatter.examplesPerSense
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(OxfordFormatter.blocks(raw,exampleLimit: exampleLimit).enumerated()), id: \.offset) { _, block in
                switch block {
                case .pronunciation(let value):
                    Text(value).resultCopy(value).font(Theme.mono(Theme.shortcut)).foregroundStyle(Theme.muted)
                case .part(let name):
                    InverseTag(name).padding(.top, 6)
                case .sense(let number, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(number).font(Theme.mono(Theme.body))
                        Text(text).resultCopy(text).font(Theme.font(Theme.body)).fixedSize(horizontal: false, vertical: true)
                    }
                case .example(let text):
                    Text("▸ " + text).resultCopy(text).font(Theme.font(Theme.shortcut)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true).padding(.leading, 22)
                case .more(let count):
                    Text("另有 \(count) 条例句").font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted).padding(.leading, 22)
                case .text(let text):
                    Text(text).resultCopy(text).font(Theme.font(Theme.body)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif


#if DEBUG
private struct ExpandedDiagnosticSectionsKey: EnvironmentKey { static let defaultValue: Set<String> = [] }
extension EnvironmentValues {
    var expandedDiagnosticSections: Set<String> { get { self[ExpandedDiagnosticSectionsKey.self] } set { self[ExpandedDiagnosticSectionsKey.self] = newValue } }
}
struct ResultFramesKey: PreferenceKey {
    static var defaultValue: [String:CGRect] = [:]
    static func reduce(value: inout [String:CGRect],nextValue: () -> [String:CGRect]) { value.merge(nextValue(),uniquingKeysWith: { _,new in new }) }
}
#endif
extension View {
    @ViewBuilder func resultFrame(_ key: String) -> some View {
        #if DEBUG
        self.background(GeometryReader { geometry in Color.clear.preference(key: ResultFramesKey.self,value: [key:geometry.frame(in: .named("query.result.layout"))]) })
        #else
        self
        #endif
    }
}
