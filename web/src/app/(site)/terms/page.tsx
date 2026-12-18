import type { Metadata } from "next";
import Link from "next/link";

import {
    ContactList,
    ContactVia,
    LegalPage,
    type LegalSection,
    LINK,
    List,
} from "@/components/legal/legal-page";
import { getSiteConfig, type SiteConfig } from "@/lib/site-config";

export const metadata: Metadata = {
    title: "Terms of service",
    description:
        "The rules for using ThriftWalk: accounts, 3D scans, stalls, listings, tokens, the casino and chat in the mall.",
};

const LAST_UPDATED = { iso: "2026-12-18", label: "December 18, 2026" };

function sections(config: SiteConfig): LegalSection[] {
    const contact = <ContactVia config={config} />;
    return [
        {
            id: "agreement",
            title: "Agreeing to these terms",
            body: (
                <>
                    <p>
                        ThriftWalk is a virtual shopping mall run by the
                        ThriftWalk team (“we”, “us”). We are a project team, not
                        a company. ThriftWalk includes this website, the 3D
                        scanning service, and the multiplayer mall you play in
                        your browser at{" "}
                        <Link href="/play" className={LINK}>
                            /play
                        </Link>{" "}
                        (together, the “Service”).
                    </p>
                    <p>
                        By creating an account or using the Service you agree to
                        these terms. If you don’t agree, please don’t use the
                        Service. Our{" "}
                        <Link href="/privacy" className={LINK}>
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
                <>
                    <p>
                        You must be at least <strong>18 years old</strong> to
                        create an account or use the Service, and old enough to
                        agree to these terms where you live. If you use the
                        Service on behalf of a business, you confirm you’re
                        allowed to accept these terms for it.
                    </p>
                    <p>
                        If we learn that an account belongs to someone under 18,
                        we may close it and delete its information.
                    </p>
                </>
            ),
        },
        {
            id: "accounts",
            title: "Accounts and approval",
            body: (
                <>
                    <p>
                        ThriftWalk is for members only. You can sign up with an
                        email address and password, or with Google where that
                        option is offered. New accounts start locked: you unlock
                        yours by entering a six-digit approval code. Each code
                        approves one account. Don’t sell, publish or share codes
                        you were given for someone else.
                    </p>
                    <List>
                        <li>
                            Give accurate information and keep your password
                            safe. You’re responsible for what happens under your
                            account.
                        </li>
                        <li>
                            One person per account. Don’t use someone else’s
                            account or pretend to be someone you’re not.
                        </li>
                        <li>
                            Other members can see your display name: it appears
                            above your character, next to your chat messages,
                            and on the leaderboards.
                        </li>
                        <li>
                            Tell us {contact} if you think someone else has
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
                        “Your content” means what you add to ThriftWalk: photos
                        you upload, 3D models made from them, store names, item
                        names, descriptions, prices and listing links, your
                        profile, and chat messages.
                    </p>
                    <p>
                        You keep ownership of your content. You give us a
                        worldwide, non-exclusive, royalty-free license to host,
                        store, copy, process, resize, convert and display it,
                        only as needed to run, improve and promote the Service.
                        That includes turning your photos into 3D models (which
                        may run on cloud computers operated by our service
                        providers) and showing your stores and items to other
                        signed-in members on the website and in the mall. The
                        license ends when you delete the content or your account
                        is deleted, except for copies in backups, which last
                        only as long as those backups are kept.
                    </p>
                    <p>
                        You promise that you have the rights to everything you
                        upload, and that it doesn’t break these terms or the
                        law.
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
                        You can upload 3 to 20 photos of an item and we’ll try
                        to turn them into a 3D model. A few things to know:
                    </p>
                    <List>
                        <li>
                            Only photograph items you own or have permission to
                            photograph. Keep people, faces, documents and other
                            private information out of the shot.
                        </li>
                        <li>
                            Models are made automatically. They can be
                            inaccurate, incomplete or fail entirely, and a model
                            may not show the true size, color or condition of an
                            item.
                        </li>
                        <li>
                            We set limits on the number and size of photos, on
                            how many scans you can have waiting, and on how many
                            you can keep. We may change these limits, and
                            processing times depend on demand.
                        </li>
                        <li>
                            A scan used by one of your items can’t be deleted
                            until you remove it from that item.
                        </li>
                    </List>
                    <p>
                        See the{" "}
                        <Link href="/help/3d-scan" className={LINK}>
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
                        You can create stores, add items to them, and claim one
                        of the mall’s ten stalls to put a store’s items on
                        display.
                    </p>
                    <List>
                        <li>
                            A stall is a shared space, not property. Each stall
                            has one holder at a time and each player can hold
                            one stall.
                        </li>
                        <li>
                            Your stall is released when you give it up or when
                            you’ve been out of the mall for longer than a short
                            grace period (two minutes today). Items on display
                            go back to your inventory, and your store remembers
                            its layout for next time.
                        </li>
                        <li>
                            We may move, reset or release stalls, or remove
                            items from display, for example to fix problems,
                            change the mall, or enforce these terms.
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
                        ThriftWalk is a place to show and discover items. We
                        don’t process payments, hold money, ship items or charge
                        fees for selling.
                    </p>
                    <p>
                        An item can show a price and link to a listing on
                        another website. Any sale happens on that site, between
                        the buyer and the seller, under that site’s terms. We
                        aren’t a party to the sale and we don’t check items,
                        prices, sellers or the sites they link to. Prices shown
                        in ThriftWalk may be out of date: the linked listing is
                        what counts.
                    </p>
                    <p>
                        Sellers are responsible for their listings, for
                        following the law (including tax and consumer law), and
                        for honoring the sales they make.
                    </p>
                </>
            ),
        },
        {
            id: "tokens",
            title: "Tokens and the casino",
            body: (
                <>
                    <p>
                        The mall has a casino with slot machines, roulette,
                        blackjack, baccarat and poker. These are simulated games
                        played only with tokens. You get 10 free tokens the
                        first time you enter the mall each day.
                    </p>
                    <List>
                        <li>
                            <strong>Tokens have no cash value.</strong> They
                            can’t be bought, sold, cashed out or given to
                            another player, and nothing won in the casino can be
                            exchanged for money, goods or anything outside the
                            game.
                        </li>
                        <li>
                            The game server decides every result. At the poker
                            table, the tokens you win from other players are
                            tokens they lost. If you sit alone, you play the
                            house’s player, called House, until someone else
                            sits down. The house keeps a small share (a rake) of
                            every pot that reaches the flop: 1 chip in 20, and 3
                            chips at most.
                        </li>
                        <li>
                            Tokens are a feature of the game, not property or an
                            account balance. We may change how tokens and the
                            casino work, correct balances after a bug or an
                            outage, or reset or remove tokens.
                        </li>
                        <li>
                            Don’t use bots, scripts, extra accounts or bugs to
                            get tokens or to win.
                        </li>
                    </List>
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
                        mall at the time. We don’t store chat history. Messages
                        pass through an automatic filter that masks some words,
                        and sending is rate-limited. The filter won’t catch
                        everything, so you may still see things you don’t like:
                        you can mute other players on your own screen.
                    </p>
                    <p>
                        In the mall, in chat and anywhere else on ThriftWalk,
                        don’t:
                    </p>
                    <List>
                        <li>
                            harass, threaten, bully or impersonate anyone, or
                            post hate speech;
                        </li>
                        <li>
                            share sexual content, graphic violence, or anything
                            involving minors that is sexual or harmful;
                        </li>
                        <li>
                            share other people’s personal information without
                            their permission;
                        </li>
                        <li>
                            spam, advertise unrelated products or run scams;
                        </li>
                        <li>
                            use names, store names or item names that break
                            these rules.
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
                            items that are illegal to sell or own where you or
                            the buyer are, including weapons, drugs, stolen
                            goods and recalled products;
                        </li>
                        <li>
                            counterfeits, or anything that infringes someone
                            else’s copyright, trademark or other rights;
                        </li>
                        <li>
                            adult content, or content that is hateful, violent
                            or exploitative;
                        </li>
                        <li>
                            links to malware, phishing or sites that try to
                            trick people.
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
                            cheat, exploit bugs, or use bots, scripts or
                            modified clients in the mall or the casino;
                        </li>
                        <li>
                            get around approval codes, rate limits, upload
                            limits, stall rules or other restrictions;
                        </li>
                        <li>
                            overload, probe or attack the website, game server
                            or scanning service;
                        </li>
                        <li>
                            scrape or bulk-download content, including other
                            members’ 3D models;
                        </li>
                        <li>
                            reverse engineer the Service, except where the law
                            allows it.
                        </li>
                    </List>
                    <p>
                        If you find a bug or security problem, please tell us{" "}
                        {contact} instead of using it.
                    </p>
                </>
            ),
        },
        {
            id: "third-parties",
            title: "Third-party services and links",
            body: (
                <p>
                    The Service relies on other companies, for example to host
                    it, sign you in with Google, send password reset emails, and
                    process 3D scans. It also links to other websites, including
                    sellers’ listings. We don’t control those services or sites
                    and aren’t responsible for them. Your use of them is covered
                    by their own terms and privacy policies.
                </p>
            ),
        },
        {
            id: "our-ip",
            title: "Our intellectual property",
            body: (
                <p>
                    ThriftWalk, its logo, the mall, the game, and the website’s
                    design and software belong to the ThriftWalk team or our
                    licensors. We give you a personal, non-transferable,
                    revocable permission to use them through the Service while
                    you follow these terms. If you send us feedback or ideas, we
                    may use them without owing you anything.
                </p>
            ),
        },
        {
            id: "termination",
            title: "Suspension and ending your account",
            body: (
                <>
                    <p>
                        You can stop using ThriftWalk at any time. There is no
                        button to delete your account yet: to have your account
                        and content deleted, contact us {contact}. Deleting your
                        account removes your profile, stores, items, photos,
                        scans, wishlist and tokens.
                    </p>
                    <p>
                        We may remove content, release your stall, remove you
                        from the mall, or suspend or close your account if you
                        break these terms, if we have to by law, or to protect
                        other members or the Service. Where it’s reasonable,
                        we’ll tell you why. Sections that by their nature should
                        survive (such as the license for backups, disclaimers,
                        limits on liability and governing law) continue after
                        your account ends.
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
                        ThriftWalk is in early development. Features, limits and
                        the mall itself will change, and some may be removed. We
                        may reset game data such as stall claims, item
                        placements and tokens when the mall changes.
                    </p>
                    <p>
                        We may update these terms. When we make a material
                        change we’ll update the date at the top of this page and
                        post a notice on the site before it takes effect, and we
                        may also email you. If you keep using the Service after
                        that, you accept the new terms.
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
                    error-free, that 3D models will be accurate, or that content
                    and listings from other members are accurate, safe or legal.
                    Some places don’t allow these exclusions, so some may not
                    apply to you.
                </p>
            ),
        },
        {
            id: "liability",
            title: "Limitation of liability",
            body: (
                <p>
                    To the extent the law allows, the ThriftWalk team won’t be
                    liable for any indirect, incidental, special, consequential
                    or punitive damages, or for lost profits, data or goodwill,
                    or for any purchase or dealing between members or with
                    third-party sites. Our total liability for any claim about
                    the Service is limited to the greater of the amount you paid
                    us in the 12 months before the claim, or US$100. Nothing in
                    these terms limits liability that can’t be limited by law.
                </p>
            ),
        },
        {
            id: "indemnity",
            title: "Indemnity",
            body: (
                <p>
                    If someone brings a claim against us because of your
                    content, your listings or sales, or your breach of these
                    terms, you agree to cover our reasonable costs and losses
                    from that claim, to the extent the law allows.
                </p>
            ),
        },
        {
            id: "law",
            title: "Governing law and disputes",
            body: (
                <p>
                    These terms are governed by the laws of the United States,
                    without regard to conflict-of-law rules. Disputes will be
                    handled by a court with jurisdiction in the United States,
                    unless the law where you live gives you the right to bring
                    them elsewhere. Please contact us first: most problems can
                    be sorted out informally.
                </p>
            ),
        },
        {
            id: "contact",
            title: "Contact us",
            body: (
                <>
                    <p>
                        Questions about these terms, reports of content that
                        breaks them, or copyright complaints: contact us{" "}
                        {contact}. For a report, include a link to or the name
                        of the store, item or player, and what the problem is.
                    </p>
                    <ContactList
                        config={config}
                        emailFor="reports, copyright complaints and account requests"
                    />
                </>
            ),
        },
    ];
}

export default async function Terms() {
    const config = await getSiteConfig();
    return (
        <LegalPage
            eyebrow="House rules"
            title="Terms of service"
            lead="The rules for using ThriftWalk: your account, your scans and stalls, buying and selling, tokens and the casino, and how to behave in the mall."
            updated={LAST_UPDATED}
            draftNote="These terms describe how ThriftWalk works today. They may change after legal review; if they do, we’ll update the date above and post a notice on the site."
            summary={[
                <>
                    ThriftWalk is for members aged <strong>18 or older</strong>{" "}
                    with an approved account.
                </>,
                <>
                    You keep ownership of your photos, scans and listings. We
                    use them only to run, improve and promote the Service.
                </>,
                <>
                    Sales happen on the seller’s own site. We don’t take
                    payments, ship items or charge fees.
                </>,
                <>
                    Casino tokens are free play money with{" "}
                    <strong>no cash value</strong>. They can’t be bought or
                    cashed out.
                </>,
                <>
                    Be honest in listings and decent in chat. We can remove
                    content or close accounts that break these rules.
                </>,
            ]}
            summaryNote="This summary is here to help. The full terms below are what apply."
            sections={sections(config)}
        />
    );
}
