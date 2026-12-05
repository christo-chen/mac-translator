import SwiftUI
import UniformTypeIdentifiers

struct DocumentView: View {
    @ObservedObject var model: DocumentTranslationModel
    var choose: () -> Void
    var export: () -> Void
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            SectionLabel("文档")
            if let doc = model.document {
                Text("\(doc.name) · \(doc.pageCount) 页 · 已完成 \(model.completed) / \(model.total) 段").font(Theme.mono(Theme.caption))
                    .accessibilityIdentifier("document.info")
                Text("\(model.total) 段 · \(doc.characterCount) 字符 · 预计 \(model.estimatedRequests) 次请求（缓存命中会减少，异常回退会增加）").font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("document.statistics")
            }
            BrutalCellRow(count: 4) { index in
                if index == 0 { control("选择文件","document.choose",choose) }
                else if index == 1 {
                    control(model.running ? (model.paused ? "继续" : "暂停") : "开始翻译","document.start") {
                        if model.running { if model.paused { model.resume() } else { model.pause() } } else { model.start() }
                    }.disabled(model.document == nil || model.reading || model.preparing)
                } else if index == 2 { control("取消","document.cancel",model.cancel).disabled(!model.reading && !model.running && !model.preparing) }
                else { control("导出 Markdown","document.export",export).disabled(model.document == nil) }
            }
            if model.reading { Text(model.readProgress).font(Theme.mono(Theme.caption)).accessibilityIdentifier("document.reading") }
            #if APP_STORE
            ConsentReviewButton(message: model.notice, onAgreement: model.start)
            #endif
            if !model.notice.isEmpty { Text(model.notice).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).accessibilityIdentifier("document.notice") }
            if let doc = model.document {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(1...max(1,doc.pageCount),id: \.self) { page in
                            SectionLabel("第 \(page) 页").padding(Theme.compact).frame(maxWidth: .infinity,alignment: .leading)
                            ForEach(Array(doc.paragraphs.enumerated()).filter { $0.element.page == page },id: \.element.id) { index,p in
                                HStack(alignment: .top,spacing: 0) {
                                    Text(p.source).lineSpacing(Theme.lineSpacing(Theme.body)).textSelection(.enabled).padding(Theme.compact).frame(maxWidth: .infinity,alignment: .topLeading)
                                    Rectangle().fill(Theme.ink).frame(width: Theme.border)
                                    VStack(alignment: .leading) {
                                        Text(p.verbatim ? p.source : p.translation ?? p.error ?? (p.working ? "翻译中…" : "等待"))
                                            .lineSpacing(Theme.lineSpacing(Theme.body))
                                            .foregroundStyle(p.translation == nil && !p.verbatim ? Theme.muted : Theme.ink).textSelection(.enabled)
                                            .accessibilityIdentifier("document.translation.\(index)")
                                        #if APP_STORE
                                        ConsentReviewButton(message: p.error ?? "") { model.retry(p.id) }
                                        #endif
                                        if p.error != nil {
                                            control("重试","document.retry.\(index)") { model.retry(p.id) }
                                                .overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border).allowsHitTesting(false) }
                                        }
                                    }.padding(Theme.compact).frame(maxWidth: .infinity,alignment: .topLeading)
                                }.fixedSize(horizontal: false,vertical: true)
                                BrutalRule(thin: true)
                            }
                        }
                    }
                }.overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border).allowsHitTesting(false) }
            } else if !model.reading { Text("拖入 PDF、图片、Word、TXT 或 Markdown，或点击选择文件").foregroundStyle(Theme.muted).frame(maxWidth: .infinity,maxHeight: .infinity) }
        }.font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper).onDrop(of: [.fileURL],isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data,_ in
                if let data,let url = URL(dataRepresentation: data,relativeTo: nil) { Task { @MainActor in model.read(url) } }
            }; return true
        }
    }
    private func control(_ title: String,_ id: String,_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(Theme.mono(Theme.caption)).brutalCellLabel() }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier(id)
    }
}
