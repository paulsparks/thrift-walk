import Link from "next/link";
import type { ReactNode } from "react";

import { GameShot, NeonSign, WallShapes } from "@/components/mall";
import { ThemeToggle } from "@/components/theme-toggle";
import { ThriftWalkLogo } from "@/components/thriftwalk-logo";
import { STALL_COUNT } from "@/lib/market/validation";
import { SCAN_MAX_PHOTOS, SCAN_MIN_PHOTOS } from "@/lib/scan-config";

// Each line is true of the game today: STALL_COUNT stalls on the concourse,
// photos or a 3D scan from SCAN_MIN_PHOTOS to SCAN_MAX_PHOTOS phone photos,
// "View listing" opening the seller's own link, and the casino's games played
// with free daily tokens (README: The mall, Tokens, Casino).
const points = [
    `Claim one of ${STALL_COUNT} stalls and set out what you sell as photos or as 3D models scanned from ${SCAN_MIN_PHOTOS} to ${SCAN_MAX_PHOTOS} phone photos.`,
    "Shoppers click View listing to buy an item from the seller's own listing, on the site where they sell it.",
    "Chat with whoever is walking the mall, or try the casino off the lobby: slots, roulette and card tables, played with free tokens.",
];

/**
 * The pages a signed-out visitor sees (sign in, create account, password
 * recovery) and the invite code page. On large screens the form sits beside
 * a panel showing the game; on phones the form comes first.
 *
 * The site header and footer are left out on purpose: their links lead to
 * members-only pages.
 */
export default function AuthLayout({ children }: { children: ReactNode }) {
    return (
        <div className="grid flex-1 grid-cols-1 lg:min-h-screen lg:grid-cols-2 lg:grid-rows-[auto_1fr_auto]">
            <header className="lg:col-start-2 lg:row-start-1">
                <div className="flex items-center justify-between gap-4 px-4 py-3 sm:px-6">
                    <p className="flex items-center gap-3">
                        <ThriftWalkLogo size={40} className="shrink-0" />
                        <span className="font-display text-2xl font-extrabold tracking-tight">
                            ThriftWalk
                        </span>
                        <span className="sign sign-teal hidden text-[0.65rem] sm:inline-flex lg:hidden">
                            Mall
                        </span>
                    </p>
                    <ThemeToggle className="size-11" />
                </div>
                <div className="wall-stripes lg:hidden" aria-hidden="true" />
            </header>

            <main
                id="content"
                className="flex items-start justify-center px-4 py-8 sm:px-6 sm:py-12 lg:col-start-2 lg:row-start-2 lg:items-center"
            >
                {children}
            </main>

            <aside
                aria-labelledby="auth-about"
                className="section-dark relative flex flex-col overflow-hidden border-y-2 border-base-content lg:col-start-1 lg:row-span-3 lg:row-start-1 lg:border-y-0 lg:border-r-2"
            >
                <div className="wall-stripes" aria-hidden="true" />
                <WallShapes className="absolute -right-10 top-8 hidden w-48 opacity-80 sm:block xl:w-56" />
                <div className="relative mx-auto flex w-full max-w-2xl flex-1 flex-col gap-8 px-6 py-10 sm:px-10 lg:py-12">
                    <NeonSign sub="Mall" className="self-start">
                        Thrift Walk
                    </NeonSign>
                    <GameShot
                        name="lobby"
                        unoptimized
                        priority
                        sizes="(min-width: 1024px) 50vw, 100vw"
                    />
                    <div>
                        <h2
                            id="auth-about"
                            className="font-display text-2xl font-extrabold leading-snug tracking-tight sm:text-3xl"
                        >
                            ThriftWalk is a retro shopping mall you walk around
                            in your browser, with stalls of real things for
                            sale: new, handmade and second-hand.
                        </h2>
                        <ul className="mt-6 space-y-4">
                            {points.map((point) => (
                                <li key={point} className="flex gap-3">
                                    <span
                                        className="mt-2 size-3 shrink-0 rotate-45 bg-accent"
                                        aria-hidden="true"
                                    />
                                    <span>{point}</span>
                                </li>
                            ))}
                        </ul>
                    </div>
                </div>
                <div className="tile-band tile-band-lg" aria-hidden="true" />
            </aside>

            <footer className="px-4 py-4 text-base sm:px-6 lg:col-start-2 lg:row-start-3">
                <div className="flex flex-wrap items-center justify-between gap-x-6 gap-y-1">
                    <nav aria-label="Legal">
                        <ul className="flex flex-wrap gap-x-6">
                            <li>
                                <Link
                                    href="/terms"
                                    className="link inline-flex min-h-11 items-center"
                                >
                                    Terms of service
                                </Link>
                            </li>
                            <li>
                                <Link
                                    href="/privacy"
                                    className="link inline-flex min-h-11 items-center"
                                >
                                    Privacy policy
                                </Link>
                            </li>
                        </ul>
                    </nav>
                    <p className="text-sm opacity-80">
                        Run by the ThriftWalk team
                    </p>
                </div>
            </footer>
        </div>
    );
}
