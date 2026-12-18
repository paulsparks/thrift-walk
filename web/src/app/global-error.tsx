"use client"; // Error boundaries must be Client Components.

import { useEffect } from "react";

import { DAY, NIGHT, THEME_KEY, ThemeScript } from "@/components/theme-script";
import "./globals.css";

/**
 * Shown only when the root layout itself fails. It replaces the whole
 * document, so it brings its own <html>, <body>, styles and theme, and stays
 * small: no fonts, no shared components that could fail again.
 */
export default function GlobalError({
    error,
    retry,
}: {
    error: Error & { digest?: string };
    retry: () => void;
}) {
    useEffect(() => {
        console.error(error);
        // When this renders in the browser the theme script does not run,
        // so put the saved theme back on <html> here.
        try {
            const saved = localStorage.getItem(THEME_KEY);
            if (saved === DAY || saved === NIGHT)
                document.documentElement.dataset.theme = saved;
        } catch {}
    }, [error]);

    return (
        <html lang="en" suppressHydrationWarning>
            <body className="flex min-h-screen flex-col bg-base-100 font-sans text-lg text-base-content">
                <ThemeScript />
                <title>Something went wrong | ThriftWalk</title>
                <main className="mx-auto flex w-full max-w-2xl flex-1 flex-col items-center justify-center px-6 py-16 text-center">
                    <p className="sign text-sm">Out of order</p>
                    <h1 className="mt-6 font-display text-4xl font-extrabold tracking-tight">
                        Something went wrong
                    </h1>
                    <p className="mt-4 text-xl opacity-80">
                        ThriftWalk could not load. Please try again in a moment.
                    </p>
                    <div className="mt-8 flex w-full flex-wrap justify-center gap-4">
                        <button
                            type="button"
                            onClick={() => retry()}
                            className="btn btn-secondary btn-lg max-sm:w-full"
                        >
                            Try again
                        </button>
                        {/* A full page load: the app is not usable here. */}
                        <a
                            href="/"
                            className="btn btn-ghost-outline btn-lg border-base-content max-sm:w-full"
                        >
                            Home
                        </a>
                    </div>
                    {error.digest && (
                        <p className="mt-8 text-sm opacity-70">
                            Reference: <code>{error.digest}</code>
                        </p>
                    )}
                </main>
                <div className="wall-stripes" aria-hidden="true" />
            </body>
        </html>
    );
}
