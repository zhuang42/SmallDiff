#if os(iOS)
import Darwin
import Foundation
import SmallDiffCore

struct VoiceDraft: Codable, Equatable {
    let id: UUID
    let text: String
    let created: Date
    var expires: Date { created.addingTimeInterval(30) }
}

/// One short-lived text draft. Never store audio or host context here.
struct VoiceDraftStore {
    private let directory: URL?
    private let now: () -> Date

    static var shared: VoiceDraftStore {
        let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SmallDiffStorageKeys.sharedAppGroupID
        )
        return VoiceDraftStore(directory: group?.appendingPathComponent("Library/Caches/SayKey"))
    }

    init(directory: URL?, now: @escaping () -> Date = { Date() }) {
        self.directory = directory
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
    func publish(_ text: String) throws -> VoiceDraft {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 16384 else { throw Failure.invalid }
        return try locked { file in
            let draft = VoiceDraft(id: UUID(), text: text, created: now())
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
