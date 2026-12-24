/**
 * What to tell people about a request that failed. With no answer at all
 * fetch throws a TypeError, which every browser words in its own way (such as
 * "Failed to fetch").
 */
export function errorText(e: unknown) {
    if (e instanceof TypeError)
        return "Could not reach the server. Check your connection and try again.";
    return e instanceof Error && e.message
        ? e.message
        : "Something went wrong. Try again.";
}
