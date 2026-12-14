import SwiftUI
import UIKit

/// Native UIButton wrapper so tap switches immediately and long-press opens iOS's system keyboard picker.
struct NextKeyboardButton: UIViewRepresentable {
    let target: AnyObject?
    let action: Selector

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        let config = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        button.setImage(UIImage(systemName: "globe", withConfiguration: config), for: .normal)
        button.tintColor = .label
        button.backgroundColor = UIColor.secondarySystemFill
        button.layer.cornerRadius = 6
        button.accessibilityLabel = "Next Keyboard"
        if let target {
            button.addTarget(target, action: action, for: .allTouchEvents)
        }
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {}
}

struct EnglishQWERTYView: View {
    let needsInputModeSwitchKey: Bool
    let onCharacter: (String) -> Void
    let onBackspace: () -> Void
    let onReturn: () -> Void
    let onAdvanceNextKeyboard: () -> Void
    let nextKeyboardTarget: AnyObject?
    let nextKeyboardAction: Selector?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isShifted = false
    @State private var isNumbersMode = false

    private var primaryKeycapFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.24) : Color(uiColor: .systemBackground)
    }

    private var secondaryKeycapFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.13) : Color(uiColor: .secondarySystemFill)
    }

    private let letterRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"]
    ]

    private let numberRows: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'", "_", "#", "%"]
    ]

    var body: some View {
        VStack(spacing: 7) {
            if isNumbersMode {
                keyRow(numberRows[0])
                keyRow(numberRows[1])
                HStack(spacing: 5) {
                    modeKey(title: "ABC") { isNumbersMode = false }
                        .frame(width: 48)
                    keyRow(numberRows[2])
                    backspaceKey
                }
            } else {
                keyRow(letterRows[0])
                keyRow(letterRows[1])
                    .padding(.horizontal, 14)
                HStack(spacing: 5) {
                    shiftKey
                    keyRow(letterRows[2])
                    backspaceKey
                }
            }

            HStack(spacing: 6) {
                modeKey(title: isNumbersMode ? "ABC" : "123") {
                    isNumbersMode.toggle()
                }
                .frame(width: 48)

                if needsInputModeSwitchKey {
                    if let nextKeyboardTarget, let nextKeyboardAction {
                        NextKeyboardButton(target: nextKeyboardTarget, action: nextKeyboardAction)
                            .frame(width: 42, height: 40)
                    } else {
                        Button(action: onAdvanceNextKeyboard) {
                            Image(systemName: "globe")
                                .font(.system(size: 17))
                                .frame(width: 42, height: 40)
                                .background(secondaryKeycapFill, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    onCharacter(" ")
                } label: {
                    Text("space")
                        .font(.system(size: 15))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(primaryKeycapFill, in: RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.12), radius: 0.5, x: 0, y: 1)
                }
                .buttonStyle(.plain)

                Button(action: onReturn) {
                    Text("return")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 74, height: 40)
                        .background(secondaryKeycapFill, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
    }

    private func keyRow(_ keys: [String]) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { key in
                let label = (!isNumbersMode && isShifted) ? key.uppercased() : key
                Button {
                    onCharacter(label)
                    if isShifted {
                        isShifted = false
                    }
                } label: {
                    Text(label)
                        .font(.system(size: 20))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(primaryKeycapFill, in: RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.12), radius: 0.5, x: 0, y: 1)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var shiftKey: some View {
        Button {
            isShifted.toggle()
        } label: {
            Image(systemName: isShifted ? "shift.fill" : "shift")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 42, height: 40)
                .background(
                    isShifted ? primaryKeycapFill : secondaryKeycapFill,
                    in: RoundedRectangle(cornerRadius: 6)
                )
        }
        .buttonStyle(.plain)
    }

    private var backspaceKey: some View {
        Button(action: onBackspace) {
            Image(systemName: "delete.left")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 42, height: 40)
                .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete")
    }

    private func modeKey(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}
