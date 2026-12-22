"use client";

import Image from "next/image";
import { type ReactNode, useState } from "react";

import { itemThumbnailUrl } from "@/lib/format";

/**
 * The picture at the top of an item card: the item's photo, or its 3D scan's
 * transparent preview, shown whole on the plain card surface. `empty` is what
 * shows when the item has neither; `children` sit on top (a badge).
 */
export function ItemThumbnail({
    item,
    sizes,
    empty,
    children,
}: {
    item: {
        name: string;
        scanJobId: string | null;
        imageAssetId: string | null;
    };
    sizes: string;
    empty: ReactNode;
    children?: ReactNode;
}) {
    const src =
        item.imageAssetId || item.scanJobId ? itemThumbnailUrl(item) : "";
    // Remember which picture failed, so a new one gets its own try.
    const [failedSrc, setFailedSrc] = useState("");

    return (
        <div className="relative flex aspect-[4/3] shrink-0 items-center justify-center border-b-2 border-base-content bg-base-100">
            {src && src !== failedSrc ? (
                <Image
                    unoptimized
                    src={src}
                    alt={
                        item.scanJobId
                            ? `3D scan of ${item.name}`
                            : `Picture of ${item.name}`
                    }
                    fill
                    sizes={sizes}
                    className="object-contain p-6"
                    onError={() => setFailedSrc(src)}
                />
            ) : (
                <span className="px-6 text-center text-sm text-base-content/80">
                    {src
                        ? item.scanJobId
                            ? "The 3D scan preview could not be loaded."
                            : "The picture could not be loaded."
                        : empty}
                </span>
            )}
            {children}
        </div>
    );
}
