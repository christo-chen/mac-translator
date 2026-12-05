enum BuildCapabilities {
    #if APP_STORE
    static let appStore = true
    #else
    static let appStore = false
    #endif

    static let automaticSelection = !appStore
    static let shortcutSelection = !appStore
    static let systemDictionary = !appStore
    static let dictionaryGuide = !appStore
    static let checksUpdates = !appStore
    static let selectionService = appStore
    static let requiresAIConsent = appStore
}

#if APP_STORE
typealias ConfirmedDictionaryEntry = Never
#else
typealias ConfirmedDictionaryEntry = OxfordLookup
#endif
