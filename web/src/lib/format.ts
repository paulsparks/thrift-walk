/** Formats a price stored in cents, e.g. 8500 -> "$85", 1250 -> "$12.50". */
export function formatPrice(cents: number | null) {
    if (cents === null) return "See listing";
    return new Intl.NumberFormat("en-US", {
        style: "currency",
        currency: "USD",
        minimumFractionDigits: cents % 100 === 0 ? 0 : 2,
    }).format(cents / 100);
}

/** Thumbnail for a store item: its 3D scan's preview, else its listing image. */
export function itemThumbnailUrl({
    scanJobId,
    imageAssetId,
}: {
    scanJobId: string | null;
    imageAssetId: string | null;
}) {
    return scanJobId
        ? `/api/media/models/${encodeURIComponent(scanJobId)}?preview=1`
        : `/api/media/${encodeURIComponent(imageAssetId || "")}?thumb=1`;
}
