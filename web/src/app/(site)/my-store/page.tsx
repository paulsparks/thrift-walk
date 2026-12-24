import Link from "next/link";
import { redirect } from "next/navigation";

import { OwnerInventory } from "@/components/owner-inventory";
import { StorePageHeader } from "@/components/store-page-header";
import { ITEM_LIMIT } from "@/lib/market/validation";
import { getSessionDb } from "@/lib/session-db";

export const metadata = {
    title: "My stores",
    description:
        "Create your stores and add the items you show in your stall in the mall.",
};

export default async function MyStore() {
    const session = await getSessionDb();
    if (!session) redirect("/sign-in?redirect=/my-store");
    return (
        <main>
            <StorePageHeader
                eyebrow="My stores"
                title="Your stores"
                lead="Add the things you sell here, then set them out in a stall in the mall. Visitors click View listing to buy on the site where you list them."
            >
                <Link
                    href="/my-store/upload"
                    className="btn btn-secondary max-sm:h-11"
                >
                    Scan an item in 3D
                </Link>
                <Link
                    href="/help/3d-scan"
                    className="btn btn-ghost-outline border-base-content max-sm:h-11"
                >
                    3D scan help
                </Link>
            </StorePageHeader>
            {/* The limit is handed over because its module holds server code,
                which the browser should not have to download. */}
            <OwnerInventory name={session.user.name} itemLimit={ITEM_LIMIT} />
        </main>
    );
}
