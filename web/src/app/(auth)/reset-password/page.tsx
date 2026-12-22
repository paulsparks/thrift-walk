import type { Metadata } from "next";
import Link from "next/link";

import { InvalidLink, ResetPasswordForm } from "@/components/password-recovery";

import { AuthCard } from "../_components/auth-card";
import { passwordRecoveryAvailable } from "../_components/recovery";

export const metadata: Metadata = { title: "Choose a new password" };

/**
 * The recovery email's link goes through /api/auth/reset-password/:token,
 * which sends the browser here with `?token=` for a good link or
 * `?error=INVALID_TOKEN` for an expired or used one.
 */
export default async function ResetPasswordPage({
    searchParams,
}: {
    searchParams: Promise<{
        token?: string | string[];
        error?: string | string[];
    }>;
}) {
    const { token, error } = await searchParams;
    const forgotHref = (await passwordRecoveryAvailable())
        ? "/forgot-password"
        : null;
    const valid = typeof token === "string" && token !== "" && !error;

    return (
        <AuthCard
            eyebrow="Lost and found"
            title="Choose a new password"
            lead={
                valid ? (
                    <p>Pick a new password for your ThriftWalk account.</p>
                ) : undefined
            }
            footer={
                <Link href="/sign-in" className="link font-semibold">
                    Back to sign in
                </Link>
            }
        >
            {valid ? (
                <ResetPasswordForm token={token} forgotHref={forgotHref} />
            ) : (
                <InvalidLink
                    forgotHref={forgotHref}
                    missing={!token && !error}
                />
            )}
        </AuthCard>
    );
}
