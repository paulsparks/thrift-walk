import {
    IconBuildingStore,
    IconDeviceMobile,
    IconMessageCircle,
    IconNeedleThread,
    IconRecycle,
    IconTag,
} from "@tabler/icons-react";
import Link from "next/link";
import type { ReactNode } from "react";
import { Suspense } from "react";

import { LiveStats } from "@/components/home/live-stats";
import {
    GameShot,
    NeonSign,
    SectionHeading,
    Sticker,
    WallShapes,
} from "@/components/mall";
import { SCAN_MAX_PHOTOS, SCAN_MIN_PHOTOS } from "@/lib/scan-config";
import type { ScreenName } from "@/lib/screens";

export const metadata = {
    description:
        "ThriftWalk is a retro 3D mall you play in your browser. Members set out real items in its ten stalls, new, handmade or second-hand, and visitors buy them on the seller's own listing.",
};

const steps: { title: string; text: ReactNode }[] = [
    {
        title: "Set up a store",
        text: (
            <>
                On{" "}
                <Link
                    href="/my-store"
                    className="link link-hover font-semibold"
                >
                    My Stores
                </Link>
                , make a store (you can have up to three) and add items: a name,
                a few details, the HTTPS link to your listing, and a photo or a
                3D scan made from {SCAN_MIN_PHOTOS} to {SCAN_MAX_PHOTOS} photos
                of the item.
            </>
        ),
    },
    {
        title: "Claim a stall",
        text: "In the mall, walk up to a free stall's sign and press E (USE on a phone). Pick the store to open there and its name goes up on the board. One stall per player, and a reload or dropped connection keeps it for two minutes.",
    },
    {
        title: "Set out your items",
        text: "3D scans go on the three tables, photos hang in frames on the walls. Give the stall up and everything goes back to your inventory, with the layout saved for the next time you open that store.",
    },
    {
        title: "Visitors walk in",
        text: "Anyone passing can look at an item and press E to see its details, save it to their wishlist, or choose View listing to buy it on your site. The sale happens there, not in ThriftWalk.",
    },
];

// The three kinds of item the mall is for. Items carry no kind or category
// in the data (web/zenstack/schema.zmodel, Item): every kind is added and
// shown the same way, so nothing here may promise a label or a filter.
const kinds: { icon: ReactNode; title: string; text: string }[] = [
    {
        icon: <IconTag size={28} />,
        title: "New",
        text: "Stock from your shop or brand. Link each item to its product page, on your own site or a marketplace.",
    },
    {
        icon: <IconNeedleThread size={28} />,
        title: "Made by you",
        text: "Things you make yourself, from pottery and prints to clothes and furniture. A 3D scan lets shoppers walk around the piece.",
    },
    {
        icon: <IconRecycle size={28} />,
        title: "Second-hand",
        text: "Vintage pieces, collectibles and things you no longer need, linked to wherever you have them listed.",
    },
];

const places: {
    shot: ScreenName;
    caption: string;
    title: string;
    text: string;
}[] = [
    {
        shot: "lobbyBack",
        caption: "Lobby",
        title: "The lobby",
        text: "Everyone arrives here, by the fountain under the round skylight. The concourse doors are ahead under the Thrift Walk Mall sign, and the casino is through the doors behind you.",
    },
    {
        shot: "concourse",
        caption: "Concourse",
        title: "The concourse and its ten stalls",
        text: "Five stalls face each other on either side of a checkered walkway with palms and benches. A free stall's board reads AVAILABLE; a claimed one shows the name of the store inside.",
    },
    {
        shot: "stallStocked",
        caption: "Stall",
        title: "Inside a stall",
        text: "Three tables in a U hold 3D scans, and a picture board on each of the three walls holds photos. Walk in and open any item to see what it is and where to buy it.",
    },
];

const games: { name: string; text: string }[] = [
    { name: "Slots", text: "Eight machines, 1, 2, 5 or 10 tokens a spin." },
    { name: "Roulette", text: "One table for everyone, single zero." },
    { name: "Blackjack", text: "Your own hand against the dealer." },
    { name: "Baccarat", text: "Bet on the Player, the Banker or a tie." },
    {
        name: "Poker",
        text: "Limit hold'em against other players, or the house when you sit alone.",
    },
];

export default function Home() {
    return (
        <main>
            {/* Hero */}
            <section className="relative overflow-hidden bg-base-200">
                <WallShapes className="absolute -left-10 top-4 hidden w-44 opacity-80 lg:block" />
                <WallShapes
                    flip
                    className="absolute -right-12 bottom-6 hidden w-44 opacity-80 xl:block"
                />
                <div className="relative mx-auto grid max-w-6xl items-center gap-14 px-6 py-14 lg:grid-cols-[1fr_1.1fr] lg:py-20">
                    <div>
                        <p className="sign text-sm">Members' mall</p>
                        <h1 className="mt-6 font-display text-5xl font-extrabold leading-[1.05] tracking-tight sm:text-6xl">
                            A walk-through mall of <Sticker>real</Sticker>{" "}
                            things for sale
                        </h1>
                        <p className="mt-6 max-w-xl text-xl opacity-80">
                            ThriftWalk is a 3D shopping mall you play in your
                            browser. Members set out real items in its ten
                            stalls, as photos or 3D scans, and anyone walking
                            past can take a closer look and buy on the seller's
                            own listing.
                        </p>
                        <div className="mt-8 flex flex-wrap gap-4">
                            <a
                                href="/play"
                                className="btn btn-secondary btn-lg"
                            >
                                Enter the mall
                            </a>
                            <a
                                href="#how"
                                className="btn btn-ghost-outline btn-lg border-base-content bg-transparent"
                            >
                                How it works
                            </a>
                        </div>
                    </div>
                    <div className="relative pt-10 sm:pt-12">
                        <div
                            className="absolute inset-x-0 top-0 z-10 flex justify-center"
                            aria-hidden="true"
                        >
                            <NeonSign sub="Mall">Thrift Walk</NeonSign>
                        </div>
                        <GameShot
                            name="lobby"
                            priority
                            sizes="(min-width: 1152px) 600px, (min-width: 1024px) 52vw, 100vw"
                        />
                    </div>
                </div>
                <div className="wall-stripes" aria-hidden="true" />
                <div className="border-b-2 border-base-content" />
            </section>

            <Suspense fallback={null}>
                <LiveStats />
            </Suspense>

            {/* How it works */}
            <section id="how" className="bg-base-100 py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        eyebrow="How it works"
                        title="From your listing to a stall in the mall"
                        lead="ThriftWalk doesn't sell anything itself. You list the item wherever you already sell it, and the mall sends shoppers there."
                    />
                    <ol className="mt-14 grid gap-10 sm:grid-cols-2 lg:grid-cols-4 lg:gap-6">
                        {steps.map((step, i) => (
                            <li
                                key={step.title}
                                className="card card-border hard-shadow-sm relative border-base-content bg-base-200"
                            >
                                <div className="card-body pt-10">
                                    <span
                                        className="stall-number absolute -top-5 left-5 text-lg"
                                        aria-hidden="true"
                                    >
                                        {String(i + 1).padStart(2, "0")}
                                    </span>
                                    <h3 className="card-title font-display text-2xl font-extrabold">
                                        <span className="sr-only">
                                            Step {i + 1}:{" "}
                                        </span>
                                        {step.title}
                                    </h3>
                                    <p className="opacity-85">{step.text}</p>
                                </div>
                            </li>
                        ))}
                    </ol>
                    <p className="mt-10 max-w-2xl text-sm opacity-80">
                        New to scanning?{" "}
                        <Link
                            href="/help/3d-scan"
                            className="link font-semibold"
                        >
                            Read how to photograph an item for a 3D scan
                        </Link>
                        .
                    </p>
                </div>
            </section>

            {/* What you can sell */}
            <section
                aria-labelledby="kinds-heading"
                className="border-t-2 border-base-content bg-base-200 py-20"
            >
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        eyebrow="What you can sell"
                        title={
                            <span id="kinds-heading">
                                New, handmade or second-hand
                            </span>
                        }
                        lead="Any real item you're selling can go in a stall, as long as it has a listing on the web."
                    />
                    <div className="mt-12 grid gap-6 md:grid-cols-3">
                        {kinds.map((kind) => (
                            <FeatureCard
                                key={kind.title}
                                icon={kind.icon}
                                title={kind.title}
                            >
                                {kind.text}
                            </FeatureCard>
                        ))}
                    </div>
                    <p className="mt-10 max-w-2xl opacity-85">
                        All three work the same way: a name, a description, the
                        link to the listing, and a photo or a 3D scan.
                    </p>
                </div>
            </section>

            <div className="tile-band tile-band-lg" aria-hidden="true" />

            {/* Around the mall */}
            <section className="bg-base-200 py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        eyebrow="Around the mall"
                        title="One mall, open to every member"
                        lead="Members who are online share one mall, so the people you pass on the concourse are other players."
                    />
                    <div className="mt-14 space-y-16 lg:space-y-20">
                        {places.map((place, i) => (
                            <article
                                key={place.shot}
                                className="grid items-center gap-8 lg:grid-cols-2 lg:gap-14"
                            >
                                <GameShot
                                    name={place.shot}
                                    caption={place.caption}
                                    sizes="(min-width: 1152px) 540px, (min-width: 1024px) 46vw, 100vw"
                                    className={i % 2 ? "lg:order-2" : ""}
                                />
                                <div>
                                    <h3 className="font-display text-3xl font-extrabold tracking-tight">
                                        {place.title}
                                    </h3>
                                    <p className="mt-4 text-lg opacity-85">
                                        {place.text}
                                    </p>
                                </div>
                            </article>
                        ))}
                    </div>

                    <div className="mt-16 grid gap-6 md:grid-cols-3">
                        <FeatureCard
                            icon={<IconMessageCircle size={28} />}
                            title="Text chat"
                        >
                            Press Enter or T to talk. Messages go to everyone in
                            the mall, in the chat box and as a bubble over your
                            head, and none of them are saved.
                        </FeatureCard>
                        <FeatureCard
                            icon={<IconBuildingStore size={28} />}
                            title="Your stores, your layouts"
                        >
                            Each of your stores keeps its own arrangement, so
                            whichever stall you open it in, the items go
                            straight back where you left them.
                        </FeatureCard>
                        <FeatureCard
                            icon={<IconDeviceMobile size={28} />}
                            title="Phones and tablets"
                        >
                            On a phone or tablet the game shows on-screen
                            controls: a stick to walk, drag to look, and buttons
                            to use things, chat and open your bag. Hold it
                            sideways.
                        </FeatureCard>
                    </div>
                </div>
            </section>

            {/* Casino */}
            <section className="section-dark relative overflow-hidden border-y-2 border-base-content py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <div className="grid items-start gap-12 lg:grid-cols-[1fr_1.1fr]">
                        <div>
                            <p className="sign mb-4 text-xs">Casino</p>
                            <h2 className="font-display text-4xl font-extrabold tracking-tight sm:text-5xl">
                                Five games, played for free tokens
                            </h2>
                            <p className="mt-4 text-lg opacity-85">
                                Through the doors behind the lobby, under CASINO
                                in neon, are slot machines, a roulette table and
                                three card tables. You get 10 free tokens the
                                first time you enter the mall each day, and any
                                you don't spend carry over.
                            </p>
                            <p className="mt-4 opacity-85">
                                Tokens are play money with no cash value. They
                                can't be bought, sold, cashed out or passed to
                                another player.
                            </p>
                            <ul className="mt-8 grid gap-3 sm:grid-cols-2">
                                {games.map((game) => (
                                    <li
                                        key={game.name}
                                        className="rounded-box last:sm:col-span-2 border-2 border-secondary bg-[var(--sign-board)] p-4"
                                    >
                                        <span className="font-sign text-sm font-bold uppercase tracking-[0.14em] text-[var(--neon-coral)]">
                                            {game.name}
                                        </span>
                                        <span className="mt-1 block text-sm text-neutral-content/85">
                                            {game.text}
                                        </span>
                                    </li>
                                ))}
                            </ul>
                        </div>
                        <div className="grid gap-8">
                            <GameShot
                                name="casino"
                                caption="Roulette and slots"
                                sizes="(min-width: 1152px) 580px, (min-width: 1024px) 50vw, 100vw"
                            />
                            <GameShot
                                name="cardTables"
                                caption="Card tables"
                                sizes="(min-width: 1152px) 580px, (min-width: 1024px) 50vw, 100vw"
                            />
                        </div>
                    </div>
                </div>
            </section>

            {/* Closing call to action */}
            <section className="relative overflow-hidden bg-base-100 py-20">
                <WallShapes className="absolute -left-8 bottom-8 hidden w-48 opacity-80 md:block" />
                <WallShapes
                    flip
                    className="absolute -right-8 top-8 hidden w-48 opacity-80 md:block"
                />
                <div className="relative mx-auto max-w-3xl px-6 text-center">
                    <SectionHeading
                        center
                        title="Pick a stall and set up shop"
                        lead="Walk in and look around, get your store ready on the website, or start a 3D scan of something you're selling."
                    />
                    <div className="mt-10 flex flex-wrap justify-center gap-4">
                        <a href="/play" className="btn btn-secondary btn-lg">
                            Enter the mall
                        </a>
                        <Link
                            href="/my-store"
                            className="btn btn-primary btn-lg"
                        >
                            Open My Stores
                        </Link>
                        <Link
                            href="/my-store/upload"
                            className="btn btn-ghost-outline btn-lg border-base-content bg-transparent"
                        >
                            Scan an item
                        </Link>
                    </div>
                </div>
            </section>
        </main>
    );
}

function FeatureCard({
    icon,
    title,
    children,
}: {
    icon: ReactNode;
    title: string;
    children: ReactNode;
}) {
    return (
        <div className="card card-border hard-shadow-sm border-base-content bg-base-100">
            <div className="card-body">
                <span
                    className="grid size-12 place-items-center rounded-full border-2 border-base-content bg-secondary text-secondary-content"
                    aria-hidden="true"
                >
                    {icon}
                </span>
                <h3 className="card-title mt-2 font-display text-xl font-extrabold">
                    {title}
                </h3>
                <p className="opacity-85">{children}</p>
            </div>
        </div>
    );
}
