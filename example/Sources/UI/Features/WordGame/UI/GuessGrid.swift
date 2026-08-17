import Core
import SwiftUI

struct GuessGrid: View {
  let state: WordGameState

  private let spacing: CGFloat = 8

  var body: some View {
    GeometryReader { proxy in
      let tileSize = min(
        64,
        (proxy.size.width - spacing * CGFloat(state.wordLength - 1)) / CGFloat(state.wordLength)
      )

      VStack(spacing: spacing) {
        ForEach(0..<state.maximumAttempts, id: \.self) { row in
          HStack(spacing: spacing) {
            ForEach(0..<state.wordLength, id: \.self) { column in
              GuessTile(
                letter: letter(atRow: row, column: column),
                mark: mark(atRow: row, column: column)
              )
              .frame(width: tileSize, height: tileSize)
            }
          }
          .frame(maxWidth: .infinity)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .aspectRatio(gridAspectRatio, contentMode: .fit)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Guess board")
  }

  private var gridAspectRatio: CGFloat {
    let width = CGFloat(state.wordLength) * 64 + CGFloat(state.wordLength - 1) * spacing
    let height = CGFloat(state.maximumAttempts) * 64 + CGFloat(state.maximumAttempts - 1) * spacing
    return width / height
  }

  private func letter(atRow row: Int, column: Int) -> String {
    if row < state.evaluations.count {
      return state.evaluations[row].letters[column].letter
    }

    guard row == state.evaluations.count else {
      return ""
    }

    let letters = Array(state.currentGuess)
    guard column < letters.count else {
      return ""
    }

    return String(letters[column])
  }

  private func mark(atRow row: Int, column: Int) -> LetterMark? {
    guard row < state.evaluations.count else {
      return nil
    }

    return state.evaluations[row].letters[column].mark
  }
}

struct GuessTile: View {
  let letter: String
  let mark: LetterMark?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack(alignment: .topTrailing) {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(fillColor)
        .overlay {
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(borderColor, lineWidth: borderWidth)
        }

      Text(letter)
        .font(GameTypography.tile)
        .foregroundStyle(foregroundColor)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      if let mark {
        Image(systemName: symbol(for: mark))
          .font(.system(size: 9, weight: .black))
          .foregroundStyle(foregroundColor)
          .padding(6)
          .accessibilityHidden(true)
      }
    }
    .animation(
      reduceMotion ? nil : .easeOut(duration: 0.2),
      value: mark
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
  }

  private var fillColor: Color {
    switch mark {
    case .correct:
      return GamePalette.correct
    case .present:
      return GamePalette.present
    case .absent:
      return GamePalette.absent
    case nil:
      return letter.isEmpty ? GamePalette.surface : GamePalette.elevatedSurface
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

  private var borderColor: Color {
    guard mark == nil else {
      return .clear
    }

    return letter.isEmpty ? GamePalette.border : GamePalette.accent
  }

  private var borderWidth: CGFloat {
    letter.isEmpty ? 1.5 : 2.5
  }

  private var accessibilityLabel: String {
    guard !letter.isEmpty else {
      return "Empty letter"
    }

    guard let mark else {
      return letter
    }

    return "\(letter), \(mark.accessibilityName)"
  }

  private func symbol(for mark: LetterMark) -> String {
    switch mark {
    case .correct:
      return "checkmark"
    case .present:
      return "circle.fill"
    case .absent:
      return "xmark"
    }
  }
}
