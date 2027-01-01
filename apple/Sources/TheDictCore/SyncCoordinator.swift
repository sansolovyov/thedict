import Foundation
#if canImport(CloudKit)
import CloudKit
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Pluggable sync transport abstraction keeping `core/` (`library.db`) as the single source of truth.
public protocol SyncTransport: Sendable {
    var provider: SyncProvider { get }
    func availabilityError() async -> String?
    func start(
        library: TheDictLibrary,
        onRemoteMerge: @escaping @Sendable (SyncMergeSummary) -> Void
    ) async throws
    func stop() async
    func notifyLocalChanges() async
    func syncNow() async throws -> SyncMergeSummary
}

/// Deterministic ASCII record key helper for CloudKit (`CKRecord.ID.recordName` <= 255 ASCII chars).
public enum SyncRecordKey {
    public static func sha256Hex(_ input: String) -> String {
        let data = Data(input.utf8)
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        // Fallback FNV-1a 64-bit hex for non-Apple environments
        var hash: UInt64 = 14695981039346656037
        for b in data {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
        #endif
    }

    public static func historyRecordName(normKey: String) -> String {
        "hist_\(sha256Hex(normKey))"
    }

    public static func bookmarkRecordName(normKey: String, dictId: String) -> String {
        "bm_\(sha256Hex("\(normKey)\u{0}\(dictId)"))"
    }

    public static func groupRecordName(id: String) -> String {
        "grp_\(sha256Hex(id))"
    }
}

#if canImport(CloudKit)
/// CloudKit Private Database transport backed by `CKSyncEngine` (iOS 17+ / macOS 14+).
///
/// Guards all `CKContainer` creation with a runtime iCloud availability check so sideloaded
/// (`xtool`) and simulator (`x86sim`) builds without CloudKit entitlements never crash.
public final class CloudKitSyncTransport: NSObject, SyncTransport, CKSyncEngineDelegate, @unchecked Sendable {
    public let provider: SyncProvider = .iCloud

    private static let zoneID = CKRecordZone.ID(zoneName: "TheDictSyncZone", ownerName: CKCurrentUserDefaultName)
    private static let historyType = "HistoryItem"
    private static let bookmarkType = "BookmarkItem"
    private static let groupType = "DictionaryGroup"
    private static let containerInfoKey = "TheDictCloudKitContainer"

    private let lock = NSLock()
    private var library: TheDictLibrary?
    private var onRemoteMerge: (@Sendable (SyncMergeSummary) -> Void)?
    private var engine: CKSyncEngine?
    private var stateFileURL: URL?
    private var lastPushTimestamp: Int64 = 0
    private var containerIdentifier: String?

    public init(containerIdentifier: String? = nil) {
        self.containerIdentifier = containerIdentifier
        super.init()
    }

    /// Runtime check that avoids touching `CKContainer` when iCloud entitlements or an account are absent.
    public func availabilityError() async -> String? {
        // 1. Require an explicit container identifier (via init or Info.plist `TheDictCloudKitContainer`)
        //    first so unsigned/ad-hoc/xtool dev builds without CloudKit entitlements report a clear
        //    explanation and never crash inside `CKContainer.default()`.
        guard let containerId = resolvedContainerIdentifier() else {
            return "iCloud sync isn’t available in this unsigned build. Sign the app with an Apple Developer account and enable iCloud (CloudKit) capability."
        }

        // 2. `ubiquityIdentityToken` is nil when iCloud is signed out OR the app lacks iCloud entitlements.
        //    Unlike `CKContainer.default()`, it never throws an ObjC NSException.
        guard FileManager.default.ubiquityIdentityToken != nil else {
            return "iCloud unavailable (sign in to iCloud or enable iCloud capability)"
        }

        let container = CKContainer(identifier: containerId)
        do {
            let status = try await container.accountStatus()
            switch status {
            case .available:
                return nil
            case .noAccount:
                return "No iCloud account signed in"
            case .restricted:
                return "iCloud account is restricted"
            case .couldNotDetermine, .temporarilyUnavailable:
                return "iCloud is temporarily unavailable"
            @unknown default:
                return "iCloud status unknown"
            }
        } catch {
            return error.localizedDescription
        }
    }

    private func resolvedContainerIdentifier() -> String? {
        if let explicit = containerIdentifier, !explicit.isEmpty {
            return explicit
        }
        if let fromPlist = Bundle.main.object(forInfoDictionaryKey: Self.containerInfoKey) as? String,
           !fromPlist.isEmpty {
            return fromPlist
        }
        return nil
    }

    public func start(
        library: TheDictLibrary,
        onRemoteMerge: @escaping @Sendable (SyncMergeSummary) -> Void
    ) async throws {
        if let err = await availabilityError() {
            throw TheDictError(err)
        }
        guard let containerId = resolvedContainerIdentifier() else {
            throw TheDictError("Missing CloudKit container identifier")
        }

        let dataDir = library.dataDirectory
        let stateURL = dataDir.appendingPathComponent("cloudkit_sync_state.bin")
        let savedState: CKSyncEngine.State.Serialization? = {
            guard let data = try? Data(contentsOf: stateURL) else { return nil }
            return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }()

        let container = CKContainer(identifier: containerId)
        let config = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: savedState,
            delegate: self
        )
        let syncEngine = CKSyncEngine(config)

        lock.withLock {
            self.library = library
            self.onRemoteMerge = onRemoteMerge
            self.stateFileURL = stateURL
            self.engine = syncEngine
        }

        // Ensure our custom zone exists in private DB.
        syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        await enqueuePendingRecords(since: 0)
    }

    public func stop() async {
        lock.withLock {
            self.engine = nil
            self.library = nil
            self.onRemoteMerge = nil
        }
    }

    public func notifyLocalChanges() async {
        let since = lock.withLock { lastPushTimestamp }
        await enqueuePendingRecords(since: since)
    }

    public func syncNow() async throws -> SyncMergeSummary {
        guard let syncEngine = lock.withLock({ engine }) else {
            throw TheDictError("iCloud sync is not active")
        }
        let since = lock.withLock { lastPushTimestamp }
        await enqueuePendingRecords(since: since)
        try await syncEngine.fetchChanges()
        try await syncEngine.sendChanges()
        return SyncMergeSummary()
    }

    private func enqueuePendingRecords(since: Int64) async {
        guard let (lib, syncEngine) = lock.withLock({ () -> (TheDictLibrary, CKSyncEngine)? in
            guard let lib = library, let eng = engine else { return nil }
            return (lib, eng)
        }) else {
            return
        }

        guard let payload = try? await lib.exportSyncState(since: since), !payload.isEmpty else {
            return
        }

        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        changes.reserveCapacity(payload.history.count + payload.bookmarks.count + payload.groups.count)

        for item in payload.history {
            let rid = CKRecord.ID(recordName: SyncRecordKey.historyRecordName(normKey: item.normKey), zoneID: Self.zoneID)
            changes.append(.saveRecord(rid))
        }
        for bm in payload.bookmarks {
            let rid = CKRecord.ID(recordName: SyncRecordKey.bookmarkRecordName(normKey: bm.normKey, dictId: bm.dictId), zoneID: Self.zoneID)
            changes.append(.saveRecord(rid))
        }
        for grp in payload.groups {
            let rid = CKRecord.ID(recordName: SyncRecordKey.groupRecordName(id: grp.id), zoneID: Self.zoneID)
            changes.append(.saveRecord(rid))
        }

        if !changes.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: changes)
        }
    }

    // MARK: - CKSyncEngineDelegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let stateUpdate):
            if let url = lock.withLock({ stateFileURL }),
               let data = try? JSONEncoder().encode(stateUpdate.stateSerialization) {
                try? data.write(to: url, options: .atomic)
            }

        case .accountChange(let accountChange):
            if case .signOut = accountChange.changeType {
                if let url = lock.withLock({ stateFileURL }) {
                    try? FileManager.default.removeItem(at: url)
                }
            }

        case .fetchedRecordZoneChanges(let fetched):
            await mergeFetchedRecords(fetched.modifications.map(\.record))

        case .sentRecordZoneChanges(let sent):
            if !sent.savedRecords.isEmpty {
                let now = Int64(Date().timeIntervalSince1970)
                lock.withLock {
                    if now > lastPushTimestamp {
                        lastPushTimestamp = now
                    }
                }
            }
            // If server had a newer record, merge server version into local core and re-queue our merged state.
            var serverRecordsToMerge: [CKRecord] = []
            for failed in sent.failedRecordSaves {
                if failed.error.code == .serverRecordChanged,
                   let serverRecord = failed.error.serverRecord {
                    serverRecordsToMerge.append(serverRecord)
                }
            }
            if !serverRecordsToMerge.isEmpty {
                await mergeFetchedRecords(serverRecordsToMerge)
                let ids = serverRecordsToMerge.map { CKSyncEngine.PendingRecordZoneChange.saveRecord($0.recordID) }
                syncEngine.state.add(pendingRecordZoneChanges: ids)
            }

        default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard let lib = lock.withLock({ library }) else { return nil }
        guard let payload = try? await lib.exportSyncState(since: 0) else { return nil }

        let historyByName = Dictionary(
            uniqueKeysWithValues: payload.history.map { (SyncRecordKey.historyRecordName(normKey: $0.normKey), $0) }
        )
        let bookmarksByName = Dictionary(
            uniqueKeysWithValues: payload.bookmarks.map { (SyncRecordKey.bookmarkRecordName(normKey: $0.normKey, dictId: $0.dictId), $0) }
        )
        let groupsByName = Dictionary(
            uniqueKeysWithValues: payload.groups.map { (SyncRecordKey.groupRecordName(id: $0.id), $0) }
        )

        let pending = syncEngine.state.pendingRecordZoneChanges.filter { change in
            context.options.scope.contains(change)
        }

        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            let name = recordID.recordName
            if let h = historyByName[name] {
                let rec = CKRecord(recordType: Self.historyType, recordID: recordID)
                rec["word"] = h.word as CKRecordValue
                rec["normKey"] = h.normKey as CKRecordValue
                rec["dictId"] = h.dictId as CKRecordValue
                rec["lookedUpAt"] = NSNumber(value: h.lookedUpAt)
                rec["lookupCount"] = NSNumber(value: h.lookupCount)
                rec["deletedAt"] = NSNumber(value: h.deletedAt)
                return rec
            }
            if let bm = bookmarksByName[name] {
                let rec = CKRecord(recordType: Self.bookmarkType, recordID: recordID)
                rec["word"] = bm.word as CKRecordValue
                rec["normKey"] = bm.normKey as CKRecordValue
                rec["dictId"] = bm.dictId as CKRecordValue
                rec["snippet"] = bm.snippet as CKRecordValue
                rec["note"] = bm.note as CKRecordValue
                rec["collection"] = bm.collection as CKRecordValue
                rec["createdAt"] = NSNumber(value: bm.createdAt)
                rec["updatedAt"] = NSNumber(value: bm.updatedAt)
                rec["deletedAt"] = NSNumber(value: bm.deletedAt)
                return rec
            }
            if let grp = groupsByName[name] {
                let rec = CKRecord(recordType: Self.groupType, recordID: recordID)
                rec["groupId"] = grp.id as CKRecordValue
                rec["name"] = grp.name as CKRecordValue
                rec["icon"] = grp.icon as CKRecordValue
                rec["sortOrder"] = NSNumber(value: grp.sortOrder)
                rec["dictIds"] = grp.dictIds as CKRecordValue
                rec["updatedAt"] = NSNumber(value: grp.updatedAt)
                rec["deletedAt"] = NSNumber(value: grp.deletedAt)
                return rec
            }
            return nil
        }
    }

    private func mergeFetchedRecords(_ records: [CKRecord]) async {
        guard !records.isEmpty else { return }
        guard let (lib, callback) = lock.withLock({ () -> (TheDictLibrary, (@Sendable (SyncMergeSummary) -> Void)?)? in
            guard let lib = library else { return nil }
            return (lib, onRemoteMerge)
        }) else {
            return
        }

        var history: [SyncHistoryRecord] = []
        var bookmarks: [SyncBookmarkRecord] = []
        var groups: [SyncGroupRecord] = []

        for rec in records {
            switch rec.recordType {
            case Self.historyType:
                guard let normKey = rec["normKey"] as? String, !normKey.isEmpty else { continue }
                history.append(SyncHistoryRecord(
                    word: (rec["word"] as? String) ?? normKey,
                    normKey: normKey,
                    dictId: (rec["dictId"] as? String) ?? "",
                    lookedUpAt: (rec["lookedUpAt"] as? NSNumber)?.int64Value ?? 0,
                    lookupCount: (rec["lookupCount"] as? NSNumber)?.int64Value ?? 1,
                    deletedAt: (rec["deletedAt"] as? NSNumber)?.int64Value ?? 0
                ))

            case Self.bookmarkType:
                guard let normKey = rec["normKey"] as? String, !normKey.isEmpty else { continue }
                bookmarks.append(SyncBookmarkRecord(
                    word: (rec["word"] as? String) ?? normKey,
                    normKey: normKey,
                    dictId: (rec["dictId"] as? String) ?? "",
                    snippet: (rec["snippet"] as? String) ?? "",
                    note: (rec["note"] as? String) ?? "",
                    collection: (rec["collection"] as? String) ?? "",
                    createdAt: (rec["createdAt"] as? NSNumber)?.int64Value ?? 0,
                    updatedAt: (rec["updatedAt"] as? NSNumber)?.int64Value ?? 0,
                    deletedAt: (rec["deletedAt"] as? NSNumber)?.int64Value ?? 0
                ))

            case Self.groupType:
                guard let groupId = rec["groupId"] as? String, !groupId.isEmpty else { continue }
                groups.append(SyncGroupRecord(
                    id: groupId,
                    name: (rec["name"] as? String) ?? groupId,
                    icon: (rec["icon"] as? String) ?? "",
                    sortOrder: (rec["sortOrder"] as? NSNumber)?.int32Value ?? 0,
                    dictIds: (rec["dictIds"] as? [String]) ?? [],
                    updatedAt: (rec["updatedAt"] as? NSNumber)?.int64Value ?? 0,
                    deletedAt: (rec["deletedAt"] as? NSNumber)?.int64Value ?? 0
                ))

            default:
                continue
            }
        }

        let payload = SyncPayload(
            schemaVersion: 1,
            exportedAt: Int64(Date().timeIntervalSince1970),
            history: history,
            bookmarks: bookmarks,
            groups: groups
        )
        guard !payload.isEmpty else { return }

        if let summary = try? await lib.mergeSyncState(payload), summary.totalMerged > 0 {
            callback?(summary)
        }
    }
}
#endif

/// Coordinates active sync transport lifecycle and debounced local-change notifications.
public actor SyncCoordinator {
    private let library: TheDictLibrary
    private let transportFactory: @Sendable (SyncProvider) -> (any SyncTransport)?
    private var activeTransport: (any SyncTransport)?
    private var debounceTask: Task<Void, Never>?
    private var onRemoteMerge: (@Sendable (SyncMergeSummary) -> Void)?

    public private(set) var provider: SyncProvider = .off
    public private(set) var status: SyncStatus = .disabled

    public init(
        library: TheDictLibrary,
        transportFactory: (@Sendable (SyncProvider) -> (any SyncTransport)?)? = nil
    ) {
        self.library = library
        self.transportFactory = transportFactory ?? { provider in
            switch provider {
            case .off:
                return nil
            case .iCloud:
                #if canImport(CloudKit)
                return CloudKitSyncTransport()
                #else
                return nil
                #endif
            }
        }
    }

    public func configure(
        provider: SyncProvider,
        onRemoteMerge: @escaping @Sendable (SyncMergeSummary) -> Void
    ) async -> SyncStatus {
        self.onRemoteMerge = onRemoteMerge
        debounceTask?.cancel()
        debounceTask = nil

        if let existing = activeTransport {
            await existing.stop()
            activeTransport = nil
        }

        self.provider = provider
        guard provider != .off else {
            status = .disabled
            return status
        }

        guard let transport = transportFactory(provider) else {
            status = .unavailable("\(provider.label) sync is not supported on this platform")
            return status
        }

        if let reason = await transport.availabilityError() {
            status = .unavailable(reason)
            return status
        }

        do {
            try await transport.start(library: library, onRemoteMerge: onRemoteMerge)
            activeTransport = transport
            status = .idle(lastSyncedAt: Date())
        } catch {
            status = .error(error.localizedDescription)
        }
        return status
    }

    public func notifyLocalChanges() {
        guard let transport = activeTransport else { return }
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await transport.notifyLocalChanges()
        }
    }

    public func syncNow() async -> SyncStatus {
        guard let transport = activeTransport else {
            return status
        }
        status = .syncing
        do {
            let summary = try await transport.syncNow()
            if summary.totalMerged > 0 {
                onRemoteMerge?(summary)
            }
            status = .idle(lastSyncedAt: Date())
        } catch {
            status = .error(error.localizedDescription)
        }
        return status
    }
}
