# Third-party notices

The application source is MIT licensed; dictionary data retains the licences below. Downloaded sources and generated SQLite databases are not stored in this Git repository. The build converts dictionary sources into independent read-only databases and includes their licence texts and provenance in the app's `Contents/Resources/Licenses` directory and Settings → About / Acknowledgements.

| Resource | Version / date | Source and licence |
|---|---|---|
| ECDICT | Upstream unversioned `master` CSV, downloaded at build time | [skywind3000/ECDICT](https://github.com/skywind3000/ECDICT), MIT; [upstream copyright and terms](App/Resources/Licenses/ECDICT-MIT.txt) |
| Open English WordNet | 2025, fixed source URL and SHA-256 in the build tool | [Open English WordNet](https://github.com/globalwordnet/english-wordnet), [CC BY 4.0](App/Resources/Licenses/OEWN-2025-LICENSE.txt), with [Princeton WordNet attribution and licence](App/Resources/Licenses/Princeton-WordNet.txt) retained |
| CC-CEDICT | Rolling official export; exact source date and SHA-256 recorded in the built app's `Licenses/build-info.json` and shown in its acknowledgements | [MDBG / CC-CEDICT community](https://www.mdbg.net/chinese/dictionary?page=cc-cedict), [CC BY-SA 4.0](App/Resources/Licenses/CC-CEDICT-BY-SA-4.0.txt) |

ECDICT changes: SQLite conversion and a Chinese reverse index. Open English WordNet changes: SQLite conversion retaining lexical entries, ordered senses, definitions, synset membership and at most one example per synset; other relations omitted. Attribution remains with Princeton University WordNet and the Open English WordNet Team / Community.

CC-CEDICT derives from CEDICT and credits its original author in the included upstream notices. Changes: SQLite conversion of traditional and simplified forms, numbered pinyin and glosses; presentation converts pinyin to tone marks and removes internal markup. The derived CC-CEDICT SQLite database is distributed under CC BY-SA 4.0. Its changing source date and checksum are intentionally not pinned in this source notice. Validation failure preserves the previous resources.

The app reads Oxford dictionary entries from the user's installed macOS Dictionary resources. Neither this repository nor the release bundle distributes Oxford dictionary data or original exports. Tests contain independently authored synthetic entries with invented words and examples in the same structural format.

DeepSeek is an external AI service, not bundled software. Its terms and privacy policy apply when using AI features. A personal API key uses a direct connection; the optional developer-funded service proxies AI text without logging its content. Apple device translation and speech recognition use system frameworks and downloaded system language assets.

The optional proxy uses no third-party runtime packages. Pinned Cloudflare Wrangler, Miniflare, Workers types and TypeScript are development tools only; their package metadata and licences remain in their upstream packages and lock file. They are not included in the macOS app.
