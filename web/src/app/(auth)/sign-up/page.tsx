import type { Metadata } from "next";
import Link from "next/link";

import { getSafeRedirect, withRedirect } from "@/lib/auth-redirect";

import { AuthCard } from "../_components/auth-card";
import { skipIfSignedIn } from "../_components/skip-if-signed-in";
import { SignUpForm } from "./sign-up-form";

export const metadata: Metadata = { title: "Create account" };

export default async function SignUpPage({
    searchParams,
}: {
    searchParams: Promise<{ redirect?: string | string[] }>;
}) {
    const redirectTo = getSafeRedirect((await searchParams).redirect);
    await skipIfSignedIn(redirectTo);

    return (
        <AuthCard
            eyebrow="New here"
            title="Create an account"
            lead={
                // New accounts start unapproved; the proxy sends them to
                // /approval until they redeem a code (lib/approval.ts).
                <p>
                    ThriftWalk is members-only. After you sign up we&apos;ll ask
                    for an invite code from a ThriftWalk admin before you can go
                    in.
                </p>
            }
            footer={
                <p>
                    Already have an account?{" "}
                    <Link
                        href={withRedirect("/sign-in", redirectTo)}
                        className="link font-semibold"
                    >
                        Sign in
                    </Link>
                </p>
            }
        >
            <SignUpForm redirectTo={redirectTo} />
        </AuthCard>
    );
}
