import Core
import SwiftUI

struct WordGameScreen: View {
  let state: WordGameState
  let send: (WordGameAction) -> Void

  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        gameStatus

        GuessGrid(state: state)
          .frame(maxWidth: 352)

        gameControls
          .frame(maxWidth: 560)
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 16)
      .padding(.top, 8)
      .padding(.bottom, 20)
    }
    .scrollBounceBehavior(.basedOnSize)
    .background(GamePalette.background)
    .navigationTitle("WORDLE")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        Text("WORDLE")
          .font(GameTypography.brand)
          .accessibilityAddTraits(.isHeader)
      }

      ToolbarItem(placement: .topBarTrailing) {
        Button {
          send(.helpTapped)
        } label: {
          Image(systemName: "questionmark.circle")
            .frame(width: 44, height: 44)
        }
        .accessibilityLabel("How to play")
      }
    }
    .sheet(item: routeBinding) { route in
      switch route {
      case .help:
        HelpView {
          send(.routeDismissed)
        }
      case .result(let result):
        ResultView(
          result: result,
          onNewGame: { send(.newGameTapped) },
          onClose: { send(.routeDismissed) }
        )
        .presentationDetents([.medium])
      }
    }
    .alert(
      state.presentedError?.title ?? "",
      isPresented: errorBinding
    ) {
      if state.phase == .idle {
        Button("Try Again") {
          send(.retryTapped)
        }
      }

      Button("OK", role: .cancel) {
        send(.errorDismissed)
      }
    } message: {
      Text(state.presentedError?.message ?? "")
    }
  }

  @ViewBuilder
  private var gameStatus: some View {
    switch state.phase {
    case .idle:
      VStack(spacing: 8) {
        Text("Ready for a word?")
          .font(GameTypography.sectionTitle)
        Button("Start Game") {
          send(.retryTapped)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
      }
      .frame(minHeight: 54)

    case .loading:
      HStack(spacing: 10) {
        ProgressView()
        Text("Choosing a word…")
          .font(.subheadline.weight(.semibold))
      }
      .frame(minHeight: 54)
      .accessibilityElement(children: .combine)
      .accessibilityLabel("Choosing a new word")

    case .playing:
      Text("Guess \(state.attemptNumber) of \(state.maximumAttempts)")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(GamePalette.secondaryText)
        .frame(minHeight: 54)
        .accessibilityLabel(
          "Guess \(state.attemptNumber) of \(state.maximumAttempts)"
        )

    case .won:
      statusPill(title: "Solved", systemImage: "checkmark.circle.fill")

    case .lost:
      statusPill(title: "Puzzle complete", systemImage: "flag.checkered")
    }
  }

  @ViewBuilder
  private var gameControls: some View {
    switch state.phase {
    case .playing:
      ZStack {
        GameKeyboard(state: state, send: send)

        if state.isSubmitting {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(GamePalette.background.opacity(0.74))
          ProgressView("Checking word…")
            .padding(16)
            .background(GamePalette.elevatedSurface, in: Capsule())
        }
      }

    case .won, .lost:
      Button {
        send(.newGameTapped)
      } label: {
        Label("Play Another Word", systemImage: "arrow.clockwise")
          .frame(maxWidth: .infinity, minHeight: 48)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .accessibilityHint("Loads a fresh puzzle")

    case .idle, .loading:
      Color.clear
        .frame(height: 1)
        .accessibilityHidden(true)
    }
  }

  private func statusPill(title: String, systemImage: String) -> some View {
    Label(title, systemImage: systemImage)
      .font(.subheadline.weight(.bold))
      .padding(.horizontal, 16)
      .frame(minHeight: 44)
      .background(GamePalette.surface, in: Capsule())
  }

  private var routeBinding: Binding<WordGameRoute?> {
    Binding(
      get: { state.route },
      set: { route in
        if route == nil {
          send(.routeDismissed)
        }
      }
    )
  }

  private var errorBinding: Binding<Bool> {
    Binding(
      get: { state.presentedError != nil },
      set: { isPresented in
        if !isPresented {
          send(.errorDismissed)
        }
      }
    )
  }
}
