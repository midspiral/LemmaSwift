public enum GuessScorer {
  //@ contract Scores exact matches first, then consumes each unmatched answer letter at most once.
  //@ contract Not yet machine-checked: outside the verified subset.
  //@ requires WordRules.normalizedWord(rawGuess) !== undefined
  //@ requires WordRules.normalizedWord(puzzle.answer) !== undefined
  //@ ensures \result.guess === WordRules.normalizedWord(rawGuess)
  //@ ensures \result.letters.length === puzzle.wordLength
  //@ ensures \result.isCorrect <==> \result.guess === puzzle.answer
  //@ ensures forall(i, 0 <= i && i < \result.letters.length ==> \result.letters[i].letter === \result.guess[i])
  //@ ensures forall(i, 0 <= i && i < \result.letters.length ==> (\result.letters[i].mark === "correct" <==> \result.guess[i] === puzzle.answer[i]))
  public static func evaluate(
    guess rawGuess: String,
    against puzzle: WordPuzzle
  ) throws(WordGameError) -> GuessEvaluation {
    guard let guess = WordRules.normalizedWord(rawGuess) else {
      throw .invalidCharacters
    }

    let scored = ASCIIWordScoring.evaluate(
      guess: Array(guess.utf8),
      against: Array(puzzle.answer.utf8)
    )

    let evaluations = zip(scored.guess, scored.marks).map { code, mark in
      LetterEvaluation(letter: String(decoding: [code], as: UTF8.self), mark: mark)
    }

    return GuessEvaluation(guess: guess, letters: evaluations)
  }
}
