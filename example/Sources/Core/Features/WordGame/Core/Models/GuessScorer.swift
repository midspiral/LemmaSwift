public enum GuessScorer {
  public static func evaluate(
    guess rawGuess: String,
    against puzzle: WordPuzzle
  ) throws(WordGameError) -> GuessEvaluation {
    //@ contract Scores exact matches first, then consumes each unmatched answer letter at most once.
    //@ verify
    //@ requires WordRules.normalizedWord(rawGuess) !== undefined
    //@ requires WordRules.normalizedWord(puzzle.answer) !== undefined
    //@ ensures \result.guess === WordRules.normalizedWord(rawGuess)
    //@ ensures \result.letters.length === puzzle.wordLength
    //@ ensures \result.isCorrect <==> \result.guess === puzzle.answer
    //@ ensures forall(i, 0 <= i && i < \result.letters.length ==> \result.letters[i].letter === \result.guess[i])
    //@ ensures forall(i, 0 <= i && i < \result.letters.length ==> (\result.letters[i].mark === "correct" <==> \result.guess[i] === puzzle.answer[i]))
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
