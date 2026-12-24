"use client";

import { IconMoon, IconSun } from "@tabler/icons-react";
import { useLayoutEffect, useState } from "react";

import { DAY, NIGHT, restoreTheme, THEME_KEY } from "./theme-script";

/** Whether the page shows the night colors now. */
function showingNight() {
    const root = document.documentElement;
    return (
        root.dataset.theme === NIGHT ||
        (!root.dataset.theme &&
            matchMedia("(prefers-color-scheme: dark)").matches)
    );
}

/**
 * Switches between the mall by day and the casino at night. The choice is
 * kept in this browser; until one is made the system setting decides.
 *
 * A toggle button named "Night colors", pressed when they are on, so screen
 * readers say which theme is showing. The server can't know the theme, so
 * the pressed state is filled in once the page is running in the browser.
 */
export function ThemeToggle({ className = "" }: { className?: string }) {
    const [night, setNight] = useState<boolean | null>(null);
    // Before the first paint, so a restored theme doesn't flash.
    useLayoutEffect(() => {
        restoreTheme();
        setNight(showingNight());
    }, []);

    function toggle() {
        const next = showingNight() ? DAY : NIGHT;
        document.documentElement.dataset.theme = next;
        setNight(next === NIGHT);
        try {
            localStorage.setItem(THEME_KEY, next);
        } catch {
            // Private browsing: the choice lasts for this page only.
        }
    }

    return (
        <button
            type="button"
            onClick={toggle}
            className={`btn btn-ghost btn-circle shadow-none ${className}`}
            aria-label="Night colors"
            aria-pressed={night ?? undefined}
            title="Day / night"
        >
            {/* Which icon shows is decided in CSS, so the server and the
                browser render the same thing whatever the theme is. */}
            <IconMoon size={22} aria-hidden="true" className="night:hidden" />
            <IconSun
                size={22}
                aria-hidden="true"
                className="hidden night:block"
            />
        </button>
    );
}
