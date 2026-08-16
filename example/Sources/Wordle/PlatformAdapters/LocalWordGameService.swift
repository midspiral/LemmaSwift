import Core
import Foundation

actor LocalWordGameService: WordGameService {
  private let answers = [
    "APPLE", "BEACH", "BLEND", "BLOOM", "BRAVE", "BRICK", "CHARM",
    "CHEST", "CLOUD", "CRANE", "DREAM", "EARTH", "FLAME", "FRESH",
    "GHOST", "GRACE", "GRAPE", "GREEN", "HEART", "LIGHT", "MAPLE",
    "MIGHT", "MUSIC", "NIGHT", "OCEAN", "PAINT", "PEARL", "PLANT",
    "PRIDE", "QUEST", "RIVER", "SHINE", "SHORE", "SLATE", "SMILE",
    "SOLAR", "SPARK", "STONE", "STORM", "SWEET", "TIGER", "TRAIL",
    "WATER", "WHALE", "WORLD",
  ]

  private let allowedWords: Set<String>
  private var previousAnswer: String?

  init() {
    let additionalWords = [
      "ABOUT", "ABOVE", "ACTOR", "ADORE", "AFTER", "AGAIN", "AGENT",
      "ALERT", "ALIEN", "ALIVE", "ALLEY", "ALLOW", "ALONE", "ANGLE",
      "APPLY", "ARGUE", "ARISE", "ARRAY", "AUDIO", "AVOID", "AWAKE",
      "BADGE", "BASIC", "BATCH", "BEGIN", "BELOW", "BENCH", "BERRY",
      "BLACK", "BLAME", "BLANK", "BLIND", "BLOCK", "BOARD", "BRAIN",
      "BREAD", "BREAK", "BRING", "BROWN", "BUILD", "BUYER", "CABLE",
      "CARRY", "CATCH", "CAUSE", "CHAIN", "CHAIR", "CHART", "CHASE",
      "CHEER", "CHILD", "CHOIR", "CLEAN", "CLEAR", "CLIMB", "CLOCK",
      "COACH", "COAST", "COLOR", "COUNT", "COURT", "COVER", "CRAFT",
      "CRASH", "CREAM", "CROWN", "DAILY", "DANCE", "DEBUT", "DELAY",
      "DEPTH", "DOUBT", "DOZEN", "DRAFT", "DRINK", "DRIVE", "EAGER",
      "EARLY", "EIGHT", "EMPTY", "ENJOY", "ENTRY", "EQUAL", "EVENT",
      "EVERY", "EXACT", "EXIST", "EXTRA", "FAITH", "FALSE", "FAULT",
      "FIELD", "FIFTH", "FINAL", "FIRST", "FLOOR", "FOCUS", "FORCE",
      "FRAME", "FRONT", "FRUIT", "FUNNY", "GIANT", "GIVEN", "GLASS",
      "GLOBE", "GLORY", "GRAND", "GRANT", "GRASS", "GREAT", "GROUP",
      "GUARD", "GUESS", "GUEST", "GUIDE", "HAPPY", "HEAVY", "HONEY",
      "HORSE", "HOTEL", "HOUSE", "HUMAN", "IDEAL", "IMAGE", "INDEX",
      "INNER", "ISSUE", "JOINT", "JUDGE", "KNIFE", "LARGE", "LATER",
      "LAYER", "LEARN", "LEMON", "LEVEL", "LIMIT", "LOCAL", "LUCKY",
      "LUNCH", "MAJOR", "MAKER", "MARCH", "MATCH", "METAL", "MODEL",
      "MONEY", "MONTH", "MOTOR", "MOUSE", "MOVIE", "NEVER", "NORTH",
      "NOVEL", "NURSE", "OFFER", "ORDER", "OTHER", "OWNER", "PANEL",
      "PAPER", "PARTY", "PAUSE", "PEACE", "PHONE", "PHOTO", "PIANO",
      "PIECE", "PILOT", "PITCH", "PLACE", "PLAIN", "PLANE", "POINT",
      "POWER", "PRESS", "PRICE", "PRIME", "PRINT", "PRIZE", "PROUD",
      "QUICK", "QUIET", "RADIO", "RAISE", "RANGE", "REACH", "READY",
      "RIGHT", "ROUND", "ROYAL", "RURAL", "SCALE", "SCENE", "SCOPE",
      "SCORE", "SERVE", "SEVEN", "SHAPE", "SHARE", "SHARP", "SHEET",
      "SHELF", "SHIFT", "SHIRT", "SHORT", "SIXTH", "SKILL", "SLEEP",
      "SMALL", "SMART", "SOLID", "SOUND", "SOUTH", "SPACE", "SPEAK",
      "SPEED", "SPEND", "SPORT", "STAFF", "STAGE", "STAND", "START",
      "STATE", "STEAM", "STEEL", "STICK", "STILL", "STOCK", "STUDY",
      "STYLE", "SUGAR", "TABLE", "TASTE", "TEACH", "THANK", "THEME",
      "THERE", "THING", "THINK", "THREE", "TITLE", "TODAY", "TOTAL",
      "TOUCH", "TOWER", "TRACK", "TRADE", "TRAIN", "TREAT", "TREND",
      "TRIAL", "TRUST", "TRUTH", "TWICE", "UNDER", "UNION", "VALUE",
      "VIDEO", "VISIT", "VOICE", "WASTE", "WATCH", "WHEEL", "WHITE",
      "WHOLE", "WOMAN", "WORTH", "WRITE", "WRONG", "YOUNG",
    ]

    allowedWords = Set(answers + additionalWords)
  }

  func loadPuzzle() async throws(WordGameError) -> WordPuzzle {
    let candidates = answers.filter { $0 != previousAnswer }
    guard let answer = (candidates.isEmpty ? answers : candidates).randomElement() else {
      throw .unavailable
    }

    previousAnswer = answer
    return try WordPuzzle(answer: answer)
  }

  func isAllowed(_ word: String) async throws(WordGameError) -> Bool {
    guard let normalizedWord = WordRules.normalizedWord(word) else {
      throw .invalidCharacters
    }

    return allowedWords.contains(normalizedWord)
  }
}
