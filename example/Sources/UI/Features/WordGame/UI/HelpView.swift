import Core
import SwiftUI

struct HelpView: View {
  let onDone: () -> Void

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          VStack(alignment: .leading, spacing: 8) {
            Text("Find the five-letter word")
              .font(.title2.weight(.bold))
            Text(
              "You have six guesses. Each submitted row shows how close every letter is to the answer."
            )
            .foregroundStyle(GamePalette.secondaryText)
          }

          VStack(alignment: .leading, spacing: 14) {
            LegendRow(
              letter: "L",
              mark: .correct,
              title: "Right letter, right spot"
            )
            LegendRow(
              letter: "E",
              mark: .present,
              title: "Right letter, different spot"
            )
            LegendRow(
              letter: "M",
              mark: .absent,
              title: "Letter is not in the word"
            )
          }

          VStack(alignment: .leading, spacing: 8) {
            Label("Repeated letters count separately", systemImage: "character.book.closed")
              .font(GameTypography.sectionTitle)
            Text(
              "A guess can contain the same letter more than once. Each tile is evaluated against the remaining unmatched letters in the answer."
            )
            .foregroundStyle(GamePalette.secondaryText)
          }
          .padding(16)
          .background(GamePalette.surface, in: RoundedRectangle(cornerRadius: 14))
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(20)
      }
      .background(GamePalette.background)
      .navigationTitle("How to Play")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", action: onDone)
        }
      }
    }
  }
}

private struct LegendRow: View {
  let letter: String
  let mark: LetterMark
  let title: String

  var body: some View {
    HStack(spacing: 14) {
      GuessTile(letter: letter, mark: mark)
        .frame(width: 52, height: 52)

      Text(title)
        .font(.body.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
