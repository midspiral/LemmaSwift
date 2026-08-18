import Core
import SwiftUI

struct ResultView: View {
  let result: GameResult
  let onNewGame: () -> Void
  let onClose: () -> Void

  var body: some View {
    VStack(spacing: 22) {
      Image(systemName: result.won ? "checkmark.seal.fill" : "flag.checkered")
        .font(.system(size: 42, weight: .semibold))
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(result.won ? GamePalette.correct : GamePalette.accent)
        .accessibilityHidden(true)

      VStack(spacing: 8) {
        Text(result.won ? "Nicely solved" : "Good try")
          .font(.title2.weight(.bold))

        Text(result.answer)
          .font(.system(.largeTitle, design: .rounded, weight: .black))
          .tracking(6)
          .lineLimit(1)
          .minimumScaleFactor(0.6)
          .accessibilityLabel("The answer was \(result.answer)")

        Text(resultSummary)
          .font(.subheadline)
          .foregroundStyle(GamePalette.secondaryText)
      }

      VStack(spacing: 10) {
        Button {
          onNewGame()
        } label: {
          Label("Play Another Word", systemImage: "arrow.clockwise")
            .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)

        Button("Close", action: onClose)
          .frame(minWidth: 120, minHeight: 44)
      }
    }
    .frame(maxWidth: 420)
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(GamePalette.background)
  }

  private var resultSummary: String {
    if result.won {
      return "Solved in \(result.attempts) of \(result.maximumAttempts) guesses"
    }

    return "Out of guesses after \(result.attempts) of \(result.maximumAttempts) tries"
  }
}
