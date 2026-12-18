import type { ReactNode } from "react";

import { SiteFooter } from "@/components/site-footer";
import { SiteHeader } from "@/components/site-header";
import { getSessionDb } from "@/lib/session-db";

export default async function SiteLayout({
    children,
}: {
    children: ReactNode;
}) {
    // Terms and Privacy render here for signed-out visitors too.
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
            {/* Pages render their own <main>; this wrapper is the skip target
                and pushes the footer to the bottom of short pages. */}
            <div id="content" className="flex-1" tabIndex={-1}>
                {children}
            </div>
            <SiteFooter />
        </>
    );
}
