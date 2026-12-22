"use client";

import { useRouter } from "next/navigation";
import { type SubmitEvent, useState } from "react";

import { signUp } from "@/lib/auth-client";

import {
    FormError,
    PasswordField,
    SubmitButton,
    TextField,
} from "../_components/fields";

const MIN_PASSWORD = 8;

export function SignUpForm({ redirectTo }: { redirectTo: string }) {
    const router = useRouter();
    const [loading, setLoading] = useState(false);
    const [error, setError] = useState<string>();

    async function onSubmit(e: SubmitEvent<HTMLFormElement>) {
        e.preventDefault();
        if (loading) return;
        const data = new FormData(e.currentTarget);
        const password = String(data.get("password"));

        // The browser checks this box too (it is `required`); this covers
        // browsers that skip form validation.
        if (!data.get("agree")) {
            setError(
                "Please confirm you are 18 or older and agree to the Terms of service and Privacy policy.",
            );
            return;
        }
        if (password !== String(data.get("confirmPassword"))) {
            setError("Passwords do not match.");
            return;
        }

        try {
            await signUp.email(
                {
                    name: String(data.get("name")),
                    email: String(data.get("email")),
                    password,
                },
                {
                    onRequest: () => {
                        setError(undefined);
                        setLoading(true);
                    },
                    onSuccess: () => {
                        // better-auth signs the user in after sign-up by default.
                        router.replace(redirectTo);
                        router.refresh();
                    },
                    onError: (ctx) => {
                        setLoading(false);
                        // A proxy error page has no message of its own.
                        setError(
                            ctx.error.message ||
                                "Sign-up isn't working right now. Please try again later.",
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
        <form onSubmit={onSubmit} className="flex flex-col gap-5">
            <TextField
                id="sign-up-name"
                label="Name"
                name="name"
                autoComplete="name"
                maxLength={120}
                hint="Other members see this name, for example on the leaderboards."
                required
            />
            <TextField
                id="sign-up-email"
                label="Email"
                type="email"
                name="email"
                autoComplete="email"
                inputMode="email"
                required
            />
            <PasswordField
                id="sign-up-password"
                label="Password"
                name="password"
                autoComplete="new-password"
                minLength={MIN_PASSWORD}
                hint={`At least ${MIN_PASSWORD} characters.`}
                required
            />
            <PasswordField
                id="sign-up-confirm"
                label="Confirm password"
                name="confirmPassword"
                autoComplete="new-password"
                minLength={MIN_PASSWORD}
                required
            />

            <label className="flex cursor-pointer items-start gap-3">
                <input
                    type="checkbox"
                    name="agree"
                    value="yes"
                    required
                    className="checkbox mt-0.5 shrink-0 border-base-content/70"
                />
                <span>
                    I am 18 or older and agree to the{" "}
                    <a
                        href="/terms"
                        target="_blank"
                        rel="noopener noreferrer"
                        className="link font-semibold"
                    >
                        Terms of service
                        <span className="sr-only"> (opens in a new tab)</span>
                    </a>{" "}
                    and{" "}
                    <a
                        href="/privacy"
                        target="_blank"
                        rel="noopener noreferrer"
                        className="link font-semibold"
                    >
                        Privacy policy
                        <span className="sr-only"> (opens in a new tab)</span>
                    </a>
                    .
                </span>
            </label>

            <FormError message={error} />

            <SubmitButton
                busy={loading}
                label="Create account"
                busyLabel="Creating account…"
            />
        </form>
    );
}
