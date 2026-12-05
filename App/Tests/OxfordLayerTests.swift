#if !APP_STORE
import XCTest

final class OxfordLayerTests: XCTestCase {
    private func entry(_ body: String) -> OxfordRecordPresentation.Entry {
        OxfordRecordPresentation.entries(.legacy("plim | plɪm | "+body),chinese: false)[0]
    }
    func testMainPartsAndPhrasalRowsHaveIndependentBoundariesAndFirstTwoMeanings() {
        let value = entry("A. noun ① 绒纸 róngzhǐ B. intransitive verb ① 绒跑 róngpǎo C. transitive verb ① 绒折 róngzhé PHRASAL VERBS plim away intransitive verb ① informal (fold) 绒跑 róngpǎo ▸ We plim away. 纸船跑 pǎo。 ② 绒折 róngzhé ③ 绒纸 róngzhǐ plim into transitive verb ① 绒入 róngrù")
        XCTAssertNil(value.fallbackRaw)
        XCTAssertEqual(value.parts.map(\.name),["名词","不及物动词","及物动词"])
        XCTAssertEqual(value.supplements.map(\.headword),["plim away","plim into"])
        XCTAssertEqual(value.supplements.map(\.summary),["绒跑；绒折","绒入"])
        XCTAssertTrue(value.supplements.allSatisfy { $0.kind == .phrasal })
        XCTAssertFalse(value.parts.flatMap(\.senses).flatMap(\.examples).contains { $0.contains("PHRASAL") })
    }
    func testJoinedLettersAndBracketedValencyBelongToTheirOwnPart() {
        let value = entry("A. noun ① 绒纸 róngzhǐ ‹paper›D. [plim something] intransitive verb ① 绒跑 róngpǎo ▸ A boat turns. 纸船转。PHRASAL VERB plim up A. transitive verb ① 绒折 róngzhé B. intransitive verb ① 绒跑 róngpǎo")
        XCTAssertEqual(value.parts.map(\.name),["名词","不及物动词"])
        XCTAssertEqual(value.parts[0].senses[0].annotations,"‹paper›")
        XCTAssertTrue(value.parts[1].senses[0].annotations.contains("[plim something]"))
        XCTAssertEqual(value.parts[1].senses[0].examples,["A boat turns. 纸船转。"])
        XCTAssertEqual(value.supplements[0].summary,"绒折；绒跑")
    }
    func testVerifiedButUnextractablePhraseStaysInItsFoldedCategory() {
        let raw = "plim aside verb ① mysterious-label 绒纸 róngzhǐ ▸ A boat turns. 纸船转。"
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB "+raw)
        XCTAssertNil(value.fallbackRaw);XCTAssertEqual(value.parts.count,1)
        XCTAssertEqual(value.supplements.count,1)
        XCTAssertTrue(value.supplements[0].isFallback)
        XCTAssertEqual(value.supplements[0].original,raw)
        XCTAssertFalse(value.parts[0].senses[0].raw.contains("mysterious"))
    }
    func testExplicitPhraseCategoryWithoutExtractableGrammarKeepsItsRawRowInsideFold() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim beyond unrecognized grammar 绒纸 róngzhǐ")
        XCTAssertEqual(value.parts.count,1);XCTAssertEqual(value.supplements.count,1)
        XCTAssertTrue(value.supplements[0].isFallback)
        XCTAssertEqual(value.supplements[0].original,"plim beyond unrecognized grammar 绒纸 róngzhǐ")
        XCTAssertFalse(value.parts[0].senses[0].raw.contains("unrecognized grammar"))
    }
    func testAnUnclearFirstMeaningCannotBeSkippedForALaterClearOne() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim up verb ① = imaginary cross reference ② 绒折 róngzhé ③ 绒入 róngrù")
        XCTAssertTrue(value.supplements[0].isFallback)
        XCTAssertTrue(value.supplements[0].original.contains("③"))
    }
    func testUnknownOwnershipAndMentionedMarkersRemainVerbatimInMain() {
        let raw = "noun ① 绒纸 róngzhǐ UNKNOWN SECTION imagined data PHRASAL VERB appears in a fictional note"
        let value = entry(raw)
        XCTAssertTrue(value.supplements.isEmpty)
        XCTAssertTrue(value.parts[0].senses[0].raw.contains("UNKNOWN SECTION imagined data PHRASAL VERB"))
    }
    func testUnknownSectionBetweenKnownCategoriesIsRetained() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB unconfirmed fragment IDIOMS under plim noun ① 绒折 róngzhé")
        XCTAssertTrue(value.parts[0].senses[0].raw.contains("PHRASAL VERB unconfirmed fragment"))
        XCTAssertEqual(value.supplements.count,1)
        guard value.supplements.count == 1 else { return }
        XCTAssertEqual(value.supplements[0].kind,.idioms)
        XCTAssertEqual(value.supplements[0].summary,"绒折")
    }
    func testAllCentralUsageLabelsMoveBehindChineseAndExamplesRemainExact() {
        for label in OxfordRecordPresentation.usageLabels {
            let example = "A \(label) boat turns. 纸船转 zhuǎn。"
            let sense = entry("noun ① \(label) (paper) 绒纸 róngzhǐ ‹boat› ▸ "+example).parts[0].senses[0]
            XCTAssertEqual(sense.primary,"绒纸",label);XCTAssertTrue(sense.styled,label)
            XCTAssertEqual(sense.annotations,label+" (paper) ‹boat›")
            XCTAssertEqual(sense.examples,[example])
        }
        let middle = entry("noun ① (paper) 绒纸 róngzhǐ informal").parts[0].senses[0]
        XCTAssertEqual(middle.primary,"绒纸");XCTAssertEqual(middle.annotations,"informal (paper)")
    }
    func testUnknownUsageAndUnbalancedNotesFallBackWithoutLosingPinyin() {
        for raw in ["unverified-label 绒纸 róngzhǐ","in plural 绒纸 róngzhǐ","informal (unfinished 绒纸 róngzhǐ"] {
            let sense = entry("noun ① "+raw).parts[0].senses[0]
            XCTAssertEqual(sense.primary,raw);XCTAssertFalse(sense.styled)
        }
    }
    func testLabelsInsideEnglishNotesAreNotMistakenForSeparateUsageTags() {
        let sense = entry("noun ① (a formal paper) 绒纸 róngzhǐ").parts[0].senses[0]
        XCTAssertEqual(sense.annotations,"(a formal paper)")
        XCTAssertEqual(sense.primary,"绒纸")
    }
    func testHomographRowsRetainSourceOrderAndNeverMerge() {
        let first = OxfordRecord(headword: "plim¹",rawHeadword: "plim¹",definition: "plim¹ | plɪm | noun ① 绒纸 róngzhǐ PHRASAL VERB plim up verb ① 绒折 róngzhé")
        let second = OxfordRecord(headword: "plim²",rawHeadword: "plim²",definition: "plim² | plaɪm | verb ① 绒跑 róngpǎo PHRASAL VERB plim up verb ① 绒入 róngrù")
        let values = OxfordRecordPresentation.entries(.init(records: [first,second]),chinese: false)
        XCTAssertEqual(values.flatMap(\.supplements).map(\.summary),["绒折","绒入"])
        XCTAssertEqual(Set(values.flatMap(\.supplements).map(\.id)).count,2)
    }
    func testAliasesRemainOneRowAndReferenceOnlyPhrasesResolveInsideCategory() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERBS plim by, plim past transitive verb ① 绒入 róngrù plim aside verb = plim beyond plim up verb ① 绒折 róngzhé")
        XCTAssertEqual(value.supplements.map(\.headword),["plim by, plim past","plim aside","plim up"])
        XCTAssertEqual(value.supplements.filter(\.isFallback).count,0)
        XCTAssertEqual(value.supplements[1].referenceTarget,"plim beyond")
        XCTAssertEqual(value.supplements[1].summary,"= plim beyond")
    }
    func testUnnumberedMeaningSeparatesLeadingFormsAndExampleOnlyPartRemainsVisible() {
        let value = entry("A. verb past tense, past participle plimmed [plim something] 绒折 róngzhé B. adverb ▸ A boat turns. 纸船转。 PHRASAL VERB plim down verb past tense plam [plim paper] 绒入 róngrù")
        XCTAssertNil(value.fallbackRaw)
        XCTAssertEqual(value.forms,"plimmed")
        XCTAssertEqual(value.parts[0].senses[0].primary,"绒折")
        XCTAssertEqual(value.parts[1].senses[0].examples,["A boat turns. 纸船转。"])
        XCTAssertEqual(value.supplements[0].summary,"绒入")
    }
    func testOnlyVerifiedStructuralLettersAreConsumedInFallbackRows() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim up A. verb ① = imaginary reference B. [plim paper] noun ① 绒纸 róngzhǐ")
        let row = value.supplements[0]
        XCTAssertTrue(row.isFallback)
        XCTAssertFalse(row.fallbackText.contains("A. verb"));XCTAssertFalse(row.fallbackText.contains("B. ["))
        XCTAssertTrue(row.fallbackText.contains("= imaginary reference"))
        XCTAssertTrue(row.original.contains("A. verb"));XCTAssertTrue(row.original.contains("róngzhǐ"))
        XCTAssertEqual(OxfordRecordPresentation.removingPinyin("绒来绒去 róng… róng"),"绒来绒去")
    }
    @MainActor func testGroupExpansionUsesTheSameFreshDetailLifetimeAsPartExpansion() {
        let old = OxfordDetailExpansion()
        old.toggle("r0.p0");old.toggle("supplement.phrasal");old.toggle("supplement.idioms")
        XCTAssertEqual(old.values.count,3)
        old.toggle("supplement.phrasal");XCTAssertEqual(old.values.count,2)
        XCTAssertTrue(OxfordDetailExpansion().values.isEmpty)
    }
    func testThreeGluedReferenceBoundariesKeepTargetsOutOfHeaders() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERBS plim beside verb British = plim around withplim across verb ① 绒入 róngrù plim near verb = plim aroundplim round with verb ① 绒折 róngzhé plim along verb = plim byplim round verb ① 绒跑 róngpǎo")
        XCTAssertEqual(value.supplements.map(\.headword),["plim beside","plim across","plim near","plim round with","plim along","plim round"])
        XCTAssertEqual(value.supplements.compactMap(\.referenceTarget),["plim around with","plim around","plim by"])
        XCTAssertEqual(value.supplements.filter(\.isFallback).count,0)
        XCTAssertEqual(value.supplements[0].notes,"英式")
    }
    func testGluedHeadersRecognizeOnlyExplicitInflectionFields() {
        let value = entry("present participle plimming past tense plam past participle plum A. verb ① 绒纸 róngzhǐ PHRASAL VERBS plim away verb ① 绒入 róngrùplam across verb ① 绒折 róngzhéplumming away verb ① unchanged fictional material")
        XCTAssertEqual(value.supplements.map(\.headword),["plim away","plam across"])
        XCTAssertTrue(value.supplements[1].original.contains("plumming away"))
        XCTAssertFalse(OxfordEnglishSections.phrasalRoots("plim | plɪm | verb ① 绒纸 róngzhǐ",headword: "plim").contains("plam"))
        XCTAssertEqual(OxfordEnglishSections.phrasalRoots("plim | plɪm | past tense plam, past participle plum US plummed A. verb ① 绒纸 róngzhǐ",headword: "plim"),["plim","plam","plum","plummed"])
        XCTAssertEqual(OxfordEnglishSections.phrasalRoots("plim | plɪm | past tense, past participle plimmed A. verb ① 绒纸 róngzhǐ",headword: "plim"),["plim","plimmed"])
    }
    func testCompleteReferenceHasLocalizedSecondaryLabelsAndUntouchedOriginal() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim aside intransitive verb British informal = plim around")
        let row = value.supplements[0]
        XCTAssertEqual(row.summary,"= plim around");XCTAssertEqual(row.referenceTarget,"plim around")
        XCTAssertEqual(row.notes,"英式 非正式");XCTAssertFalse(row.isFallback)
        XCTAssertEqual(row.original,"plim aside intransitive verb British informal = plim around")
    }
    func testEqualsFollowedByGrammarCannotInventANewPhraseHeader() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim aside verb = plim around verb")
        XCTAssertEqual(value.supplements.count,1)
        XCTAssertTrue(value.supplements[0].isFallback)
        XCTAssertTrue(value.supplements[0].original.contains("= plim around verb"))
    }
    func testPhraseSummarySkipsValencyLabelsAndNumbersButKeepsFirstTwoActualSenses() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim in A. [plim something in, plim in something] transitive verb Finance ① (paper) 绒入 róngrù ▸ A paper boat turns. 纸船转 zhuǎn。 ② informal 绒折 róngzhé B. intransitive verb ① unknown-label 绒跑 róngpǎo")
        XCTAssertEqual(value.supplements[0].summary,"绒入；绒折")
        XCTAssertFalse(value.supplements[0].isFallback)
        XCTAssertTrue(value.supplements[0].original.contains("unknown-label"))
    }
    func testVerifiedPhraseDomainLabelsDoNotChangeMainMeaningRules() {
        for label in OxfordRecordPresentation.phraseDomainLabels {
            let value = entry("noun ① \(label) 绒纸 róngzhǐ PHRASAL VERB plim in verb [plim something in] ① British \(label) 绒入 róngrù ② informal 绒折 róngzhé")
            XCTAssertFalse(value.parts[0].senses[0].styled)
            XCTAssertEqual(value.parts[0].senses[0].raw,"\(label) 绒纸 róngzhǐ")
            XCTAssertEqual(value.supplements[0].summary,"绒入；绒折")
        }
    }
    func testExampleOnlyPhraseKeepsRawFallbackInsteadOfInventingChineseMeanings() {
        let raw = "plim by verb ▸ We plim a paper boat by the lamp. 我们把纸船给灯看。 ▸ We plim by. 我们路过。"
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB "+raw)
        XCTAssertTrue(value.supplements[0].isFallback)
        XCTAssertEqual(value.supplements[0].original,raw)
    }
    func testUnclearFirstPhraseMeaningStillCannotBeSkipped() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim in verb [plim something] ① unknown-label 绒入 róngrù ② 绒折 róngzhé ③ 绒跑 róngpǎo")
        XCTAssertTrue(value.supplements[0].isFallback)
        XCTAssertTrue(value.supplements[0].original.contains("róngrù"))
    }
    func testPhraseChangesLeaveEveryMainPartSenseAndExampleIdentical() {
        let main = "A. noun ① uncountable (paper) 绒纸 róngzhǐ ▸ A paper boat turns. 纸船转 zhuǎn。 B. verb ① 未知说明 original fictional words"
        let before = entry(main),after = entry(main+" PHRASAL VERBS plim beside verb British = plim aroundplim by verb [plim something] ① 绒入 róngrù ② 绒折 róngzhé")
        XCTAssertEqual(before.parts,after.parts)
        XCTAssertEqual(before.forms,after.forms);XCTAssertEqual(before.headword,after.headword)
        XCTAssertEqual(before.pronunciation,after.pronunciation);XCTAssertEqual(before.fallbackRaw,after.fallbackRaw)
    }
    func testAnExampleWithoutAPOSBoundaryIsNeverAPhraseHeader() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim by verb ① 绒入 róngrù ▸ A plim around paper boat turns. 纸船转 zhuǎn。 ② 绒折 róngzhé")
        XCTAssertEqual(value.supplements.count,1)
        XCTAssertEqual(value.supplements[0].summary,"绒入；绒折")
    }
    func testReferenceSectionLetterIsRemovedWithoutTruncatingCapitalizedWords() {
        for suffix in [" A"," A."," B."] {
            let row = entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim about verb British = plim around"+suffix).supplements[0]
            XCTAssertEqual(row.referenceTarget,"plim around");XCTAssertEqual(row.notes,"英式")
            XCTAssertTrue(row.original.hasSuffix(suffix))
        }
        XCTAssertEqual(entry("noun ① 绒纸 róngzhǐ PHRASAL VERB plim about verb = plim around Africa").supplements[0].referenceTarget,"plim around Africa")
    }
    func testGluedReferenceTargetAndFollowingHeaderSplitIndependently() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERBS plim past verb = plim byplim round verb British = plim around A.")
        XCTAssertEqual(value.supplements.map(\.headword),["plim past","plim round"])
        XCTAssertEqual(value.supplements.map(\.referenceTarget),["plim by","plim around"])
        XCTAssertEqual(value.supplements[1].notes,"英式")
        XCTAssertFalse(value.supplements.contains(where: \.isFallback))
        XCTAssertEqual(value.parts,entry("noun ① 绒纸 róngzhǐ").parts)
    }
    func testGluedFollowingHeaderRecognizesNonbreakingPOSWhitespace() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERBS plim past verb = plim byplim round intransitive\u{00a0}verb = plim around A.")
        XCTAssertEqual(value.supplements.map(\.headword),["plim past","plim round"])
        XCTAssertEqual(value.supplements.map(\.referenceTarget),["plim by","plim around"])
        XCTAssertFalse(value.supplements.contains(where: \.isFallback))
    }
    func testGluedFollowingHeaderWithCombinedVerbPartKeepsItsOwnReference() {
        let value = entry("noun ① 绒纸 róngzhǐ PHRASAL VERBS plim past verb = plim byplim round intransitive or transitive verb British = plim around A.")
        XCTAssertEqual(value.supplements.map(\.headword),["plim past","plim round"])
        XCTAssertEqual(value.supplements.map(\.referenceTarget),["plim by","plim around"])
        XCTAssertEqual(value.supplements[1].notes,"英式")
        XCTAssertTrue(value.supplements[1].original.contains("intransitive or transitive verb"))
        XCTAssertEqual(value.parts,entry("noun ① 绒纸 róngzhǐ").parts)
    }
    func testChineseReadingsKeepTheOldParserAndNeverAcquireSupplementGroups() {
        let raw = "绒略 rǎ noun imaginary paper PHRASAL VERB plim up verb a fictional note"
        let record = OxfordRecord(headword: "绒略 rǎ",rawHeadword: "绒略",definition: raw)
        let value = OxfordRecordPresentation.entries(.init(records: [record]),chinese: true)[0]
        XCTAssertTrue(value.supplements.isEmpty);XCTAssertEqual(value.pronunciation,"rǎ")
        XCTAssertTrue(value.parts.flatMap(\.senses).map(\.raw).joined().contains("PHRASAL VERB"))
    }
}
#endif
