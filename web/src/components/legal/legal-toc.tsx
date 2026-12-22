"use client";

import { useEffect, useState } from "react";

export type TocEntry = { id: string; title: string };

/**
 * The numbered list of a legal page's sections. While the page scrolls, the
 * section being read is highlighted and marked with aria-current.
 */
export function LegalToc({ entries }: { entries: TocEntry[] }) {
    const [active, setActive] = useState<string | null>(null);

    useEffect(() => {
        const targets = entries
            .map((e) => document.getElementById(e.id))
            .filter((el): el is HTMLElement => el !== null);
        if (targets.length === 0) return;

        let frame = 0;
        const update = () => {
            frame = 0;
            // The last section whose top has passed the sticky header.
            const line = 140;
            let current: string | null = null;
            for (const el of targets) {
                if (el.getBoundingClientRect().top <= line) current = el.id;
                else break;
            }
            // At the very bottom the last sections may never reach the line.
            const atEnd =
                window.innerHeight + window.scrollY >=
                document.documentElement.scrollHeight - 4;
            if (atEnd) current = targets[targets.length - 1].id;
            setActive(current);
        };
        const onScroll = () => {
            if (!frame) frame = requestAnimationFrame(update);
        };
        update();
        window.addEventListener("scroll", onScroll, { passive: true });
        window.addEventListener("resize", onScroll);
        return () => {
            window.removeEventListener("scroll", onScroll);
            window.removeEventListener("resize", onScroll);
            if (frame) cancelAnimationFrame(frame);
        };
    }, [entries]);

    return (
        <ol className="space-y-0.5 text-base">
            {entries.map((e, i) => {
                const current = e.id === active;
                return (
                    <li key={e.id}>
                        <a
                            href={`#${e.id}`}
                            aria-current={current ? "location" : undefined}
                            className={`flex min-h-11 items-center gap-3 rounded-lg px-2 py-1.5 leading-snug transition-colors lg:min-h-0 ${
                                current
                                    ? "bg-secondary font-semibold text-secondary-content"
                                    : "hover:bg-base-300"
                            }`}
                        >
                            <span
                                aria-hidden="true"
                                className="w-6 shrink-0 font-sign text-sm opacity-70"
                            >
                                {String(i + 1).padStart(2, "0")}
                            </span>
                            <span>{e.title}</span>
                        </a>
                    </li>
                );
            })}
        </ol>
    );
}
