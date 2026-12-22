import type { Metadata } from "next";
import Link from "next/link";

import { RequestRecoveryForm } from "@/components/password-recovery";
import { getSafeRedirect, withRedirect } from "@/lib/auth-redirect";
import { getSiteConfig } from "@/lib/site-config";

import { AuthCard } from "../_components/auth-card";
import { ContactLinks } from "../_components/contact-links";
import { passwordRecoveryAvailable } from "../_components/recovery";

export const metadata: Metadata = { title: "Forgot password" };

export default async function ForgotPasswordPage({
    searchParams,
}: {
    searchParams: Promise<{ redirect?: string | string[] }>;
}) {
    const redirectTo = getSafeRedirect((await searchParams).redirect);
    const backToSignIn = (
        <Link
            href={withRedirect("/sign-in", redirectTo)}
            className="link font-semibold"
        >
            Back to sign in
        </Link>
    );

    if (!(await passwordRecoveryAvailable())) {
        // better-auth would still accept the request, but with no email
        // delivery set up no link could ever arrive. Say so instead.
        const contact = await getSiteConfig();
        const reachable = Boolean(contact.discordUrl || contact.contactEmail);
        return (
            <AuthCard
                eyebrow="Lost and found"
                title="Forgot your password?"
                lead={
                    <>
                        <p>
                            Password recovery by email isn&apos;t available on
                            this server.
                        </p>
                        <p>
                            {reachable
                                ? "Contact the ThriftWalk team from the email address on your account and ask for help getting back in."
                                : "Ask the ThriftWalk team for help getting back in."}
                        </p>
                    </>
                }
                footer={backToSignIn}
            >
                <ContactLinks {...contact} />
            </AuthCard>
        );
    }

    return (
        <AuthCard
            eyebrow="Lost and found"
            title="Forgot your password?"
            lead={
                <p>
                    Enter the email you signed up with and we&apos;ll send a
                    link to choose a new password.
                </p>
            }
            footer={backToSignIn}
        >
            <RequestRecoveryForm />
        </AuthCard>
    );
}
