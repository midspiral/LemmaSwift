import Core
import SwiftUI

struct GameKeyboard: View {
  let state: WordGameState
  let send: (WordGameAction) -> Void

  private let rows: [[KeyboardKey]] = [
    "QWERTYUIOP".map { .letter(String($0)) },
    "ASDFGHJKL".map { .letter(String($0)) },
    [.submit] + "ZXCVBNM".map { .letter(String($0)) } + [.delete],
  ]

  var body: some View {
    VStack(spacing: 8) {
      ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
        HStack(spacing: 5) {
          if rowIndex == 1 {
            Spacer(minLength: 14)
          }

          ForEach(row) { key in
            KeyboardButton(
              key: key,
              mark: mark(for: key),
              isEnabled: isEnabled(key),
              action: { handle(key) }
            )
            .frame(maxWidth: width(for: key))
          }

          if rowIndex == 1 {
            Spacer(minLength: 14)
          }
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Game keyboard")
  }

  private func mark(for key: KeyboardKey) -> LetterMark? {
    guard case .letter(let letter) = key else {
      return nil
    }

    return state.keyboardMark(for: letter)
  }

  private func isEnabled(_ key: KeyboardKey) -> Bool {
    switch key {
    case .letter:
      return state.canEditGuess && state.currentGuess.count < state.wordLength
    case .submit:
      return state.canSubmit
    case .delete:
      return state.canEditGuess && !state.currentGuess.isEmpty
    }
  }

  private func width(for key: KeyboardKey) -> CGFloat {
    switch key {
    case .letter:
      return 44
    case .submit, .delete:
      return 58
    }
  }

  private func handle(_ key: KeyboardKey) {
    switch key {
    case .letter(let letter):
      send(.letterTapped(letter))
    case .submit:
      send(.submitTapped)
    case .delete:
      send(.deleteTapped)
    }
  }
}

private enum KeyboardKey: Hashable, Identifiable {
  case letter(String)
  case submit
  case delete

  var id: String {
    switch self {
    case .letter(let letter):
      return letter
    case .submit:
      return "submit"
    case .delete:
      return "delete"
    }
  }
}

private struct KeyboardButton: View {
  let key: KeyboardKey
  let mark: LetterMark?
  let isEnabled: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      label
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(backgroundColor, in: keyShape)
        .overlay {
          if mark == .present {
            keyShape.strokeBorder(GamePalette.onPresent, lineWidth: 2)
          }
        }
        .foregroundStyle(foregroundColor)
        .contentShape(Rectangle())
    }
    .buttonStyle(KeyboardButtonStyle())
    .disabled(!isEnabled)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityValue(accessibilityValue)
    .accessibilityHint(accessibilityHint)
  }

  @ViewBuilder
  private var label: some View {
    switch key {
    case .letter(let letter):
      Text(letter)
        .font(GameTypography.key)
    case .submit:
      Image(systemName: "return")
        .font(.system(size: 17, weight: .bold))
    case .delete:
      Image(systemName: "delete.left")
        .font(.system(size: 18, weight: .bold))
    }
  }

  private var keyShape: RoundedRectangle {
    RoundedRectangle(cornerRadius: 8, style: .continuous)
  }

  private var backgroundColor: Color {
    switch mark {
    case .correct:
      return GamePalette.correct
    case .present:
      return GamePalette.present
    case .absent:
      return GamePalette.absent.opacity(0.72)
    case nil:
      return GamePalette.keyboardSurface
    }
  }

  private var foregroundColor: Color {
    switch mark {
    case .correct:
      return GamePalette.onCorrect
    case .present:
      return GamePalette.onPresent
    case .absent:
      return GamePalette.onAbsent
    case nil:
      return GamePalette.text
    }
  }

  private var accessibilityLabel: String {
    switch key {
    case .letter(let letter):
      return letter
    case .submit:
      return "Submit guess"
    case .delete:
      return "Delete letter"
    }
  }

  private var accessibilityValue: String {
    guard let mark else {
      return ""
    }

    return mark.accessibilityName
  }

  private var accessibilityHint: String {
    switch key {
    case .letter:
      return "Adds this letter to the current guess"
    case .submit:
      return "Checks the current five-letter guess"
    case .delete:
      return "Removes the last letter"
    }
  }
}

private struct KeyboardButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? 0.68 : 1)
      .opacity(isEnabled ? 1 : 0.42)
      .animation(
        reduceMotion ? nil : .easeOut(duration: 0.12),
        value: configuration.isPressed
      )
  }
}
