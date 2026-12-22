import { IconBrandDiscord, IconMail } from "@tabler/icons-react";
import Link from "next/link";

import { getSiteConfig } from "@/lib/site-config";

import { NewsletterForm } from "./newsletter-form";
import { ThriftWalkLogo } from "./thriftwalk-logo";

const columns: { title: string; links: { label: string; href: string }[] }[] = [
    {
        title: "The mall",
        links: [
            { label: "Enter the mall", href: "/play" },
            { label: "How it works", href: "/#how" },
            { label: "My Stores", href: "/my-store" },
            { label: "Scan an item", href: "/my-store/upload" },
            { label: "Leaderboards", href: "/leaderboards" },
        ],
    },
    {
        title: "Help",
        links: [
            { label: "How to play", href: "/help" },
            { label: "3D scanning FAQ", href: "/help/3d-scan" },
            { label: "Connected sites", href: "/connected-sites" },
            { label: "Contact", href: "/contact" },
        ],
    },
    {
        title: "ThriftWalk",
        links: [
            { label: "About", href: "/about" },
            { label: "Terms of service", href: "/terms" },
            { label: "Privacy policy", href: "/privacy" },
        ],
    },
];

export async function SiteFooter() {
    const { discordUrl, contactEmail } = await getSiteConfig();

    return (
        <footer>
            <div className="tile-band" aria-hidden="true" />
            <div className="mx-auto grid max-w-6xl gap-10 px-6 py-14 sm:grid-cols-2 lg:grid-cols-[1.3fr_1fr_1fr_1fr_1.5fr]">
                <div>
                    <Link
                        href="/"
                        className="flex items-center gap-2.5 font-display text-xl font-extrabold"
                    >
                        <ThriftWalkLogo size={32} />
                        ThriftWalk
                    </Link>
                    <p className="mt-3 text-base opacity-70">
                        A retro mall you walk through, stocked with real things
                        for sale: new, handmade and{" "}
                        <span className="whitespace-nowrap">second-hand</span>.
                    </p>
                    {(discordUrl || contactEmail) && (
                        <div className="mt-4 flex gap-2">
                            {discordUrl && (
                                <a
                                    href={discordUrl}
                                    target="_blank"
                                    rel="noopener noreferrer"
                                    className="btn btn-ghost btn-circle shadow-none"
                                    aria-label="ThriftWalk on Discord (opens in a new tab)"
                                    title="Discord"
                                >
                                    <IconBrandDiscord
                                        size={22}
                                        aria-hidden="true"
                                    />
                                </a>
                            )}
                            {contactEmail && (
                                <a
                                    href={`mailto:${contactEmail}`}
                                    className="btn btn-ghost btn-circle shadow-none"
                                    aria-label={`Email ${contactEmail}`}
                                    title="Email"
                                >
                                    <IconMail size={22} aria-hidden="true" />
                                </a>
                            )}
                        </div>
                    )}
                </div>
                {columns.map((column) => (
                    <nav
                        key={column.title}
                        className="flex flex-col text-base sm:gap-2"
                        aria-label={column.title}
                    >
                        <h2 className="mb-1 font-sign text-sm font-bold uppercase tracking-[0.14em]">
                            {column.title}
                        </h2>
                        {column.links.map((l) => (
                            <Link
                                key={l.label}
                                className="link link-hover opacity-80 max-sm:py-2.5"
                                href={l.href}
                            >
                                {l.label}
                            </Link>
                        ))}
                    </nav>
                ))}
                <div className="sm:col-span-2 lg:col-span-1">
                    <h2 className="mb-1 font-sign text-sm font-bold uppercase tracking-[0.14em]">
                        Join the market
                    </h2>
                    <p className="mb-3 text-base opacity-80">
                        Get an email when new stalls and features open. You can
                        unsubscribe at any time.
                    </p>
                    <NewsletterForm />
                </div>
            </div>
            <div className="mx-auto max-w-6xl border-t border-base-content/20 px-6 py-5 text-sm opacity-70">
                © {new Date().getFullYear()} The ThriftWalk team. Purchases
                happen on the seller’s own site, not on ThriftWalk.
            </div>
        </footer>
    );
}
