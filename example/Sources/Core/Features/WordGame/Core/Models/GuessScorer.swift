public enum GuessScorer {
  // @annotation(
  //   requires: WordRules.normalizedWord(rawGuess) != nil,
  //   requires: puzzle.answer.count == puzzle.wordLength,
  //   ensures: result.guess == WordRules.normalizedWord(rawGuess),
  //   ensures: result.letters.count == puzzle.wordLength,
  //   ensures: forall(i, result[i].mark == .correct <=> guess[i] == answer[i]),
  //   ensures: forall(letter, nonAbsentCount(result, letter) <= answerCount(letter))
  // )
  public static func evaluate(
    guess rawGuess: String,
    against puzzle: WordPuzzle
  ) throws(WordGameError) -> GuessEvaluation {
    guard let guess = WordRules.normalizedWord(rawGuess) else {
      throw .invalidCharacters
    }

    let answerLetters = Array(puzzle.answer)
    let guessLetters = Array(guess)
    var marks = Array(repeating: LetterMark.absent, count: puzzle.wordLength)
    var unmatchedAnswerCounts: [Character: Int] = [:]

    for index in answerLetters.indices {
      if guessLetters[index] == answerLetters[index] {
        marks[index] = .correct
      } else {
        unmatchedAnswerCounts[answerLetters[index], default: 0] += 1
      }
    }

    for index in guessLetters.indices where marks[index] != .correct {
      let letter = guessLetters[index]
      guard let remainingCount = unmatchedAnswerCounts[letter],
        remainingCount > 0
      else {
        continue
      }

      marks[index] = .present
      unmatchedAnswerCounts[letter] = remainingCount - 1
    }

    let evaluations = zip(guessLetters, marks).map { letter, mark in
      LetterEvaluation(letter: String(letter), mark: mark)
    }

    return GuessEvaluation(guess: guess, letters: evaluations)
  }
}
