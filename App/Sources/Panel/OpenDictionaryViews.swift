import SwiftUI

#if !APP_STORE
enum DictionaryRecommendationPolicy {
    static func shouldShow(kind: QueryPanelKind,allowed: Bool,states: [SystemDictionaryKind:SystemDictionaryReadiness],handled: Bool,empty: Bool = true) -> Bool {
        empty && kind == .menu && allowed && !handled && states.count == 3 && states.values.contains { $0 != .available }
    }
}
#endif

struct DictionarySource: View {
    let name: String
    var identifier: String
    var body: some View { Text("来源："+name).resultCopy("来源："+name).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).accessibilityIdentifier(identifier) }
}
struct EnglishDefinitionParts: View {
    let parts: [EnglishDictionaryFormatter.Part]
    let wordnet: Bool
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            ForEach(Array(parts.enumerated()),id: \.offset) { _,part in
                if !part.name.isEmpty { InverseTag(EnglishPartOfSpeech.display(part.name)) }
                ForEach(Array(part.senses.enumerated()),id: \.offset) { _,sense in
                    Text(sense.definition).resultFrame("english.sense").resultCopy(sense.definition).textSelection(.enabled)
                    if let example = sense.example { MutedText("▸ "+example).resultCopy(example).textSelection(.enabled) }
                }
            }
            if wordnet { DictionarySource(name: "Open English WordNet",identifier: "query.detail.english.source") }
        }
    }
}

struct DictionaryCreditsView: View {
    let entries: [DictionaryCredits.Entry]
    var body: some View {
        ForEach(entries) { entry in
            VStack(alignment: .leading,spacing: Theme.compact) {
                Text(entry.name).font(Theme.font(Theme.body,weight: .bold))
                Text(entry.license).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted)
                if !entry.version.isEmpty { Text("版本："+entry.version).font(Theme.mono(Theme.caption)).textSelection(.enabled) }
                if !entry.sha256.isEmpty { Text("SHA-256："+entry.sha256).font(Theme.mono(Theme.caption)).textSelection(.enabled) }
                Link("来源与许可证",destination: entry.url).tint(Theme.ink)
            }.padding(Theme.padding).accessibilityElement(children: .contain).accessibilityIdentifier("settings.credits."+entry.id)
        }
    }
}
#if !APP_STORE
struct OpenDictionaryHint: View {
    let open: () -> Void
    var body: some View {
        Button(action: open) { Text("启用系统牛津词典可查看更权威的释义").font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).padding(.vertical,Theme.compact) }
            .buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("query.oxfordHint")
    }
}
#endif
struct CEDICTView: View {
    let entries: [CEDICTEntry]
    let collected: Set<String>
    let identifier: String
    let open: (String) -> Void
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            ForEach(Array(entries.enumerated()),id: \.offset) { index,entry in
                Text(entry.pinyin).resultCopy(entry.pinyin).font(Theme.mono(Theme.shortcut)).foregroundStyle(Theme.muted).accessibilityIdentifier(identifier+".pinyin.\(index)")
                ForEach(Array(entry.definitions.enumerated()),id: \.offset) { definitionIndex,definition in
                    SynonymFlow(spacing: 0) {
                        ForEach(Array(CEDICTPresentation.subitems(definition).enumerated()),id: \.offset) { subindex,item in
                            HStack(alignment: .firstTextBaseline,spacing: 0) {
                                if subindex > 0 { Text("; ") }
                                if let term = Self.target(item,collected: collected) {
                                    Button { open(term) } label: { Text(item).underline().multilineTextAlignment(.leading) }
                                        .buttonStyle(BrutalButtonStyle()).resultCopy(item).accessibilityIdentifier(identifier+".definition.\(index).\(definitionIndex).subitem.\(subindex)")
                                } else { Text(item).resultCopy(item).textSelection(.enabled) }
                            }
                        }
                    }.accessibilityElement(children: .contain).accessibilityIdentifier(identifier+".definition.\(index).\(definitionIndex)")
                }
            }
            DictionarySource(name: "CC-CEDICT",identifier: identifier+".source")
        }.accessibilityElement(children: .contain).accessibilityIdentifier(identifier)
    }
    static func target(_ definition: String,collected: Set<String>) -> String? {
        guard let term = CEDICTPresentation.lookupTerm(definition),collected.contains(term) else { return nil }
        return term
    }
}

#if !APP_STORE
@MainActor enum DictionaryRecommendationAction {
    case enable,dismiss
    func perform(preferences: PanelPreferences,open: () -> Void) {
        switch self { case .enable: open();case .dismiss: preferences.dismissDictionaryRecommendation() }
    }
}

struct DictionaryRecommendation: View {
    @ObservedObject var preferences: PanelPreferences
    let open: () -> Void
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            Text("推荐启用系统牛津词典，释义更权威（免费，约一分钟）")
            BrutalCellRow(count: 2) { index in
                if index == 0 { Button { DictionaryRecommendationAction.enable.perform(preferences: preferences,open: open) } label: { Text("去启用").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("dictionary.recommendation.enable") }
                else { Button { DictionaryRecommendationAction.dismiss.perform(preferences: preferences,open: open) } label: { Text("以后再说").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("dictionary.recommendation.dismiss") }
            }
        }.padding(Theme.padding).overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border) }.padding(Theme.padding)
            .accessibilityElement(children: .contain).accessibilityIdentifier("dictionary.recommendation")
    }
}
#endif


enum EnglishPartOfSpeech {
    static func display(_ name: String) -> String {
        ["noun":"名词","verb":"动词","adjective":"形容词","adjective satellite":"形容词","adverb":"副词"][name.lowercased()] ?? name
    }
}
