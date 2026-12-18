import type { Metadata } from "next";
import { headers } from "next/headers";
import { notFound } from "next/navigation";

import { currentSession } from "@/lib/approval";
import { emailRoute } from "@/lib/email";
import { MarketError } from "@/lib/market/validation";
import { listSubscribers } from "@/lib/newsletter";

import { MailingListView } from "./mailing-list-view";

// Anyone who is not an administrator gets the 404 page, and its title too,
// so the tab does not give away what is here.
export async function generateMetadata(): Promise<Metadata> {
    const session = await currentSession(await headers());
    const admin = session?.user.approved && session.user.role === "Admin";
    return {
        title: admin ? "Mailing list" : "Page not found",
        robots: { index: false, follow: false },
    };
}

export default async function NewsletterAdminPage() {
    let subscribers: Awaited<ReturnType<typeof listSubscribers>>;
    try {
        subscribers = await listSubscribers(await headers());
    } catch (e) {
        // Only administrators may see the list. Everyone else gets the same
        // page as for an address that doesn't exist.
        if (e instanceof MarketError && e.status === 403) notFound();
        throw e;
    }
    return (
        <MailingListView
            emailRoute={emailRoute()}
            rows={subscribers.map((s) => ({
                email: s.email,
                joined: s.createdAt.toISOString(),
                welcomed: s.welcomeSentAt?.toISOString() ?? null,
                unsubscribeUrl: s.unsubscribeUrl,
            }))}
        />
    );
}
