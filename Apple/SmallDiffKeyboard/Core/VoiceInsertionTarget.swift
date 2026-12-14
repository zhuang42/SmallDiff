import Foundation
import SmallDiffCore

/// Separate from SelectionAnchor. Voice drafts may only insert at a caret.
struct VoiceInsertionTarget: Equatable {
    private let document: UUID
    private let before: String?
    private let after: String?

    @MainActor
    init?(_ proxy: KeyboardDocumentProxy) {
        guard !proxy.isSecureTextEntryField, proxy.selectedText?.isEmpty != false else { return nil }
        document = proxy.documentIdentifier
        let left = proxy.documentContextBeforeInput
        let right = proxy.documentContextAfterInput
        guard left != nil || right != nil else { return nil }
        before = left.map { SelectionAnchor.localDigest($0) }
        after = right.map { SelectionAnchor.localDigest($0) }
    }
}
