import { formatPrice } from "@/lib/format";

/**
 * An item's price. With a listing link it links to the seller's own site
 * (only plain HTTPS links, as in the game); without one it is plain text.
 */
export function ItemPrice({
    priceCents,
    externalUrl,
}: {
    priceCents: number | null;
    externalUrl?: string | null;
}) {
    let listing: URL | undefined;
    try {
        const url = new URL(externalUrl || "");
        if (url.protocol === "https:" && !url.username && !url.password)
            listing = url;
    } catch {
        /* Legacy items may not have a listing URL. */
    }
    return listing ? (
        <a
            href={listing.href}
            target="_blank"
            rel="noopener noreferrer"
            className="link font-semibold"
            aria-label={`${formatPrice(priceCents)}, open the listing on ${listing.hostname} in a new tab`}
            title={`Open the listing on ${listing.hostname}`}
        >
            {formatPrice(priceCents)} <span aria-hidden="true">↗</span>
        </a>
    ) : (
        <span>
            {priceCents === null
                ? "Price unavailable"
                : formatPrice(priceCents)}
        </span>
    );
}
