/**
 * Keeps what `load` gave for each key for `ms` milliseconds, in this process
 * only, so pages that count across whole tables (the home page's numbers,
 * the leaderboards) are not counted again on every load or by someone
 * holding down refresh. Requests at the same moment share one load. A load
 * that fails is not kept. At most `max` keys are kept; the oldest go first.
 */
export function shortCache<T>(ms: number, max = 1000) {
    const entries = new Map<string, { at: number; value: Promise<T> }>();
    return (key: string, load: () => Promise<T>): Promise<T> => {
        const now = Date.now();
        const hit = entries.get(key);
        if (hit && now - hit.at < ms) return hit.value;
        const value = load();
        // Re-inserted, so the map stays in order of age.
        entries.delete(key);
        entries.set(key, { at: now, value });
        value.catch(() => {
            if (entries.get(key)?.value === value) entries.delete(key);
        });
        for (const [old, entry] of entries) {
            if (entries.size <= max && now - entry.at < ms) break;
            entries.delete(old);
        }
        return value;
    };
}
