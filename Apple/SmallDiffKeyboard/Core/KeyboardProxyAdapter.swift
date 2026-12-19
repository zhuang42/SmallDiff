import Foundation
import UIKit
import SmallDiffCore

/// Splits long transcripts before writing through `UITextDocumentProxy.insertText(_:)` so
/// third-party iOS keyboard XPC IPC never silently truncates or drops long payloads.
enum KeyboardTextChunker {
    static let defaultThreshold = 160
    static let defaultChunkSize = 120

    static func chunks(
        for text: String,
        threshold: Int = defaultThreshold,
        chunkSize: Int = defaultChunkSize
    ) -> [String] {
        guard !text.isEmpty else { return [] }
        guard text.count > threshold, chunkSize > 0 else { return [text] }

        var result: [String] = []
        result.reserveCapacity((text.count / chunkSize) + 1)
        var start = text.startIndex
        while start < text.endIndex {
            let end = text.index(start, offsetBy: chunkSize, limitedBy: text.endIndex) ?? text.endIndex
            result.append(String(text[start..<end]))
            start = end
        }
        return result
    }
}

/// Abstraction over `UITextDocumentProxy` so keyboard selection, staleness, privacy,
/// chunked insertion, and 1-tap undo logic are directly testable in iOS Simulator E2E tests.
@MainActor
protocol KeyboardDocumentProxy: AnyObject {
    var documentIdentifier: UUID { get }
    var selectedText: String? { get }
    var documentContextBeforeInput: String? { get }
    var documentContextAfterInput: String? { get }
    var isSecureTextEntryField: Bool { get }
    var isReadyForInput: Bool { get }
    func insertText(_ text: String)
    func deleteBackward()
}

@MainActor
final class LiveUITextDocumentProxyAdapter: KeyboardDocumentProxy {
    private let provider: () -> UITextDocumentProxy
    private let readyProvider: () -> Bool

    init(
        provider: @escaping () -> UITextDocumentProxy,
        readyProvider: @escaping () -> Bool = { true }
    ) {
        self.provider = provider
        self.readyProvider = readyProvider
    }

    var documentIdentifier: UUID {
        provider().documentIdentifier
    }

    var selectedText: String? {
        provider().selectedText
    }

    var documentContextBeforeInput: String? {
        provider().documentContextBeforeInput
    }

    var documentContextAfterInput: String? {
        provider().documentContextAfterInput
    }

    var isSecureTextEntryField: Bool {
        provider().isSecureTextEntry ?? false
    }

    var isReadyForInput: Bool {
        readyProvider()
    }

    func insertText(_ text: String) {
        provider().insertText(text)
    }

    func deleteBackward() {
        provider().deleteBackward()
    }
}

@MainActor
enum KeyboardSelectionSnapshotBuilder {
    static func currentAnchor(from proxy: KeyboardDocumentProxy) -> SelectionAnchor? {
        if proxy.isSecureTextEntryField {
            return nil
        }
        guard let selected = proxy.selectedText,
              !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        // Hash surrounding text purely in RAM for staleness detection — NEVER transmitted over network.
        let contextMaterial = "\(proxy.documentContextBeforeInput ?? "")\u{1F}\(proxy.documentContextAfterInput ?? "")"
        let digest = SelectionAnchor.localDigest(contextMaterial)
        return SelectionAnchor(
            sourceID: proxy.documentIdentifier.uuidString,
            selectedText: selected,
            rangeLocation: nil,
            rangeLength: selected.count,
            contextDigest: digest
        )
    }
}
