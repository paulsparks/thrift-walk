import type { Metadata } from "next";

import { VacantStall } from "@/components/vacant-stall";

export const metadata: Metadata = { title: "Page not found" };

/**
 * The 404 for pages under (site) and (admin) that call notFound() (for
 * example /admin/newsletter for anyone who is not an admin). The (site)
 * layout already draws the header and footer around it.
 */
export default function SiteNotFound() {
    return (
        <main className="flex min-h-full flex-col">
            <VacantStall />
        </main>
    );
}
