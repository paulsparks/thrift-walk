import type { Metadata } from "next";

import { SiteFooter } from "@/components/site-footer";
import { SiteHeader } from "@/components/site-header";
import { VacantStall } from "@/components/vacant-stall";
import { getSessionDb } from "@/lib/session-db";

export const metadata: Metadata = { title: "Page not found" };

/**
 * The 404 for every unknown address. Signed-out visitors never get here (the
 * proxy sends them to sign in first), so this is for members, with the full
 * site header and footer: it renders inside the root layout only, outside
 * the (site) layout that normally adds them. Pages under (site) that call
 * notFound() get app/(site)/not-found.tsx instead, so the header and footer
 * are never drawn twice.
 */
export default async function NotFound() {
    const member = (await getSessionDb()) !== null;

    return (
        <>
            <a
                href="#content"
                className="btn btn-secondary sr-only z-50 focus:not-sr-only focus:fixed focus:left-4 focus:top-4"
            >
                Skip to content
            </a>
            <SiteHeader member={member} />
            <main id="content" tabIndex={-1} className="flex flex-1 flex-col">
                <VacantStall />
            </main>
            <SiteFooter />
        </>
    );
}
