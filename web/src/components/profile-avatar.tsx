"use client";

import { IconUserFilled } from "@tabler/icons-react";
import { useCallback, useEffect, useRef, useState } from "react";

/**
 * The profile photo URL as it may be shown, or null. The URL is whatever the
 * player typed, so only a plain HTTPS link (no embedded user name or
 * password) is ever put in an <img>; anything else shows the default avatar.
 */
export function safeAvatarUrl(value: string | null | undefined) {
    if (!value) return null;
    try {
        const url = new URL(value.trim());
        if (url.protocol !== "https:" || url.username || url.password)
            return null;
        return url.href;
    } catch {
        return null;
    }
}

/**
 * A player's profile photo, filling its (sized, bordered) parent. Falls back
 * to the default avatar when there is no usable URL or the image fails to
 * load; `onStatus` reports which happened, for the editor's preview.
 */
export function ProfileAvatar({
    src,
    alt,
    onStatus,
}: {
    src: string | null | undefined;
    alt: string;
    onStatus?: (status: "loaded" | "failed") => void;
}) {
    const url = safeAvatarUrl(src);
    // Remembers which URL failed, so a new URL gets a fresh try.
    const [failedUrl, setFailedUrl] = useState<string | null>(null);
    // The latest callback, so the image's ref below only changes with the URL.
    const report = useRef(onStatus);
    useEffect(() => {
        report.current = onStatus;
    });

    const failed = useCallback(() => {
        setFailedUrl(url);
        report.current?.("failed");
    }, [url]);
    // The image can finish (or fail) before React hydrates the page and
    // attaches its handlers, so check it once when it is attached.
    const checkLoaded = useCallback(
        (img: HTMLImageElement | null) => {
            if (!img?.complete) return;
            if (img.naturalWidth === 0) failed();
            else report.current?.("loaded");
        },
        [failed],
    );

    if (!url || failedUrl === url) {
        return (
            <span className="grid size-full place-items-center bg-base-300 text-base-content/60">
                <IconUserFilled
                    className="size-3/4"
                    role="img"
                    aria-label="Default profile picture"
                />
            </span>
        );
    }
    return (
        // A plain <img>: the photo is on someone else's site, and sending it
        // through the image optimizer would fetch arbitrary URLs server-side.
        // biome-ignore lint/performance/noImgElement: see above
        <img
            key={url}
            src={url}
            alt={alt}
            referrerPolicy="no-referrer"
            loading="lazy"
            decoding="async"
            className="size-full object-cover"
            ref={checkLoaded}
            onLoad={() => report.current?.("loaded")}
            onError={failed}
        />
    );
}
