import {
    IconBuildingStore,
    IconCheck,
    IconExternalLink,
    IconGavel,
    IconHanger,
    IconHeart,
    IconInfoCircle,
    IconLink,
    IconNeedleThread,
    IconPackage,
    IconShirt,
} from "@tabler/icons-react";
import Link from "next/link";
import type { ReactNode } from "react";

import { GameShot, PageHero, SectionHeading, Sticker } from "@/components/mall";

export const metadata = {
    title: "Connected sites",
    description:
        "Every item in a ThriftWalk stall links to the shop where it is really for sale. Here is how those links work and what they need.",
};

// The three steps from a listing on another site to a shopper clicking
// through in the game. Checked against owner-inventory.tsx (the form),
// marketSaveItem / marketPlace in lib/market/procedures.ts and
// game/scripts/app/app_ui.gd (the item panel).
const steps: { title: string; text: ReactNode; icon: ReactNode }[] = [
    {
        title: "Add the item and its link",
        text: (
            <>
                In My Stores, give each item a title, a description and the
                HTTPS address of its listing on the site where you sell it. Then
                pick a photo or one of your finished 3D scans.
            </>
        ),
        icon: <IconLink size={28} aria-hidden="true" />,
    },
    {
        title: "Set it out in your stall",
        text: (
            <>
                In the game, claim a free stall at its sign and choose which of
                your stores to open there. Photos hang in frames on the stall’s
                walls; 3D scans stand on its tables.
            </>
        ),
        icon: <IconBuildingStore size={28} aria-hidden="true" />,
    },
    {
        title: "Shoppers click through",
        text: (
            <>
                A shopper who stops at the item opens its panel and chooses{" "}
                <span className="font-semibold">View listing</span>. Your
                listing opens in a new browser tab, and the sale happens there.
            </>
        ),
        icon: <IconExternalLink size={28} aria-hidden="true" />,
    },
];

// What the in-game item panel shows (app_ui.gd, _render_details).
const panel: { title: string; text: ReactNode }[] = [
    {
        title: "The item",
        text: "Its title, a picture of the photo or 3D model, your store’s name and the description you wrote.",
    },
    {
        title: "View listing on your site",
        text: (
            <>
                The button names the site the link goes to, such as{" "}
                <span className="font-sign">View listing on www.etsy.com</span>,
                so shoppers know where they are headed before they click.
            </>
        ),
    },
    {
        title: "Add to wishlist",
        text: "Shoppers can save the item to their wishlist and find it again later.",
    },
];

// Real marketplaces, named only as examples of where sellers already list.
// There are no integrations with any of them: any public HTTPS listing page
// works the same way. Text and generic icons only, no logos or brand colours.
const marketplaces: { name: string; text: string; icon: ReactNode }[] = [
    {
        name: "eBay",
        text: "Auctions and fixed-price listings for almost anything, new or used.",
        icon: <IconGavel size={28} aria-hidden="true" />,
    },
    {
        name: "Etsy",
        text: "Handmade goods, vintage pieces and craft supplies.",
        icon: <IconNeedleThread size={28} aria-hidden="true" />,
    },
    {
        name: "Depop",
        text: "Clothing, shoes and accessories, new and second-hand.",
        icon: <IconShirt size={28} aria-hidden="true" />,
    },
    {
        name: "Poshmark",
        text: "New and pre-owned clothing, shoes, bags and home goods.",
        icon: <IconHanger size={28} aria-hidden="true" />,
    },
    {
        name: "Mercari",
        text: "New and used items of all kinds, from electronics to toys and clothes.",
        icon: <IconPackage size={28} aria-hidden="true" />,
    },
];

// Exactly what is enforced when an item is saved: listingUrl() in
// lib/market/validation.ts on the server, and the form's own checks.
const rules = [
    "Every item needs a listing link. An item can’t be saved without one.",
    "It must be a full web address beginning with https:// (plain http:// links are refused).",
    "No username or password inside the address.",
    "Up to 2,048 characters.",
    "One link per item.",
];

const notes = [
    "We don’t open or check the page itself, so point each link at that item’s own listing rather than your shop’s front page.",
    "If a listing moves or ends, edit the item in My Stores to change its link, or take the item down.",
    "Payment, shipping and returns are all handled by the site you sell on, under its own terms. ThriftWalk doesn’t take payments.",
];

export default function ConnectedSites() {
    return (
        <main>
            <PageHero
                eyebrow="Connected sites"
                title={
                    <>
                        Your shop, <Sticker tone="secondary">connected</Sticker>
                    </>
                }
                lead="ThriftWalk doesn’t sell anything itself. Every item in a stall links to the page where it’s really for sale, so you keep selling where you already sell."
            />

            <section className="bg-base-100 py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        eyebrow="How it works"
                        title="From your listing to a stall"
                        lead="Three steps from a listing you already have to a shopper on its page."
                    />
                    <ol className="mt-14 grid gap-10 md:grid-cols-3 md:gap-6">
                        {steps.map((s, i) => (
                            <li
                                key={s.title}
                                className="card card-border hard-shadow-sm relative border-base-content bg-base-200"
                            >
                                <div className="card-body pt-9">
                                    <span
                                        className="stall-number absolute -top-4 left-5 font-sign"
                                        aria-hidden="true"
                                    >
                                        {String(i + 1).padStart(2, "0")}
                                    </span>
                                    <div className="grid size-12 place-items-center rounded-full border-2 border-base-content bg-base-100">
                                        {s.icon}
                                    </div>
                                    <h3 className="card-title mt-2 font-display text-2xl font-extrabold">
                                        <span className="sr-only">
                                            Step {i + 1}:{" "}
                                        </span>
                                        {s.title}
                                    </h3>
                                    <p className="text-base opacity-80">
                                        {s.text}
                                    </p>
                                </div>
                            </li>
                        ))}
                    </ol>
                </div>
            </section>

            <section className="border-y-2 border-base-content bg-base-200 py-20">
                <div className="mx-auto grid max-w-6xl items-center gap-12 px-6 lg:grid-cols-2">
                    <div>
                        <SectionHeading
                            eyebrow="In the game"
                            title="What shoppers see"
                            lead={
                                <>
                                    Walking past a stall, a shopper looks at an
                                    item to see its name, then presses{" "}
                                    <kbd className="kbd kbd-sm">E</kbd> (or{" "}
                                    <span className="font-semibold">Use</span>{" "}
                                    on a phone) to open its panel.
                                </>
                            }
                        />
                        <dl className="mt-8 space-y-5">
                            {panel.map((p) => (
                                <div key={p.title} className="flex gap-4">
                                    <span
                                        className="mt-1 grid size-7 shrink-0 place-items-center rounded-full bg-secondary text-secondary-content"
                                        aria-hidden="true"
                                    >
                                        {p.title === "Add to wishlist" ? (
                                            <IconHeart size={16} />
                                        ) : p.title === "The item" ? (
                                            <IconCheck size={16} />
                                        ) : (
                                            <IconExternalLink size={16} />
                                        )}
                                    </span>
                                    <div>
                                        <dt className="font-display text-lg font-extrabold">
                                            {p.title}
                                        </dt>
                                        <dd className="opacity-80">{p.text}</dd>
                                    </div>
                                </div>
                            ))}
                        </dl>
                    </div>
                    <GameShot
                        name="stallStocked"
                        caption="Inside a stall"
                        sizes="(min-width: 1024px) 540px, 100vw"
                    />
                </div>
            </section>

            <div className="tile-band" aria-hidden="true" />

            <section className="section-dark py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        center
                        eyebrow="Examples"
                        title="Where sellers already list"
                        lead="A few of the places a ThriftWalk listing link might point to, for new, handmade and second-hand items alike."
                    />
                    <ul className="mt-12 grid gap-5 sm:grid-cols-2 lg:grid-cols-3">
                        {marketplaces.map((site) => (
                            <li
                                key={site.name}
                                className="card border-2 border-neutral-content/40"
                            >
                                <div className="card-body flex-row items-start gap-4">
                                    <div className="grid size-12 shrink-0 place-items-center rounded-full border-2 border-neutral-content/60">
                                        {site.icon}
                                    </div>
                                    <div>
                                        <h3 className="font-display text-xl font-extrabold">
                                            {site.name}
                                        </h3>
                                        <p className="mt-1 text-base opacity-80">
                                            {site.text}
                                        </p>
                                    </div>
                                </div>
                            </li>
                        ))}
                        <li className="card border-2 border-dashed border-secondary">
                            <div className="card-body flex-row items-start gap-4">
                                <div className="grid size-12 shrink-0 place-items-center rounded-full bg-secondary text-secondary-content">
                                    <IconLink size={28} aria-hidden="true" />
                                </div>
                                <div>
                                    <h3 className="font-display text-xl font-extrabold">
                                        Your own shop
                                    </h3>
                                    <p className="mt-1 text-base opacity-80">
                                        Any store with a public HTTPS page for
                                        each item works the same way.
                                    </p>
                                </div>
                            </div>
                        </li>
                    </ul>
                    <aside
                        aria-label="About these examples"
                        className="mx-auto mt-10 flex max-w-3xl gap-4 rounded-box border-2 border-accent p-6"
                    >
                        <IconInfoCircle
                            size={28}
                            className="shrink-0 text-accent"
                            aria-hidden="true"
                        />
                        <p>
                            <span className="font-semibold">
                                These are examples only.
                            </span>{" "}
                            ThriftWalk has no partnerships or integrations with
                            any of these sites and is not affiliated with or
                            endorsed by them. Any shop with a public HTTPS
                            listing page works.
                        </p>
                    </aside>
                </div>
            </section>

            <div className="tile-band" aria-hidden="true" />

            <section className="bg-base-100 py-20">
                <div className="mx-auto grid max-w-6xl items-start gap-12 px-6 lg:grid-cols-2">
                    <div>
                        <SectionHeading
                            eyebrow="Link rules"
                            title="What counts as a listing link"
                            lead="We check the link every time you save an item. If it doesn’t pass, the item isn’t saved and the form tells you why."
                        />
                        <h3 className="mt-8 font-display text-xl font-extrabold">
                            Good to know
                        </h3>
                        <ul className="mt-4 space-y-4">
                            {notes.map((n) => (
                                <li key={n} className="flex gap-3">
                                    <IconInfoCircle
                                        size={22}
                                        className="mt-0.5 shrink-0 text-info night:text-secondary"
                                        aria-hidden="true"
                                    />
                                    <span className="opacity-80">{n}</span>
                                </li>
                            ))}
                        </ul>
                    </div>
                    <div className="hard-shadow rounded-box border-2 border-base-content bg-base-200 p-6 sm:p-8">
                        <h3 className="sign sign-teal text-sm">
                            What we check
                        </h3>
                        <ul className="mt-6 space-y-4">
                            {rules.map((r) => (
                                <li key={r} className="flex gap-3">
                                    <span
                                        className="mt-0.5 grid size-6 shrink-0 place-items-center rounded-full bg-accent text-accent-content"
                                        aria-hidden="true"
                                    >
                                        <IconCheck size={14} stroke={3} />
                                    </span>
                                    <span>{r}</span>
                                </li>
                            ))}
                        </ul>
                    </div>
                </div>
            </section>

            <section className="border-t-2 border-base-content bg-base-200">
                <div className="wall-stripes" aria-hidden="true" />
                <div className="mx-auto max-w-6xl px-6 py-20 text-center">
                    <h2 className="font-display text-3xl font-extrabold tracking-tight sm:text-4xl">
                        Ready to bring your shop in?
                    </h2>
                    <p className="mx-auto mt-3 max-w-md opacity-80">
                        Set up a store, add your listing links, then claim a
                        stall in the game and set your items out.
                    </p>
                    <div className="mt-8 flex flex-wrap justify-center gap-4">
                        <Link
                            href="/my-store"
                            className="btn btn-secondary btn-lg"
                        >
                            Open My Stores
                        </Link>
                        <Link
                            href="/help/3d-scan"
                            className="btn btn-ghost-outline btn-lg border-base-content"
                        >
                            3D scanning FAQ
                        </Link>
                    </div>
                </div>
            </section>
        </main>
    );
}
