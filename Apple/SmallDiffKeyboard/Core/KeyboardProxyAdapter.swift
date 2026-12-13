import Foundation
import UIKit
import SmallDiffCore

/// Abstraction over `UITextDocumentProxy` so keyboard selection, staleness, privacy,
/// and in-place replacement logic are directly testable in iOS Simulator E2E tests.
@MainActor
protocol KeyboardDocumentProxy: AnyObject {
    var documentIdentifier: UUID { get }
    var selectedText: String? { get }
    var documentContextBeforeInput: String? { get }
    var documentContextAfterInput: String? { get }
    var isSecureTextEntryField: Bool { get }
    func insertText(_ text: String)
    func deleteBackward()
}

@MainActor
final class LiveUITextDocumentProxyAdapter: KeyboardDocumentProxy {
    private let provider: () -> UITextDocumentProxy

    init(provider: @escaping () -> UITextDocumentProxy) {
        self.provider = provider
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
