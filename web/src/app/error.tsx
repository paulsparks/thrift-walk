"use client"; // Error boundaries must be Client Components.

import { useEffect } from "react";

import { WallShapes } from "@/components/mall";
import { ThriftWalkLogo } from "@/components/thriftwalk-logo";

/**
 * Shown when a page fails to render. It replaces everything under the root
 * layout, the site header and footer included (the error may have come from
 * them), so it carries its own way home.
 */
export default function ErrorPage({
    error,
    retry,
}: {
    error: Error & { digest?: string };
    retry: () => void;
}) {
    useEffect(() => {
        console.error(error);
    }, [error]);

    return (
        <main className="relative flex flex-1 flex-col overflow-hidden bg-base-200">
            <title>Something went wrong | ThriftWalk</title>
            <WallShapes className="absolute -left-6 top-8 hidden w-52 opacity-90 md:block lg:left-8 lg:w-60" />
            <WallShapes
                flip
                className="absolute -right-6 bottom-16 hidden w-52 opacity-90 md:block lg:right-8 lg:w-60"
            />
            <div className="relative mx-auto flex w-full max-w-3xl flex-1 flex-col items-center justify-center px-6 py-16 text-center lg:py-24">
                {/* A full page load, in case the app itself is in a bad state. */}
                <a
                    href="/"
                    className="flex items-center gap-2.5 font-display text-xl font-extrabold"
                >
                    <ThriftWalkLogo size={36} />
                    ThriftWalk
                </a>
                <p className="sign mt-10 text-sm sm:text-base">Out of order</p>
                <h1 className="mt-6 font-display text-4xl font-extrabold leading-tight tracking-tight sm:text-5xl">
                    Something went wrong
                </h1>
                <p className="mx-auto mt-5 max-w-xl text-xl opacity-80">
                    This page could not be loaded. It is often a passing
                    problem, so trying again usually works.
                </p>
                <div className="mt-8 flex w-full flex-wrap justify-center gap-4">
                    <button
                        type="button"
                        onClick={() => retry()}
                        className="btn btn-secondary btn-lg max-sm:w-full"
                    >
                        Try again
                    </button>
                    <a
                        href="/"
                        className="btn btn-ghost-outline btn-lg border-base-content max-sm:w-full"
                    >
                        Home
                    </a>
                </div>
                {error.digest && (
                    <p className="mt-8 text-sm opacity-70">
                        If it keeps happening, mention this reference when you
                        contact the team:{" "}
                        <code className="font-sign">{error.digest}</code>
                    </p>
                )}
            </div>
            <div className="wall-stripes" aria-hidden="true" />
            <div className="tile-band tile-band-lg" aria-hidden="true" />
        </main>
    );
}
