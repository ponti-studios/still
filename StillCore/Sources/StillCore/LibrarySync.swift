import Foundation

/// Syncs the library with Hominem: flush the outbox first (the user's edits win
/// over a stale server), then pull the delta since the last cursor. Hominem is
/// the source of truth; the cache is a copy that always shows the person's own
/// unconfirmed edits on top. See docs/sync-contract.md on the server side.
public struct LibrarySync: Sendable {
  private let service: StillAccountService
  private let store: StillLibraryStore

  public init(service: StillAccountService, store: StillLibraryStore) {
    self.service = service
    self.store = store
  }

  /// The cursor before the first pull: ask for everything.
  static let epoch = "1970-01-01T00:00:00Z"

  public func sync() async throws -> LibrarySyncResult {
    let outbox = LibraryOutbox(service: service, store: store)
    switch try await outbox.flush() {
    case .offline:
      // Keep the ops and serve the cache; the React Native side shows the
      // optimistic rows and retries on the next sync.
      throw StillProblem.noService
    case .done(let summary):
      // After a rejection the server's row must win again, so pull everything
      // (idempotent upserts make the replay cheap and safe). Otherwise resume
      // from the cursor.
      let since = summary.hadRejection ? Self.epoch : (store.cursor() ?? Self.epoch)
      let serverTime = try await pull(since: since)
      store.setCursor(serverTime)
      store.reapplyPendingOps()
      return LibrarySyncResult(payload: store.readPayload(), notices: summary.notices)
    }
  }

  /// Applies a delta pull and returns the earliest server time seen, which
  /// becomes the next cursor. Taking the minimum across the four endpoints
  /// cannot skip a row between two responses; a replay is harmless.
  private func pull(since: String) async throws -> String {
    let encoded = since.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? since
    async let containersData = service.request(
      method: "GET", path: "/api/possessions/containers?since=\(encoded)", body: nil)
    async let collectionPages = fetchCollections(since: encoded)
    async let membershipData = service.request(
      method: "GET", path: "/api/collections/membership?since=\(encoded)", body: nil)
    // The managed categories are a nicety, not part of the record set: a server
    // that does not answer (an older deploy, a blip) keeps the list already
    // cached rather than failing the whole pull. It is a full list, so it is
    // left out of the cursor.
    async let categoriesData = try? service.request(
      method: "GET", path: "/api/possessions/categories", body: nil)
    let possessionPage = try await fetchPossessions(since: encoded)
    let (containersJson, collections, membershipJson) = try await (
      containersData, collectionPages, membershipData)

    var delta = LibraryDelta(
      possessions: Self.withServerPhotos(possessionPage.rows, images: possessionPage.images),
      containers: try Self.rows(containersJson, key: "containers"),
      collections: collections.rows,
      membership: try Self.membershipLinks(membershipJson),
      tombstones: possessionPage.tombstones)
    delta.tombstones.append(contentsOf: Self.tombstones(containersJson))
    delta.tombstones.append(contentsOf: collections.tombstones)
    delta.tombstones.append(contentsOf: Self.tombstones(membershipJson))
    // A server that sends no `serverTime` has no delta pull: its answer is the whole list,
    // so anything it leaves out was deleted.
    if possessionPage.serverTime == nil, possessionPage.complete {
      delta.snapshot.possessions = Self.ids(delta.possessions)
    }
    if Self.serverTime(containersJson) == nil {
      delta.snapshot.containers = Self.ids(delta.containers)
    }
    if collections.serverTime == nil, collections.complete {
      delta.snapshot.collections = Self.ids(delta.collections)
    }
    if Self.serverTime(membershipJson) == nil {
      delta.snapshot.membership = Set(
        delta.membership.map { LibrarySnapshot.link($0.collectionId, $0.entityId) })
    }
    store.applyDelta(delta)

    let categoriesJson = await categoriesData
    if let categories = categoriesJson.flatMap(Self.categoryRows) {
      store.replaceCategories(categories)
    }

    let times = [possessionPage.serverTime, Self.serverTime(containersJson),
      collections.serverTime, Self.serverTime(membershipJson)].compactMap { $0 }
    return times.min() ?? since
  }

  /// The managed category records, or nil when the response is not one (so the
  /// caller keeps what it has rather than clearing the list).
  private static func categoryRows(_ data: Data) -> [(id: String, name: String)]? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let rows = object["categories"] as? [[String: Any]]
    else { return nil }
    return rows.compactMap { row in
      guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
      return (id, name)
    }
  }

  /// All possessions changed since `since`, paged. The first page keeps the
  /// old `limit=5000` shape; further pages use `limit=1000` with an offset.
  /// Rows dedup by id, so a repeated page (rather than a missing one) ends the
  /// walk without doubles.
  private func fetchPossessions(
    since: String
  ) async throws -> (
    rows: [[String: Any]], tombstones: [LibraryTombstone], images: [String: [String: Any]],
    serverTime: String?, complete: Bool
  ) {
    var all: [[String: Any]] = []
    var images: [String: [String: Any]] = [:]
    var tombstones: [LibraryTombstone] = []
    var times: [String] = []
    var seen = Set<String>()
    var offset = 0
    var limit = 5000
    var complete = false
    for _ in 0..<25 {
      let data = try await service.request(
        method: "GET", path: "/api/possessions?since=\(since)&limit=\(limit)&offset=\(offset)", body: nil)
      let page = try Self.rows(data, key: "possessions")
      tombstones.append(contentsOf: Self.tombstones(data))
      images.merge(Self.firstImages(data)) { _, new in new }
      if let time = Self.serverTime(data) { times.append(time) }
      var added = 0
      for row in page {
        guard let id = row["id"] as? String, seen.insert(id).inserted else { continue }
        all.append(row)
        added += 1
      }
      if page.count < limit || added == 0 {
        // A full page that added nothing means the walk is stuck, not finished.
        complete = page.count < limit
        break
      }
      offset += page.count
      limit = 1000
    }
    return (all, tombstones, images, times.min(), complete)
  }

  /// Every collection, following `nextCursor` fifty at a time.
  private func fetchCollections(
    since: String
  ) async throws -> (
    rows: [[String: Any]], tombstones: [LibraryTombstone], serverTime: String?, complete: Bool
  ) {
    var all: [[String: Any]] = []
    var tombstones: [LibraryTombstone] = []
    var times: [String] = []
    var cursor: String?
    for _ in 0..<25 {
      var path = "/api/collections?limit=50&since=\(since)"
      if let cursor { path += "&cursor=\(Self.queryValue(cursor))" }
      let data = try await service.request(method: "GET", path: path, body: nil)
      all.append(contentsOf: try Self.rows(data, key: "collections"))
      tombstones.append(contentsOf: Self.tombstones(data))
      if let time = Self.serverTime(data) { times.append(time) }
      cursor = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["nextCursor"]
        as? String
      if cursor == nil { break }
    }
    return (all, tombstones, times.min(), cursor == nil)
  }

  private static func queryValue(_ text: String) -> String {
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    return text.addingPercentEncoding(withAllowedCharacters: safe) ?? text
  }

  private static func ids(_ rows: [[String: Any]]) -> Set<String> {
    Set(rows.compactMap { $0["id"] as? String })
  }

  /// The first photo of each possession in a page (lowest `displayOrder`), keyed
  /// by possession id. A response without an `images` map yields nothing.
  private static func firstImages(_ data: Data) -> [String: [String: Any]] {
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let json = object as? [String: Any],
      let map = json["images"] as? [String: [[String: Any]]]
    else { return [:] }
    var first: [String: [String: Any]] = [:]
    for (possessionId, images) in map {
      let ordered = images.sorted {
        ($0["displayOrder"] as? Int ?? 0) < ($1["displayOrder"] as? Int ?? 0)
      }
      if let image = ordered.first(where: { $0["url"] is String && $0["fileId"] is String }) {
        first[possessionId] = image
      }
    }
    return first
  }

  /// Puts the server photo into each possession's metadata as
  /// `serverPhoto = {url, fileId}`. It is cache-only (the outbox strips it on the
  /// way out), and a possession without a photo loses any stale one.
  static func withServerPhotos(
    _ rows: [[String: Any]], images: [String: [String: Any]]
  ) -> [[String: Any]] {
    rows.map { row in
      guard let id = row["id"] as? String else { return row }
      var row = row
      var metadata = row["metadata"] as? [String: Any] ?? [:]
      if let image = images[id], let url = image["url"], let fileId = image["fileId"] {
        metadata["serverPhoto"] = ["url": url, "fileId": fileId]
      } else {
        metadata.removeValue(forKey: "serverPhoto")
      }
      row["metadata"] = metadata
      return row
    }
  }

  /// The batch membership index as (collection id, possession id) links.
  /// Non-possession entity types ride the same index and are filtered here.
  private static func membershipLinks(_ data: Data) throws -> [(collectionId: String, entityId: String)] {
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let json = object as? [String: Any],
      let links = json["membership"] as? [[String: Any]]
    else { throw StillProblem.other }
    return links.compactMap { link in
      guard link["entityType"] as? String == "possessions",
        let collectionId = link["collectionId"] as? String,
        let entityId = link["entityId"] as? String
      else { return nil }
      return (collectionId, entityId)
    }
  }

  private static func tombstones(_ data: Data) -> [LibraryTombstone] {
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let json = object as? [String: Any],
      let rows = json["tombstones"] as? [[String: Any]]
    else { return [] }
    return rows.compactMap { row in
      guard let entity = LibraryTombstone.Entity(rawValue: row["entity"] as? String ?? ""),
        let entityId = row["entityId"] as? String
      else { return nil }
      return LibraryTombstone(
        entity: entity, entityId: entityId, collectionId: row["collectionId"] as? String)
    }
  }

  private static func serverTime(_ data: Data) -> String? {
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let json = object as? [String: Any]
    else { return nil }
    return json["serverTime"] as? String
  }

  private static func rows(_ data: Data, key: String) throws -> [[String: Any]] {
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let json = object as? [String: Any],
      let rows = json[key] as? [[String: Any]]
    else { throw StillProblem.other }
    return rows
  }
}
