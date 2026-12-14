#if os(iOS)
import Darwin
import Foundation
import SmallDiffCore

struct VoiceDraft: Codable, Equatable {
    let id: UUID
    let text: String
    let created: Date
    let lifetimeSeconds: TimeInterval
    let providerLabel: String?

    var expires: Date { created.addingTimeInterval(lifetimeSeconds) }

    init(
        id: UUID,
        text: String,
        created: Date,
        lifetimeSeconds: TimeInterval = VoiceDraftStore.defaultLifetimeSeconds,
        providerLabel: String? = nil
    ) {
        self.id = id
        self.text = text
        self.created = created
        self.lifetimeSeconds = lifetimeSeconds
        self.providerLabel = providerLabel
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case text
        case created
        case lifetimeSeconds
        case providerLabel
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.text = try container.decode(String.self, forKey: .text)
        self.created = try container.decode(Date.self, forKey: .created)
        self.lifetimeSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .lifetimeSeconds)
            ?? VoiceDraftStore.defaultLifetimeSeconds
        self.providerLabel = try container.decodeIfPresent(String.self, forKey: .providerLabel)
    }
}

/// One short-lived text draft shared between the SayKey container app and the SmallDiff keyboard.
/// Never stores audio or host-app context.
struct VoiceDraftStore {
    static let defaultLifetimeSeconds: TimeInterval = 90

    private let directory: URL?
    private let lifetimeSeconds: TimeInterval
    private let now: () -> Date

    static var shared: VoiceDraftStore {
        let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SmallDiffStorageKeys.sharedAppGroupID
        )
        return VoiceDraftStore(directory: group?.appendingPathComponent("Library/Caches/SayKey"))
    }

    init(
        directory: URL?,
        lifetimeSeconds: TimeInterval = VoiceDraftStore.defaultLifetimeSeconds,
        now: @escaping () -> Date = { Date() }
    ) {
        self.directory = directory
        self.lifetimeSeconds = max(10, lifetimeSeconds)
        self.now = now
    }

    enum Failure: Error { case unavailable, invalid, busy }

    /// Serialize app and keyboard without blocking either process.
    private func locked<T>(_ body: (URL) throws -> T) throws -> T {
        guard let directory else { throw Failure.unavailable }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.appendingPathComponent("draft.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        return try body(directory.appendingPathComponent("draft-v1.json"))
    }

    @discardableResult
    func publish(_ text: String, providerLabel: String? = nil) throws -> VoiceDraft {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, text.utf8.count <= 16384 else { throw Failure.invalid }
        return try locked { file in
            let draft = VoiceDraft(
                id: UUID(),
                text: text,
                created: now(),
                lifetimeSeconds: lifetimeSeconds,
                providerLabel: providerLabel
            )
            try JSONEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtection])
            return draft
        }
    }

    private func read(_ file: URL) throws -> VoiceDraft? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let draft = try JSONDecoder().decode(VoiceDraft.self, from: Data(contentsOf: file))
        let time = now()
        guard draft.created <= time, time < draft.expires else {
            try FileManager.default.removeItem(at: file)
            return nil
        }
        return draft
    }

    func pending() -> VoiceDraft? {
        try? locked { try read($0) }
    }

    /// Compare and remove under one lock. A stale preview cannot consume a new draft.
    func take(_ expected: VoiceDraft) -> Bool {
        (try? locked { file in
            guard try read(file) == expected else { return false }
            try FileManager.default.removeItem(at: file)
            return true
        }) ?? false
    }
}
#endif
