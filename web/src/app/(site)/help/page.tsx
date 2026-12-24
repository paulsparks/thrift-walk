import {
    IconArrowUp,
    IconBrandDiscord,
    IconCube,
    IconDeviceMobile,
    IconKeyboard,
    IconMail,
    IconPlayerPlay,
} from "@tabler/icons-react";
import type { Metadata } from "next";
import Link from "next/link";
import type { ReactNode } from "react";

import {
    GameShot,
    PageHero,
    SectionHeading,
    Sticker,
    Zigzag,
} from "@/components/mall";
import { ITEM_LIMIT } from "@/lib/market/validation";
import { getSiteConfig } from "@/lib/site-config";

export const metadata: Metadata = {
    title: "How to play",
    description:
        "The controls, the mall, running a stall, chat, tokens and the casino: a guide to playing ThriftWalk in your browser.",
};

/*
 * Every fact on this page comes from the game's code or the README:
 *   keys        game/project.godot [input], scripts/app/input_mode.gd (Tab,
 *               Escape), scripts/app/chat_hud.gd (Enter, T),
 *               scripts/store/market.gd (click to place, scroll to turn)
 *   touch       scripts/app/touch_controls.gd
 *   stalls      README "The mall", "Claiming a stall", "Display surfaces";
 *               scripts/app/stall_panel.gd, scripts/app/app_ui.gd
 *   chat        README "Text chat", scripts/app/chat.gd
 *   tokens      README "Tokens", web/src/lib/tokens/procedures.ts
 *   casino      README "Casino", the constants in scripts/casino/*.gd
 *   graphics    README "Textures, lighting and graphics quality"
 *   phones      README "Phones and tablets", web/public/game.webmanifest
 * Change this page when any of those change.
 */

const sections = [
    { id: "getting-in", title: "Getting in" },
    { id: "controls", title: "Controls" },
    { id: "finding-your-way", title: "Finding your way" },
    { id: "running-a-stall", title: "Running a stall" },
    { id: "browsing", title: "Browsing the stalls" },
    { id: "chat", title: "Chat" },
    { id: "tokens-and-casino", title: "Tokens and the casino" },
    { id: "graphics", title: "Graphics" },
    { id: "troubleshooting", title: "Troubleshooting" },
] as const;

type SectionId = (typeof sections)[number]["id"];

function number(id: SectionId) {
    return String(sections.findIndex((s) => s.id === id) + 1).padStart(2, "0");
}

/** A key, or a run of keys pressed one after another (W A S D). */
function Keys({ keys }: { keys: string[] }) {
    return (
        <span className="inline-flex flex-wrap gap-1">
            {keys.map((k) => (
                <kbd key={k} className="kbd font-sign">
                    {k}
                </kbd>
            ))}
        </span>
    );
}

/** The labels on the round touch buttons, drawn like the game draws them. */
function TouchButton({ children }: { children: string }) {
    return (
        <span className="inline-grid min-h-8 min-w-8 place-items-center rounded-full border-2 border-base-content bg-neutral px-2.5 font-sign text-xs font-bold text-neutral-content">
            {children}
        </span>
    );
}

const keyboardControls: { keys: ReactNode; action: ReactNode }[] = [
    {
        keys: <Keys keys={["W", "A", "S", "D"]} />,
        action: (
            <>
                Walk. The game reads the keys by position, so on other keyboard
                layouts use the keys in the same place.
            </>
        ),
    },
    { keys: "Mouse", action: "Look around" },
    { keys: <Keys keys={["Space"]} />, action: "Jump" },
    { keys: <Keys keys={["Shift"]} />, action: "Run, while held" },
    { keys: <Keys keys={["C"]} />, action: "Duck, while held" },
    {
        keys: <Keys keys={["E"]} />,
        action: "Use what you are looking at: a stall sign, an item, a slot machine or a table",
    },
    {
        keys: <Keys keys={["Tab"]} />,
        action: "Open or close your inventory (My Stores)",
    },
    {
        keys: (
            <span className="inline-flex flex-wrap items-center gap-1">
                <Keys keys={["Enter"]} /> or <Keys keys={["T"]} />
            </span>
        ),
        action: "Start a chat message. Enter sends it, Esc cancels it.",
    },
    {
        keys: <Keys keys={["Esc"]} />,
        action: "Pause menu, and gives the mouse pointer back to your browser",
    },
];

const placingControls: { keys: ReactNode; action: string }[] = [
    { keys: "Left click", action: "Put the item where the preview is" },
    { keys: "Scroll wheel", action: "Turn a 3D model (pictures don't turn)" },
    { keys: <Keys keys={["Esc"]} />, action: "Stop placing" },
];

const touchControls: { control: ReactNode; action: string }[] = [
    { control: "Thumbstick, bottom left", action: "Walk" },
    { control: "Drag anywhere on the right", action: "Look around" },
    { control: <TouchButton>JUMP</TouchButton>, action: "Jump" },
    {
        control: <TouchButton>RUN</TouchButton>,
        action: "Run. Stays on until you let go of the stick.",
    },
    {
        control: <TouchButton>DUCK</TouchButton>,
        action: "Duck. Tap again to stand up.",
    },
    {
        control: <TouchButton>USE</TouchButton>,
        action: "Use what you are looking at. It appears when there is something to use.",
    },
    { control: <TouchButton>BAG</TouchButton>, action: "Your inventory" },
    { control: <TouchButton>CHAT</TouchButton>, action: "Type a message" },
    { control: <TouchButton>II</TouchButton>, action: "Pause menu" },
    {
        control: <TouchButton>FULL</TouchButton>,
        action: "Full screen (EXIT to leave it). Hidden when the game was started from your home screen.",
    },
    {
        control: (
            <span className="inline-flex flex-wrap gap-1">
                <TouchButton>PLACE</TouchButton>
                <TouchButton>TURN L</TouchButton>
                <TouchButton>TURN R</TouchButton>
                <TouchButton>CANCEL</TouchButton>
            </span>
        ),
        action: "While placing an item: put it down, turn a 3D model, or go back to your inventory",
    },
];

const stallSteps: { title: string; body: ReactNode }[] = [
    {
        title: "Make a store",
        body: (
            <>
                Create a store on{" "}
                <Link href="/my-store" className="link">
                    My Stores
                </Link>
                , or with <strong>New store</strong> in the game&apos;s
                inventory. You can have up to three. The name you give it is
                what goes up on the stall&apos;s name board.
            </>
        ),
    },
    {
        title: "Add your items on the website",
        body: (
            <>
                Each item needs a title, a description, the HTTPS link to your
                listing, and either a photo or a finished{" "}
                <Link href="/help/3d-scan" className="link">
                    3D scan
                </Link>
                . A photo hangs in a frame on the stall&apos;s walls. A 3D scan
                stands on its tables. Items missing a photo, scan or link show{" "}
                <strong>Finish setup</strong> in the game until you complete
                them. A store can hold {ITEM_LIMIT} items.
            </>
        ),
    },
    {
        title: "Claim a free stall",
        body: (
            <>
                Walk up to the sign on a stand beside a stall&apos;s entrance
                and press <Keys keys={["E"]} /> (or USE). Pick which of your
                stores to open there. One player per stall and one stall per
                player, and only items from that store can go in it.
            </>
        ),
    },
    {
        title: "Set out your items",
        body: (
            <>
                Open your inventory (<Keys keys={["Tab"]} /> or BAG) and choose{" "}
                <strong>Place</strong> next to an item. Aim at one of your three
                tables for a 3D model, or one of the three wall boards for a
                picture. The preview turns teal where the item fits and coral
                where it doesn&apos;t, and the game tells you why.
            </>
        ),
    },
    {
        title: "Change things",
        body: (
            <>
                <strong>Remove item</strong> in the inventory takes an item off
                display. Edit or delete items on{" "}
                <Link href="/my-store" className="link">
                    My Stores
                </Link>
                : deleting one also takes it out of the mall.
            </>
        ),
    },
    {
        title: "Give the stall up",
        body: (
            <>
                Use the sign again and choose <strong>Give up stall</strong>.
                Your items go back to your inventory, and the store remembers
                where each one was. The next time you open that store in any
                stall, they go straight back. To show a different store, give
                the stall up and claim one again.
            </>
        ),
    },
];

const casinoGames: {
    name: string;
    bet: string;
    summary: string;
}[] = [
    {
        name: "Slot machines",
        bet: "1, 2, 5 or 10 a spin",
        summary:
            "Eight machines, one player each. Three reels; three sevens on the line pays 50 times the bet.",
    },
    {
        name: "Roulette",
        bet: "1 to 10 a spot, 50 a round",
        summary:
            "One table for everyone, European rules with a single zero. The first bet starts a 25-second countdown.",
    },
    {
        name: "Blackjack",
        bet: "2, 4, 6 or 10",
        summary:
            "Your own hand against the dealer, at your own pace. Blackjack pays 3 to 2 and the dealer stands on 17.",
    },
    {
        name: "Baccarat",
        bet: "1 to 10 on each bet",
        summary:
            "Bet on the Player, the Banker or a tie. Nobody decides anything after betting; a tie pays 8 to 1.",
    },
    {
        name: "Poker",
        bet: "Buy 10, 20 or 40 chips",
        summary:
            "Limit Texas hold'em for up to five players, blinds of 1 and 2. You play each other, or the house's player when you sit alone, and the house keeps a small rake.",
    },
];

// README "Textures, lighting and graphics quality" (scripts/app/graphics.gd).
const graphicsSettings: { name: string; rows: [string, string][] }[] = [
    {
        name: "High",
        rows: [
            ["Shadows", "Yes"],
            ["Glow", "Yes"],
            ["Smoothed edges", "Yes, 2× anti-aliasing"],
            ["3D view", "Full resolution"],
        ],
    },
    {
        name: "Low",
        rows: [
            ["Shadows", "No"],
            ["Glow", "No"],
            ["Smoothed edges", "No"],
            [
                "3D view",
                "75% of full resolution, or full resolution in a browser on Windows, where that is faster",
            ],
        ],
    },
];

const troubles: { problem: string; fix: ReactNode }[] = [
    {
        problem: "Moving the mouse doesn't turn the view",
        fix: "Click the game once. That click only gives the game the mouse pointer back; it doesn't press or place anything.",
    },
    {
        problem: "The game is slow, or a phone gets hot",
        fix: (
            <>
                Pause and switch <strong>Graphics</strong> to Low. See{" "}
                <a href="#graphics" className="link">
                    Graphics
                </a>
                .
            </>
        ),
    },
    {
        problem: "“Turn your phone sideways to play”",
        fix: "The game plays in landscape. Turn the phone and the controls come back.",
    },
    {
        problem: "No full screen on iPhone",
        fix: "Safari can't put a web page in full screen. Tap Share, then Add to Home Screen, and start ThriftWalk from the new icon.",
    },
    {
        problem: "“Update required”",
        fix: "The game was updated while your tab was open. Press Reload to get the new version.",
    },
    {
        problem: "“Connection interrupted”",
        fix: "Press Retry. A reload or a dropped connection keeps your stall for two minutes, so you won't lose it if you're back in time.",
    },
    {
        problem: "“Your session ended. Sign in again.”",
        fix: "Your sign-in expired. Sign in on the form the game shows; your browser can fill it in.",
    },
    {
        problem: "The Place button is greyed out",
        fix: "Claim a stall first, and pick items from the store that stall is showing. The inventory says which store that is.",
    },
    {
        problem: "An item says Finish setup",
        fix: (
            <>
                It is missing a photo or 3D scan, or its listing link. Open it
                on{" "}
                <Link href="/my-store" className="link">
                    My Stores
                </Link>{" "}
                and fill in what is missing.
            </>
        ),
    },
    {
        problem: "“You do not have enough tokens for that bet”",
        fix: "Nothing was taken. Pick a smaller bet, or come back tomorrow for your 10 free tokens.",
    },
    {
        problem: "The game stopped in the middle of a casino round",
        fix: "Bets still open on that round are refunded when the game server starts again. At poker you get back the chips you had after the last finished hand.",
    },
    {
        problem: "The game won't start at all",
        fix: "The game needs WebGL 2. Update your browser to its latest version and reload the page.",
    },
];

function Section({
    id,
    tone,
    children,
}: {
    id: SectionId;
    tone: "base-100" | "base-200" | "dark";
    children: ReactNode;
}) {
    const bg =
        tone === "dark"
            ? "section-dark"
            : tone === "base-200"
              ? "bg-base-200"
              : "bg-base-100";
    return (
        <section
            id={id}
            aria-labelledby={`${id}-title`}
            className={`border-t-2 border-base-content py-16 lg:py-24 ${bg}`}
        >
            <div className="mx-auto max-w-6xl px-6">{children}</div>
        </section>
    );
}

/** The h2 of a guide section, with its number on a coral plate. */
function GuideHeading({
    id,
    lead,
    dark = false,
}: {
    id: SectionId;
    lead?: ReactNode;
    dark?: boolean;
}) {
    const title = sections.find((s) => s.id === id)?.title ?? "";
    return (
        <div className="flex flex-wrap items-start gap-x-4 gap-y-3">
            <span className="stall-number mt-1.5 text-lg" aria-hidden="true">
                {number(id)}
            </span>
            <div className="min-w-0 flex-1">
                <h2
                    id={`${id}-title`}
                    // Smaller on the narrowest phones, where "Troubleshooting"
                    // is wider than the page.
                    className="font-display text-3xl font-extrabold tracking-tight min-[360px]:text-4xl sm:text-5xl"
                >
                    {title}
                </h2>
                {lead && (
                    <p
                        className={`mt-3 max-w-2xl text-lg ${dark ? "opacity-85" : "opacity-80"}`}
                    >
                        {lead}
                    </p>
                )}
            </div>
        </div>
    );
}

function BackToTop() {
    return (
        <p className="mt-12">
            <a
                href="#contents"
                className="inline-flex min-h-11 items-center gap-1.5 text-sm font-semibold underline-offset-4 opacity-80 hover:underline hover:opacity-100"
            >
                <IconArrowUp size={16} aria-hidden="true" />
                Back to contents
            </a>
        </p>
    );
}

export default async function HowToPlay() {
    const { discordUrl, contactEmail } = await getSiteConfig();

    return (
        <main>
            <PageHero
                eyebrow="Help"
                title={
                    <>
                        How to <Sticker>play</Sticker>
                    </>
                }
                lead="Everything you can do in the mall, from your first steps in the lobby to a hand of poker in the casino."
            >
                <a href="/play" className="btn btn-primary btn-lg">
                    <IconPlayerPlay size={20} aria-hidden="true" />
                    Play now
                </a>
                <a
                    href="#controls"
                    className="btn btn-ghost-outline btn-lg border-base-content"
                >
                    <IconKeyboard size={20} aria-hidden="true" />
                    See the controls
                </a>
            </PageHero>

            {/* Contents */}
            <section
                id="contents"
                aria-labelledby="contents-title"
                className="bg-base-100 py-14 lg:py-20"
            >
                <div className="mx-auto max-w-6xl px-6">
                    <nav
                        aria-labelledby="contents-title"
                        className="rounded-box border-2 border-base-content bg-neutral p-6 text-neutral-content hard-shadow sm:p-8"
                    >
                        <div className="flex flex-wrap items-center justify-between gap-4">
                            <h2
                                id="contents-title"
                                className="sign sign-teal text-sm"
                            >
                                On this page
                            </h2>
                            <Zigzag
                                className="h-3 w-28"
                                color="var(--neon-coral)"
                            />
                        </div>
                        <ol className="mt-6 grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
                            {sections.map((s) => (
                                <li key={s.id}>
                                    <a
                                        href={`#${s.id}`}
                                        className="group flex min-h-12 items-center gap-3 rounded-lg px-2 py-1.5 font-semibold transition-colors hover:bg-neutral-content/10"
                                    >
                                        <span
                                            className="stall-number shrink-0 text-sm"
                                            aria-hidden="true"
                                        >
                                            {number(s.id)}
                                        </span>
                                        <span className="underline-offset-4 group-hover:underline">
                                            {s.title}
                                        </span>
                                    </a>
                                </li>
                            ))}
                        </ol>
                    </nav>
                </div>
            </section>

            <div className="tile-band" aria-hidden="true" />

            {/* 01 Getting in */}
            <Section id="getting-in" tone="base-200">
                <div className="grid items-center gap-12 lg:grid-cols-2">
                    <div>
                        <GuideHeading
                            id="getting-in"
                            lead="The game runs in a browser tab on a computer, phone or tablet. There is nothing to install."
                        />
                        <ol className="mt-8 grid gap-5">
                            <li className="flex gap-4">
                                <span className="stall-number shrink-0 bg-secondary text-secondary-content">
                                    1
                                </span>
                                <p>
                                    Press <strong>Play</strong>, or go to{" "}
                                    <a href="/play" className="link">
                                        /play
                                    </a>
                                    . The game loads in this tab.
                                </p>
                            </li>
                            <li className="flex gap-4">
                                <span className="stall-number shrink-0 bg-secondary text-secondary-content">
                                    2
                                </span>
                                <p>
                                    You are already signed in here, so the game
                                    offers <strong>Continue as</strong> your
                                    name. <strong>Use another account</strong>{" "}
                                    signs you out to switch. If your session has
                                    ended, the game shows a sign-in form that
                                    your browser&apos;s password manager can
                                    fill in.
                                </p>
                            </li>
                            <li className="flex gap-4">
                                <span className="stall-number shrink-0 bg-secondary text-secondary-content">
                                    3
                                </span>
                                <p>
                                    On a computer, click the game so it can take
                                    the mouse pointer. On a phone, hold it
                                    sideways and tap{" "}
                                    <TouchButton>FULL</TouchButton> for full
                                    screen.
                                </p>
                            </li>
                        </ol>
                        <div className="mt-8 rounded-box border-2 border-base-content bg-base-100 p-5 hard-shadow-sm">
                            <h3 className="flex items-center gap-2 font-display text-xl font-extrabold">
                                <IconDeviceMobile
                                    size={22}
                                    aria-hidden="true"
                                />
                                Add it to your home screen
                            </h3>
                            <p className="mt-2 opacity-85">
                                Safari on iPhone has no full-screen mode for web
                                pages. Open the game, tap <strong>Share</strong>
                                , then <strong>Add to Home Screen</strong>, and
                                start ThriftWalk from the new icon: it opens
                                without the browser&apos;s bars.
                            </p>
                        </div>
                        <p className="mt-6 opacity-80">
                            <strong>Sign out</strong> in the pause menu signs
                            you out.
                        </p>
                    </div>
                    <GameShot
                        name="lobby"
                        caption="Where you arrive"
                        priority
                        sizes="(min-width: 1024px) 540px, 100vw"
                    />
                </div>
            </Section>

            {/* 02 Controls */}
            <Section id="controls" tone="base-100">
                <GuideHeading
                    id="controls"
                    lead="A computer always uses the keyboard and mouse, even with a touchscreen. Phones and tablets get on-screen controls."
                />
                <div className="mt-12 grid items-start gap-8 lg:grid-cols-2">
                    <div className="card card-border border-base-content bg-base-200 hard-shadow-sm">
                        <div className="card-body text-base gap-4 p-5 sm:p-6">
                            <h3 className="flex items-center gap-2 font-display text-2xl font-extrabold">
                                <IconKeyboard size={26} aria-hidden="true" />
                                Keyboard and mouse
                            </h3>
                            <table className="table text-[0.95rem]">
                                <caption className="sr-only">
                                    Keyboard and mouse controls
                                </caption>
                                <thead>
                                    <tr className="border-base-content/30">
                                        <th
                                            scope="col"
                                            className="w-28 pl-0 sm:w-36"
                                        >
                                            Key
                                        </th>
                                        <th scope="col">What it does</th>
                                    </tr>
                                </thead>
                                <tbody>
                                    {keyboardControls.map((c, i) => (
                                        <tr
                                            // biome-ignore lint/suspicious/noArrayIndexKey: a fixed list
                                            key={i}
                                            className="border-base-content/20"
                                        >
                                            <td className="pl-0 align-top font-semibold">
                                                {c.keys}
                                            </td>
                                            <td className="align-top">
                                                {c.action}
                                            </td>
                                        </tr>
                                    ))}
                                </tbody>
                            </table>
                            <h4 className="mt-2 font-display text-lg font-extrabold">
                                While placing an item
                            </h4>
                            <table className="table text-[0.95rem]">
                                <caption className="sr-only">
                                    Controls while placing an item
                                </caption>
                                <tbody>
                                    {placingControls.map((c, i) => (
                                        <tr
                                            // biome-ignore lint/suspicious/noArrayIndexKey: a fixed list
                                            key={i}
                                            className="border-base-content/20"
                                        >
                                            <td className="w-28 pl-0 align-top font-semibold sm:w-36">
                                                {c.keys}
                                            </td>
                                            <td className="align-top">
                                                {c.action}
                                            </td>
                                        </tr>
                                    ))}
                                </tbody>
                            </table>
                            <p className="text-sm opacity-80">
                                At the card tables you press the buttons on the
                                cloth with the mouse. Esc gets you up from the
                                table.
                            </p>
                        </div>
                    </div>

                    <div className="card card-border border-base-content bg-base-200 hard-shadow-sm">
                        <div className="card-body text-base gap-4 p-5 sm:p-6">
                            <h3 className="flex items-center gap-2 font-display text-2xl font-extrabold">
                                <IconDeviceMobile
                                    size={26}
                                    aria-hidden="true"
                                />
                                Phone and tablet
                            </h3>
                            <table className="table text-[0.95rem]">
                                <caption className="sr-only">
                                    Touch controls
                                </caption>
                                <thead>
                                    <tr className="border-base-content/30">
                                        <th
                                            scope="col"
                                            className="w-28 pl-0 sm:w-36"
                                        >
                                            Control
                                        </th>
                                        <th scope="col">What it does</th>
                                    </tr>
                                </thead>
                                <tbody>
                                    {touchControls.map((c, i) => (
                                        <tr
                                            // biome-ignore lint/suspicious/noArrayIndexKey: a fixed list
                                            key={i}
                                            className="border-base-content/20"
                                        >
                                            <td className="pl-0 align-top font-semibold">
                                                {c.control}
                                            </td>
                                            <td className="align-top">
                                                {c.action}
                                            </td>
                                        </tr>
                                    ))}
                                </tbody>
                            </table>
                            <p className="text-sm opacity-80">
                                You can walk, look and press a button at the
                                same time. Typing opens your phone&apos;s own
                                keyboard, so autocorrect and paste work.
                            </p>
                        </div>
                    </div>
                </div>
                <BackToTop />
            </Section>

            {/* 03 Finding your way */}
            <Section id="finding-your-way" tone="dark">
                <GuideHeading
                    id="finding-your-way"
                    dark
                    lead="The mall has three parts. You arrive in the lobby with your back to the casino doors."
                />
                <ul className="mt-12 grid gap-10 md:grid-cols-3">
                    <li>
                        <GameShot
                            name="lobbyBack"
                            caption="Lobby"
                            sizes="(min-width: 768px) 360px, 100vw"
                        />
                        <h3 className="mt-6 font-display text-2xl font-extrabold">
                            The lobby
                        </h3>
                        <p className="mt-2 opacity-85">
                            Where every player arrives: the fountain under the
                            skylight, benches and arcade cabinets. The neon
                            Thrift Walk Mall sign hangs over the doors to the
                            concourse.
                        </p>
                    </li>
                    <li>
                        <GameShot
                            name="concourse"
                            caption="Concourse"
                            sizes="(min-width: 768px) 360px, 100vw"
                        />
                        <h3 className="mt-6 font-display text-2xl font-extrabold">
                            The concourse
                        </h3>
                        <p className="mt-2 opacity-85">
                            Ten numbered stalls, five on each side of a
                            checkered walkway. The board over each stall shows
                            the name of the store open there.
                        </p>
                    </li>
                    <li>
                        <GameShot
                            name="casino"
                            caption="Casino"
                            sizes="(min-width: 768px) 360px, 100vw"
                        />
                        <h3 className="mt-6 font-display text-2xl font-extrabold">
                            The casino
                        </h3>
                        <p className="mt-2 opacity-85">
                            Through the lobby&apos;s entrance doors, under the
                            EXIT sign with CASINO in neon above it. Slot
                            machines line the walls, roulette is in the middle
                            and the card tables are at the back.
                        </p>
                    </li>
                </ul>
                <p className="mt-10 max-w-2xl opacity-85">
                    When you look at something you can use, its name and the key
                    to press appear on screen. Other players&apos; names float
                    over their heads.
                </p>
            </Section>

            {/* 04 Running a stall */}
            <Section id="running-a-stall" tone="base-100">
                <GuideHeading
                    id="running-a-stall"
                    lead="Every stall has three tables in a U and a picture board on each of its three walls. Here is how to make one yours."
                />
                <div className="mt-12 grid items-start gap-12 lg:grid-cols-[1fr_minmax(0,26rem)]">
                    <ol className="grid gap-5 sm:grid-cols-2">
                        {stallSteps.map((step, i) => (
                            <li
                                key={step.title}
                                className="card card-border border-base-content bg-base-200"
                            >
                                <div className="card-body text-base gap-3 p-5">
                                    <div className="flex items-center gap-3">
                                        <span className="stall-number shrink-0">
                                            {i + 1}
                                        </span>
                                        <h3 className="font-display text-xl font-extrabold">
                                            {step.title}
                                        </h3>
                                    </div>
                                    <p className="opacity-85">{step.body}</p>
                                </div>
                            </li>
                        ))}
                    </ol>
                    <div className="grid gap-8 lg:sticky lg:top-24">
                        <GameShot
                            name="stallStocked"
                            caption="Inside a stall"
                            sizes="(min-width: 1024px) 416px, 100vw"
                        />
                        <div className="rounded-box border-2 border-base-content bg-base-200 p-5">
                            <h3 className="font-display text-lg font-extrabold">
                                Leaving the game
                            </h3>
                            <p className="mt-2 opacity-85">
                                Leaving gives your stall up too, but not
                                straight away: it is kept for two minutes, so a
                                page reload or a dropped connection doesn&apos;t
                                cost you your spot. After that your items go
                                back to your inventory, with the layout saved.
                            </p>
                        </div>
                    </div>
                </div>
                <BackToTop />
            </Section>

            {/* 05 Browsing */}
            <Section id="browsing" tone="base-200">
                <div className="grid items-center gap-12 lg:grid-cols-2">
                    <GameShot
                        name="stallView"
                        caption="Across the concourse"
                        sizes="(min-width: 1024px) 540px, 100vw"
                        className="lg:order-last"
                    />
                    <div>
                        <GuideHeading
                            id="browsing"
                            lead="Walk into any stall and look around. Everything on display is a real item a player is selling somewhere else, whether new, handmade or second-hand."
                        />
                        <ul className="mt-8 grid gap-4">
                            <li className="rounded-box border-2 border-base-content bg-base-100 p-5">
                                <h3 className="font-display text-lg font-extrabold">
                                    See the details
                                </h3>
                                <p className="mt-1 opacity-85">
                                    Look at an item and press{" "}
                                    <Keys keys={["E"]} /> (or USE). You get its
                                    photo or model, the store&apos;s name and
                                    the seller&apos;s description.
                                </p>
                            </li>
                            <li className="rounded-box border-2 border-base-content bg-base-100 p-5">
                                <h3 className="font-display text-lg font-extrabold">
                                    View the listing
                                </h3>
                                <p className="mt-1 opacity-85">
                                    <strong>View listing on</strong> opens the
                                    seller&apos;s own page in a new browser tab,
                                    and you buy there. ThriftWalk doesn&apos;t
                                    take payments.
                                </p>
                            </li>
                            <li className="rounded-box border-2 border-base-content bg-base-100 p-5">
                                <h3 className="font-display text-lg font-extrabold">
                                    Save it for later
                                </h3>
                                <p className="mt-1 opacity-85">
                                    <strong>Add to wishlist</strong> saves the
                                    item. Your wishlist is on your{" "}
                                    <Link href="/profile" className="link">
                                        Profile
                                    </Link>
                                    .
                                </p>
                            </li>
                        </ul>
                    </div>
                </div>
            </Section>

            {/* 06 Chat */}
            <Section id="chat" tone="base-100">
                <div className="grid items-start gap-12 lg:grid-cols-2">
                    <div>
                        <GuideHeading
                            id="chat"
                            lead="One chat for the whole mall. Messages show in the chat box in the corner of the screen and, for a few seconds, over the speaker's head."
                        />
                        <p className="mt-8 leading-9">
                            <Keys keys={["Enter"]} /> or <Keys keys={["T"]} />{" "}
                            to type, <Keys keys={["Enter"]} /> to send,{" "}
                            <Keys keys={["Esc"]} /> to cancel. On a phone, tap{" "}
                            <TouchButton>CHAT</TouchButton>.
                        </p>
                    </div>
                    <div className="card card-border border-base-content bg-base-200 hard-shadow-sm">
                        <div className="card-body text-base gap-3 p-5 sm:p-6">
                            <h3 className="font-display text-2xl font-extrabold">
                                The rules the server applies
                            </h3>
                            <ul className="list-disc space-y-2 pl-5 marker:text-accent">
                                <li>A message is at most 200 characters.</li>
                                <li>
                                    You can send five quickly, then one every
                                    two seconds.
                                </li>
                                <li>
                                    Words on a basic profanity list are masked,
                                    and invisible characters and runs of spaces
                                    are cleaned out.
                                </li>
                                <li>
                                    Nothing is saved. Someone who joins later
                                    doesn&apos;t see earlier messages.
                                </li>
                                <li>
                                    <strong>Pause → Mute players</strong> hides
                                    a player&apos;s messages on your screen
                                    only. It lists everyone who has spoken since
                                    you joined.
                                </li>
                            </ul>
                        </div>
                    </div>
                </div>
                <BackToTop />
            </Section>

            <div className="tile-band" aria-hidden="true" />

            {/* 07 Tokens and the casino */}
            <Section id="tokens-and-casino" tone="dark">
                <GuideHeading
                    id="tokens-and-casino"
                    dark
                    lead="Tokens are play money for the casino. They can't be bought, sold, cashed out or given to another player, and they have no cash value."
                />
                <div className="mt-12 grid gap-6 md:grid-cols-3">
                    <div className="rounded-box border-2 border-neutral-content/40 p-5">
                        <p className="sign text-xs">Daily tokens</p>
                        <p className="mt-4">
                            The first time you enter the mall each day you get{" "}
                            <strong>10 free tokens</strong>. The day starts at
                            midnight US Eastern time.
                        </p>
                    </div>
                    <div className="rounded-box border-2 border-neutral-content/40 p-5">
                        <p className="sign text-xs">Your balance</p>
                        <p className="mt-4">
                            The counter in the top corner of the game shows what
                            you hold, and so does your{" "}
                            <Link href="/profile" className="link">
                                Profile
                            </Link>
                            . Unspent tokens carry over, with no cap.
                        </p>
                    </div>
                    <div className="rounded-box border-2 border-neutral-content/40 p-5">
                        <p className="sign text-xs">Fair play</p>
                        <p className="mt-4">
                            The game server decides every result with a
                            cryptographic random source, never your browser. A
                            bet you can&apos;t afford is refused and nothing is
                            taken.
                        </p>
                    </div>
                </div>

                <h3 className="mt-16 font-display text-3xl font-extrabold">
                    The five games
                </h3>
                <p className="mt-2 max-w-2xl opacity-85">
                    Walk up to a machine or a table and press{" "}
                    <kbd className="kbd font-sign">E</kbd> (or USE). Slots and
                    roulette open a panel; at the card tables the camera sits
                    you down over the cloth.
                </p>
                <ul className="mt-8 grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
                    {casinoGames.map((g) => (
                        <li
                            key={g.name}
                            className="card border-2 border-base-content bg-base-100 text-base-content"
                        >
                            <div className="card-body text-base gap-2 p-5">
                                <h4 className="font-display text-xl font-extrabold">
                                    {g.name}
                                </h4>
                                <p className="w-fit rounded-md border-2 border-base-content bg-secondary px-2 py-0.5 font-sign text-xs font-bold uppercase tracking-wide text-secondary-content">
                                    Bet: {g.bet}
                                </p>
                                <p className="opacity-85">{g.summary}</p>
                            </div>
                        </li>
                    ))}
                    <li className="grid gap-4 sm:col-span-2 lg:col-span-1">
                        <GameShot
                            name="cardTables"
                            caption="Card tables"
                            sizes="(min-width: 1024px) 360px, (min-width: 640px) 100vw, 100vw"
                        />
                    </li>
                </ul>
                <div className="mt-10 grid gap-4 md:grid-cols-2">
                    <p className="opacity-85">
                        <strong>At the card tables</strong>, the bet and the
                        rules are in a prompt on the right, and you play with
                        the buttons on the cloth: HIT, STAND, DOUBLE and SPLIT
                        at blackjack, the three bets at baccarat, FOLD, CHECK or
                        CALL and BET or RAISE at poker. Close the prompt or
                        press Esc to get up.
                    </p>
                    <p className="opacity-85">
                        <strong>At poker</strong>, a player alone at the table
                        is joined by the house&apos;s player, called House, who
                        leaves when a second person sits down. You have 30
                        seconds a move. The house keeps 1 chip in 20 from a pot
                        that saw the flop, 3 at most. Getting up pays you a
                        token for each chip you have left.
                    </p>
                </div>
                <BackToTop />
            </Section>

            {/* 08 Graphics */}
            <Section id="graphics" tone="base-100">
                <GuideHeading
                    id="graphics"
                    lead="Graphics: High or Low, in the pause menu. Phones and tablets start on Low, everything else on High, and the game remembers your choice."
                />
                <ul className="mt-12 grid gap-6 md:grid-cols-2">
                    {graphicsSettings.map((g) => (
                        <li
                            key={g.name}
                            className="rounded-box border-2 border-base-content bg-base-200 p-5 hard-shadow-sm sm:p-6"
                        >
                            <h3 className="sign text-sm">{g.name}</h3>
                            <dl className="mt-5 grid grid-cols-[auto_1fr] gap-x-6 gap-y-3">
                                {g.rows.map(([term, value]) => (
                                    <div key={term} className="contents">
                                        <dt className="font-semibold">
                                            {term}
                                        </dt>
                                        <dd className="opacity-85">{value}</dd>
                                    </div>
                                ))}
                            </dl>
                        </li>
                    ))}
                </ul>
                <p className="mt-6 max-w-2xl opacity-80">
                    Low is the one to pick if the game stutters or your phone
                    warms up. The colors and the layout of the mall are the same
                    on both.
                </p>
            </Section>

            {/* 09 Troubleshooting */}
            <Section id="troubleshooting" tone="base-200">
                <GuideHeading
                    id="troubleshooting"
                    lead="What the game is telling you, and what to do about it."
                />
                <ul className="mt-12 grid gap-4 md:grid-cols-2">
                    {troubles.map((t) => (
                        <li
                            key={t.problem}
                            className="rounded-box border-2 border-base-content bg-base-100 p-5"
                        >
                            <h3 className="font-display text-lg font-extrabold">
                                {t.problem}
                            </h3>
                            <p className="mt-1.5 opacity-85">{t.fix}</p>
                        </li>
                    ))}
                </ul>
                <BackToTop />
            </Section>

            {/* More help */}
            <section
                aria-labelledby="more-help-title"
                className="border-t-2 border-base-content bg-base-100 py-16 lg:py-24"
            >
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        eyebrow="More help"
                        title={<span id="more-help-title">Still stuck?</span>}
                        lead="Scanning has its own guide, and the team is happy to help with anything else."
                    />
                    <div className="mt-10 grid gap-5 md:grid-cols-2 lg:grid-cols-3">
                        <Link
                            href="/help/3d-scan"
                            className="card card-border border-base-content bg-base-200 transition-transform hard-shadow-sm hover:-translate-y-0.5"
                        >
                            <div className="card-body text-base gap-2 p-5">
                                <IconCube size={28} aria-hidden="true" />
                                <h3 className="font-display text-xl font-extrabold">
                                    3D scanning guide
                                </h3>
                                <p className="opacity-85">
                                    How to photograph an item so it becomes a
                                    model for your tables.
                                </p>
                            </div>
                        </Link>
                        <Link
                            href="/contact"
                            className="card card-border border-base-content bg-base-200 transition-transform hard-shadow-sm hover:-translate-y-0.5"
                        >
                            <div className="card-body text-base gap-2 p-5">
                                <IconMail size={28} aria-hidden="true" />
                                <h3 className="font-display text-xl font-extrabold">
                                    Contact the team
                                </h3>
                                <p className="opacity-85">
                                    {contactEmail
                                        ? "Ask a question or report a problem with the game."
                                        : "Ways to reach the ThriftWalk team."}
                                </p>
                            </div>
                        </Link>
                        {discordUrl && (
                            <a
                                href={discordUrl}
                                target="_blank"
                                rel="noopener noreferrer"
                                className="card card-border border-base-content bg-base-200 transition-transform hard-shadow-sm hover:-translate-y-0.5"
                            >
                                <div className="card-body text-base gap-2 p-5">
                                    <IconBrandDiscord
                                        size={28}
                                        aria-hidden="true"
                                    />
                                    <h3 className="font-display text-xl font-extrabold">
                                        Discord
                                    </h3>
                                    <p className="opacity-85">
                                        Talk to other players and the team.
                                        <span className="sr-only">
                                            {" "}
                                            (opens in a new tab)
                                        </span>
                                    </p>
                                </div>
                            </a>
                        )}
                    </div>
                </div>
            </section>
        </main>
    );
}
