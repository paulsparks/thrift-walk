"use client";

import Image from "next/image";
import { useState } from "react";

import { scanPreviewUrl } from "@/lib/scan-config";

/**
 * A finished scan's transparent preview in a small square. Shows a cube when
 * there is no preview (`hasPreview` false) or it fails to load: older scans
 * may have none.
 */
export function ScanThumbnail({
    id,
    name,
    hasPreview,
}: {
    id: string;
    name: string;
    hasPreview: boolean;
}) {
    const [failed, setFailed] = useState(false);

    return (
        <div className="grid size-24 shrink-0 place-items-center overflow-hidden rounded-box border-2 border-base-content bg-base-200 sm:size-28">
            {hasPreview && !failed ? (
                <Image
                    unoptimized
                    src={scanPreviewUrl(id)}
                    alt={`3D model of ${name}`}
                    width={112}
                    height={112}
                    className="size-full object-contain p-1"
                    onError={() => setFailed(true)}
                />
            ) : (
                <svg
                    className="size-10 opacity-80"
                    viewBox="0 0 24 24"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth={2}
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    aria-hidden="true"
                >
                    <path d="M12 3l8 4.5v9L12 21l-8-4.5v-9L12 3zM12 12l8-4.5M12 12v9M12 12L4 7.5" />
                </svg>
            )}
        </div>
    );
}
