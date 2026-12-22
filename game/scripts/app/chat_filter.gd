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
static var _marks: RegEx
static var _blocked: Dictionary = {}


## One displayable line: control and invisible formatting characters removed,
## runs of spaces collapsed, ends trimmed, cut to `limit` characters.
static func clean(text: String, limit: int) -> String:
	# Bound the work an oversized message can cause.
	var line := _visible(text.left(limit * 4))
	while line.contains("  "):
		line = line.replace("  ", " ")
	# The cut can split a flag (see _flag_length); its leftover tags go too.
	return _visible(line.strip_edges().left(limit)).strip_edges()


## `text` with control characters turned into spaces and invisible ones removed.
static func _visible(text: String) -> String:
	var line := ""
	var index := 0
	while index < text.length():
		var flag := _flag_length(text, index)
		if flag > 0:
			line += text.substr(index, flag)
			index += flag
			continue
		var code := text.unicode_at(index)
		# The line and paragraph separators break a line as a newline does.
		if code < 0x20 or (code >= 0x7f and code < 0xa0) or code == 0x2028 or code == 0x2029:
			line += " "
		elif not _invisible(code):
			line += text[index]
		index += 1
	return line


## The length of the flag that starts at `at` in `text`, or 0 if none does.
## The flags of England, Scotland and Wales are a black flag (U+1F3F4), the
## region's code in tag characters (U+E0020 to U+E007E), and a cancel tag
## (U+E007F). Tag characters anywhere else are invisible, so they go.
static func _flag_length(text: String, at: int) -> int:
	if text.unicode_at(at) != 0x1f3f4:
		return 0
	var end := at + 1
	while (
		end < text.length()
		and end - at <= 16
		and text.unicode_at(end) >= 0xe0020
		and text.unicode_at(end) <= 0xe007e
	):
		end += 1
	if end == at + 1 or end >= text.length() or text.unicode_at(end) != 0xe007f:
		return 0
	return end - at + 1


## Zero-width characters, blank fillers, tags and text-direction overrides,
## which can hide or reorder what a message says, or split a word so that the
## filter misses it. Variation selectors stay, for emoji and for the many forms
## of some Chinese and Japanese characters: `mask` reads past them.
static func _invisible(code: int) -> bool:
	return (
		code in [0xad, 0x34f, 0x61c, 0x3164, 0xfeff, 0xffa0]
		or (code >= 0x115f and code <= 0x1160)
		or (code >= 0x17b4 and code <= 0x17b5)
		or (code >= 0x180b and code <= 0x180f)
		or (code >= 0x200b and code <= 0x200f)
		or (code >= 0x202a and code <= 0x202e)
		or (code >= 0x2060 and code <= 0x2069)
		or (code >= 0x1d173 and code <= 0x1d17a)
		or (code >= 0xe0000 and code <= 0xe00ff)
		or (code >= 0xe01f0 and code <= 0xe0fff)
	)


## `text` with every blocked word replaced by asterisks of the same length.
static func mask(text: String) -> String:
	_prepare()
	var masked := ""
	var position := 0
	for found in _words.search_all(text):
		masked += text.substr(position, found.get_start() - position)
		var word := found.get_string()
		masked += "*".repeat(word.length()) if is_blocked(word) else word
		position = found.get_end()
	return masked + text.substr(position)


static func is_blocked(word: String) -> bool:
	_prepare()
	var plain := ""
	for character in _marks.sub(word, "", true).to_lower():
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


static func _prepare() -> void:
	if _words != null:
		return
	# Accents and variation selectors count as part of a word, so one typed
	# between two letters does not split it.
	_words = RegEx.create_from_string("[\\p{L}\\p{N}\\p{M}@$]+")
	_marks = RegEx.create_from_string("\\p{M}")
	for word in BLOCKED:
		_blocked[word] = true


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
