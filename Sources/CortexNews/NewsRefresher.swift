import Foundation

/// Keeps the news stream current in the background: all feeds every half hour, articles and pictures when asked for.
/// It has its own database connection and queue, so a slow site never holds up the API.
public final class NewsRefresher: @unchecked Sendable {
    public static let interval: TimeInterval = 30 * 60
    private let store: NewsStore
    private let queue = DispatchQueue(label: "local.cortex.news")
    private let fetcher = NewsFetcher()
    private var timer: DispatchSourceTimer?
    private let images: URL

    public init(path: String) throws {
        store = try NewsStore(path: path)
        images = (path == ":memory:" ? FileManager.default.temporaryDirectory.appendingPathComponent("cortex-news-\(UUID().uuidString)")
                                     : URL(fileURLWithPath: path).deletingLastPathComponent()).appendingPathComponent("NewsImages", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
    }

    deinit { timer?.cancel(); fetcher.stop() }

    public func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        // Checked every five minutes, so a Mac that slept catches up soon after it wakes.
        t.schedule(deadline: .now() + 2, repeating: 300)
        t.setEventHandler { [weak self] in self?.refreshOnQueue(minimumAge: Self.interval - 10) }
        t.resume()
        timer = t
    }

    public func stop() { timer?.cancel(); timer = nil }

    /// Refreshes now, unless a refresh is running or finished within the last ten seconds.
    public func refresh(completion: (@Sendable () -> Void)? = nil) {
        queue.async { self.refreshOnQueue(minimumAge: 10, completion: completion) }
    }

    private func refreshOnQueue(minimumAge: TimeInterval, completion: (@Sendable () -> Void)? = nil) {
        guard (try? store.claimRefresh(minimumAge: minimumAge)) == true, let feeds = try? store.feeds().filter(\.enabled) else { completion?(); return }
        let group = DispatchGroup()
        for f in feeds {
            group.enter()
            check(f) { group.leave() }
        }
        group.notify(queue: queue) { [weak self] in
            try? self?.store.prune()
            try? self?.store.scanRadars()
            self?.pruneImages()
            try? self?.store.finishRefresh()
            completion?()
        }
    }

    /// Checks one feed (used when it has just been added).
    public func check(feedID: String) {
        queue.async { if let f = try? self.store.feeds().first(where: { $0.id == feedID }) { self.check(f) { self.queue.async { try? self.store.scanRadars() } } } }
    }

    private func check(_ f: Feed, done: @escaping @Sendable () -> Void) {
        guard let url = URL(string: f.url) else { try? store.checked(f.id, error: "Not a web address"); return done() }
        let v = (try? store.validators(f.id)) ?? (etag: "", modified: "")
        fetcher.get(url, headers: ["If-None-Match": v.etag, "If-Modified-Since": v.modified]) { [weak self] result in
            guard let self else { return done() }
            self.queue.async {
                defer { done() }
                switch result {
                case .failure(let e): try? self.store.checked(f.id, error: e.description)
                case .success(let r) where r.status == 304: try? self.store.checked(f.id, error: nil)
                case .success(let r):
                    do {
                        let parsed = try FeedReader.parse(r.data, kind: FeedKind(rawValue: f.kind) ?? .feed, url: r.url, contentType: r.contentType)
                        try self.store.ingest(parsed.items, feedID: f.id)
                        try self.store.checked(f.id, error: nil, etag: r.etag, modified: r.modified)
                    } catch { try? self.store.checked(f.id, error: "\(error)") }
                }
            }
        }
    }

    // MARK: Adding a site

    public struct Found: Sendable { public var url: String; public var title: String; public var kind: FeedKind }

    /// Works out what an address offers: a feed, a page that names its feed, or a page with article cards.
    public func discover(_ url: URL, completion: @escaping @Sendable (Result<Found, FetchProblem>) -> Void) {
        if let board = FeedReader.jobBoard(url) {
            return fetcher.get(board.url) { r in
                switch r {
                case .failure(let e): completion(.failure(e))
                case .success(let f):
                    completion((try? FeedReader.parse(f.data, kind: .jobs, url: f.url)).map { _ in .success(Found(url: board.url.absoluteString, title: board.name + " jobs", kind: .jobs)) }
                        ?? .failure(.failed("That job board has no open jobs that can be read.")))
                }
            }
        }
        fetcher.get(url) { [weak self] result in
            switch result {
            case .failure(let e): completion(.failure(e))
            case .success(let r):
                if let f = try? FeedReader.parse(r.data, kind: .feed, url: r.url) {
                    return completion(.success(Found(url: url.absoluteString, title: f.title, kind: .feed)))
                }
                let html = HTMLText.decode(r.data, contentType: r.contentType)
                let asPage: Result<Found, FetchProblem> = (try? FeedReader.parse(r.data, kind: .page, url: r.url, contentType: r.contentType))
                    .map { .success(Found(url: url.absoluteString, title: $0.title, kind: .page)) }
                    ?? .failure(.failed("No feed was found on that page. Try the address of its RSS feed."))
                guard let self else { return }
                // What the page announces first, then the places feeds usually live.
                let usual = ["/feed/", "/rss.xml", "/feed.xml", "/atom.xml", "/index.xml", "/rss"].compactMap { URL(string: $0, relativeTo: r.url)?.absoluteURL }
                self.firstFeed(among: FeedReader.discover(html, url: r.url).prefix(3) + usual) { completion($0.map { .success($0) } ?? asPage) }
            }
        }
    }

    private func firstFeed(among urls: [URL], completion: @escaping @Sendable (Found?) -> Void) {
        guard let url = urls.first else { return completion(nil) }
        fetcher.get(url) { [weak self] r in
            if case .success(let f) = r, let feed = try? FeedReader.parse(f.data, kind: .feed, url: f.url) {
                return completion(Found(url: url.absoluteString, title: feed.title, kind: .feed))
            }
            guard let self else { return completion(nil) }
            self.firstFeed(among: Array(urls.dropFirst()), completion: completion)
        }
    }

    /// Finds the feed behind an address and adds it; the outcome is reported back on `completion`.
    public func add(_ url: URL, topic: String, radarOnly: Bool = false, completion: @escaping @Sendable (Result<String, FetchProblem>) -> Void) {
        discover(url) { [weak self] r in
            guard let self else { return }
            self.queue.async {
                switch r {
                case .failure(let e): completion(.failure(e))
                case .success(let f):
                    let title = f.title.isEmpty ? (url.host ?? f.url) : String(f.title.prefix(80))
                    guard let id = try? self.store.add(url: f.url, title: title, topic: topic, kind: f.kind, radarOnly: radarOnly) else {
                        return completion(.failure(.failed("The feed could not be saved.")))
                    }
                    if let feed = try? self.store.feeds().first(where: { $0.id == id }) { self.check(feed) { completion(.success(id)) } }
                }
            }
        }
    }

    // MARK: Articles and pictures

    /// Fetches the article behind an item; its state goes from "waiting" to "ok" or "failed".
    public func read(_ item: NewsItem) {
        guard let url = URL(string: item.url) else { return }
        fetcher.get(url) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .failure(let e): try? self.store.setText(item.id, state: "failed", error: e.description)
                case .success(let r):
                    let a = ReadableArticle(html: HTMLText.decode(r.data, contentType: r.contentType), url: r.url)
                    if a.text.isEmpty { try? self.store.setText(item.id, state: "failed", article: a, error: "The page has no text that can be read here.") }
                    else { try? self.store.setText(item.id, state: "ok", article: a) }
                }
            }
        }
    }

    private func file(_ id: String) -> URL { images.appendingPathComponent(id) }

    /// The stored picture of an item, or nil while it is being fetched. An empty file means there is none.
    public func image(for item: NewsItem) -> Data? {
        if let d = try? Data(contentsOf: file(item.id)) { return d }
        guard let url = URL(string: item.image) else { return Data() }
        let target = file(item.id)
        fetcher.get(url, limit: 6_000_000) { r in
            var data = Data()
            if case .success(let f) = r, Self.imageType(f.data) != nil { data = f.data }
            try? data.write(to: target, options: .atomic)
        }
        return nil
    }

    /// Decided by the bytes, never by what the site claims. SVG is left out: it can carry scripts.
    public static func imageType(_ d: Data) -> String? {
        let b = [UInt8](d.prefix(12))
        guard b.count == 12 else { return nil }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        if b.starts(with: [0x52, 0x49, 0x46, 0x46]), Array(b[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        if Array(b[4..<12]) == Array("ftypavif".utf8) { return "image/avif" }
        return nil
    }

    private func pruneImages() {
        let old = Date().addingTimeInterval(-NewsStore.keepDays * 86_400)
        for u in (try? FileManager.default.contentsOfDirectory(at: images, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < old { try? FileManager.default.removeItem(at: u) }
        }
    }
}
