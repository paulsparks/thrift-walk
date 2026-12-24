import { after } from "next/server";

const pending = new Set<Promise<unknown>>();

/**
 * Runs `task` once the response has been sent (Next's `after`), so nobody
 * waits for it and nobody can tell from the time an answer takes whether
 * there was anything to do. The server finishes it even if the visitor has
 * left. Outside a request, where `after` can't be used, it starts the task
 * right away without waiting for it; afterResponsesSettled() waits for those.
 * `what` names the task in the log if it fails.
 */
export function afterResponse(what: string, task: () => Promise<unknown>) {
    const run = () => task().catch((e) => console.error(what, e));
    try {
        after(run);
        return;
    } catch {
        // Not inside a request.
    }
    const promise = run().finally(() => pending.delete(promise));
    pending.add(promise);
}

/** Waits for tasks started outside a request (for tests). */
export async function afterResponsesSettled() {
    while (pending.size) await Promise.all([...pending]);
}
