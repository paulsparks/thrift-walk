"use client";

import Link from "next/link";
import { type SubmitEvent, useState } from "react";

import { signIn } from "@/lib/auth-client";

import { COOKIES_BLOCKED, enter } from "../_components/enter";
import {
    FormError,
    PasswordField,
    SubmitButton,
    TextField,
} from "../_components/fields";

export function SignInForm({
    redirectTo,
    recoveryHref,
}: {
    redirectTo: string;
    /** The forgot-password page, or null when recovery is unavailable. */
    recoveryHref: string | null;
}) {
    const [loading, setLoading] = useState(false);
    const [error, setError] = useState<string>();

    async function onSubmit(e: SubmitEvent<HTMLFormElement>) {
        e.preventDefault();
        if (loading) return;
        if (!navigator.cookieEnabled) {
            setError(COOKIES_BLOCKED);
            return;
        }
        const data = new FormData(e.currentTarget);

        try {
            await signIn.email(
                {
                    email: String(data.get("email")),
                    password: String(data.get("password")),
                },
                {
                    onRequest: () => {
                        setError(undefined);
                        setLoading(true);
                    },
                    onSuccess: () => {
                        // Leave `loading` on until the next page is here.
                        enter(redirectTo);
                    },
                    onError: (ctx) => {
                        setLoading(false);
                        // A proxy error page has no message of its own.
                        setError(
                            ctx.error.message ||
                                "Signing in isn't working right now. Please try again later.",
                        );
                    },
                },
            );
        } catch {
            // The request never got an answer, so onError did not run.
            setLoading(false);
            setError(
                "Couldn't reach the server. Check your connection and try again.",
            );
        }
    }

    return (
        // `post`: sent before the page's JavaScript is ready, a form would
        // otherwise put what was typed in the address.
        <form method="post" onSubmit={onSubmit} className="flex flex-col gap-5">
            <TextField
                id="sign-in-email"
                label="Email"
                type="email"
                name="email"
                autoComplete="email"
                inputMode="email"
                required
            />
            <PasswordField
                id="sign-in-password"
                label="Password"
                name="password"
                autoComplete="current-password"
                required
                action={
                    recoveryHref && (
                        <Link
                            href={recoveryHref}
                            className="link inline-flex min-h-11 items-center text-sm sm:min-h-0"
                        >
                            Forgot password?
                        </Link>
                    )
                }
            />

            <FormError message={error} />

            <SubmitButton
                busy={loading}
                label="Sign in"
                busyLabel="Signing in…"
            />
        </form>
    );
}
