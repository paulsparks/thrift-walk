import type { Metadata } from "next";
import Link from "next/link";

import { getSafeRedirect, withRedirect } from "@/lib/auth-redirect";

import { AuthCard } from "../_components/auth-card";
import { passwordRecoveryAvailable } from "../_components/recovery";
import { SignInForm } from "./sign-in-form";

export const metadata: Metadata = { title: "Sign in" };

export default async function SignInPage({
    searchParams,
}: {
    searchParams: Promise<{ redirect?: string | string[] }>;
}) {
    const redirectTo = getSafeRedirect((await searchParams).redirect);
    // No "Forgot password?" link when this server can't send the email.
    const recoveryHref = (await passwordRecoveryAvailable())
        ? withRedirect("/forgot-password", redirectTo)
        : null;

    return (
        <AuthCard
            eyebrow="Members' entrance"
            title="Sign in"
            lead={<p>Welcome back. Sign in to walk the mall.</p>}
            footer={
                <p>
                    New to ThriftWalk?{" "}
                    <Link
                        href={withRedirect("/sign-up", redirectTo)}
                        className="link font-semibold"
                    >
                        Create an account
                    </Link>
                </p>
            }
        >
            <SignInForm redirectTo={redirectTo} recoveryHref={recoveryHref} />
        </AuthCard>
    );
}
