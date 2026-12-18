import Link from "next/link";

import { WallShapes } from "@/components/mall";

/**
 * The body of the 404 page ("This stall is empty"). Two not-found files use
 * it: app/not-found.tsx for unknown addresses, which renders outside the
 * (site) layout and so adds the header and footer itself, and
 * app/(site)/not-found.tsx for pages that call notFound(), which already sit
 * inside the (site) layout.
 */
export function VacantStall() {
    return (
        <section className="relative flex-1 overflow-hidden bg-base-200">
            <WallShapes className="absolute -left-6 top-8 hidden w-52 opacity-90 md:block lg:left-8 lg:w-60" />
            <WallShapes
                flip
                className="absolute -right-6 bottom-8 hidden w-52 opacity-90 md:block lg:right-8 lg:w-60"
            />
            <div className="relative mx-auto max-w-3xl px-6 py-16 text-center lg:py-24">
                {/* The stall's sign board, with its number plate. */}
                <p className="inline-flex items-center gap-2">
                    <span className="stall-number">404</span>
                    <span className="sign sign-teal text-sm sm:text-base">
                        Vacant stall
                    </span>
                </p>
                <h1 className="mt-6 font-display text-5xl font-extrabold leading-tight tracking-tight sm:text-6xl">
                    This stall is empty
                </h1>
                <p className="mx-auto mt-5 max-w-xl text-xl opacity-80">
                    There is no page at this address. The link may have a typo,
                    or the page may have moved.
                </p>
                <div className="mt-8 flex flex-wrap justify-center gap-4">
                    <Link
                        href="/"
                        className="btn btn-ghost-outline btn-lg border-base-content max-sm:w-full"
                    >
                        Home
                    </Link>
                    {/* A full page load: /play is a route handler that
                        redirects to the game, not a page. */}
                    <a
                        href="/play"
                        className="btn btn-secondary btn-lg max-sm:w-full"
                    >
                        Enter the mall
                    </a>
                </div>
                <p className="mt-8 text-base opacity-80">
                    Looking for your own stall? It is under{" "}
                    <Link href="/my-store" className="link">
                        My Stores
                    </Link>
                    . For how the mall works, see{" "}
                    <Link href="/help" className="link">
                        Help
                    </Link>
                    .
                </p>
            </div>
        </section>
    );
}
