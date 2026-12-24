"use client";

import { type FormEvent, useState } from "react";

type State =
    | { kind: "idle" }
    | { kind: "sending" }
    | { kind: "done"; message: string }
    | { kind: "error"; message: string };

/**
 * The footer's "Join the market" signup. Posts `{ email }` as JSON to
 * /api/newsletter, which answers `{ ok: true, message }` or
 * `{ error: string }`.
 */
export function NewsletterForm() {
    const [state, setState] = useState<State>({ kind: "idle" });

    async function onSubmit(e: FormEvent<HTMLFormElement>) {
        e.preventDefault();
        const form = e.currentTarget;
        const email = String(new FormData(form).get("email") ?? "").trim();
        setState({ kind: "sending" });
        try {
            const response = await fetch("/api/newsletter", {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ email }),
            });
            const body = (await response.json().catch(() => ({}))) as {
                ok?: boolean;
                message?: string;
                error?: string;
            };
            // `ok` in the answer itself too: a hotel's Wi-Fi sign-in page also
            // answers 200.
            if (!response.ok || body.ok !== true) {
                setState({
                    kind: "error",
                    message:
                        response.status === 401
                            ? "Sign in to join the list."
                            : (body.error ??
                              "That didn’t work. Try again in a moment."),
                });
                return;
            }
            form.reset();
            setState({
                kind: "done",
                message: body.message ?? "Thanks, you’re on the list.",
            });
        } catch {
            setState({
                kind: "error",
                message: "Couldn’t reach the server. Check your connection.",
            });
        }
    }

    return (
        <>
            <form
                // Without it, a form sent before the page's JavaScript is
                // ready puts the email address in the page's address.
                method="post"
                onSubmit={onSubmit}
                className="join w-full"
            >
                <input
                    type="email"
                    name="email"
                    required
                    maxLength={254}
                    autoComplete="email"
                    placeholder="Email address"
                    aria-label="Email address"
                    className="input join-item w-full border-base-content bg-base-200 max-sm:h-11"
                />
                <button
                    // The site-wide offset shadow and hover nudge would push the button
                    // out of line with the input it is joined to.
                    className="btn btn-primary join-item border-base-content shadow-none! transform-none! max-sm:h-11"
                    type="submit"
                    disabled={state.kind === "sending"}
                >
                    {state.kind === "sending" ? "Joining" : "Join"}
                </button>
            </form>
            <div
                role="status"
                // Coral text is too faint on the cream day background, so in
                // the day theme an error keeps the normal ink behind a coral
                // marker; on navy the coral itself reads well.
                className={`mt-2 min-h-6 text-base font-semibold ${state.kind === "error" ? "border-error border-l-4 pl-2 night:text-error" : ""}`}
            >
                {state.kind === "done" || state.kind === "error"
                    ? state.message
                    : ""}
            </div>
        </>
    );
}
