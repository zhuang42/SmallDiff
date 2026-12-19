import XCTest
@testable import SmallDiffCore

final class AXEditabilityEvaluatorTests: XCTestCase {
    // MARK: - INV-19: Strict Input-Box-Only Editability (Chromium, WebKit/Safari, Firefox, AppKit)

    func testRejectsGoogleSearchResultLinksAndReadOnlyWebpageNodes() {
        // Google Search result link (`<a href><h3>Title</h3></a>`) and normal webpage nodes
        let readOnlyWebNodes: [AXNodeEditabilitySnapshot] = [
            // AXLink (focused after mousedown/tab on search result)
            AXNodeEditabilitySnapshot(role: "AXLink", isEnabled: true, isWebElement: true),
            // AXStaticText inside a search result link
            AXNodeEditabilitySnapshot(role: "AXStaticText", isEnabled: true, isWebElement: true),
            // AXHeading (`<h3>` inside search result link)
            AXNodeEditabilitySnapshot(role: "AXHeading", isEnabled: true, isWebElement: true),
            // Normal read-only AXWebArea
            AXNodeEditabilitySnapshot(role: "AXWebArea", isEnabled: true, isWebElement: true),
            // Generic webpage AXGroup container
            AXNodeEditabilitySnapshot(role: "AXGroup", isEnabled: true, isWebElement: true),
            // Even if a buggy AX server claims AXSelectedText is settable on AXLink or AXStaticText
            AXNodeEditabilitySnapshot(role: "AXLink", isEnabled: true, canSetSelectedText: true, isWebElement: true),
            AXNodeEditabilitySnapshot(role: "AXStaticText", isEnabled: true, canSetSelectedText: true, isWebElement: true)
        ]

        for node in readOnlyWebNodes {
            XCTAssertFalse(
                AXEditabilityEvaluator.isDirectlyEditable(node),
                "Read-only webpage node must NEVER be treated as directly editable: \(node)"
            )
        }
    }

    func testRejectsChromiumNonTextAriaWidgetsEvenWhenSelectedTextSetterReportsAllowed() {
        // Chromium `ax_role_properties.cc::IsReadOnlySupported` returns true for these roles, causing
        // `AXPlatformNodeCocoa::isAccessibilitySelectorAllowed:` to report `setAccessibilitySelectedText:`
        // allowed even though none of these are text input boxes.
        let nonTextWidgets = [
            "AXTable", "AXGrid", "AXCell", "AXRow", "AXList",
            "AXCheckBox", "AXRadioButton", "AXRadioGroup", "AXSlider", "AXSwitch", "AXButton", "AXTab"
        ]
        for role in nonTextWidgets {
            let node = AXNodeEditabilitySnapshot(
                role: role,
                isEnabled: true,
                canSetValue: role == "AXSlider",
                canSetSelectedText: true,
                canSetSelectedTextRange: false,
                hasEditableAncestor: false,
                isWebElement: true
            )
            XCTAssertFalse(
                AXEditabilityEvaluator.isDirectlyEditable(node),
                "Non-text ARIA widget \(role) must NEVER trigger Refine"
            )
        }

        // Non-editable ARIA combobox dropdown (`kComboBoxMenuButton` / `kComboBoxSelect`):
        // `canSetValue == false` and `hasEditableAncestor == false`, even if `canSetSelectedText == true`.
        let dropdownComboBox = AXNodeEditabilitySnapshot(
            role: "AXComboBox",
            isEnabled: true,
            canSetValue: false,
            canSetSelectedText: true,
            canSetSelectedTextRange: false,
            hasEditableAncestor: false,
            isWebElement: true
        )
        XCTAssertFalse(AXEditabilityEvaluator.isDirectlyEditable(dropdownComboBox))
    }

    func testAcceptsEditableWebInputsAndContentEditableAcrossChromeAndSafari() {
        // Chrome / Safari `<input type="text">`
        let webInput = AXNodeEditabilitySnapshot(
            role: "AXTextField",
            isEnabled: true,
            canSetValue: true,
            canSetSelectedText: true,
            canSetSelectedTextRange: true,
            hasEditableAncestor: true,
            isWebElement: true
        )
        XCTAssertTrue(AXEditabilityEvaluator.isDirectlyEditable(webInput))

        // Google Search `<textarea name="q">` (`AXComboBox` or `AXTextArea` with `canSetValue == true`)
        let googleSearchBox = AXNodeEditabilitySnapshot(
            role: "AXComboBox",
            isEnabled: true,
            canSetValue: true,
            canSetSelectedText: true,
            canSetSelectedTextRange: true,
            hasEditableAncestor: true,
            isWebElement: true
        )
        XCTAssertTrue(AXEditabilityEvaluator.isDirectlyEditable(googleSearchBox))

        // Chromium bare `<div contenteditable="true">` without `role="textbox"`:
        // Blink maps to `AXTextArea`, `CanSetValueAttribute()` is false, `State::kEditable` makes
        // `AXSelectedTextRange` settable and `AXEditableAncestor` points to self.
        let chromiumBareContentEditable = AXNodeEditabilitySnapshot(
            role: "AXTextArea",
            isEnabled: true,
            canSetValue: false,
            canSetSelectedText: true,
            canSetSelectedTextRange: true,
            hasEditableAncestor: true,
            isWebElement: true
        )
        XCTAssertTrue(AXEditabilityEvaluator.isDirectlyEditable(chromiumBareContentEditable))

        // Safari `<div contenteditable="true">` (`isNonNativeTextControl()` -> `canSetValue == true`)
        let safariContentEditable = AXNodeEditabilitySnapshot(
            role: "AXTextArea",
            isEnabled: true,
            canSetValue: true,
            canSetSelectedText: true,
            canSetSelectedTextRange: true,
            hasEditableAncestor: false,
            isWebElement: true
        )
        XCTAssertTrue(AXEditabilityEvaluator.isDirectlyEditable(safariContentEditable))

        // `document.designMode = "on"` editable iframe (e.g. Mail Compose / TinyMCE)
        let designModeWebArea = AXNodeEditabilitySnapshot(
            role: "AXWebArea",
            isEnabled: true,
            canSetValue: true,
            canSetSelectedText: true,
            canSetSelectedTextRange: true,
            hasEditableAncestor: false,
            isWebElement: true
        )
        XCTAssertTrue(AXEditabilityEvaluator.isDirectlyEditable(designModeWebArea))
    }

    func testRejectsReadOnlyAndDisabledWebInputsInChromeAndSafari() {
        // Chrome `<textarea readonly>`: Blink sets `restriction=readOnly`, no `State::kEditable`,
        // so `canSetValue == false`, `canSetSelectedText == false`, `canSetSelectedTextRange == false`.
        let chromeReadOnlyTextarea = AXNodeEditabilitySnapshot(
            role: "AXTextArea",
            isEnabled: true,
            canSetValue: false,
            canSetSelectedText: false,
            canSetSelectedTextRange: false,
            hasEditableAncestor: true,
            isWebElement: true
        )
        XCTAssertFalse(AXEditabilityEvaluator.isDirectlyEditable(chromeReadOnlyTextarea))

        // Safari `<textarea readonly>` / `<input readonly>`: WebKit reports `canSetValue == false`,
        // `canSetSelectedText == true` (`isTextControl()`), and `hasEditableAncestor == false` (excludes self).
        let safariReadOnlyTextarea = AXNodeEditabilitySnapshot(
            role: "AXTextArea",
            isEnabled: true,
            canSetValue: false,
            canSetSelectedText: true,
            canSetSelectedTextRange: true,
            hasEditableAncestor: false,
            isWebElement: true
        )
        XCTAssertFalse(AXEditabilityEvaluator.isDirectlyEditable(safariReadOnlyTextarea))

        let safariReadOnlyInput = AXNodeEditabilitySnapshot(
            role: "AXTextField",
            isEnabled: true,
            canSetValue: false,
            canSetSelectedText: true,
            canSetSelectedTextRange: true,
            hasEditableAncestor: false,
            isWebElement: true
        )
        XCTAssertFalse(AXEditabilityEvaluator.isDirectlyEditable(safariReadOnlyInput))

        // Disabled input
        let disabledInput = AXNodeEditabilitySnapshot(
            role: "AXTextField",
            isEnabled: false,
            canSetValue: true,
            canSetSelectedText: true,
            isWebElement: true
        )
        XCTAssertFalse(AXEditabilityEvaluator.isDirectlyEditable(disabledInput))
        XCTAssertTrue(AXEditabilityEvaluator.isHardBlocked(disabledInput))
    }

    func testDistinguishesNativeAppKitEditableVsReadOnlyTextViewsAndFields() {
        // Editable AppKit NSTextView (TextEdit, Notes, Xcode editor)
        let editableTextView = AXNodeEditabilitySnapshot(
            role: "AXTextArea",
            isEnabled: true,
            canSetValue: true,
            canSetSelectedText: true,
            canSetSelectedTextRange: true,
            isWebElement: false
        )
        XCTAssertTrue(AXEditabilityEvaluator.isDirectlyEditable(editableTextView))

        // Read-only selectable AppKit NSTextView (Mail message viewer, Console, Preview, Terminal):
        // `canSetSelectedTextRange == true` so users can highlight & copy, while `canSetValue` & `canSetSelectedText` are false.
        let readOnlyTextView = AXNodeEditabilitySnapshot(
            role: "AXTextArea",
            isEnabled: true,
            canSetValue: false,
            canSetSelectedText: false,
            canSetSelectedTextRange: true,
            isWebElement: false
        )
        XCTAssertFalse(AXEditabilityEvaluator.isDirectlyEditable(readOnlyTextView))

        // Editable AppKit NSTextField / NSSearchField
        let editableField = AXNodeEditabilitySnapshot(
            role: "AXTextField",
            isEnabled: true,
            canSetValue: true,
            canSetSelectedText: true,
            canSetSelectedTextRange: true,
            isWebElement: false
        )
        XCTAssertTrue(AXEditabilityEvaluator.isDirectlyEditable(editableField))

        // Read-only selectable AppKit NSTextField label
        let readOnlyLabelField = AXNodeEditabilitySnapshot(
            role: "AXTextField",
            isEnabled: true,
            canSetValue: false,
            canSetSelectedText: false,
            canSetSelectedTextRange: true,
            isWebElement: false
        )
        XCTAssertFalse(AXEditabilityEvaluator.isDirectlyEditable(readOnlyLabelField))

        // Password / secure field is ALWAYS hard-blocked
        let secureField = AXNodeEditabilitySnapshot(
            role: "AXTextField",
            subrole: "AXSecureTextField",
            isEnabled: true,
            isProtectedContent: true,
            canSetValue: true,
            canSetSelectedText: true,
            canSetSelectedTextRange: true
        )
        XCTAssertFalse(AXEditabilityEvaluator.isDirectlyEditable(secureField))
        XCTAssertTrue(AXEditabilityEvaluator.isHardBlocked(secureField))
    }

    func testMarkerRangeOwnershipBlocksGoogleSearchLinkWhenSearchTextareaStillFocused() {
        // Exact Chromium bug: DOM focus stays on Google Search `<textarea>`, `AXSelectedText` returns nil
        // (HasVisibleCaretOrSelection == false), while `AXSelectedTextMarkerRange` returns the page-wide
        // selection on a read-only Google Search result link (`startEndpointEditable == false`).
        XCTAssertEqual(
            AXEditabilityEvaluator.evaluateMarkerRangeOwnership(
                hasDirectSelectedText: false,
                hasMarkerRange: true,
                startEndpointEditable: false,
                endEndpointEditable: false
            ),
            .rejected
        )

        // Drag-selection starting inside an input box and spilling out onto read-only text MUST be rejected.
        XCTAssertEqual(
            AXEditabilityEvaluator.evaluateMarkerRangeOwnership(
                hasDirectSelectedText: true,
                hasMarkerRange: true,
                startEndpointEditable: true,
                endEndpointEditable: false
            ),
            .rejected
        )
        XCTAssertEqual(
            AXEditabilityEvaluator.evaluateMarkerRangeOwnership(
                hasDirectSelectedText: false,
                hasMarkerRange: true,
                startEndpointEditable: false,
                endEndpointEditable: true
            ),
            .rejected
        )

        // Unverified document-wide marker range without direct element-scoped `AXSelectedText` fails closed.
        XCTAssertEqual(
            AXEditabilityEvaluator.evaluateMarkerRangeOwnership(
                hasDirectSelectedText: false,
                hasMarkerRange: true,
                startEndpointEditable: nil,
                endEndpointEditable: nil
            ),
            .rejected
        )

        // Selection verified inside a `<div contenteditable="true">` or Google Search `<textarea>` succeeds.
        XCTAssertEqual(
            AXEditabilityEvaluator.evaluateMarkerRangeOwnership(
                hasDirectSelectedText: false,
                hasMarkerRange: true,
                startEndpointEditable: true,
                endEndpointEditable: true
            ),
            .verifiedEditable
        )

        // Native AppKit control without text markers allows direct element-scoped `AXSelectedText`.
        XCTAssertEqual(
            AXEditabilityEvaluator.evaluateMarkerRangeOwnership(
                hasDirectSelectedText: true,
                hasMarkerRange: false,
                startEndpointEditable: nil,
                endEndpointEditable: nil
            ),
            .allowDirectTextOnly
        )
    }
}
