"use client";

import { useSyncExternalStore } from "react";

const subscribe = () => () => {};

function format(iso: string, timeZone?: string) {
    return new Intl.DateTimeFormat("en-US", {
        dateStyle: "medium",
        timeZone,
    }).format(new Date(iso));
}

/**
 * A date in the visitor's own time zone, e.g. "Dec 9, 2026". The server can't
 * know that zone, so it renders the UTC date and the browser corrects it.
 */
export function LocalDate({ iso }: { iso: string }) {
    const text = useSyncExternalStore(
        subscribe,
        () => format(iso),
        () => format(iso, "UTC"),
    );
    return <time dateTime={iso}>{text}</time>;
}
