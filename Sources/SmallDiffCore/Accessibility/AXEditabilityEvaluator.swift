import Foundation

/// Pure, platform-independent snapshot of the macOS Accessibility attributes that determine
/// whether a single AXUIElement node is itself an editable text input box.
///
/// Semantics verified directly against:
/// - Chromium (`ui/accessibility/platform/ax_platform_node_cocoa.mm`,
///   `ui/accessibility/platform/browser_accessibility_cocoa.mm`,
///   `third_party/blink/renderer/modules/accessibility/ax_object.cc`)
/// - WebKit (`Source/WebCore/accessibility/mac/WebAccessibilityObjectWrapperMac.mm`,
///   `Source/WebCore/accessibility/AccessibilityNodeObject.cpp`,
///   `Source/WebCore/accessibility/AXCoreObject.h`)
/// - Firefox (`accessible/mac/mozTextAccessible.mm`)
/// - AppKit (`NSTextView`, `NSTextField`, `NSSearchField`, `NSComboBox`)
public struct AXNodeEditabilitySnapshot: Equatable, Sendable {
    public let role: String
    public let subrole: String?
    public let isEnabled: Bool?
    public let isReadOnly: Bool?
    public let isEditableAttribute: Bool?
    public let isProtectedContent: Bool
    public let canSetValue: Bool
    public let canSetSelectedText: Bool
    public let canSetSelectedTextRange: Bool
    public let hasEditableAncestor: Bool
    public let isWebElement: Bool

    public init(
        role: String,
        subrole: String? = nil,
        isEnabled: Bool? = nil,
        isReadOnly: Bool? = nil,
        isEditableAttribute: Bool? = nil,
        isProtectedContent: Bool = false,
        canSetValue: Bool = false,
        canSetSelectedText: Bool = false,
        canSetSelectedTextRange: Bool = false,
        hasEditableAncestor: Bool = false,
        isWebElement: Bool = false
    ) {
        self.role = role
        self.subrole = subrole
        self.isEnabled = isEnabled
        self.isReadOnly = isReadOnly
        self.isEditableAttribute = isEditableAttribute
        self.isProtectedContent = isProtectedContent
        self.canSetValue = canSetValue
        self.canSetSelectedText = canSetSelectedText
        self.canSetSelectedTextRange = canSetSelectedTextRange
        self.hasEditableAncestor = hasEditableAncestor
        self.isWebElement = isWebElement
    }
}

/// Verdict from verifying whether the start & end endpoints of a browser's `AXSelectedTextMarkerRange`
/// actually live inside editable text input(s) rather than read-only webpage content (e.g. a Google
/// Search result link selected while the page's search `<textarea>` still holds DOM focus).
public enum AXMarkerRangeOwnershipDecision: Equatable, Sendable {
    /// Both selection endpoints resolved to editable text inputs.
    case verifiedEditable
    /// At least one endpoint resolved to a non-editable or protected node, OR the selection relies on
    /// an unverified document-wide marker range without a direct element-scoped `AXSelectedText`.
    case rejected
    /// `AXTextMarkerRange` / `AXUIElementForTextMarker` is unavailable (e.g. native AppKit), and
    /// direct element-scoped `AXSelectedText` on a verified editable control is permitted.
    case allowDirectTextOnly
}

/// Deterministic, zero-heuristic evaluator deciding whether an AX node or selection belongs strictly
/// inside an editable text input box.
public enum AXEditabilityEvaluator {
    public static let primaryTextInputRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField"
    ]

    /// Returns `true` ONLY when `node` itself is an editable text input control (not a read-only
    /// text view, read-only web `<input readonly>`/`<textarea readonly>`, webpage link/static text,
    /// or ARIA widget like `grid`/`listbox`/`checkbox` whose Chromium setter check ignores role).
    ///
    /// Leaf nodes inside a `contenteditable` editor (e.g. `AXStaticText` inside `<p>`) intentionally
    /// return `false` here and are resolved to their editable container via `AXEditableAncestor` or
    /// bounded parent traversal.
    public static func isDirectlyEditable(_ node: AXNodeEditabilitySnapshot) -> Bool {
        if isHardBlocked(node) {
            return false
        }

        if primaryTextInputRoles.contains(node.role) {
            if node.isEditableAttribute == true {
                return true
            }
            if node.canSetValue {
                return true
            }
            if node.isWebElement {
                // Chromium bare `<div contenteditable="true">` (without `role="textbox"`) maps to
                // `AXTextArea` where Blink's `CanSetValueAttribute()` returns false for `kGenericContainer`,
                // yet Chromium sets `State::kEditable` (making `AXSelectedTextRange` settable) and
                // returns itself as `AXEditableAncestor`. Meanwhile:
                // - Chromium `<input/textarea readonly>` has `canSetSelectedTextRange == false` & `canSetSelectedText == false`.
                // - Safari `<input/textarea readonly>` has `canSetValue == false` & `hasEditableAncestor == false`
                //   (WebKit's `editableAncestor()` excludes self, while Safari editable `contenteditable` has `canSetValue == true`).
                // - Non-editable ARIA `combobox` dropdowns have `canSetValue == false` & `hasEditableAncestor == false`.
                return node.hasEditableAncestor && (node.canSetSelectedTextRange || node.canSetSelectedText)
            }
            // Native AppKit / SwiftUI / Catalyst / desktop editors:
            // Read-only selectable `NSTextView` (`isEditable = false`: Mail viewer, Terminal, Preview, Console)
            // reports `canSetSelectedTextRange == true` so users can highlight & copy, while BOTH
            // `canSetValue` and `canSetSelectedText` are `false`.
            return node.canSetSelectedText
        }

        // Editable rich-document iframes (`document.designMode = "on"`, e.g. Mail Compose / TinyMCE).
        // Normal webpages have `isEditableAttribute == nil`, `canSetValue == false`, `canSetSelectedTextRange == false`.
        if node.role == "AXWebArea" {
            return node.isEditableAttribute == true || (node.canSetValue && node.canSetSelectedTextRange)
        }

        // Custom rich-text containers that expose `AXGroup` instead of `AXTextArea`.
        if node.role == "AXGroup" {
            return node.isEditableAttribute == true
                || (node.canSetValue && (node.canSetSelectedText || node.canSetSelectedTextRange))
        }

        // All other roles (`AXLink`, `AXStaticText`, `AXHeading`, `AXButton`, `AXImage`, `AXTable`,
        // `AXGrid`, `AXRow`, `AXCell`, `AXList`, `AXCheckBox`, `AXRadioButton`, `AXSlider`, `AXTab`,
        // `AXWindow`, `AXApplication`, `AXScrollArea`, `AXToolbar`, etc.) are NEVER directly editable.
        return false
    }

    /// Returns `true` when the node itself explicitly forbids editing (secure/protected, disabled,
    /// read-only, or `AXEditable == false`). A hard-blocked leaf MUST NOT be rescued by walking up
    /// to an editable ancestor.
    public static func isHardBlocked(_ node: AXNodeEditabilitySnapshot) -> Bool {
        if node.isProtectedContent || node.subrole == "AXSecureTextField" {
            return true
        }
        if node.isEnabled == false {
            return true
        }
        if node.isReadOnly == true {
            return true
        }
        if node.isEditableAttribute == false {
            return true
        }
        return false
    }

    /// Evaluates whether a selection may proceed given:
    /// - `hasDirectSelectedText`: whether `kAXSelectedTextAttribute` on the focused editable control
    ///   directly returned non-empty text (scoped to the control itself in Chromium, WebKit, and AppKit).
    /// - `hasMarkerRange`: whether `AXSelectedTextMarkerRange` was present.
    /// - `startEndpointEditable`: `true` if `AXUIElementForTextMarker(start)` resolved to an editable
    ///   host, `false` if it resolved to a non-editable/protected element, or `nil` if unavailable.
    /// - `endEndpointEditable`: same for `AXUIElementForTextMarker(end)`.
    public static func evaluateMarkerRangeOwnership(
        hasDirectSelectedText: Bool,
        hasMarkerRange: Bool,
        startEndpointEditable: Bool?,
        endEndpointEditable: Bool?
    ) -> AXMarkerRangeOwnershipDecision {
        // If either selection endpoint positively resolved to a non-editable / protected element
        // (e.g. a Google Search result link selected while the search `<textarea>` still has focus,
        // or a drag-selection spilling out of an input box onto read-only text), ALWAYS reject.
        if startEndpointEditable == false || endEndpointEditable == false {
            return .rejected
        }

        // If both endpoints positively resolved inside editable inputs, we have full confirmation.
        if startEndpointEditable == true && endEndpointEditable == true {
            return .verifiedEditable
        }

        // If we do NOT have direct element-scoped `AXSelectedText`, we are relying on Chromium/WebKit's
        // document-wide `AXSelectedTextMarkerRange`. Fail closed unless BOTH endpoints are confirmed editable.
        if !hasDirectSelectedText {
            return .rejected
        }

        // Direct element-scoped `AXSelectedText` on an already-verified editable control (e.g. AppKit
        // `NSTextView`/`NSTextField` where text markers do not exist, or an app without `AXUIElementForTextMarker`).
        if !hasMarkerRange || (startEndpointEditable == nil && endEndpointEditable == nil) {
            return .allowDirectTextOnly
        }

        // One endpoint resolved editable and the other couldn't be queried; with direct element-scoped
        // `AXSelectedText` already confirmed, allow direct text only.
        return .allowDirectTextOnly
    }
}
