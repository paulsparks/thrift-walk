import { IconBrandDiscord, IconExternalLink } from "@tabler/icons-react";
import type { Metadata } from "next";
import Link from "next/link";
import type { ReactNode } from "react";

import {
    GameShot,
    PageHero,
    SectionHeading,
    Sticker,
    WallShapes,
    Zigzag,
} from "@/components/mall";
import type { ScreenName } from "@/lib/screens";
import { getSiteConfig } from "@/lib/site-config";

export const metadata: Metadata = {
    title: "About",
    description:
        "ThriftWalk is a retro shopping mall you walk through in your browser. Players stock its stalls with things they sell, new, handmade or second-hand, and you buy them on the seller's own listing.",
};

// What the game does today. Each line is checked against the code and README:
// ten stalls and three stores per player (web/src/lib/market), 3–20 photos
// per scan (web/src/lib/scan-config.ts), MASt3R and BiRefNet in worker/,
// 10 free tokens a day that can't be bought or cashed out (README, Tokens).
const built: {
    title: string;
    shot: ScreenName;
    caption: string;
    body: ReactNode;
}[] = [
    {
        title: "A mall that runs in your browser",
        shot: "lobby",
        caption: "The lobby",
        body: (
            <>
                <p>
                    The game is built with Godot and plays in a browser tab,
                    with nothing to install. You arrive in the lobby by the
                    fountain. Through the concourse doors are ten stalls, five
                    on each side, and behind you is the casino.
                </p>
                <p>
                    Other players walk the mall with you, and a text chat
                    reaches everyone inside. On a phone or tablet the game
                    switches to on-screen controls.
                </p>
            </>
        ),
    },
    {
        title: "Stalls that sellers set up themselves",
        shot: "stallStocked",
        caption: "A stocked stall",
        body: (
            <>
                <p>
                    You can make up to three stores on this site. In the game,
                    walk up to a free stall&apos;s sign, claim it and pick which
                    store to open there. Its name goes up on the board over the
                    entrance.
                </p>
                <p>
                    Pictures hang on the stall&apos;s three walls and 3D models
                    sit on its three tables. When you give the stall up, the
                    store remembers where everything was, and it goes back the
                    same way next time.
                </p>
            </>
        ),
    },
    {
        title: "3D models from your phone photos",
        shot: "stallView",
        caption: "Display tables",
        body: (
            <>
                <p>
                    Take 3 to 20 photos of an item from different sides and
                    upload them. Our scan worker rebuilds the item in 3D with
                    MASt3R, and BiRefNet outlines the item in each photo so the
                    model keeps the item and leaves out what it stood on.
                </p>
                <p>
                    The finished model keeps the item&apos;s proportions and
                    goes on a table in your stall, where visitors can walk
                    around it.
                </p>
            </>
        ),
    },
    {
        title: "A casino that runs on free tokens",
        shot: "cardTables",
        caption: "The card tables",
        body: (
            <>
                <p>
                    The first time you enter the mall each day you get 10 free
                    tokens. Spend them on the slot machines, the roulette wheel,
                    or at the blackjack, baccarat and poker tables.
                </p>
                <p>
                    Tokens are play money. They can&apos;t be bought, sold or
                    cashed out, and they have nothing to do with buying items.
                </p>
            </>
        ),
    },
];

const buying = [
    {
        title: "Look closer",
        text: "Walk up to an item in a stall and press E (USE on a phone) to see its name, its store and the seller's description.",
    },
    {
        title: "View listing",
        text: "The item's View listing button opens the seller's own listing in a new tab. Sellers can link to any HTTPS listing page.",
    },
    {
        title: "Buy from the seller",
        text: "You pay the seller on their site, and shipping and returns follow that site's rules. ThriftWalk never takes payment.",
    },
];

// The real team, in the order they gave. No roles or photos on purpose:
// we only show what we know.
const team = [
    "JR Stidham",
    "Paul Sparks",
    "Patrick Newman",
    "Ivan Roller",
    "Henry Pursell",
    "Conner Morgan",
];

// "JR Stidham" -> "JRS": a part already written as initials stays whole.
function initials(name: string) {
    return name
        .split(" ")
        .map((part) => (/^[A-Z]{2,3}$/.test(part) ? part : part[0]))
        .join("");
}

export default async function About() {
    const { discordUrl } = await getSiteConfig();

    return (
        <main>
            <PageHero
                eyebrow="About ThriftWalk"
                title={
                    <>
                        A mall of <Sticker>real</Sticker> goods
                    </>
                }
                lead="ThriftWalk is a retro shopping mall you walk through in your browser. Players stock its stalls with things they're selling, whether new, made by hand or second-hand, and you buy them on the seller's own listing."
            >
                {/* /play is a route handler that redirects to the game, so a
                    plain link (no client-side navigation or prefetch). */}
                <a href="/play" className="btn btn-secondary btn-lg">
                    Enter the mall
                </a>
                <a
                    href="#buying"
                    className="btn btn-ghost-outline btn-lg border-base-content"
                >
                    How buying works
                </a>
            </PageHero>

            {/* Why a mall */}
            <section className="bg-base-100 py-20" aria-labelledby="why">
                <div className="mx-auto grid max-w-6xl items-center gap-12 px-6 lg:grid-cols-2">
                    <div>
                        <SectionHeading
                            eyebrow="The idea"
                            title={<span id="why">Why a mall</span>}
                        />
                        <div className="mt-6 space-y-5 text-lg opacity-85">
                            <p>
                                Online marketplaces are good at search and bad
                                at browsing. You get a grid of thumbnails, and
                                the best part of a shopping trip goes missing:
                                turning a corner and spotting something you
                                weren&apos;t looking for.
                            </p>
                            <p>
                                So we built a place to walk. Sellers set out
                                what they sell in a stall, whether they stock
                                it, make it or found it second-hand, and you
                                wander past, step inside and take a closer look,
                                the way you would at a real market.
                            </p>
                        </div>
                    </div>
                    <GameShot
                        name="concourse"
                        caption="The concourse"
                        className="lg:rotate-1"
                    />
                </div>
            </section>

            <div className="tile-band" aria-hidden="true" />

            {/* What we built */}
            <section className="bg-base-200 py-20" aria-labelledby="built">
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        center
                        eyebrow="In the game"
                        title={<span id="built">What we built</span>}
                        lead="Everything here is in the game today."
                    />
                    <ol className="mt-16 grid gap-20">
                        {built.map((item, i) => (
                            <li
                                key={item.title}
                                className="grid items-center gap-10 lg:grid-cols-2 lg:gap-14"
                            >
                                <GameShot
                                    name={item.shot}
                                    caption={item.caption}
                                    sizes="(min-width: 1152px) 528px, (min-width: 1024px) 45vw, 100vw"
                                    className={
                                        i % 2 === 1 ? "lg:order-last" : ""
                                    }
                                />
                                <div>
                                    <div className="flex items-center gap-3">
                                        <span
                                            className="stall-number"
                                            aria-hidden="true"
                                        >
                                            {String(i + 1).padStart(2, "0")}
                                        </span>
                                        <Zigzag
                                            className="h-3 w-20 text-info"
                                            color="currentColor"
                                        />
                                    </div>
                                    <h3 className="mt-4 font-display text-3xl font-extrabold tracking-tight sm:text-4xl">
                                        {item.title}
                                    </h3>
                                    <div className="mt-4 space-y-4 text-lg opacity-85">
                                        {item.body}
                                    </div>
                                </div>
                            </li>
                        ))}
                    </ol>
                </div>
            </section>

            {/* How buying works */}
            <section
                id="buying"
                className="section-dark scroll-mt-24 border-y-2 border-base-content py-20"
                aria-labelledby="buying-title"
            >
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        center
                        eyebrow="Buying"
                        title={<span id="buying-title">How buying works</span>}
                        lead="ThriftWalk is where you find things. The sale happens between you and the seller, on the site where they listed it."
                    />
                    <ol className="mt-12 grid gap-6 md:grid-cols-3">
                        {buying.map((step, i) => (
                            <li
                                key={step.title}
                                className="rounded-box border-2 border-neutral-content/30 bg-neutral-content/5 p-6"
                            >
                                <span
                                    className="stall-number"
                                    aria-hidden="true"
                                >
                                    {String(i + 1).padStart(2, "0")}
                                </span>
                                <h3 className="mt-4 font-display text-2xl font-extrabold">
                                    {step.title}
                                </h3>
                                <p className="mt-2 opacity-85">{step.text}</p>
                            </li>
                        ))}
                    </ol>
                    <p className="mt-10 text-center">
                        <Link
                            href="/connected-sites"
                            className="btn btn-lg border-neutral-content bg-transparent text-neutral-content shadow-none hover:bg-neutral-content hover:text-neutral"
                        >
                            Where sellers list their items
                        </Link>
                    </p>
                </div>
            </section>

            {/* The team */}
            <section
                className="relative overflow-hidden bg-base-100 py-20"
                aria-labelledby="team"
            >
                <WallShapes className="absolute -right-10 top-8 hidden w-48 opacity-40 lg:block" />
                <div className="relative mx-auto max-w-6xl px-6">
                    <SectionHeading
                        center
                        eyebrow="Who we are"
                        title={<span id="team">The team</span>}
                        lead="ThriftWalk is made by six people."
                    />
                    <ul className="mx-auto mt-14 grid max-w-4xl grid-cols-2 gap-4 sm:gap-8 lg:grid-cols-3">
                        {team.map((name) => (
                            <li
                                key={name}
                                className="overflow-hidden rounded-box border-2 border-base-content bg-base-200 hard-shadow-sm"
                            >
                                <div className="flex flex-col items-center bg-[var(--sign-board)] px-3 pt-5 pb-3 sm:px-6 sm:pt-6 sm:pb-4">
                                    <span
                                        className="font-sign text-4xl font-bold sm:text-5xl tracking-[0.12em] text-[var(--neon-coral)] [text-shadow:0_0_14px_rgb(255_75_75/0.6)]"
                                        aria-hidden="true"
                                    >
                                        {initials(name)}
                                    </span>
                                    <Zigzag
                                        className="mt-2 h-2 w-20"
                                        color="var(--neon-teal)"
                                    />
                                </div>
                                <div
                                    className="wall-stripes"
                                    aria-hidden="true"
                                />
                                <h3 className="px-3 py-4 text-center font-display text-lg sm:px-6 sm:py-5 sm:text-xl font-extrabold">
                                    {name}
                                </h3>
                            </li>
                        ))}
                    </ul>
                </div>
            </section>

            <div className="tile-band" aria-hidden="true" />

            {/* Closing */}
            <section className="bg-base-200 py-20" aria-labelledby="contact">
                <div className="mx-auto max-w-3xl px-6 text-center">
                    <SectionHeading
                        center
                        eyebrow="Say hello"
                        title={<span id="contact">Questions or ideas?</span>}
                        lead="Ask us anything, report a problem or tell us what you'd like to see in the mall."
                    />
                    <div className="mt-8 flex flex-wrap justify-center gap-4">
                        <Link href="/contact" className="btn btn-accent btn-lg">
                            Contact us
                        </Link>
                        {discordUrl && (
                            <a
                                href={discordUrl}
                                target="_blank"
                                rel="noopener noreferrer"
                                className="btn btn-ghost-outline btn-lg border-base-content"
                            >
                                <IconBrandDiscord
                                    size={22}
                                    aria-hidden="true"
                                />
                                Join our Discord
                                <IconExternalLink
                                    size={16}
                                    aria-hidden="true"
                                />
                                <span className="sr-only">
                                    (opens in a new tab)
                                </span>
                            </a>
                        )}
                    </div>
                </div>
            </section>
        </main>
    );
}
