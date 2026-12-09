class_name ChatFilter
extends RefCounted
## Cleans up chat messages on the game server before anyone sees them.
##
## `clean` makes a message safe to display (one line, no invisible characters,
## at most Chat.MAX_LENGTH long). `mask` replaces profanity and slurs with
## asterisks. The filter is deliberately basic: it matches whole words, with
## common endings and digit-for-letter spellings, so ordinary words that merely
## contain a blocked one ("class", "Scunthorpe") are left alone. Add words to
## BLOCKED in lower case, and to ALLOWED any ordinary word that a blocked one
## plus an ending then spells.

const BLOCKED: Array[String] = [
	"asshole",
	"bitch",
	"bullshit",
	"chink",
	"cunt",
	"dumbass",
	"dyke",
	"fag",
	"faggot",
	"fuck",
	"gook",
	"jackass",
	"kike",
	"motherfucker",
	"nigga",
	"nigger",
	"paki",
	"pussy",
	"retard",
	"shit",
	"shitty",
	"slut",
	"spic",
	"tranny",
	"twat",
	"wanker",
	"wetback",
	"whore",
]
# Ordinary words that a blocked word plus an ending happens to spell.
const ALLOWED: Array[String] = ["spiced", "spices", "spicing", "spicy"]
# Endings a blocked word may carry ("fucking", "bitches", "retarded").
const ENDINGS: Array[String] = ["", "s", "es", "ed", "er", "ers", "ing", "in", "y"]
# Digits and symbols commonly typed in place of letters.
const LOOKALIKES := {"0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "@": "a", "$": "s"}

static var _words: RegEx
static var _blocked: Dictionary = {}


## One displayable line: control and invisible formatting characters removed,
## runs of spaces collapsed, ends trimmed, cut to `limit` characters.
static func clean(text: String, limit: int) -> String:
	var line := ""
	# Bound the work an oversized message can cause.
	for character in text.left(limit * 4):
		var code := character.unicode_at(0)
		if code < 0x20 or (code >= 0x7f and code < 0xa0):
			line += " "
		elif not _invisible(code):
			line += character
	while line.contains("  "):
		line = line.replace("  ", " ")
	return line.strip_edges().left(limit).strip_edges()


## Zero-width characters and text-direction overrides, which can hide or
## reorder what a message says.
static func _invisible(code: int) -> bool:
	return (
		(code >= 0x200b and code <= 0x200f)
		or (code >= 0x202a and code <= 0x202e)
		or (code >= 0x2060 and code <= 0x2069)
		or code == 0xfeff
	)


## `text` with every blocked word replaced by asterisks of the same length.
static func mask(text: String) -> String:
	if _words == null:
		_words = RegEx.create_from_string("[\\p{L}\\p{N}@$]+")
		for word in BLOCKED:
			_blocked[word] = true
	var masked := ""
	var position := 0
	for found in _words.search_all(text):
		masked += text.substr(position, found.get_start() - position)
		var word := found.get_string()
		masked += "*".repeat(word.length()) if is_blocked(word) else word
		position = found.get_end()
	return masked + text.substr(position)


static func is_blocked(word: String) -> bool:
	var plain := ""
	for character in word.to_lower():
		plain += str(LOOKALIKES.get(character, character))
	# "fuuuuck" and "shiiit" are read with the stretched letter once or twice.
	for candidate: String in [plain, _squeeze(plain, 1), _squeeze(plain, 2)]:
		if candidate in ALLOWED:
			continue
		for ending in ENDINGS:
			if candidate.ends_with(ending):
				var stem := candidate.left(candidate.length() - ending.length())
				if _blocked.has(stem):
					return true
	return false


## `word` with each run of three or more of the same letter cut down to `keep`.
static func _squeeze(word: String, keep: int) -> String:
	var squeezed := ""
	var index := 0
	while index < word.length():
		var run := 1
		while index + run < word.length() and word[index + run] == word[index]:
			run += 1
		squeezed += word[index].repeat(keep if run >= 3 else run)
		index += run
	return squeezed
