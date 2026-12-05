#if !APP_STORE
import Foundation
import Combine

struct AppVersion: Comparable, Equatable {
    let text: String
    private let parts: [String]
    init?(_ raw: String) {
        let value = raw.hasPrefix("v") ? String(raw.dropFirst()) : raw
        guard value.range(of: "^[0-9]+(?:\\.[0-9]+)*\\z",options: .regularExpression) != nil else { return nil }
        text = value
        var numbers = value.split(separator: ".").map { part -> String in
            let digits = part.drop(while: { $0 == "0" });return digits.isEmpty ? "0" : String(digits)
        }
        while numbers.count > 1 && numbers.last == "0" { numbers.removeLast() }
        parts = numbers
    }
    static func == (lhs: Self,rhs: Self) -> Bool { lhs.parts == rhs.parts }
    static func < (lhs: Self,rhs: Self) -> Bool {
        for index in 0..<max(lhs.parts.count,rhs.parts.count) {
            let a = index < lhs.parts.count ? lhs.parts[index] : "0",b = index < rhs.parts.count ? rhs.parts[index] : "0"
            if a != b { return a.count == b.count ? a < b : a.count < b.count }
        }
        return false
    }
}
struct AppRelease: Codable, Equatable, Sendable {
    let version: String
    let url: URL
}
struct UpdateConfiguration: Sendable {
    let repository: String
    let currentVersion: String
    var enabled: Bool { repository.range(of: "^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\\z",options: .regularExpression) != nil && ![".",".."].contains(repository.split(separator: "/").last.map(String.init) ?? "") && AppVersion(currentVersion) != nil }
    var endpoint: URL? { enabled ? URL(string: "https://api.github.com/repos/"+repository+"/releases/latest") : nil }
    func safeDownload(_ url: URL) -> Bool {
        guard enabled,url.absoluteString.hasPrefix("https://github.com/"+repository+"/releases/"),
              url.scheme == "https",url.host == "github.com",url.user == nil,url.password == nil,url.port == nil else { return false }
        let components = URLComponents(url: url,resolvingAgainstBaseURL: false)?.percentEncodedPath.split(separator: "/") ?? []
        return components.allSatisfy { part in
            guard let decoded = String(part).removingPercentEncoding else { return false }
            return decoded != "." && decoded != ".." && !decoded.contains("/") && !decoded.contains("\\")
        }
    }
    static var bundled: Self { Self(repository: Bundle.main.object(forInfoDictionaryKey: "UpdateRepository") as? String ?? "",currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0") }
}
enum UpdateFailure: Error { case response, link }
protocol UpdateFetching: Sendable { func latest() async throws -> AppRelease? }
private final class UpdateSessionDelegate: NSObject,URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession,task: URLSessionTask,willPerformHTTPRedirection response: HTTPURLResponse,newRequest request: URLRequest,completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession,task: URLSessionTask,didReceive challenge: URLAuthenticationChallenge,completionHandler: @escaping (URLSession.AuthChallengeDisposition,URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge,nil)
    }
}
final class GitHubUpdateClient: UpdateFetching, @unchecked Sendable {
    static let timeout: TimeInterval = 10
    private let configuration: UpdateConfiguration
    private let session: URLSession
    init(configuration: UpdateConfiguration,session: URLSession? = nil) {
        self.configuration = configuration
        if let session { self.session = session }
        else {
            let settings = URLSessionConfiguration.ephemeral
            settings.httpCookieStorage = nil;settings.httpShouldSetCookies = false;settings.urlCredentialStorage = nil;settings.urlCache = nil
            settings.timeoutIntervalForRequest = Self.timeout;settings.timeoutIntervalForResource = Self.timeout
            self.session = URLSession(configuration: settings,delegate: UpdateSessionDelegate(),delegateQueue: nil)
        }
    }
    func latest() async throws -> AppRelease? {
        guard let endpoint = configuration.endpoint else { return nil }
        var request = URLRequest(url: endpoint,cachePolicy: .reloadIgnoringLocalCacheData,timeoutInterval: Self.timeout)
        request.httpMethod = "GET";request.setValue("MacTranslator/"+configuration.currentVersion,forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json",forHTTPHeaderField: "Accept")
        request.setValue("en",forHTTPHeaderField: "Accept-Language");request.httpShouldHandleCookies = false
        request.setValue("2026-03-10",forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data,response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,data.count <= 1_048_576 else { throw UpdateFailure.response }
        struct Release: Decodable { let tag_name: String;let draft: Bool;let prerelease: Bool;let html_url: String }
        let value = try JSONDecoder().decode(Release.self,from: data)
        guard !value.draft,!value.prerelease,let version = AppVersion(value.tag_name) else { return nil }
        guard let url = URL(string: value.html_url),configuration.safeDownload(url) else { throw UpdateFailure.link }
        return AppRelease(version: version.text,url: url)
    }
}
struct UpdateState: Codable, Equatable {
    var automatic = true
    var lastAttempt: Date?
    var ignoredVersion: String?
    var ignoredVersions: [String]?
    var discovered: AppRelease?
}
protocol UpdateStateStore { func load() throws -> UpdateState;func save(_ value: UpdateState) throws }
struct UpdateStateFile: UpdateStateStore {
    let url: URL
    func load() throws -> UpdateState {
        guard FileManager.default.fileExists(atPath: url.path) else { return UpdateState() }
        return try PropertyListDecoder().decode(UpdateState.self,from: Data(contentsOf: url))
    }
    func save(_ value: UpdateState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),withIntermediateDirectories: true)
        try PropertyListEncoder().encode(value).write(to: url,options: .atomic)
    }
}
struct UpdateClock: Sendable {
    var now: @Sendable () -> Date = { Date() }
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0,$0)*1_000_000_000)) }
}
@MainActor final class UpdateModel: ObservableObject {
    static let launchDelay: TimeInterval = 10, interval: TimeInterval = 24*60*60
    enum Result: Equatable { case idle,checking,current,available(AppRelease),failed }
    let configuration: UpdateConfiguration
    @Published private(set) var state: UpdateState
    @Published private(set) var result = Result.idle
    private let store: (any UpdateStateStore)?
    private let fetcher: any UpdateFetching
    private let clock: UpdateClock
    private var loop: Task<Void,Never>?
    private var request: Task<AppRelease?,Error>?
    private var requestID = UUID(),manualInterest = false
    init(configuration: UpdateConfiguration,store: (any UpdateStateStore)? = nil,fetcher: (any UpdateFetching)? = nil,clock: UpdateClock = UpdateClock()) {
        self.configuration = configuration;self.store = store;self.fetcher = fetcher ?? GitHubUpdateClient(configuration: configuration);self.clock = clock
        var loaded = (try? store?.load()) ?? UpdateState()
        // Cached notifications must be revalidated against this installed App.
        if let cached = loaded.discovered,
           !configuration.safeDownload(cached.url) || AppVersion(cached.version) == nil || AppVersion(configuration.currentVersion).map({ $0 >= AppVersion(cached.version)! }) != false {
            loaded.discovered = nil;try? store?.save(loaded)
        }
        state = loaded
    }
    static func disabled() -> UpdateModel { UpdateModel(configuration: .init(repository: "",currentVersion: "0")) }
    var enabled: Bool { configuration.enabled }
    var banner: AppRelease? {
        guard enabled,state.automatic,let candidate = state.discovered,
              let version = AppVersion(candidate.version),let current = AppVersion(configuration.currentVersion),version > current,
              configuration.safeDownload(candidate.url),
              !((state.ignoredVersions ?? []) + (state.ignoredVersion.map { [$0] } ?? [])).compactMap(AppVersion.init).contains(version) else { return nil }
        return candidate
    }
    var message: String {
        switch result {
        case .idle:return ""
        case .checking:return "正在检查…"
        case .current:return "已是最新版本（\(configuration.currentVersion)）"
        case .available(let release):return "发现新版本 "+release.version
        case .failed:return "检查失败，请稍后再试"
        }
    }
    var manualRelease: AppRelease? { if case .available(let value) = result { return value };return nil }
    private func persist() { try? store?.save(state) }
    func ignore() {
        guard let release = banner else { return }
        var versions = state.ignoredVersions ?? []
        if let old = state.ignoredVersion,!versions.contains(old) { versions.append(old) }
        if !versions.contains(release.version) { versions.append(release.version) }
        state.ignoredVersions = versions;state.ignoredVersion = release.version;persist()
    }
    func setAutomatic(_ value: Bool) {
        state.automatic = value;persist();loop?.cancel();loop = nil
        if !value && !manualInterest { request?.cancel();request = nil;requestID = UUID() }
        if value { start() }
    }
    func start() {
        guard enabled,state.automatic,loop == nil else { return }
        loop = Task { [weak self,clock] in
            do {
                try await clock.sleep(Self.launchDelay)
                while let self,!Task.isCancelled,self.state.automatic {
                    let delay = self.state.lastAttempt.map { max(0,Self.interval-clock.now().timeIntervalSince($0)) } ?? 0
                    if delay > 0 { try await clock.sleep(min(delay,Self.interval));continue }
                    await self.check(automatic: true)
                }
            } catch { }
        }
    }
    func stop() { loop?.cancel();loop = nil;request?.cancel() }
    func manualCheck() { Task { await check(automatic: false) } }
    func check(automatic: Bool) async {
        guard enabled,!automatic || state.automatic else { return }
        if automatic,let last = state.lastAttempt,clock.now().timeIntervalSince(last) < Self.interval { return }
        if !automatic { result = .checking;manualInterest = true }
        let task: Task<AppRelease?,Error>,ticket: UUID
        if let current = request { task = current;ticket = requestID }
        else {
            state.lastAttempt = clock.now();persist();requestID = UUID();ticket = requestID
            task = Task { [fetcher] in try await fetcher.latest() };request = task
        }
        defer { if ticket == requestID { request = nil;manualInterest = false } }
        do {
            let release = try await task.value
            guard ticket == requestID,!Task.isCancelled,!automatic || state.automatic else { return }
            let newer = release.flatMap { candidate -> AppRelease? in
                guard configuration.safeDownload(candidate.url),let current = AppVersion(configuration.currentVersion),let remote = AppVersion(candidate.version),remote > current else { return nil };return candidate
            }
            if automatic { state.discovered = newer;persist() }
            else { result = newer.map(Result.available) ?? .current }
        } catch { if !automatic { result = .failed } }
    }
}
#endif

#if APP_STORE
import Combine
// Shared view constructors accept an update model in both distributions.
final class UpdateModel: ObservableObject {
    static func disabled() -> UpdateModel { UpdateModel() }
}
#endif
