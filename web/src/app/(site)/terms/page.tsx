import Link from "next/link";
import type { ReactNode } from "react";

export const metadata = {
    title: "Terms of service | ThriftWalk",
    description:
        "The rules for using ThriftWalk: accounts, 3D scans, stalls, listings, chat and the virtual mall.",
};

const LAST_UPDATED = { iso: "2026-12-09", label: "December 9, 2026" };

// TODO: fill these in before publishing. Each one renders as a highlighted
// placeholder until it is replaced with plain text.
function Placeholder({ children }: { children: string }) {
    return (
        <mark className="rounded bg-warning px-1 font-semibold text-warning-content">
            [{children}]
        </mark>
    );
}
const ENTITY = <Placeholder>LEGAL ENTITY NAME</Placeholder>;
const CONTACT_EMAIL = <Placeholder>CONTACT EMAIL</Placeholder>;
const JURISDICTION = <Placeholder>GOVERNING JURISDICTION</Placeholder>;
const MINIMUM_AGE = <Placeholder>MINIMUM AGE</Placeholder>;

function List({ children }: { children: ReactNode }) {
    return <ul className="list-disc space-y-2 pl-6">{children}</ul>;
}

const sections: { id: string; title: string; body: ReactNode }[] = [
    {
        id: "agreement",
        title: "Agreeing to these terms",
        body: (
            <>
                <p>
                    ThriftWalk is a virtual thrift mall run by {ENTITY} (“we”,
                    “us”). It includes this website, the 3D scanning service,
                    and the multiplayer mall you play in your browser at{" "}
                    <Link href="/play" className="link">
                        /play
                    </Link>{" "}
                    (together, the “Service”).
                </p>
                <p>
                    By creating an account or using the Service you agree to
                    these terms. If you don’t agree, please don’t use the
                    Service. Our{" "}
                    <Link href="/privacy" className="link">
                        Privacy policy
                    </Link>{" "}
                    explains what we collect and how we use it.
                </p>
            </>
        ),
    },
    {
        id: "eligibility",
        title: "Who can use ThriftWalk",
        body: (
            <p>
                You must be at least {MINIMUM_AGE} years old, and old enough to
                agree to these terms where you live. If you use the Service on
                behalf of a business, you confirm you’re allowed to accept these
                terms for it.
            </p>
        ),
    },
    {
        id: "accounts",
        title: "Accounts and approval",
        body: (
            <>
                <p>
                    You can sign up with an email address and password, or with
                    Google where that option is offered. New accounts start
                    locked: you unlock yours by entering a six-digit approval
                    code. Each code approves one account. Don’t sell, publish or
                    share codes you were given for someone else.
                </p>
                <List>
                    <li>
                        Give accurate information and keep your password safe.
                        You’re responsible for what happens under your account.
                    </li>
                    <li>
                        One person per account. Don’t use someone else’s account
                        or pretend to be someone you’re not.
                    </li>
                    <li>
                        Your display name, bio and profile picture can be seen
                        by other users, and your name appears above your
                        character and next to your chat messages in the mall.
                    </li>
                    <li>
                        Tell us at {CONTACT_EMAIL} if you think someone else has
                        access to your account.
                    </li>
                </List>
            </>
        ),
    },
    {
        id: "your-content",
        title: "Your content",
        body: (
            <>
                <p>
                    “Your content” means what you add to ThriftWalk: photos you
                    upload, 3D models made from them, store names, item names,
                    descriptions, prices and listing links, your profile, and
                    chat messages.
                </p>
                <p>
                    You keep ownership of your content. You give us a worldwide,
                    non-exclusive, royalty-free license to host, store, copy,
                    process, resize, convert and display it, only as needed to
                    run, improve and promote the Service. That includes turning
                    your photos into 3D models (which may run on cloud computers
                    operated by our service providers) and showing your stores
                    and items to other signed-in users on the website and in the
                    mall. The license ends when you delete the content or your
                    account, except for copies already in backups, which we
                    remove on our normal schedule.
                </p>
                <p>
                    You promise that you have the rights to everything you
                    upload, and that it doesn’t break these terms or the law.
                </p>
            </>
        ),
    },
    {
        id: "scanning",
        title: "3D scanning",
        body: (
            <>
                <p>
                    You can upload a set of photos of an item and we’ll try to
                    turn them into a 3D model. A few things to know:
                </p>
                <List>
                    <li>
                        Only photograph items you own or have permission to
                        photograph. Keep people, faces, documents and other
                        private information out of the shot.
                    </li>
                    <li>
                        Models are made automatically. They can be inaccurate,
                        incomplete or fail entirely, and a model may not show
                        the true size, color or condition of an item.
                    </li>
                    <li>
                        We set limits on the number and size of photos, on how
                        many scans you can have waiting, and on how many you can
                        keep. We may change these limits, and processing times
                        depend on demand.
                    </li>
                    <li>
                        A scan used by one of your items can’t be deleted until
                        you remove it from that item.
                    </li>
                </List>
                <p>
                    See the{" "}
                    <Link href="/help/3d-scan" className="link">
                        3D scanning FAQ
                    </Link>{" "}
                    for tips on getting a good result.
                </p>
            </>
        ),
    },
    {
        id: "stalls",
        title: "Stores, stalls and listings",
        body: (
            <>
                <p>
                    You can create stores, add items to them, and claim a stall
                    in the mall to put a store’s items on display.
                </p>
                <List>
                    <li>
                        A stall is a shared space, not property. Each stall has
                        one holder at a time and each player can hold one stall.
                    </li>
                    <li>
                        Your stall is released when you give it up or when you
                        leave the mall for more than a short grace period. Items
                        on display go back to your inventory, and your store
                        remembers its layout for next time.
                    </li>
                    <li>
                        We may move, reset or release stalls, or remove items
                        from display, for example to fix problems, change the
                        mall, or enforce these terms.
                    </li>
                    <li>
                        Listings must describe a real item honestly. Names,
                        descriptions, photos, models and prices must not be
                        misleading.
                    </li>
                </List>
            </>
        ),
    },
    {
        id: "buying-selling",
        title: "Buying and selling",
        body: (
            <>
                <p>
                    ThriftWalk is a place to show and discover items. We don’t
                    process payments, hold money, ship items or charge fees for
                    selling today.
                </p>
                <p>
                    An item can show a price and link to a listing on another
                    website. Any sale happens on that site, between the buyer
                    and the seller, under that site’s terms. We aren’t a party
                    to the sale and we don’t check items, prices, sellers or the
                    sites they link to. Prices shown in ThriftWalk may be out of
                    date: the linked listing is what counts.
                </p>
                <p>
                    Sellers are responsible for their listings, for following
                    the law (including tax and consumer law), and for honoring
                    the sales they make.
                </p>
            </>
        ),
    },
    {
        id: "chat",
        title: "Chat and conduct",
        body: (
            <>
                <p>
                    Messages you send in the mall chat go to everyone in the
                    mall at the time. We don’t store chat history. Messages pass
                    through an automatic filter that masks some words, and
                    sending is rate-limited. The filter won’t catch everything,
                    so you may still see things you don’t like: you can mute
                    other players on your own screen.
                </p>
                <p>
                    In the mall, in chat and anywhere else on ThriftWalk, don’t:
                </p>
                <List>
                    <li>
                        harass, threaten, bully or impersonate anyone, or post
                        hate speech;
                    </li>
                    <li>
                        share sexual content, graphic violence, or anything
                        involving minors that is sexual or harmful;
                    </li>
                    <li>
                        share other people’s personal information without their
                        permission;
                    </li>
                    <li>spam, advertise unrelated products or run scams;</li>
                    <li>
                        use names, store names or item names that break these
                        rules.
                    </li>
                </List>
            </>
        ),
    },
    {
        id: "prohibited",
        title: "Prohibited items and content",
        body: (
            <>
                <p>Don’t upload, list or link to:</p>
                <List>
                    <li>
                        items that are illegal to sell or own where you or the
                        buyer are, including weapons, drugs, stolen goods and
                        recalled products;
                    </li>
                    <li>
                        counterfeits, or anything that infringes someone else’s
                        copyright, trademark or other rights;
                    </li>
                    <li>
                        adult content, or content that is hateful, violent or
                        exploitative;
                    </li>
                    <li>
                        links to malware, phishing or sites that try to trick
                        people.
                    </li>
                </List>
                <p>
                    We may remove anything that breaks these rules, with or
                    without notice.
                </p>
            </>
        ),
    },
    {
        id: "acceptable-use",
        title: "Acceptable use",
        body: (
            <>
                <p>Please don’t:</p>
                <List>
                    <li>
                        cheat, exploit bugs, or use bots, scripts or modified
                        clients in the mall;
                    </li>
                    <li>
                        get around approval codes, rate limits, upload limits,
                        stall rules or other restrictions;
                    </li>
                    <li>
                        overload, probe or attack the website, game server or
                        scanning service;
                    </li>
                    <li>
                        scrape or bulk-download content, including other users’
                        3D models;
                    </li>
                    <li>
                        reverse engineer the Service, except where the law
                        allows it.
                    </li>
                </List>
                <p>
                    If you find a bug or security problem, please tell us at{" "}
                    {CONTACT_EMAIL} instead of using it.
                </p>
            </>
        ),
    },
    {
        id: "third-parties",
        title: "Third-party services and links",
        body: (
            <p>
                The Service relies on other companies, for example to sign you
                in with Google, send password reset emails, and process 3D
                scans. It also links to other websites, including sellers’
                listings. We don’t control those services or sites and aren’t
                responsible for them. Your use of them is covered by their own
                terms and privacy policies.
            </p>
        ),
    },
    {
        id: "our-ip",
        title: "Our intellectual property",
        body: (
            <p>
                ThriftWalk, its logo, the mall, the game, and the website’s
                design and software belong to {ENTITY} or our licensors. We give
                you a personal, non-transferable, revocable permission to use
                them through the Service while you follow these terms. If you
                send us feedback or ideas, we may use them without owing you
                anything.
            </p>
        ),
    },
    {
        id: "termination",
        title: "Suspension and ending your account",
        body: (
            <>
                <p>
                    You can stop using ThriftWalk at any time. To delete your
                    account and content, email {CONTACT_EMAIL}. Deleting your
                    account removes your stores, items, scans, uploads and
                    wishlist.
                </p>
                <p>
                    We may remove content, release your stall, remove you from
                    the mall, or suspend or close your account if you break
                    these terms, if we have to by law, or to protect other users
                    or the Service. Where it’s reasonable, we’ll tell you why.
                    Sections that by their nature should survive (such as the
                    license for backups, disclaimers, limits on liability and
                    governing law) continue after your account ends.
                </p>
            </>
        ),
    },
    {
        id: "changes",
        title: "Changes to the Service and these terms",
        body: (
            <>
                <p>
                    ThriftWalk is in early development. Features, limits and the
                    mall itself will change, and some may be removed. We may
                    reset game data such as stall claims and item placements
                    when the mall changes.
                </p>
                <p>
                    We may update these terms. When we make a material change
                    we’ll update the date at the top and, where we can, tell you
                    on the website or by email before it takes effect. If you
                    keep using the Service after that, you accept the new terms.
                </p>
            </>
        ),
    },
    {
        id: "disclaimers",
        title: "Disclaimers",
        body: (
            <p>
                The Service is provided “as is” and “as available”. To the
                extent the law allows, we make no warranties of any kind,
                including that the Service will be uninterrupted, secure or
                error-free, that 3D models will be accurate, or that content and
                listings from other users are accurate, safe or legal. Some
                places don’t allow these exclusions, so some may not apply to
                you.
            </p>
        ),
    },
    {
        id: "liability",
        title: "Limitation of liability",
        body: (
            <p>
                To the extent the law allows, {ENTITY} won’t be liable for any
                indirect, incidental, special, consequential or punitive
                damages, or for lost profits, data or goodwill, or for any
                purchase or dealing between users or with third-party sites. Our
                total liability for any claim about the Service is limited to
                the greater of the amount you paid us in the 12 months before
                the claim, or <Placeholder>LIABILITY CAP AMOUNT</Placeholder>.
                Nothing in these terms limits liability that can’t be limited by
                law.
            </p>
        ),
    },
    {
        id: "indemnity",
        title: "Indemnity",
        body: (
            <p>
                If someone brings a claim against us because of your content,
                your listings or sales, or your breach of these terms, you agree
                to cover our reasonable costs and losses from that claim, to the
                extent the law allows.
            </p>
        ),
    },
    {
        id: "law",
        title: "Governing law and disputes",
        body: (
            <p>
                These terms are governed by the laws of {JURISDICTION}, without
                regard to conflict-of-law rules. Disputes will be handled by the
                courts of {JURISDICTION}, unless the law where you live gives
                you the right to bring them elsewhere. Please contact us first:
                most problems can be sorted out informally.
            </p>
        ),
    },
    {
        id: "contact",
        title: "Contact us",
        body: (
            <p>
                Questions about these terms, reports of content that breaks
                them, or copyright complaints: email {CONTACT_EMAIL}. Postal
                address: <Placeholder>POSTAL ADDRESS</Placeholder>.
            </p>
        ),
    },
];

export default function Terms() {
    return (
        <main>
            <section className="border-b-2 border-base-content bg-base-200 py-12 lg:py-16">
                <div className="mx-auto max-w-6xl px-6">
                    <h1 className="font-display text-4xl font-extrabold tracking-tight sm:text-5xl lg:text-6xl">
                        Terms of service
                    </h1>
                    <p className="mt-3 opacity-80">
                        Last updated{" "}
                        <time dateTime={LAST_UPDATED.iso}>
                            {LAST_UPDATED.label}
                        </time>
                    </p>
                    <div
                        role="note"
                        className="mt-6 max-w-2xl rounded-box border-2 border-base-content bg-warning p-4 text-warning-content sm:p-5"
                    >
                        <p className="font-display text-lg font-extrabold">
                            Draft — not yet reviewed by a lawyer
                        </p>
                        <p className="mt-1">
                            These terms are a working draft. They may change
                            before ThriftWalk launches, and highlighted parts in
                            brackets still need to be filled in.
                        </p>
                    </div>
                </div>
            </section>

            <div className="mx-auto grid max-w-6xl gap-10 px-6 py-12 lg:grid-cols-[15rem_minmax(0,1fr)] lg:gap-16 lg:py-16">
                <nav
                    aria-labelledby="terms-contents"
                    className="h-fit rounded-box border-2 border-base-content bg-base-100 p-5 lg:sticky lg:top-24"
                >
                    <h2
                        id="terms-contents"
                        className="font-display text-lg font-extrabold"
                    >
                        Contents
                    </h2>
                    <ol className="mt-3 list-decimal space-y-1.5 pl-5 text-sm marker:opacity-60">
                        {sections.map((s) => (
                            <li key={s.id}>
                                <a
                                    href={`#${s.id}`}
                                    className="link link-hover opacity-80 hover:opacity-100"
                                >
                                    {s.title}
                                </a>
                            </li>
                        ))}
                    </ol>
                </nav>

                <article className="max-w-prose">
                    {sections.map((s, i) => (
                        <section
                            key={s.id}
                            id={s.id}
                            aria-labelledby={`${s.id}-heading`}
                            className="scroll-mt-24 border-base-content/20 border-b py-8 first:pt-0 last:border-b-0"
                        >
                            <h2
                                id={`${s.id}-heading`}
                                className="font-display text-2xl font-extrabold tracking-tight sm:text-3xl"
                            >
                                <span className="mr-2 opacity-50">
                                    {i + 1}.
                                </span>
                                {s.title}
                            </h2>
                            <div className="mt-4 space-y-4 leading-relaxed opacity-90">
                                {s.body}
                            </div>
                        </section>
                    ))}
                </article>
            </div>
        </main>
    );
}
