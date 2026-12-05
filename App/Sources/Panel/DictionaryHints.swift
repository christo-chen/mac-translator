#if !APP_STORE
import SwiftUI

struct DictionaryHints: View {
    let missing: [SystemDictionaryKind]
    var open: () -> Void
    var body: some View {
        let groups = missing.count == 3 ? [missing] : missing.map { [$0] }
        ForEach(Array(groups.enumerated()),id: \.offset) { index,group in
            if let text = SystemDictionaryStatus.hint(for: group) {
                Button(action: open) { Text(text).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity,alignment: .leading) }
                    .buttonStyle(BrutalButtonStyle()).padding(Theme.padding)
                    #if DEBUG
                    .accessibilityIdentifier(group.count == 3 || group[0] == .bilingual ? "query.oxfordHint" : "query.oxfordHint."+group[0].rawValue)
                    #endif
            }
        }
    }
}
#endif
