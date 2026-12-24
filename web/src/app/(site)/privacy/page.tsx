import type { Metadata } from "next";
import Link from "next/link";
import type { ReactNode } from "react";

import {
    ContactList,
    ContactVia,
    H3,
    LegalPage,
    type LegalSection,
    LINK,
    List,
} from "@/components/legal/legal-page";
import { getSiteConfig, type SiteConfig } from "@/lib/site-config";

export const metadata: Metadata = {
    title: "Privacy policy",
    description:
        "What ThriftWalk collects when you sign up, scan items, run a stall, play in the casino and chat in the mall, and what we do with it.",
};

const LAST_UPDATED = { iso: "2026-12-22", label: "December 22, 2026" };

function retention(contact: ReactNode): { what: string; how: ReactNode }[] {
    return [
        {
            what: "Scan photos",
            how: "Deleted once the 3D model is finished. If a scan fails, its photos may be kept with the failed scan, so the problem can be looked into, until you delete the scan.",
        },
        {
            what: "3D models, stores, items and item photos",
            how: "Kept until you delete them, or until your account is deleted.",
        },
        {
            what: "Sessions (IP address, browser details)",
            how: "Until you sign out or the session expires, by default 7 days after your last visit.",
        },
        {
            what: "Stall claims",
            how: "Until you give the stall up or leave the mall. The arrangement of your items is kept so it can be restored next time.",
        },
        {
            what: "Tokens and casino bets",
            how: "Your balance and its history are kept while your account exists. An open bet is kept only until it is settled.",
        },
        {
            what: "Chat messages",
            how: "Not stored on our servers. Your browser keeps the last 50 lines until you leave the mall.",
        },
        {
            what: "Mailing list",
            how: "Until you ask us to remove it. If you unsubscribe, or the account with that email address is deleted, the address stays on file marked as unsubscribed, so it isn’t emailed again or added back by someone else; ask us if you want it removed completely.",
        },
        {
            what: "Account and profile",
            how: (
                <>
                    Until your account is deleted. There is no self-service
                    deletion yet: contact us {contact} and we’ll delete it. We
                    take backups when we maintain or upgrade the service and
                    keep them privately, so a deleted account can remain in an
                    older backup until that backup is deleted. We use backups
                    only to restore the service after a problem.
                </>
            ),
        },
        {
            what: "Server logs",
            how: "For as long as needed to run, secure and fix the service. They record what our services do, not the pages you visit.",
        },
    ];
}

function sections(config: SiteConfig): LegalSection[] {
    const contact = <ContactVia config={config} />;
    return [
        {
            id: "who-we-are",
            title: "Who we are",
            body: (
                <p>
                    ThriftWalk is run by the ThriftWalk team (“we”, “us”), a
                    project team rather than a company. We decide how the
                    information described here is used, and we’re responsible
                    for it. We don’t publish a postal address: you can reach us{" "}
                    {contact}.
                </p>
            ),
        },
        {
            id: "what-we-collect",
            title: "What we collect",
            body: (
                <>
                    <H3>Your account</H3>
                    <List>
                        <li>
                            Your <strong>name</strong> and{" "}
                            <strong>email address</strong>, which you give us
                            when you sign up.
                        </li>
                        <li>
                            Your <strong>password</strong>, stored only as a
                            one-way hash. We never store or see it in plain
                            text.
                        </li>
                        <li>
                            Whether your email is verified, whether your account
                            has been approved (ThriftWalk is invite-only, using
                            single-use approval codes), your role (member or
                            admin), and when the account was created and last
                            changed.
                        </li>
                        <li>
                            If you sign in with Google: the name, email address
                            and profile picture link Google shares with us, the
                            identifier Google gives us for your account, and the
                            access tokens it issues. We do not receive your
                            Google password.
                        </li>
                    </List>

                    <H3>Your profile</H3>
                    <p>
                        A short bio, and optionally a link to a profile picture
                        hosted elsewhere on the web. We store the link, not the
                        picture.
                    </p>

                    <H3>Stores, items and wishlist</H3>
                    <List>
                        <li>
                            The stores you create and the items in them: name,
                            description, price, an optional link to the item on
                            another site, a photo and a 3D model.
                        </li>
                        <li>
                            Where your items are displayed in the mall, which
                            stall you have claimed, and how your stall was
                            arranged when you last gave it up.
                        </li>
                        <li>The items you save to your wishlist.</li>
                    </List>

                    <H3>Item photos</H3>
                    <p>
                        Photos you add to items are converted to WebP and
                        resized for thumbnails. The conversion removes
                        information cameras embed in photos, such as the camera
                        model and GPS location.
                    </p>

                    <H3>3D scan photos and models</H3>
                    <p>
                        To make a 3D model, you upload 3 to 20 photos of an item
                        and give the scan a name. Scan photos are kept exactly
                        as you uploaded them until processing is done, so{" "}
                        <strong>
                            any location or camera information embedded in them
                            is kept too
                        </strong>{" "}
                        during that time. Turn off location tagging in your
                        camera if that concerns you. We also store the scan’s
                        status and progress, any error message, and the finished
                        3D model (a .glb file). The photos are deleted once the
                        model is finished; see{" "}
                        <a href="#retention" className={LINK}>
                            How long we keep it
                        </a>
                        .
                    </p>

                    <H3>Tokens and the casino</H3>
                    <p>
                        Your token balance, your lifetime total, and a record of
                        every change to your balance: the daily free tokens,
                        each casino bet, win and refund, and when it happened.
                        While a casino bet is in play we also keep a note of it,
                        so the tokens can be returned if the game server stops
                        in the middle of a round.
                    </p>

                    <H3>Sign-in and security data</H3>
                    <p>
                        Each time you sign in we create a session that records
                        your <strong>IP address</strong>, your{" "}
                        <strong>browser’s user agent</strong> (the browser and
                        device type it reports), and when the session expires.
                        We also keep short-lived counters, some keyed by your IP
                        address, to limit how often requests can be made, and
                        single-use tickets that let you into the mall.
                    </p>

                    <H3>Server logs</H3>
                    <p>
                        Our services log technical events, such as scan jobs
                        starting, finishing or failing, and errors, so we can
                        keep ThriftWalk running. Our web server is not set up to
                        keep a log of every request, so we don’t keep a record
                        of the pages you visit. Your IP address is stored with
                        your sign-in session, as described above. Our hosting
                        provider may keep its own records of network traffic.
                    </p>

                    <H3>Email updates</H3>
                    <p>
                        If you join the mailing list with the “Join the market”
                        form in the site footer, we store the email address you
                        enter, which account added it, when it was added, when
                        we sent its welcome email, a code that makes the
                        unsubscribe link in our emails work, and when you
                        unsubscribe. Only ThriftWalk admins can see the list.
                        When an address joins, we send it one welcome email
                        straight away; it is sent only once per address, even if
                        the address joins again. If an address that unsubscribed
                        asks to rejoin, we email it a link to confirm first.
                        Otherwise we use the list only to send product updates
                        about ThriftWalk. Every email we send has an unsubscribe
                        link, and you can also ask us to remove you {contact}.
                    </p>
                </>
            ),
        },
        {
            id: "in-the-mall",
            title: "In the mall: movement and chat",
            body: (
                <List>
                    <li>
                        While you are in the mall, your{" "}
                        <strong>display name</strong> and your avatar’s position
                        and movement are shared in real time with the other
                        players there.
                    </li>
                    <li>
                        <strong>Chat messages</strong> go through our game
                        server, which tidies them up, masks offensive words,
                        limits how fast one person can send messages, and passes
                        them on to everyone in the mall at that moment.{" "}
                        <strong>We do not store chat messages.</strong> Anyone
                        in the mall can read them, though, and could copy them.
                    </li>
                    <li>
                        Each speaker comes with a code that lets other players
                        mute them. The code is derived from your account but
                        cannot be turned back into it. Mutes are kept only in
                        the muting player’s browser and are forgotten when they
                        sign out or reload the page.
                    </li>
                    <li>
                        In the casino, the chips you put on a table and the
                        cards dealt face up there can be seen by everyone in the
                        room.
                    </li>
                </List>
            ),
        },
        {
            id: "cookies",
            title: "Cookies and browser storage",
            body: (
                <>
                    <List>
                        <li>
                            <strong>Sign-in cookies.</strong> A session cookie
                            keeps you signed in. Our sign-in system may also set
                            a cookie that remembers whether you chose to stay
                            signed in, and a short-lived one while you sign in
                            with Google. They are needed for the site to work.
                        </li>
                        <li>
                            <strong>Day or night look.</strong> If you switch
                            the site between its day and night themes, your
                            choice is saved in your browser’s local storage
                            (under <code className="font-sign">tw-theme</code>)
                            so the site remembers it. It stays on your device.
                        </li>
                        <li>
                            <strong>Game settings.</strong> The game saves your
                            graphics quality setting in your browser’s storage
                            on your device.
                        </li>
                    </List>
                    <p>
                        We do not use advertising or analytics cookies, tracking
                        pixels, or third-party analytics. The site’s fonts are
                        served from our own servers.
                    </p>
                </>
            ),
        },
        {
            id: "how-we-use",
            title: "How we use your information",
            body: (
                <>
                    <List>
                        <li>
                            To run your account: sign you in, keep you signed
                            in, and reset your password when you ask.
                        </li>
                        <li>
                            To turn your photos into 3D models and show your
                            items, stores and stall to other members.
                        </li>
                        <li>
                            To run the shared mall, its chat, the daily tokens
                            and the casino.
                        </li>
                        <li>
                            To keep ThriftWalk secure: approve new members,
                            limit abuse, and investigate problems.
                        </li>
                        <li>
                            To send product updates, only if you joined the
                            mailing list.
                        </li>
                    </List>
                    <p>
                        We do not sell your personal information, and we do not
                        use it for advertising.
                    </p>
                    <p>
                        Where data protection law asks for a legal basis, such
                        as in the EU or the UK, we rely on performing our
                        agreement with you (our{" "}
                        <Link href="/terms" className={LINK}>
                            Terms of service
                        </Link>
                        ) to run your account, your stores and the mall; on our
                        legitimate interest in running, securing and improving
                        the service; and on your consent for the mailing list,
                        which you can withdraw at any time by unsubscribing.
                    </p>
                </>
            ),
        },
        {
            id: "who-sees-what",
            title: "Who can see what",
            body: (
                <>
                    <p>
                        ThriftWalk is only open to signed-in, approved members.
                    </p>
                    <List>
                        <li>
                            <strong>Visible to other members:</strong> your
                            display name (above your character, next to your
                            chat messages and on the leaderboards), your store
                            names, the items in your stores, on display or not
                            (with their photos, 3D models, prices and links),
                            your avatar in the mall, anything you say in chat,
                            and what you play on a casino table. If you are
                            among the top players on the leaderboards, they also
                            show your level, how many 3D scans you have finished
                            and how many tokens you hold.
                        </li>
                        <li>
                            <strong>Private to you:</strong> your email address,
                            password, bio and profile picture link (shown only
                            on your own profile page), scan photos, and sign-in
                            sessions. Your wishlist is private too: the
                            leaderboards show only how many members saved an
                            item, not who.
                        </li>
                        <li>
                            <strong>ThriftWalk admins</strong> can see account
                            information as needed to approve members and run the
                            service.
                        </li>
                    </List>
                </>
            ),
        },
        {
            id: "service-providers",
            title: "Services we rely on",
            body: (
                <>
                    <p>
                        We share information with these services only so they
                        can do their part in running ThriftWalk:
                    </p>
                    <List>
                        <li>
                            <strong>Hosting:</strong> our hosting provider runs
                            the server that holds our database, uploaded photos
                            and 3D models.
                        </li>
                        <li>
                            <strong>3D processing:</strong> when cloud
                            processing is turned on, your scan photos are sent
                            to GPU servers run by Runpod, through links that
                            expire within 2 hours. The finished model comes back
                            to our servers.
                        </li>
                        <li>
                            <strong>Email delivery:</strong> for a password
                            reset, your name, email address and a reset link are
                            sent to our email delivery provider so it can email
                            you. When an address joins the mailing list, the
                            address and its welcome email, with the unsubscribe
                            link, go to the same provider. So do the address and
                            the link to confirm when it asks to rejoin.
                        </li>
                        <li>
                            <strong>Google:</strong> only if you choose to sign
                            in with Google.
                        </li>
                        <li>
                            <strong>Profile picture hosts:</strong> if you link
                            a profile picture, it is loaded from the site that
                            hosts it, which can see the request.
                        </li>
                    </List>
                    <p>
                        We may also disclose information if the law requires it,
                        or to protect our members and the service.
                    </p>
                </>
            ),
        },
        {
            id: "retention",
            title: "How long we keep it",
            body: (
                <dl className="overflow-hidden rounded-box border-2 border-base-content">
                    {retention(contact).map((r, i) => (
                        <div
                            key={r.what}
                            className={`grid gap-1 px-5 py-4 sm:grid-cols-[13rem_minmax(0,1fr)] sm:gap-6 ${
                                i % 2 ? "bg-base-200" : "bg-base-100"
                            } ${i > 0 ? "border-base-content/20 border-t-2" : ""}`}
                        >
                            <dt className="font-semibold">{r.what}</dt>
                            <dd className="text-base leading-relaxed">
                                {r.how}
                            </dd>
                        </div>
                    ))}
                </dl>
            ),
        },
        {
            id: "your-choices",
            title: "Your choices and rights",
            body: (
                <>
                    <List>
                        <li>
                            Edit your name, bio and profile picture from{" "}
                            <Link href="/profile/edit" className={LINK}>
                                your profile
                            </Link>
                            .
                        </li>
                        <li>
                            Delete scans, items and stores from{" "}
                            <Link href="/my-store" className={LINK}>
                                My Stores
                            </Link>{" "}
                            and your profile, and give up your stall in the
                            mall.
                        </li>
                        <li>Mute other players in chat.</li>
                        <li>
                            Leave the mailing list with the unsubscribe link in
                            any email we send.
                        </li>
                        <li>
                            To get a copy of your information or delete your
                            account, contact us {contact}. There is no
                            self-service account deletion yet. Deleting an
                            account removes its profile, sessions, stores,
                            items, scans, photos, wishlist and tokens. Its own
                            email address is taken off the mailing list but kept
                            as unsubscribed, so it isn’t emailed again; ask us
                            if you want it removed completely.
                        </li>
                    </List>
                    <p>
                        Wherever you live, you can ask us to access, correct or
                        delete your information, or object to how we use it, by
                        contacting us {contact}. We answer within 30 days.
                        Before acting on a request, we may ask you to confirm
                        that you control the email address on the account.
                        Depending on where you live, you may also have the right
                        to complain to a data protection authority.
                    </p>
                </>
            ),
        },
        {
            id: "security",
            title: "Security",
            body: (
                <p>
                    Passwords are hashed, the site is served over HTTPS, sign-in
                    and other requests are rate-limited, and access rules let
                    you read only your own private data. No system is perfectly
                    secure, so please use a password you don’t use anywhere
                    else.
                </p>
            ),
        },
        {
            id: "children",
            title: "Children",
            body: (
                <p>
                    ThriftWalk is for adults: you must be 18 or older to use it.
                    We don’t knowingly collect information from anyone under 18.
                    If you believe someone under 18 has an account, contact us{" "}
                    {contact} and we will delete it.
                </p>
            ),
        },
        {
            id: "changes",
            title: "Changes to this policy",
            body: (
                <p>
                    We will update this page when our practices change and
                    change the date at the top. For significant changes we will
                    also post a notice on the site, and we may email members.
                </p>
            ),
        },
        {
            id: "contact",
            title: "Contact us",
            body: (
                <>
                    <p>
                        Questions about this policy or your information? Contact
                        us {contact}.
                    </p>
                    <ContactList
                        config={config}
                        emailFor="privacy requests and questions about your data"
                    />
                </>
            ),
        },
    ];
}

export default async function Privacy() {
    const config = await getSiteConfig();
    return (
        <LegalPage
            eyebrow="Your data"
            title="Privacy policy"
            lead="What ThriftWalk collects when you sign up, scan items, run a stall, play in the casino and chat in the mall, why we need it, and what control you have over it."
            updated={LAST_UPDATED}
            draftNote="This policy describes how ThriftWalk works today. It may change after legal review; if it does, we’ll update the date above and post a notice on the site."
            summary={[
                <>
                    We don’t sell your information, show ads, or use analytics
                    or tracking cookies.
                </>,
                <>Scan photos are deleted once your 3D model is finished.</>,
                <>
                    Chat is passed on live and <strong>never stored</strong> on
                    our servers.
                </>,
                <>
                    Other members see your display name, your stores and the
                    items in them, and what you say in chat. Your email address
                    stays private.
                </>,
                <>
                    You can ask to see, correct or delete your information at
                    any time, and we answer within 30 days.
                </>,
            ]}
            summaryNote="This summary is here to help. The full policy below is what applies."
            sections={sections(config)}
        />
    );
}
