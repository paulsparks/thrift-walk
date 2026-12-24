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
##
## `tidy` is for the other texts people type for each other, on the website:
## the names of players, stores and items, and what sellers write about them.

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

## The most accents one letter may carry, as in web/src/lib/text-rules.ts.
## Godot lays out a letter and everything attached to it as one, and never
## finishes when that is more than 255 characters, so one such text would
## freeze the game of everyone who sees it.
const MAX_ACCENTS := 8
# What attaches to the character before it: accents (combining marks), a Thai
# and a Lao vowel, the joiners inside emoji and some scripts, the half-width
# voice marks of Japanese, skin tones, and the tags that spell some flags.
const ATTACHED := (
	"\\p{M}\\x{e33}\\x{eb3}\\x{200c}\\x{200d}\\x{ff9e}\\x{ff9f}"
	+ "\\x{1f3fb}-\\x{1f3ff}\\x{e0020}-\\x{e007f}"
)
# HIDDEN_CHARACTERS in text-rules.ts: control characters, line and paragraph
# separators, and the marks that turn the direction of text around.
const HIDDEN := (
	"\\x{0}-\\x{1f}\\x{7f}-\\x{9f}\\x{2028}\\x{2029}" + "\\x{202a}-\\x{202e}\\x{2066}-\\x{2069}"
)

static var _words: RegEx
static var _marks: RegEx
# For `tidy`: whether a name, or a longer text, has anything to clean.
static var _odd_name: RegEx
static var _odd_prose: RegEx
static var _breaks: RegEx
static var _rare_breaks: RegEx
static var _hidden: RegEx
static var _pile: RegEx
static var _chain: RegEx
static var _blocked: Dictionary = {}


## One displayable line: control and invisible formatting characters removed,
## runs of spaces collapsed, ends trimmed, cut to `limit` characters.
static func clean(text: String, limit: int) -> String:
	# Bound the work an oversized message can cause.
	var line := _unpile(_visible(text.left(limit * 4)))
	while line.contains("  "):
		line = line.replace("  ", " ")
	# The cut can split a flag (see _flag_length); its leftover tags go too.
	return _visible(line.strip_edges().left(limit)).strip_edges()


## `text`, a name someone typed on the website, safe to draw: on one line, with
## no hidden characters and no more than MAX_ACCENTS accents on a letter. The
## website refuses such texts now, but older ones may still have them. `prose`,
## such as a description, keeps its line breaks and tabs.
static func tidy(text: String, prose: bool = false) -> String:
	_prepare()
	# Nearly every text is fine as it is, and one quick look tells.
	if (_odd_prose if prose else _odd_name).search(text) == null:
		return text
	var tidied := _rare_breaks.sub(text, "\n", true) if prose else _breaks.sub(text, " ", true)
	return _unpile(_hidden.sub(tidied, "", true)).strip_edges()


## Tidies what people typed in `entry`, an item, store, stall or account as the
## backend sends it, and returns it. Do this once, when it arrives.
static func tidy_entry(entry: Dictionary) -> Dictionary:
	for key: String in ["name", "storeName", "details"]:
		if entry.get(key) is String:
			entry[key] = tidy(entry[key] as String, key == "details")
	return entry


static func tidy_entries(entries: Array) -> Array:
	for entry: Dictionary in entries:
		tidy_entry(entry)
	return entries


## `text` with no more than MAX_ACCENTS attached characters in a row, and no
## more than that many emoji (or letters) joined into one.
static func _unpile(text: String) -> String:
	_prepare()
	return _chain.sub(_pile.sub(text, "$1", true), "$1", true)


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
	# The look-ahead skips plain English quickly, which most texts are.
	var odd := "(?:[%s]|[%s]{%d}|\\x{200d})" % [HIDDEN, ATTACHED, MAX_ACCENTS + 1]
	_odd_name = RegEx.create_from_string("(?=[^ -~])" + odd)
	_odd_prose = RegEx.create_from_string("(?=[^\\t\\n\\r -~])" + odd)
	_breaks = RegEx.create_from_string("[\\t-\\r\\x{85}\\x{2028}\\x{2029}]+")
	_rare_breaks = RegEx.create_from_string("[\\x{b}\\x{c}\\x{85}\\x{2028}\\x{2029}]")
	_hidden = RegEx.create_from_string("(?![\\t\\n\\r])[%s]" % HIDDEN)
	_pile = RegEx.create_from_string("([%s]{%d})[%s]+" % [ATTACHED, MAX_ACCENTS, ATTACHED])
	var joined := "[^%s][%s]*" % [ATTACHED, ATTACHED]
	_chain = RegEx.create_from_string(
		"((?:%s\\x{200d}){%d}%s?)\\x{200d}+(?=[^%s])" % [joined, MAX_ACCENTS - 1, joined, ATTACHED]
	)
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
