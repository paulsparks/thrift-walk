import Link from "next/link";
import type { ReactNode } from "react";

export const metadata = {
    title: "Privacy Policy | ThriftWalk",
    description:
        "What ThriftWalk collects when you sign up, scan items, run a stall and chat in the mall, and what we do with it.",
};

const LAST_UPDATED = "2026-12-09";

const sections = [
    { id: "who-we-are", title: "Who we are" },
    { id: "what-we-collect", title: "What we collect" },
    { id: "in-the-mall", title: "In the mall: movement and chat" },
    { id: "cookies", title: "Cookies and browser storage" },
    { id: "how-we-use", title: "How we use your information" },
    { id: "who-sees-what", title: "Who can see what" },
    { id: "service-providers", title: "Services we rely on" },
    { id: "retention", title: "How long we keep it" },
    { id: "your-choices", title: "Your choices and rights" },
    { id: "security", title: "Security" },
    { id: "children", title: "Children" },
    { id: "changes", title: "Changes to this policy" },
    { id: "contact", title: "Contact us" },
];

const retention: { what: string; how: ReactNode }[] = [
    {
        what: "Scan photos",
        how: "Deleted as soon as the 3D model is finished. Photos from a failed scan are deleted with the scan, 7 days after it fails. Uploads that never finish are removed after 1 hour.",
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
        what: "Chat messages",
        how: "Not stored on our servers. Your browser keeps the last 50 lines until you leave the mall.",
    },
    {
        what: "Account and profile",
        how: (
            <>
                Until your account is deleted.{" "}
                <Todo>Retention after account deletion, including backups</Todo>
            </>
        ),
    },
    {
        what: "Server logs",
        how: <Todo>Log retention period</Todo>,
    },
];

/** Marks text the site owner still has to fill in. */
function Todo({ children }: { children: ReactNode }) {
    return (
        <mark className="rounded bg-warning px-1 font-semibold text-warning-content">
            [{children}]
        </mark>
    );
}

function Section({
    id,
    title,
    children,
}: {
    id: string;
    title: string;
    children: ReactNode;
}) {
    return (
        <section id={id} className="scroll-mt-24">
            <h2 className="font-display text-2xl font-extrabold tracking-tight sm:text-3xl">
                {title}
            </h2>
            <div className="mt-4 space-y-4">{children}</div>
        </section>
    );
}

function H3({ children }: { children: ReactNode }) {
    return (
        <h3 className="pt-2 font-display text-lg font-extrabold sm:text-xl">
            {children}
        </h3>
    );
}

function List({ children }: { children: ReactNode }) {
    return <ul className="list-disc space-y-2 pl-6">{children}</ul>;
}

export default function Privacy() {
    return (
        <main>
            <section className="border-b-2 border-base-content bg-base-200 py-12 lg:py-16">
                <div className="mx-auto max-w-3xl px-6">
                    <h1 className="font-display text-4xl font-extrabold tracking-tight sm:text-5xl">
                        Privacy policy
                    </h1>
                    <p className="mt-3 opacity-80">
                        Last updated:{" "}
                        <time dateTime={LAST_UPDATED}>{LAST_UPDATED}</time>
                    </p>
                    <div
                        role="note"
                        className="mt-6 rounded-box border-2 border-base-content bg-warning p-4 text-warning-content"
                    >
                        <p className="font-display font-extrabold">
                            Draft — not yet reviewed by a lawyer
                        </p>
                        <p className="mt-1 text-base">
                            This policy describes how ThriftWalk works today,
                            but it may change before it is final. Text in
                            brackets is still to be filled in.
                        </p>
                    </div>
                </div>
            </section>

            <div className="mx-auto max-w-3xl px-6 py-12 lg:py-16">
                <nav
                    aria-labelledby="toc-heading"
                    className="rounded-box border-2 border-base-content bg-base-100 p-6"
                >
                    <h2
                        id="toc-heading"
                        className="font-display text-lg font-extrabold"
                    >
                        On this page
                    </h2>
                    <ol className="mt-3 grid list-decimal gap-x-8 gap-y-1.5 pl-6 text-base sm:grid-cols-2">
                        {sections.map((s) => (
                            <li key={s.id}>
                                <a
                                    href={`#${s.id}`}
                                    className="link link-hover opacity-80"
                                >
                                    {s.title}
                                </a>
                            </li>
                        ))}
                    </ol>
                </nav>

                <div className="mt-12 space-y-12 leading-relaxed [&_p]:opacity-90 [&_li]:opacity-90">
                    <p className="text-xl">
                        ThriftWalk is a virtual thrift mall. You scan real items
                        into 3D models, set up a stall, and walk around a shared
                        mall with other collectors. This policy explains what
                        information that involves, why we need it, and what
                        control you have over it.
                    </p>

                    <Section id="who-we-are" title="Who we are">
                        <p>
                            ThriftWalk is operated by{" "}
                            <Todo>legal name of the operator</Todo>, located at{" "}
                            <Todo>postal address</Todo>. We are responsible for
                            the information described here. You can reach us at{" "}
                            <Todo>privacy contact email</Todo>.
                        </p>
                    </Section>

                    <Section id="what-we-collect" title="What we collect">
                        <H3>Your account</H3>
                        <List>
                            <li>
                                Your <strong>name</strong> and{" "}
                                <strong>email address</strong>, which you give
                                us when you sign up.
                            </li>
                            <li>
                                Your <strong>password</strong>, stored only as a
                                one-way hash. We never store or see it in plain
                                text.
                            </li>
                            <li>
                                Whether your email is verified, whether your
                                account has been approved (ThriftWalk is
                                currently invite-only, using single-use approval
                                codes), your role (member or admin), and when
                                the account was created and last changed.
                            </li>
                            <li>
                                If you sign in with Google, the identifier
                                Google gives us for your account and the access
                                tokens it issues. We do not receive your Google
                                password.
                            </li>
                        </List>

                        <H3>Your profile</H3>
                        <p>
                            A short bio, and optionally a link to a profile
                            picture hosted elsewhere on the web. We store the
                            link, not the picture.
                        </p>

                        <H3>Stores, items and wishlist</H3>
                        <List>
                            <li>
                                The stores you create and the items in them:
                                name, description, price, an optional link to
                                the item on another site, a photo and a 3D
                                model.
                            </li>
                            <li>
                                Where your items are displayed in the mall,
                                which stall you have claimed, and how your stall
                                was arranged when you last gave it up.
                            </li>
                            <li>The items you save to your wishlist.</li>
                        </List>

                        <H3>Item photos</H3>
                        <p>
                            Photos you add to items are converted to WebP and
                            resized for thumbnails. The conversion removes
                            information cameras embed in photos, such as the
                            camera model and GPS location.
                        </p>

                        <H3>3D scan photos and models</H3>
                        <p>
                            To make a 3D model, you upload 3 to 20 photos of an
                            item and give the scan a name. Scan photos are kept
                            exactly as you uploaded them until processing is
                            done, so{" "}
                            <strong>
                                any location or camera information embedded in
                                them is kept too
                            </strong>{" "}
                            during that time. Turn off location tagging in your
                            camera if that concerns you. We also store the
                            scan&rsquo;s status and progress, any error message,
                            and the finished 3D model (a .glb file). The photos
                            are deleted once the model is finished; see{" "}
                            <a href="#retention" className="link">
                                How long we keep it
                            </a>
                            .
                        </p>

                        <H3>Sign-in and security data</H3>
                        <p>
                            Each time you sign in we create a session that
                            records your <strong>IP address</strong>, your{" "}
                            <strong>browser&rsquo;s user agent</strong> (the
                            browser and device type it reports), and when the
                            session expires. We also keep short-lived records to
                            limit how often requests can be made, and single-use
                            tickets that let you into the mall.
                        </p>

                        <H3>Server logs</H3>
                        <p>
                            Our servers record technical events, such as scan
                            jobs starting and finishing, to keep the service
                            running.{" "}
                            <Todo>
                                Describe web server and hosting logs (whether
                                they record IP addresses or request URLs)
                            </Todo>
                        </p>

                        <H3>Email updates</H3>
                        <p>
                            The &ldquo;Join the market&rdquo; form in the site
                            footer does not currently send your email address
                            anywhere. If we start a mailing list, we will update
                            this policy first and say which provider we use.
                        </p>
                    </Section>

                    <Section
                        id="in-the-mall"
                        title="In the mall: movement and chat"
                    >
                        <List>
                            <li>
                                While you are in the mall, your{" "}
                                <strong>display name</strong> and your
                                avatar&rsquo;s position and movement are shared
                                in real time with the other players there.
                            </li>
                            <li>
                                <strong>Chat messages</strong> go through our
                                game server, which tidies them up, masks
                                offensive words, limits how fast one person can
                                send messages, and passes them on to everyone in
                                the mall at that moment.{" "}
                                <strong>We do not store chat messages.</strong>{" "}
                                Anyone in the mall can read them, though, and
                                could copy them.
                            </li>
                            <li>
                                Each speaker comes with a code that lets other
                                players mute them. The code is derived from your
                                account but cannot be turned back into it. Mutes
                                are kept only in the muting player&rsquo;s
                                browser and are forgotten when they sign out or
                                reload the page.
                            </li>
                        </List>
                    </Section>

                    <Section id="cookies" title="Cookies and browser storage">
                        <List>
                            <li>
                                <strong>Session cookie.</strong> Keeps you
                                signed in. It is required for the site to work.
                            </li>
                            <li>
                                <strong>Game settings.</strong> The game saves
                                your graphics settings in your browser&rsquo;s
                                storage on your device.
                            </li>
                        </List>
                        <p>
                            We do not use advertising or analytics cookies,
                            tracking pixels, or third-party analytics. The
                            site&rsquo;s fonts are served from our own servers.
                        </p>
                    </Section>

                    <Section
                        id="how-we-use"
                        title="How we use your information"
                    >
                        <List>
                            <li>
                                To run your account: sign you in, keep you
                                signed in, and reset your password when you ask.
                            </li>
                            <li>
                                To turn your photos into 3D models and show your
                                items, stores and stall to other players.
                            </li>
                            <li>To run the shared mall and its chat.</li>
                            <li>
                                To keep ThriftWalk secure: approve new members,
                                limit abuse, and investigate problems.
                            </li>
                        </List>
                        <p>
                            We do not sell your personal information, and we do
                            not use it for advertising.
                        </p>
                        <p>
                            <Todo>
                                Legal bases for processing, if serving users in
                                the EU or UK (for example, contract and
                                legitimate interests)
                            </Todo>
                        </p>
                    </Section>

                    <Section id="who-sees-what" title="Who can see what">
                        <p>
                            ThriftWalk is only open to signed-in, approved
                            members.
                        </p>
                        <List>
                            <li>
                                <strong>Visible to other members:</strong> your
                                display name, your store names, the items you
                                display or share (with their photos, 3D models,
                                prices and links), your avatar in the mall, and
                                anything you say in chat.
                            </li>
                            <li>
                                <strong>Private to you:</strong> your email
                                address, password, wishlist, scan photos, and
                                sign-in sessions.
                            </li>
                            <li>
                                <strong>ThriftWalk admins</strong> can see
                                account information as needed to approve members
                                and run the service.
                            </li>
                        </List>
                    </Section>

                    <Section id="service-providers" title="Services we rely on">
                        <p>
                            We share information with these services only so
                            they can do their part in running ThriftWalk:
                        </p>
                        <List>
                            <li>
                                <strong>Hosting:</strong>{" "}
                                <Todo>hosting provider and server region</Todo>{" "}
                                stores our database and files.
                            </li>
                            <li>
                                <strong>3D processing:</strong> when cloud
                                processing is turned on, your scan photos are
                                sent to GPU servers run by Runpod, through links
                                that expire within 2 hours. The finished model
                                comes back to our servers.
                            </li>
                            <li>
                                <strong>Password reset emails:</strong> your
                                name, email address and a reset link are sent to{" "}
                                <Todo>email delivery provider</Todo> so it can
                                email you.
                            </li>
                            <li>
                                <strong>Google:</strong> only if you choose to
                                sign in with Google.
                            </li>
                            <li>
                                <strong>Profile picture hosts:</strong> if you
                                link a profile picture, it is loaded from the
                                site that hosts it, which can see the request.
                            </li>
                        </List>
                        <p>
                            We may also disclose information if the law requires
                            it, or to protect our members and the service.
                        </p>
                    </Section>

                    <Section id="retention" title="How long we keep it">
                        <div className="overflow-x-auto rounded-box border-2 border-base-content">
                            <table className="table text-base">
                                <thead>
                                    <tr className="border-b-2 border-base-content bg-base-200 text-base text-base-content">
                                        <th scope="col">Information</th>
                                        <th scope="col">How long</th>
                                    </tr>
                                </thead>
                                <tbody>
                                    {retention.map((r) => (
                                        <tr
                                            key={r.what}
                                            className="border-base-content/20 align-top"
                                        >
                                            <th
                                                scope="row"
                                                className="font-semibold"
                                            >
                                                {r.what}
                                            </th>
                                            <td>{r.how}</td>
                                        </tr>
                                    ))}
                                </tbody>
                            </table>
                        </div>
                    </Section>

                    <Section id="your-choices" title="Your choices and rights">
                        <List>
                            <li>
                                Edit your name, bio and profile picture from{" "}
                                <Link href="/profile/edit" className="link">
                                    your profile
                                </Link>
                                .
                            </li>
                            <li>
                                Delete scans, items and stores, and give up your
                                stall, from{" "}
                                <Link href="/my-store" className="link">
                                    My Store
                                </Link>{" "}
                                and your profile.
                            </li>
                            <li>Mute other players in chat.</li>
                            <li>
                                To get a copy of your information or delete your
                                account, email{" "}
                                <Todo>privacy contact email</Todo>. There is no
                                self-service account deletion yet. Deleting an
                                account removes its profile, sessions, stores,
                                items, scans, photos and wishlist.
                            </li>
                        </List>
                        <p>
                            Depending on where you live, you may have further
                            rights, such as to correct your information, object
                            to how we use it, or complain to a data protection
                            authority.{" "}
                            <Todo>
                                Rights by region and how requests are verified
                                and answered
                            </Todo>
                        </p>
                    </Section>

                    <Section id="security" title="Security">
                        <p>
                            Passwords are hashed, the site is served over HTTPS,
                            sign-in and other requests are rate-limited, and
                            access rules let you read only your own private
                            data. No system is perfectly secure, so please use a
                            password you don&rsquo;t use anywhere else.
                        </p>
                    </Section>

                    <Section id="children" title="Children">
                        <p>
                            ThriftWalk is not meant for children under{" "}
                            <Todo>minimum age, for example 13</Todo>. If you
                            believe a child has given us personal information,
                            contact us and we will delete it.
                        </p>
                    </Section>

                    <Section id="changes" title="Changes to this policy">
                        <p>
                            We will update this page when our practices change
                            and change the date at the top. For significant
                            changes, we will let members know{" "}
                            <Todo>how members are notified</Todo>.
                        </p>
                    </Section>

                    <Section id="contact" title="Contact us">
                        <p>
                            Questions about this policy or your information?
                            Email <Todo>privacy contact email</Todo> or write to{" "}
                            <Todo>postal address</Todo>.
                        </p>
                    </Section>
                </div>
            </div>
        </main>
    );
}
