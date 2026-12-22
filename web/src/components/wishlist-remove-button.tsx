"use client";

import { IconHeartBroken } from "@tabler/icons-react";
import { useClientQueries } from "@zenstackhq/tanstack-query/react";
import { useRouter } from "next/navigation";
import { useState, useTransition } from "react";

import { schema } from "~/zenstack/schema";

export function WishlistRemoveButton({
    itemId,
    name,
}: {
    itemId: string;
    name: string;
}) {
    const router = useRouter();
    const client = useClientQueries(schema);
    const remove = client.wishlistItem.useDeleteMany();
    const [failed, setFailed] = useState(false);
    // Stays true until the refreshed page (without this item) has arrived, so
    // the button can't be pressed again in between.
    const [refreshing, startRefresh] = useTransition();
    const busy = remove.isPending || refreshing;

    async function onClick() {
        if (busy) return;
        setFailed(false);
        try {
            await remove.mutateAsync({ where: { itemId } });
        } catch {
            setFailed(true);
            return;
        }
        startRefresh(() => router.refresh());
    }

    return (
        <div>
            <button
                type="button"
                className="btn btn-outline btn-block btn-sm max-sm:h-11"
                aria-label={`Remove ${name} from wishlist`}
                disabled={busy}
                onClick={onClick}
            >
                <IconHeartBroken size={16} aria-hidden="true" />
                {busy ? "Removing…" : "Remove"}
            </button>
            <div role="alert">
                {failed && (
                    <p className="mt-2 text-sm font-semibold">
                        Couldn’t remove it. Please try again.
                    </p>
                )}
            </div>
        </div>
    );
}
