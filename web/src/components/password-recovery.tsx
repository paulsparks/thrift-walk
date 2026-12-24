"use client";

import { IconCircleCheck } from "@tabler/icons-react";
import Link from "next/link";
import { type SubmitEvent, useState } from "react";

import {
    FormError,
    PasswordField,
    SubmitButton,
    TextField,
} from "@/app/(auth)/_components/fields";

const MIN_PASSWORD = 8;

/** A message from better-auth's JSON error body, if there is one. */
async function errorFrom(response: Response) {
    try {
        const body = (await response.json()) as {
            code?: unknown;
            message?: unknown;
        };
        return {
            code: typeof body.code === "string" ? body.code : "",
            message: typeof body.message === "string" ? body.message : "",
        };
    } catch {
        return { code: "", message: "" };
    }
}

function Done({ children }: { children: React.ReactNode }) {
    return (
        <div className="flex gap-3 rounded-box border-2 border-secondary bg-base-100 p-4">
            <IconCircleCheck
                size={24}
                aria-hidden="true"
                className="shrink-0 text-secondary"
            />
            <div className="space-y-2">{children}</div>
        </div>
    );
}

/**
 * Asks for a recovery email. Render it only when the server can send one
 * (see passwordRecoveryAvailable in app/(auth)/_components/recovery.ts).
 */
export function RequestRecoveryForm() {
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState<string>();
    const [sentTo, setSentTo] = useState<string>();

    async function submit(e: SubmitEvent<HTMLFormElement>) {
        e.preventDefault();
        if (busy) return;
        const email = String(new FormData(e.currentTarget).get("email"));
        setBusy(true);
        setError(undefined);
        try {
            const response = await fetch("/api/auth/request-password-reset", {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ email, redirectTo: "/reset-password" }),
            });
            if (response.status === 429)
                throw new Error(
                    "Too many tries. Wait a minute, then try again.",
                );
            if (!response.ok)
                throw new Error(
                    "Password recovery isn't working right now. Please try again later.",
                );
            setSentTo(email);
        } catch (e) {
            setError(
                e instanceof TypeError
                    ? "Couldn't reach the server. Check your connection and try again."
                    : (e as Error).message,
            );
        } finally {
            setBusy(false);
        }
    }

    return (
        <div aria-live="polite">
            {sentTo ? (
                <Done>
                    <p className="font-semibold">Check your email</p>
                    <p>
                        If an account uses{" "}
                        <span className="font-semibold break-all">
                            {sentTo}
                        </span>
                        , we&apos;ve sent it a link to choose a new password.
                        The link works for one hour.
                    </p>
                    <button
                        type="button"
                        className="link"
                        onClick={() => setSentTo(undefined)}
                    >
                        Use a different email
                    </button>
                </Done>
            ) : (
                <form
                    // Without it, a form sent before the page's JavaScript is
                    // ready puts what was typed in the address.
                    method="post"
                    onSubmit={submit}
                    className="flex flex-col gap-5"
                >
                    <TextField
                        id="recover-email"
                        label="Email"
                        type="email"
                        name="email"
                        autoComplete="email"
                        inputMode="email"
                        required
                    />
                    <FormError message={error} />
                    <SubmitButton
                        busy={busy}
                        label="Send recovery link"
                        busyLabel="Sending…"
                    />
                </form>
            )}
        </div>
    );
}

/**
 * Sets a new password with the token from the recovery email. better-auth's
 * link (/api/auth/reset-password/:token) lands here with `?token=` when the
 * link is good, or `?error=INVALID_TOKEN` when it is not.
 */
export function ResetPasswordForm({
    token,
    forgotHref,
}: {
    token: string;
    /** Where to ask for a new link, or null when recovery is unavailable. */
    forgotHref: string | null;
}) {
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState<string>();
    const [expired, setExpired] = useState(false);
    const [done, setDone] = useState(false);

    async function submit(e: SubmitEvent<HTMLFormElement>) {
        e.preventDefault();
        if (busy) return;
        const data = new FormData(e.currentTarget);
        const newPassword = String(data.get("password"));
        if (newPassword !== String(data.get("confirmPassword"))) {
            setError("Passwords do not match.");
            return;
        }
        setBusy(true);
        setError(undefined);
        try {
            const response = await fetch("/api/auth/reset-password", {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ token, newPassword }),
            });
            if (!response.ok) {
                const { code, message } = await errorFrom(response);
                if (code === "INVALID_TOKEN" || message === "Invalid token") {
                    setExpired(true);
                    return;
                }
                throw new Error(
                    response.status === 429
                        ? "Too many tries. Wait a minute, then try again."
                        : message ||
                              "Your password could not be updated. Please try again.",
                );
            }
            setDone(true);
        } catch (e) {
            setError(
                e instanceof TypeError
                    ? "Couldn't reach the server. Check your connection and try again."
                    : (e as Error).message,
            );
        } finally {
            setBusy(false);
        }
    }

    if (expired)
        return (
            <div aria-live="polite">
                <InvalidLink forgotHref={forgotHref} />
            </div>
        );

    return (
        <div aria-live="polite">
            {done ? (
                <Done>
                    <p className="font-semibold">Your password was updated</p>
                    <p>Sign in with your new password.</p>
                    <Link href="/sign-in" className="btn btn-primary h-11">
                        Sign in
                    </Link>
                </Done>
            ) : (
                <form
                    // Without it, a form sent before the page's JavaScript is
                    // ready puts what was typed in the address.
                    method="post"
                    onSubmit={submit}
                    className="flex flex-col gap-5"
                >
                    <PasswordField
                        id="reset-password"
                        label="New password"
                        name="password"
                        autoComplete="new-password"
                        minLength={MIN_PASSWORD}
                        hint={`At least ${MIN_PASSWORD} characters.`}
                        required
                    />
                    <PasswordField
                        id="reset-confirm"
                        label="Confirm new password"
                        name="confirmPassword"
                        autoComplete="new-password"
                        minLength={MIN_PASSWORD}
                        required
                    />
                    <FormError message={error} />
                    <SubmitButton
                        busy={busy}
                        label="Update password"
                        busyLabel="Updating…"
                    />
                </form>
            )}
        </div>
    );
}

/** What the reset page shows for a missing, used or expired link. */
export function InvalidLink({
    forgotHref,
    missing = false,
}: {
    /** Where to ask for a new link, or null when recovery is unavailable. */
    forgotHref: string | null;
    /** True when the page was opened without a link from an email. */
    missing?: boolean;
}) {
    return (
        <div className="space-y-4">
            <p>
                {missing
                    ? "To choose a new password, open the link in your recovery email."
                    : "This recovery link has expired or was already used. Each link works once, for one hour."}
            </p>
            {/* Without email delivery the forgot-password page says how to
                reach the team instead. */}
            <Link
                href={forgotHref ?? "/forgot-password"}
                className="btn btn-primary h-11"
            >
                {forgotHref
                    ? missing
                        ? "Send a recovery link"
                        : "Send a new link"
                    : "Get help signing in"}
            </Link>
        </div>
    );
}
