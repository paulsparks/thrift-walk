// What the text people type for others to read may hold: display names, store
// and item names, scan names and item descriptions. No imports, so the
// browser, the server and scripts can all use it. The game draws these texts
// too, and cleans what it is sent with the same limits (chat_filter.gd).

/**
 * Control characters, line and paragraph separators, and the invisible marks
 * that reverse or isolate the direction of text (they can make a name read
 * differently from what it is).
 */
export const HIDDEN_CHARACTERS =
    /[\p{Cc}\u2028\u2029\u202A-\u202E\u2066-\u2069]/u;

/** The same, except the line breaks and tabs a longer text may have. */
const HIDDEN_IN_PROSE =
    /[^\P{Cc}\n\r\t]|[\u2028\u2029\u202A-\u202E\u2066-\u2069]/u;

/**
 * Something a reader can see. Zero-width characters, blank fillers (such as
 * U+3164, which counts as a letter), tags, spaces and accents on their own do
 * not count.
 */
const VISIBLE =
    /[^\p{Default_Ignorable_Code_Point}\p{Z}\p{Cc}\p{Cf}\p{M}\u2800]/u;

/**
 * The most accents (combining marks) one letter may carry. Real writing
 * systems stay well under it. The game's text layout never finishes on a
 * letter with several hundred, which froze the browser of everyone who
 * opened the item.
 */
export const MAX_ACCENTS = 8;
const TOO_MANY_ACCENTS = new RegExp(`\\p{M}{${MAX_ACCENTS + 1}}`, "u");

/**
 * What is wrong with `value` as text for others to read, as the end of a
 * sentence that starts with the field's name, or undefined if nothing is.
 * `prose` allows line breaks and tabs. Emoji joined with U+200D, and U+200C,
 * which Persian and several Indian scripts need, are fine.
 */
export function textProblem(value: string, prose = false) {
    if ((prose ? HIDDEN_IN_PROSE : HIDDEN_CHARACTERS).test(value))
        return prose
            ? "has a hidden character that is not allowed."
            : "has a line break or another hidden character that is not allowed.";
    if (!VISIBLE.test(value)) return "needs at least one visible character.";
    if (TOO_MANY_ACCENTS.test(value))
        return `has a letter with more than ${MAX_ACCENTS} accents on it.`;
    return undefined;
}
