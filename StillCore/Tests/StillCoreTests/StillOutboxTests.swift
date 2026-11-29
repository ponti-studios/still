import CoreData
import Foundation
import Testing

@testable import StillCore

/// Records every call and answers per path, so an outbox flush can be driven
/// deterministically (success, rejection, offline).
private actor FakeOutboxService: StillAccountService {
  struct Call: Sendable, Equatable {
    var method: String
    var path: String
    var body: String?
  }

  private var responses: [String: String] = [:]
  private var failures: [String: StillProblem] = [:]
  private var calls: [Call] = []

  func signedInEmail() async throws -> String? { nil }
  func requestCode(email: String) async throws {}
  func verify(email: String, code: String) async throws -> String { email }
  func signOut() async {}

  func request(method: String, path: String, body: String?) async throws -> Data {
    calls.append(Call(method: method, path: path, body: body))
    if let failure = failures[path] { throw failure }
    let bare = String(path.prefix { $0 != "?" })
    return Data((responses["\(method) \(path)"] ?? responses[path] ?? responses[bare] ?? "{}").utf8)
  }

  func upload(to url: URL, data: Data, headers: [String: String]) async throws {
    calls.append(Call(method: "PUT", path: url.absoluteString, body: "\(data.count) bytes"))
    if let failure = failures[url.absoluteString] { throw failure }
  }

  func setResponse(_ path: String, _ json: String) { responses[path] = json }
  func setFailure(_ path: String, _ problem: StillProblem?) { failures[path] = problem }
  func takeCalls() -> [Call] {
    defer { calls = [] }
    return calls
  }
}

private func rows(_ payload: [String: Any], _ key: String) -> [[String: Any]] {
  payload[key] as? [[String: Any]] ?? []
}

private func possessionCreate(id: String, name: String) -> LibraryOp {
  LibraryOp(
    id: UUID().uuidString, entity: .possession, kind: .create, entityId: id,
    payload: #"{"name":"\#(name)","category":"home","priceCents":1200,"currencyCode":"GBP","metadata":{},"isArchived":false,"externalId":"\#(id)"}"#,
    createdAt: LibraryOp.now())
}

private func possessionUpdate(id: String, name: String) -> LibraryOp {
  LibraryOp(
    id: UUID().uuidString, entity: .possession, kind: .update, entityId: id,
    payload: #"{"name":"\#(name)"}"#, createdAt: LibraryOp.now())
}

private func membershipOp(collectionId: String, entityId: String, kind: LibraryOp.Kind) -> LibraryOp {
  LibraryOp(
    id: UUID().uuidString, entity: .membership, kind: kind, entityId: entityId,
    payload: #"{"collectionId":"\#(collectionId)"}"#, createdAt: LibraryOp.now())
}

private func photoOp(id: String, path: String, fileId: String? = nil) -> LibraryOp {
  let extra = fileId.map { #","fileId":"\#($0)""# } ?? ""
  return LibraryOp(
    id: UUID().uuidString, entity: .photo, kind: .create, entityId: id,
    payload: #"{"localPath":"\#(path)","mimetype":"image/jpeg","name":"lamp.jpg"\#(extra)}"#,
    createdAt: LibraryOp.now())
}

private func tempPhoto() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
  try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: url)
  return url.path
}

@Suite struct StillOutboxTests {
  @Test func enqueueAppliesOptimistically() {
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))

    let payload = store.readPayload()
    #expect(rows(payload, "possessions").count == 1)
    #expect(rows(payload, "possessions").first?["name"] as? String == "Lamp")
    #expect(store.pendingOps().count == 1)
  }

  @Test func createThenUpdateCoalescesIntoOneOp() {
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))
    store.enqueue(possessionUpdate(id: "client-1", name: "Desk Lamp"))

    let ops = store.pendingOps()
    #expect(ops.count == 1)
    #expect(ops.first?.kind == .create)
    #expect(ops.first?.payload.contains("Desk Lamp") == true)
    #expect(rows(store.readPayload(), "possessions").first?["name"] as? String == "Desk Lamp")
  }

  @Test func createThenDeleteCancelsBeforeTheServer() {
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))
    store.enqueue(
      LibraryOp(
        id: UUID().uuidString, entity: .possession, kind: .delete, entityId: "client-1",
        payload: "{}", createdAt: LibraryOp.now()))

    #expect(store.pendingOps().isEmpty)
    #expect(rows(store.readPayload(), "possessions").isEmpty)
  }

  @Test func pendingOpsKeepTheOrderTheyWereMade() {
    // Both ops are queued in the same second, so ordering cannot lean on the
    // timestamp; it must follow insertion. A membership must never be sent
    // before the create it points at.
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))
    store.enqueue(membershipOp(collectionId: "c1", entityId: "client-1", kind: .create))

    let ops = store.pendingOps()
    #expect(ops.count == 2)
    #expect(ops.first?.entity == .possession)
    #expect(ops.first?.kind == .create)
    #expect(ops.last?.entity == .membership)
  }

  @Test func serverPhotoCacheNeverGoesBackToTheServer() {
    let payload = #"{"name":"Lamp","metadata":{"vendor":"Ikea","serverPhoto":{"url":"https://x/a.jpg","fileId":"f1"}}}"#
    let stripped = LibraryOutbox.withoutServerPhoto(payload)
    #expect(!stripped.contains("serverPhoto"))
    #expect(stripped.contains("Ikea"))
    let plain = #"{"name":"Lamp"}"#
    #expect(LibraryOutbox.withoutServerPhoto(plain) == plain)
  }

  @Test func flushSendsAnIdempotentCreateAndRenamesTheRow() async throws {
    let service = FakeOutboxService()
    await service.setResponse(
      "/api/possessions/upsert", #"{"id":"server-1","created":true}"#)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))

    let outcome = try await LibraryOutbox(service: service, store: store).flush()

    #expect(outcome == .done(LibraryOutbox.Summary(notices: [], hadRejection: false)))
    #expect(store.pendingOps().isEmpty)
    let calls = await service.takeCalls()
    #expect(calls.count == 1)
    #expect(calls.first?.method == "POST")
    #expect(calls.first?.path == "/api/possessions/upsert")
    #expect(calls.first?.body?.contains(#""externalId":"client-1""#) == true)
    // The row now carries the server's id, so the delta pull matches it.
    #expect(rows(store.readPayload(), "possessions").first?["id"] as? String == "server-1")
  }

  @Test func aSecondFlushWithNothingQueuedSendsNothing() async throws {
    let service = FakeOutboxService()
    await service.setResponse("/api/possessions/upsert", #"{"id":"server-1","created":true}"#)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))
    let outbox = LibraryOutbox(service: service, store: store)
    _ = try await outbox.flush()
    _ = await service.takeCalls()

    _ = try await outbox.flush()

    #expect(await service.takeCalls().isEmpty)
  }

  @Test func offlineKeepsTheOps() async throws {
    let service = FakeOutboxService()
    await service.setFailure("/api/possessions/upsert", .noService)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))

    let outcome = try await LibraryOutbox(service: service, store: store).flush()

    #expect(outcome == .offline)
    #expect(store.pendingOps().count == 1)
    // The optimistic row is still shown while offline.
    #expect(rows(store.readPayload(), "possessions").count == 1)
  }

  @Test func rejectionDropsTheOpAndReportsANotice() async throws {
    let service = FakeOutboxService()
    await service.setFailure("/api/possessions/client-1", .rejected)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionUpdate(id: "client-1", name: "Nope"))

    let outcome = try await LibraryOutbox(service: service, store: store).flush()

    guard case .done(let summary) = outcome else {
      Issue.record("expected a completed flush")
      return
    }
    #expect(summary.hadRejection)
    #expect(summary.notices.count == 1)
    #expect(store.pendingOps().isEmpty)
  }

  @Test func deletingAnAlreadyGoneRowCountsAsSuccess() async throws {
    let service = FakeOutboxService()
    await service.setFailure("/api/possessions/gone", .notFound)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(
      LibraryOp(
        id: UUID().uuidString, entity: .possession, kind: .delete, entityId: "gone",
        payload: "{}", createdAt: LibraryOp.now()))

    let outcome = try await LibraryOutbox(service: service, store: store).flush()

    #expect(outcome == .done(LibraryOutbox.Summary(notices: [], hadRejection: false)))
    #expect(store.pendingOps().isEmpty)
  }

  @Test func membershipForANewRowFollowsTheServerId() async throws {
    let service = FakeOutboxService()
    await service.setResponse("/api/possessions/upsert", #"{"id":"server-1","created":true}"#)
    await service.setResponse("/api/collections/c1/items", #"{"ok":true}"#)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))
    store.enqueue(membershipOp(collectionId: "c1", entityId: "client-1", kind: .create))

    _ = try await LibraryOutbox(service: service, store: store).flush()

    let calls = await service.takeCalls()
    let membership = calls.first { $0.path == "/api/collections/c1/items" }
    #expect(membership?.body?.contains("server-1") == true)
    #expect(membership?.body?.contains("client-1") == false)
    // The cached link moved to the server id too.
    #expect(store.readPayload()["membership"] as? [String: [String]] == ["server-1": ["c1"]])
  }

  @Test func reapplyKeepsPendingEditsOnTopOfAPull() async throws {
    let store = StillLibraryStore(inMemory: true)
    store.replaceAll(
      possessions: [
        ["id": "p1", "name": "Lamp", "metadata": [:] as [String: Any],
         "createdAt": "2025-01-10T00:00:00Z"]
      ],
      containers: [], collections: [], membership: [])
    store.enqueue(possessionUpdate(id: "p1", name: "Desk Lamp"))

    // A delta arrives that still carries the old name (the edit is unconfirmed).
    store.applyDelta(
      LibraryDelta(
        possessions: [
          ["id": "p1", "name": "Lamp", "metadata": [:] as [String: Any],
           "createdAt": "2025-01-10T00:00:00Z"]
        ],
        containers: [], collections: [], membership: [], tombstones: []))
    store.reapplyPendingOps()

    #expect(rows(store.readPayload(), "possessions").first?["name"] as? String == "Desk Lamp")
  }

  @Test func photoUploadsCompletesThenAttaches() async throws {
    let service = FakeOutboxService()
    await service.setResponse(
      "/api/files/uploads",
      #"{"id":"file-1","method":"PUT","uploadUrl":"https://r2.example/put","headers":{"Content-Type":"image/jpeg"}}"#)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(photoOp(id: "p1", path: try tempPhoto()))

    let outcome = try await LibraryOutbox(service: service, store: store).flush()

    #expect(outcome == .done(LibraryOutbox.Summary(notices: [], hadRejection: false)))
    #expect(store.pendingOps().isEmpty)
    let calls = await service.takeCalls().map { "\($0.method) \($0.path)" }
    #expect(
      calls == [
        "POST /api/files/uploads", "PUT https://r2.example/put",
        "POST /api/files/uploads/file-1/complete", "POST /api/possessions/p1/images",
      ])
  }

  @Test func aNewPhotoReplacesTheOldOneWithoutTouchingThePossession() async throws {
    let service = FakeOutboxService()
    await service.setResponse(
      "/api/files/uploads",
      #"{"id":"file-2","method":"PUT","uploadUrl":"https://r2.example/put","headers":{"Content-Type":"image/jpeg"}}"#)
    await service.setResponse(
      "/api/possessions/p1/images",
      #"{"image":{"id":"new"},"images":[{"id":"old"},{"id":"new"}]}"#)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(photoOp(id: "p1", path: try tempPhoto()))

    _ = try await LibraryOutbox(service: service, store: store).flush()

    let calls = await service.takeCalls().map { "\($0.method) \($0.path)" }
    #expect(calls.contains("DELETE /api/possessions/p1/images/old"))
    #expect(!calls.contains("DELETE /api/possessions/p1/images/new"))
    #expect(!calls.contains { $0.contains("PATCH") || $0.contains("upsert") })
  }

  @Test func photoRetryAfterAFailedAttachSkipsTheUpload() async throws {
    let service = FakeOutboxService()
    await service.setResponse(
      "/api/files/uploads",
      #"{"id":"file-1","uploadUrl":"https://r2.example/put","headers":{}}"#)
    await service.setFailure("/api/possessions/p1/images", .noService)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(photoOp(id: "p1", path: try tempPhoto()))
    let outbox = LibraryOutbox(service: service, store: store)

    #expect(try await outbox.flush() == .offline)
    #expect(store.pendingOps().first?.payload.contains("file-1") == true)
    _ = await service.takeCalls()
    await service.setFailure("/api/possessions/p1/images", nil)

    _ = try await outbox.flush()

    let calls = await service.takeCalls().map { "\($0.method) \($0.path)" }
    #expect(calls == ["POST /api/possessions/p1/images"])
    #expect(store.pendingOps().isEmpty)
  }

  @Test func photoWhoseFileIsGoneIsDroppedQuietly() async throws {
    let service = FakeOutboxService()
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(photoOp(id: "p1", path: "/nonexistent/lamp.jpg"))

    let outcome = try await LibraryOutbox(service: service, store: store).flush()

    #expect(outcome == .done(LibraryOutbox.Summary(notices: [], hadRejection: false)))
    #expect(store.pendingOps().isEmpty)
    #expect(await service.takeCalls().isEmpty)
  }

  @Test func photoForAGonePossessionIsDropped() async throws {
    let service = FakeOutboxService()
    await service.setResponse(
      "/api/files/uploads", #"{"id":"file-1","uploadUrl":"https://r2.example/put","headers":{}}"#)
    await service.setFailure("/api/possessions/p1/images", .notFound)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(photoOp(id: "p1", path: try tempPhoto()))

    let outcome = try await LibraryOutbox(service: service, store: store).flush()

    #expect(outcome == .done(LibraryOutbox.Summary(notices: [], hadRejection: false)))
    #expect(store.pendingOps().isEmpty)
  }

  @Test func photoFollowsTheServerIdOfItsPossession() async throws {
    let service = FakeOutboxService()
    await service.setResponse("/api/possessions/upsert", #"{"id":"server-1","created":true}"#)
    await service.setResponse(
      "/api/files/uploads", #"{"id":"file-1","uploadUrl":"https://r2.example/put","headers":{}}"#)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))
    store.enqueue(photoOp(id: "client-1", path: try tempPhoto()))

    _ = try await LibraryOutbox(service: service, store: store).flush()

    let calls = await service.takeCalls().map { $0.path }
    #expect(calls.last == "/api/possessions/server-1/images")
  }

  // MARK: Collections and stuck changes

  @Test func aNewCollectionIsAPlainPost() async throws {
    let service = FakeOutboxService()
    await service.setResponse("/api/collections", #"{"collection":{"id":"server-c"}}"#)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(
      LibraryOp(
        id: UUID().uuidString, entity: .collection, kind: .create, entityId: "client-c",
        payload: #"{"name":"Trip","externalId":"client-c"}"#, createdAt: LibraryOp.now()))
    store.enqueue(membershipOp(collectionId: "client-c", entityId: "p1", kind: .create))

    _ = try await LibraryOutbox(service: service, store: store).flush()

    let calls = await service.takeCalls().map { "\($0.method) \($0.path)" }
    #expect(calls == ["POST /api/collections", "POST /api/collections/server-c/items"])
    #expect(store.pendingOps().isEmpty)
  }

  @Test func anEditOfAMissingRowDoesNotBlockTheQueue() async throws {
    let service = FakeOutboxService()
    await service.setFailure("/api/possessions/gone", .notFound)
    await service.setResponse("/api/possessions/upsert", #"{"id":"server-1"}"#)
    let store = StillLibraryStore(inMemory: true)
    store.enqueue(possessionUpdate(id: "gone", name: "Ghost"))
    store.enqueue(possessionCreate(id: "client-1", name: "Lamp"))

    let outcome = try await LibraryOutbox(service: service, store: store).flush()

    guard case .done(let summary) = outcome else {
      Issue.record("expected a completed flush")
      return
    }
    #expect(summary.hadRejection)
    #expect(store.pendingOps().isEmpty)
  }

  // MARK: What disappeared elsewhere

  private static let emptyServer = [
    "/api/possessions": #"{"possessions":[],"images":{}}"#,
    "/api/possessions/containers": #"{"containers":[]}"#,
    "/api/collections": #"{"collections":[],"nextCursor":null}"#,
    "/api/collections/membership": #"{"membership":[]}"#,
  ]

  private func seeded() -> StillLibraryStore {
    let store = StillLibraryStore(inMemory: true)
    store.replaceAll(
      possessions: [
        ["id": "p1", "name": "Lamp", "metadata": [:] as [String: Any],
         "createdAt": "2025-01-10T00:00:00Z"]
      ],
      containers: [["id": "b1", "name": "Box"]],
      collections: [["id": "c1", "name": "Trip"]], membership: [("c1", "p1")])
    return store
  }

  @Test func rowsDeletedElsewhereLeaveTheCache() async throws {
    let service = FakeOutboxService()
    for (path, json) in Self.emptyServer { await service.setResponse(path, json) }
    let store = seeded()

    _ = try await LibrarySync(service: service, store: store).sync()

    let payload = store.readPayload()
    #expect(rows(payload, "possessions").isEmpty)
    #expect(rows(payload, "containers").isEmpty)
    #expect(rows(payload, "collections").isEmpty)
    #expect((payload["membership"] as? [String: [String]])?.isEmpty == true)
  }

  @Test func aServerWithDeltasKeepsWhatItDoesNotMention() async throws {
    let service = FakeOutboxService()
    let time = #","serverTime":"2026-01-01T00:00:00Z"}"#
    for (path, json) in Self.emptyServer {
      await service.setResponse(path, String(json.dropLast()) + time)
    }
    let store = seeded()

    _ = try await LibrarySync(service: service, store: store).sync()

    #expect(rows(store.readPayload(), "possessions").count == 1)
    #expect(rows(store.readPayload(), "collections").count == 1)
  }

  @Test func collectionsPastTheFirstPageSurvive() async throws {
    let service = FakeOutboxService()
    for (path, json) in Self.emptyServer { await service.setResponse(path, json) }
    await service.setResponse(
      "/api/collections", #"{"collections":[{"id":"c2","name":"New"}],"nextCursor":"a+b="}"#)
    await service.setResponse(
      "GET /api/collections?limit=50&since=1970-01-01T00:00:00Z&cursor=a%2Bb%3D",
      #"{"collections":[{"id":"c1","name":"Trip"}],"nextCursor":null}"#)
    let store = seeded()

    _ = try await LibrarySync(service: service, store: store).sync()

    #expect(rows(store.readPayload(), "collections").count == 2)
  }

  // MARK: Photos on the device and on the server

  private func photo(_ store: StillLibraryStore) -> String? {
    let metadata = rows(store.readPayload(), "possessions").first?["metadata"] as? [String: Any]
    return metadata?["imageUrl"] as? String
  }

  private func pulled(_ metadata: [String: Any]) -> LibraryDelta {
    LibraryDelta(
      possessions: [
        ["id": "p1", "name": "Lamp", "metadata": metadata, "createdAt": "2025-01-10T00:00:00Z"]
      ],
      containers: [], collections: [], membership: [], tombstones: [])
  }

  @Test func theLocalPhotoSurvivesAPullUntilTheServerShowsAnother() async throws {
    let service = FakeOutboxService()
    await service.setResponse(
      "/api/files/uploads", #"{"id":"file-1","uploadUrl":"https://r2.example/put","headers":{}}"#)
    let store = seeded()
    let path = try tempPhoto()
    let uri = URL(fileURLWithPath: path).absoluteString
    store.enqueue(photoOp(id: "p1", path: path))
    #expect(photo(store) == uri)
    _ = try await LibraryOutbox(service: service, store: store).flush()

    store.applyDelta(pulled(["serverPhoto": ["url": "https://r2/1", "fileId": "file-1"]]))
    #expect(photo(store) == uri)

    store.applyDelta(pulled(["serverPhoto": ["url": "https://r2/2", "fileId": "file-2"]]))
    #expect(photo(store) == nil)
  }

  @Test func aPartialEditKeepsTheRestOfTheMetadata() throws {
    let store = seeded()
    let path = try tempPhoto()
    store.applyDelta(pulled(["vendor": "Ikea", "colour": "red"]))
    store.enqueue(photoOp(id: "p1", path: path))

    store.enqueue(
      LibraryOp(
        id: UUID().uuidString, entity: .possession, kind: .update, entityId: "p1",
        payload: #"{"metadata":{"vendor":"Habitat"}}"#, createdAt: LibraryOp.now()))

    let metadata = rows(store.readPayload(), "possessions").first?["metadata"] as? [String: Any]
    #expect(metadata?["vendor"] as? String == "Habitat")
    #expect(metadata?["colour"] as? String == "red")
    #expect(metadata?["imageUrl"] as? String == URL(fileURLWithPath: path).absoluteString)
    #expect(metadata?["localPhoto"] == nil)
  }

  @Test func twoQueuedMetadataEditsBothReachTheServer() {
    let merged = LibraryOp.merge(
      #"{"metadata":{"imageUrl":null}}"#, #"{"metadata":{"vendor":"Ikea"}}"#)
    #expect(merged.contains("imageUrl"))
    #expect(merged.contains("Ikea"))
  }

  @Test func removingAPhotoDeletesItOnTheServer() async throws {
    let service = FakeOutboxService()
    await service.setResponse(
      "/api/possessions/p1/images", #"{"images":[{"id":"i1"},{"id":"i2"}]}"#)
    let store = seeded()
    store.applyDelta(pulled(["serverPhoto": ["url": "https://r2/1", "fileId": "file-1"]]))
    // A photo still waiting to upload must not swallow the removal.
    store.enqueue(photoOp(id: "p1", path: try tempPhoto()))
    store.enqueue(
      LibraryOp(
        id: UUID().uuidString, entity: .photo, kind: .delete, entityId: "p1", payload: "{}",
        createdAt: LibraryOp.now()))
    let metadata = rows(store.readPayload(), "possessions").first?["metadata"] as? [String: Any]
    #expect(metadata?.isEmpty == true)

    _ = try await LibraryOutbox(service: service, store: store).flush()

    let calls = await service.takeCalls().map { "\($0.method) \($0.path)" }
    #expect(
      calls == [
        "GET /api/possessions/p1/images", "DELETE /api/possessions/p1/images/i1",
        "DELETE /api/possessions/p1/images/i2",
      ])
    #expect(store.pendingOps().isEmpty)
  }
}
