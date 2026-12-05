#if !APP_STORE
import Foundation

/// Display-only structure. Original records remain available to copy/history and
/// unrecognized text is retained verbatim rather than partially discarded.
enum OxfordRecordPresentation {
    static let sensesInitiallyShown = 5
    static let examplesInitiallyShown = 1
    struct Sense: Equatable {
        let number: String
        let raw: String
        let primary: String
        let annotations: String
        let styled: Bool
        var examples: [String] = []
    }
    struct Part: Equatable, Identifiable {
        var id: String
        let name: String
        var forms: String = ""
        var senses: [Sense] = []
        func visibleSenses(expanded: Bool) -> [Sense] {
            Array(senses.prefix(expanded ? senses.count : sensesInitiallyShown)).map { sense in
                var value = sense
                value.examples = Array(value.examples.prefix(expanded ? value.examples.count : examplesInitiallyShown))
                return value
            }
        }
        var hiddenSenseCount: Int { max(0,senses.count-sensesInitiallyShown) }
        var hasHiddenExamples: Bool { senses.contains { $0.examples.count > examplesInitiallyShown } }
        func buttonTitle(expanded: Bool) -> String? {
            guard hiddenSenseCount > 0 || hasHiddenExamples else { return nil }
            if expanded { return "收起" }
            return hiddenSenseCount > 0 ? "展开其余 \(hiddenSenseCount) 条" : "展开全部例句"
        }
    }
    struct Supplement: Equatable, Identifiable {
        let id: String
        let kind: OxfordEnglishSections.Kind
        let headword: String
        let summary: String?
        let original: String
        var referenceTarget: String? = nil
        var notes: String = ""
        var isFallback: Bool { summary == nil }
        var fallbackText: String { OxfordEnglishSections.withoutPartLetters(original) }
    }
    struct Entry: Equatable, Identifiable {
        var id: String
        let headword: String
        let pronunciation: String
        var forms: String = ""
        var parts: [Part] = []
        var fallbackRaw: String?
        var supplements: [Supplement] = []
    }
    static func entries(_ lookup: OxfordLookup,chinese: Bool) -> [Entry] {
        var output: [Entry] = []
        for (index,record) in lookup.records.enumerated() {
            var entry = parse(record,chinese: chinese,id: "r\(index)")
            if chinese,entry.fallbackRaw == nil,
               let existing = output.firstIndex(where: { $0.fallbackRaw == nil && $0.headword == entry.headword && $0.pronunciation == entry.pronunciation }) {
                output[existing].parts += entry.parts
            } else {
                // Forms are compared inside each English record, never across homographs.
                if !chinese {
                    let unique = Set(entry.parts.map(\.forms).filter { !$0.isEmpty })
                    if unique.count == 1 && (entry.forms.isEmpty || entry.forms == unique.first!) {
                        entry.forms = unique.first!
                        for part in entry.parts.indices { entry.parts[part].forms = "" }
                    }
                }
                output.append(entry)
            }
        }
        return output
    }
    private static func parse(_ record: OxfordRecord,chinese: Bool,id: String) -> Entry {
        guard !chinese else { return parseMain(record,chinese: true,id: id) }
        let base = record.rawHeadword.isEmpty ? record.definition.components(separatedBy: " | ")[0] : record.rawHeadword
        let split = OxfordEnglishSections.split(record.definition,headword: base)
        let main = OxfordRecord(headword: record.headword,rawHeadword: record.rawHeadword,definition: split.main)
        var entry = parseMain(main,chinese: false,id: id)
        let header = split.main.components(separatedBy: " | ")
        if !split.segments.isEmpty,header.count >= 3,header.dropFirst(2).joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entry.fallbackRaw = nil
        }
        entry.supplements = split.segments.enumerated().map { index,segment in
            guard !segment.headword.isEmpty else { return Supplement(id: id+".s\(index)",kind: segment.kind,headword: "",summary: nil,original: segment.original) }
            var body = segment.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if segment.kind == .phrasal {
                body = body.replacingOccurrences(of: "^((?:[A-Z]\\.\\s+)?)(?:"+OxfordEnglishSections.combinedPhrasalPart+")\\b",with: "$1verb",options: .regularExpression)
            }
            let raw = segment.headword+" | — | "+body
            if segment.kind == .phrasal {
                let senses = phraseMeanings(raw)
                if senses.count == 1,let reference = phraseReference(senses[0].raw,roots: OxfordEnglishSections.phrasalRoots(record.definition,headword: base)) {
                    return Supplement(id: id+".s\(index)",kind: segment.kind,headword: segment.headword,summary: "= "+reference.target,original: segment.original,referenceTarget: reference.target,notes: reference.notes)
                }
                let first = Array(senses.prefix(2))
                let summary = !first.isEmpty && first.allSatisfy(\.styled) ? first.map(\.primary).joined(separator: "；") : nil
                return Supplement(id: id+".s\(index)",kind: segment.kind,headword: segment.headword,summary: summary,original: segment.original)
            }
            let parsed = parseMain(.init(headword: segment.headword,rawHeadword: segment.headword,definition: raw),chinese: false,id: id+".s\(index)")
            let senses = Array(parsed.parts.flatMap(\.senses).prefix(2))
            let summary = parsed.fallbackRaw == nil && !senses.isEmpty && senses.allSatisfy(\.styled)
                ? senses.map(\.primary).joined(separator: "；") : nil
            return Supplement(id: id+".s\(index)",kind: segment.kind,headword: segment.headword,summary: summary,original: segment.original)
        }
        return entry
    }
    /// Phrasal rows need only the first two meanings. Structural preambles and
    /// examples are not meanings; an unclear actual meaning is never skipped.
    static let phraseDomainLabels = ["Motor Vehicles","Printing"] // Verified in the phrasal sections only.
    private static let phraseDomainPattern = try! NSRegularExpression(pattern: "(?<![\\p{Latin}])(?:"+phraseDomainLabels.map(NSRegularExpression.escapedPattern).joined(separator: "|")+")(?![\\p{Latin}])")
    private static func phraseMeanings(_ raw: String) -> [Sense] {
        var output: [Sense] = []
        for block in OxfordFormatter.blocks(preparingHeader(OxfordEnglishSections.preparingParts(raw)),exampleLimit: .max) {
            let text: String,number: String
            switch block {
            case .text(let value):
                var value = value
                if compressedForms(value) != nil { continue }
                if let boundary = value.range(of: "[\\p{Han}\\[（(«‹]",options: .regularExpression),compressedForms(String(value[..<boundary.lowerBound])) != nil {
                    value = String(value[boundary.lowerBound...])
                }
                if isMeaningPrefix(value) { continue }
                text = value;number = ""
            case .sense(let n,let value): text = value;number = n
            default: continue
            }
            let cleaned = phraseDomainPattern.stringByReplacingMatches(in: text,range: NSRange(text.startIndex...,in: text),withTemplate: " ")
            if case .text = block,isMeaningPrefix(cleaned) { continue }
            let sense = meaning(cleaned,number: number,chinese: false)
            output.append(Sense(number: number,raw: text,primary: sense.styled ? sense.primary : text,annotations: sense.annotations,styled: sense.styled))
        }
        return output
    }
    private static func phraseReference(_ raw: String,roots: [String]) -> (target: String,notes: String)? {
        let usage = separatingUsage(raw)
        let text = usage.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("=") else { return nil }
        let target = text.dropFirst().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "(?<=[a-z])\\s+[A-Z]\\.?$",with: "",options: .regularExpression)
        guard roots.contains(where: { target.hasPrefix($0+" ") }),
              target.range(of: "^[A-Za-z][A-Za-z'’/-]*(?: [A-Za-z][A-Za-z'’/-]*){1,7}(?: [0-9]+)?$",options: .regularExpression) != nil,
              !OxfordFormatter.partNames.keys.contains(where: { target.hasSuffix(" "+$0) }) else { return nil }
        let localized = ["British":"英式","American":"美式","US":"美式","informal":"非正式","formal":"正式","dated":"旧用","literary":"文学","figurative":"比喻"]
        return (target,usage.labels.map { localized[$0] ?? $0 }.joined(separator: " "))
    }
    private static func parseMain(_ record: OxfordRecord,chinese: Bool,id: String) -> Entry {
        let chineseEntry = chinese ? ChineseOxfordFormatter.entry(record.definition,exampleLimit: .max) : nil
        let header = record.definition.components(separatedBy: " | ")
        let head = chinese ? (record.rawHeadword.isEmpty ? chineseEntry!.headword : record.rawHeadword)
            .trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "[\\s0-9¹²³⁴⁵⁶⁷⁸⁹⁰]+$",with: "",options: .regularExpression)
            : header.count >= 3 ? header[0] : record.rawHeadword
        let pronunciation = record.pronunciation.isEmpty ? chineseEntry?.pinyin ?? "" : record.pronunciation
        var entry = Entry(id: id,headword: head,pronunciation: pronunciation)
        let blocks = chineseEntry?.blocks ?? OxfordFormatter.blocks(preparingHeader(OxfordEnglishSections.preparingParts(record.definition)),exampleLimit: .max)
        func fallback() -> Entry { Entry(id: id,headword: head,pronunciation: pronunciation,fallbackRaw: record.definition) }
        var pendingMeaning = ""
        for block in blocks {
            switch block {
            case .pronunciation: continue
            case .part(let name):
                guard pendingMeaning.isEmpty else { return fallback() }
                entry.parts.append(Part(id: id+".p\(entry.parts.count)",name: name))
            case .text(let rawText),.sense(_,let rawText):
                var text = rawText
                if entry.parts.isEmpty,!chinese,case .text = block,let forms = compressedForms(text),entry.forms.isEmpty {
                    entry.forms = forms;continue
                }
                guard !entry.parts.isEmpty else { return fallback() }
                let part = entry.parts.count-1
                if !chinese,case .text = block,entry.parts[part].senses.isEmpty,
                   let boundary = text.range(of: "[\\p{Han}\\[（(«‹]",options: .regularExpression),
                   let forms = compressedForms(String(text[..<boundary.lowerBound])) {
                    guard entry.parts[part].forms.isEmpty else { return fallback() }
                    entry.parts[part].forms = forms
                    text = String(text[boundary.lowerBound...])
                }
                if !chinese,entry.parts[part].senses.isEmpty,let forms = compressedForms(text) {
                    if !entry.parts[part].forms.isEmpty { return fallback() }
                    entry.parts[part].forms = forms
                } else if !chinese,case .text = block,entry.parts[part].senses.isEmpty,isMeaningPrefix(text) {
                    pendingMeaning += text+" "
                } else {
                    let number: String
                    if case .sense(let n,_) = block { number = n } else { number = "" }
                    entry.parts[part].senses.append(meaning(pendingMeaning+text,number: number,chinese: chinese))
                    pendingMeaning = ""
                }
            case .example(let text):
                guard let part = entry.parts.indices.last else { return fallback() }
                if !chinese,entry.parts[part].senses.isEmpty,pendingMeaning.isEmpty {
                    entry.parts[part].senses.append(Sense(number: "",raw: "",primary: "",annotations: "",styled: false))
                }
                guard let sense = entry.parts[part].senses.indices.last else { return fallback() }
                entry.parts[part].senses[sense].examples.append(text)
            case .more: return fallback() // Parsing always requests all original examples.
            }
        }
        guard pendingMeaning.isEmpty,!entry.parts.isEmpty,entry.parts.allSatisfy({ !$0.senses.isEmpty }) else { return fallback() }
        return entry
    }
    private static let headerPart: NSRegularExpression = {
        let names = OxfordFormatter.partNames.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        return try! NSRegularExpression(pattern: "(?<=\\s)(?:\(names))\\b")
    }()
    /// Some records put global forms before an unlettered part heading. Only
    /// insert a structural marker when the entire prefix is recognized forms.
    private static func preparingHeader(_ raw: String) -> String {
        let pieces = raw.components(separatedBy: " | ")
        guard pieces.count >= 3 else { return raw }
        let body = pieces.dropFirst(2).joined(separator: " | ")
        for match in headerPart.matches(in: body,range: NSRange(body.startIndex...,in: body)) {
            let prefix = (body as NSString).substring(to: match.range.location)
            guard compressedForms(prefix) != nil else { continue }
            let tail = (body as NSString).substring(from: match.range.location)
            return pieces.prefix(2).joined(separator: " | ")+" | "+prefix+"A. "+tail
        }
        return raw
    }
    private static let formLabels = try! NSRegularExpression(pattern: "\\b(?:present participle|past participle|past tense|third person singular|3rd person singular|plural|comparative|superlative)\\b",options: .caseInsensitive)
    static func compressedForms(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("("),text.hasSuffix(")") { text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) }
        let ns = text as NSString,matches = formLabels.matches(in: text,range: NSRange(location: 0,length: ns.length))
        guard let first = matches.first,first.range.location == 0 else { return nil }
        var values: [String] = []
        for (index,match) in matches.enumerated() {
            let end = index+1 < matches.count ? matches[index+1].range.location : ns.length
            let value = ns.substring(with: NSRange(location: NSMaxRange(match.range),length: end-NSMaxRange(match.range)))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;")))
            // Any unknown remainder stays in the meaning; never erase a sentence.
            // Adjacent labels can share their following value, e.g. past tense,
            // past participle. An empty final label remains an unknown format.
            if value.isEmpty { if index+1 < matches.count { continue };return nil }
            guard value.range(of: "^[A-Za-z][A-Za-z'’ /,-]*$",options: .regularExpression) != nil,
                  value.split(separator: " ").count <= 6 else { return nil }
            for alternative in value.components(separatedBy: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                guard !alternative.isEmpty else { return nil }
                if !values.contains(alternative) { values.append(alternative) }
            }
        }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }
    private static func meaning(_ raw: String,number: String,chinese: Bool) -> Sense {
        guard !chinese else { return Sense(number: number,raw: raw,primary: raw,annotations: "",styled: true) }
        let pairs: [Character:Character] = ["(":")","（":"）","[":"]","«":"»","‹":"›"]
        var plain = "",notes: [String] = [],index = raw.startIndex
        while index < raw.endIndex {
            let character = raw[index]
            if let close = pairs[character] {
                let start = index
                var stack: [Character] = [close]; index = raw.index(after: index)
                while index < raw.endIndex,!stack.isEmpty {
                    if let closing = pairs[raw[index]] { stack.append(closing) }
                    else if raw[index] == stack.last { stack.removeLast() }
                    index = raw.index(after: index)
                }
                guard stack.isEmpty else { return Sense(number: number,raw: raw,primary: raw,annotations: "",styled: false) }
                let annotation = String(raw[start..<index])
                if (character == "(" || character == "（") && (TextRouter.hasChinese(annotation) || annotation.range(of: "\\p{Latin}",options: .regularExpression) == nil) {
                    plain += annotation
                } else { notes.append(annotation); plain += " " }
            } else {
                // Unmatched closing punctuation is not a recognized annotation.
                if pairs.values.contains(character) { return Sense(number: number,raw: raw,primary: raw,annotations: "",styled: false) }
                plain.append(character); index = raw.index(after: index)
            }
        }
        guard TextRouter.hasChinese(plain) else { return Sense(number: number,raw: raw,primary: raw,annotations: "",styled: false) }
        let usage = separatingUsage(plain)
        plain = removingPinyin(usage.text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard plain.range(of: "\\p{Latin}",options: .regularExpression) == nil else {
            return Sense(number: number,raw: raw,primary: raw,annotations: "",styled: false)
        }
        return Sense(number: number,raw: raw,primary: plain,annotations: (usage.labels+notes).joined(separator: " "),styled: true)
    }
    private static func isMeaningPrefix(_ text: String) -> Bool {
        let withoutNotes = text.replacingOccurrences(of: "\\[[^\\]]*\\]|\\([^()]*\\)|«[^»]*»|‹[^›]*›",with: " ",options: .regularExpression)
        return separatingUsage(withoutNotes).text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    // Verified grammatical labels plus the task's explicit usage categories.
    // Only meaning text reaches this helper; examples are never rewritten.
    static let usageLabels = ["countable and uncountable","uncountable","countable","informal","formal","figurative","literary","dated","British","American","US","mainly","plural","Finance","Sport","Music","Law","Photography","Linguistics","Cinema","Hunting","Medicine"]
    private static let usagePattern = try! NSRegularExpression(pattern: "(?<![\\p{Latin}])(?:"+usageLabels.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")+")(?![\\p{Latin}])")
    private static func separatingUsage(_ text: String) -> (text: String,labels: [String]) {
        let ns = text as NSString,output = NSMutableString(string: text)
        let matches = usagePattern.matches(in: text,range: NSRange(location: 0,length: ns.length))
        for match in matches.reversed() { output.replaceCharacters(in: match.range,with: " ") }
        return (output as String,matches.map { ns.substring(with: $0.range) })
    }
    private static let pinyinRun = try! NSRegularExpression(pattern: "(?<=[\\u3400-\\u9FFF])\\s+([\\p{Latin}]+(?:(?:[\\s…/]+|['’])[\\p{Latin}]+)*)(?![\\p{Latin}\\p{N}'’:-])")
    private static let syllables = Set("a ai an ang ao ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu ca cai can cang cao ce cen ceng cha chai chan chang chao che chen cheng chi chong chou chu chua chuai chuan chuang chui chun chuo ci cong cou cu cuan cui cun cuo da dai dan dang dao de dei den deng di dia dian diao die ding diu dong dou du duan dui dun duo e ei en eng er fa fan fang fei fen feng fo fou fu ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue jun ka kai kan kang kao ke kei ken keng kong kou ku kua kuai kuan kuang kui kun kuo la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu lo long lou lu luan lun luo lue lv lve ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nuan nun nuo nue nv nve o ou pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu qi qia qian qiang qiao qie qin qing qiong qiu qu quan que qun ran rang rao re ren reng ri rong rou ru rua ruan rui run ruo sa sai san sang sao se sen seng sha shai shan shang shao she shei shen sheng shi shou shu shua shuai shuan shuang shui shun shuo si song sou su suan sui sun suo ta tai tan tang tao te teng ti tian tiao tie ting tong tou tu tuan tui tun tuo wa wai wan wang wei wen weng wo wu xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun za zai zan zang zao ze zei zen zeng zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu zhua zhuai zhuan zhuang zhui zhun zhuo zi zong zou zu zuan zui zun zuo m n ng hm".split(separator: " ").map(String.init))
    private static let toneCharacters = CharacterSet(charactersIn: "āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜńňǹḿ")
    private static func isPinyin(_ text: String) -> Bool {
        let basic = text.replacingOccurrences(of: "ɡ",with: "g").replacingOccurrences(of: "ɑ",with: "a")
            .folding(options: .diacriticInsensitive,locale: Locale(identifier: "zh"))
        let letters = Array(basic)
        var reachable = Array(repeating: false,count: letters.count+1);reachable[0] = true
        for end in 1...max(1,letters.count) where end <= letters.count {
            for start in max(0,end-6)..<end where reachable[start] {
                if syllables.contains(String(letters[start..<end])) { reachable[end] = true;break }
            }
        }
        if reachable[letters.count] { return !letters.isEmpty }
        return letters.last == "r" && letters.count > 1 && reachable[letters.count-1]
    }
    static func removingPinyin(_ source: String) -> String {
        let raw = source.precomposedStringWithCanonicalMapping
        let value = NSMutableString(string: raw)
        for match in pinyinRun.matches(in: raw,range: NSRange(raw.startIndex...,in: raw)).reversed() {
            let candidate = (raw as NSString).substring(with: match.range(at: 1))
            let tokens = candidate.lowercased().split(whereSeparator: { $0.isWhitespace || "'’…/".contains($0) }).map(String.init)
            let valid = tokens.allSatisfy(isPinyin)
            let toned = candidate.lowercased().unicodeScalars.contains { toneCharacters.contains($0) }
            let neutral: [String:String] = ["de":"的地得","le":"了","ma":"吗嘛","ba":"吧","ne":"呢","zi":"子","men":"们","zhe":"着"]
            let before = (raw as NSString).substring(to: match.range.location).last
            let neutralMatch = tokens.count == 1 && before.map { neutral[tokens[0]]?.contains($0) == true } == true
            if valid && (toned || neutralMatch) { value.replaceCharacters(in: match.range,with: "") }
        }
        return value as String
    }
}
#endif
