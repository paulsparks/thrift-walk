import type { Metadata } from "next";
import { headers } from "next/headers";
import { redirect } from "next/navigation";

import { ApprovalForm } from "@/components/approval-forms";
import { currentSession } from "@/lib/approval";
import { getSafeRedirect, withRedirect } from "@/lib/auth-redirect";
import { getSiteConfig } from "@/lib/site-config";

import { AuthCard } from "../_components/auth-card";
import { ContactLinks } from "../_components/contact-links";

export const metadata: Metadata = { title: "Invite code" };

/**
 * New accounts start unapproved; the proxy sends them here until they
 * redeem a six-digit code an admin issued (lib/approval.ts, redeemCode).
 */
export default async function ApprovalPage({
    searchParams,
}: {
    searchParams: Promise<{ redirect?: string | string[] }>;
}) {
    const redirectTo = getSafeRedirect((await searchParams).redirect);
    const session = await currentSession(await headers());
    // The proxy only lets a signed-in visitor reach this page.
    if (!session) redirect(withRedirect("/sign-in", redirectTo));
    // Nothing to do for an account that is already in. (Never back to this
    // page: that would loop.)
    if (session.user.approved)
        redirect(
            redirectTo.split(/[?#]/)[0] === "/approval" ? "/" : redirectTo,
        );

    const contact = await getSiteConfig();

    return (
        <AuthCard
            eyebrow="Invite code"
            title="Enter your invite code"
            lead={
                <>
                    <p>
                        ThriftWalk is members-only. To finish setting up your
                        account, enter the six-digit invite code a ThriftWalk
                        admin gave you. Each code works for one account.
                    </p>
                    <p>
                        {contact.discordUrl
                            ? "No code yet? Ask for one on the ThriftWalk Discord."
                            : contact.contactEmail
                              ? "No code yet? Email the ThriftWalk team to ask for one."
                              : "No code yet? Ask a ThriftWalk admin for one."}
                    </p>
                </>
            }
            footer={
                <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-1">
                    <p className="min-w-0 text-sm opacity-80">
                        Signed in as{" "}
                        <span className="font-semibold break-all">
                            {session.user.email}
                        </span>
                    </p>
                    {/* A form post, which the proxy handles: signing out
                        does not answer a plain link (see proxy.ts). */}
                    <form method="post" action="/sign-out">
                        <button
                            type="submit"
                            className="link inline-flex min-h-11 cursor-pointer items-center font-semibold"
                        >
                            Sign out
                        </button>
                    </form>
                </div>
            }
        >
            <ApprovalForm redirectTo={redirectTo} />
            <ContactLinks
                discordUrl={contact.discordUrl}
                // Email is the fallback when there is no Discord.
                contactEmail={contact.discordUrl ? null : contact.contactEmail}
            />
        </AuthCard>
    );
}
