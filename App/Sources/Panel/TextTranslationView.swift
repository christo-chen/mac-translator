import SwiftUI
import AppKit

struct TextTranslationView: View {
    @ObservedObject var model: TextTranslationModel
    @FocusState private var inputFocused: Bool
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.padding) {
            SectionLabel("翻译")
            TextEditor(text: $model.input).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).tint(Theme.ink).scrollContentBackground(.hidden).focused($inputFocused).frame(minHeight: 160).brutalField(focused: inputFocused)
                #if DEBUG
                .accessibilityIdentifier("translation.input")
                #endif
                .overlay(alignment: .topLeading) { if model.input.isEmpty { MutedText("输入需要翻译的文本").padding(Theme.padding).allowsHitTesting(false) } }
            BrutalCellRow(count: model.isLoading ? 3 : 2) { index in
                if index == 0 {
                    Button { model.translate() } label: { Text("翻译 ⌘⏎").brutalCellLabel() }.keyboardShortcut(.return,modifiers: .command).disabled(model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).buttonStyle(BrutalButtonStyle())
                        #if DEBUG
                        .accessibilityIdentifier("translation.submit")
                        #endif
                } else if model.isLoading && index == 1 {
                    Button { model.cancel() } label: { Text("停止").brutalCellLabel() }.buttonStyle(BrutalButtonStyle())
                        #if DEBUG
                        .accessibilityIdentifier("translation.stop")
                        #endif
                } else {
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(model.output,forType: .string) } label: { Text("复制译文").brutalCellLabel() }.disabled(model.output.isEmpty).buttonStyle(BrutalButtonStyle())
                        #if DEBUG
                        .accessibilityIdentifier("translation.copy")
                        #endif
                }
            }.font(Theme.font(Theme.control,weight: .bold))
            #if APP_STORE
            ConsentReviewButton(message: model.notice, onAgreement: model.translate)
            #endif
            if !model.notice.isEmpty { MutedText(model.notice) }
            if model.needsKey { Button { model.openSettings?() } label: { Text("打开设置").padding(Theme.compact) }.buttonStyle(BrutalButtonStyle(bordered: true)) }
            ScrollView {
                Text(model.output.isEmpty ? "译文将显示在这里" : model.output).font(Theme.font(Theme.translation)).foregroundStyle(model.output.isEmpty ? Theme.muted : Theme.ink).lineSpacing(Theme.lineSpacing(Theme.translation)).textSelection(.enabled).frame(maxWidth: .infinity,alignment: .leading)
                    #if DEBUG
                    .accessibilityIdentifier("translation.output")
                    #endif
            }.frame(minHeight: 160).brutalField()
        }.foregroundStyle(Theme.ink).background(Theme.paper).onAppear { model.shown() }
    }
}
