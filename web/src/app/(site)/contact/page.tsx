import {
    IconArrowRight,
    IconBrandDiscord,
    IconMail,
} from "@tabler/icons-react";
import type { Metadata } from "next";
import Link from "next/link";

import { PageHero, SectionHeading, Sticker } from "@/components/mall";
import { getSiteConfig } from "@/lib/site-config";

export const metadata: Metadata = {
    title: "Contact",
    description:
        "How to reach the ThriftWalk team about your account, a scan, a store, privacy or the terms.",
};

const include = [
    {
        title: "Your account's email address",
        body: "The one you sign in with, so we can find your account.",
    },
    {
        title: "The store, item or scan",
        body: "Its name, as it shows on My Stores or the scan page.",
    },
    {
        title: "What happened",
        body: "What you did, what you expected and what you got instead. Copy any message exactly as it appeared.",
    },
    {
        title: "Where it happened",
        body: "Which page or which part of the mall, and the device and browser you were using.",
    },
];

const pointers = [
    {
        title: "How to play",
        body: "Controls, running a stall, chat, tokens and the casino, and fixing problems.",
        href: "/help",
    },
    {
        title: "3D scanning FAQ",
        body: "Taking photos that scan well, and what to do when a scan fails.",
        href: "/help/3d-scan",
    },
    {
        title: "Terms of service",
        body: "The rules for using ThriftWalk and listing items.",
        href: "/terms",
    },
    {
        title: "Privacy policy",
        body: "What we collect, why, and how to get a copy or have it deleted.",
        href: "/privacy",
    },
];

export default async function ContactPage() {
    const { discordUrl, contactEmail } = await getSiteConfig();
    const hasContact = Boolean(discordUrl || contactEmail);

    return (
        <main>
            <PageHero
                eyebrow="Contact"
                title={
                    <>
                        Get in <Sticker>touch</Sticker>
                    </>
                }
                lead="Questions about your account, a scan, a store or these pages go to the ThriftWalk team. Here's how to reach us."
            />

            <section aria-labelledby="ways" className="bg-base-100">
                <div className="mx-auto max-w-6xl px-6 py-16 lg:py-20">
                    <SectionHeading
                        eyebrow="Reach us"
                        title={<span id="ways">Ways to reach us</span>}
                    />
                    {hasContact ? (
                        <div
                            className={`mt-10 grid gap-6 ${discordUrl && contactEmail ? "md:grid-cols-2" : "max-w-xl"}`}
                        >
                            {discordUrl && (
                                <article className="card card-border border-base-content bg-base-200 hard-shadow-sm">
                                    <div className="flex flex-1 flex-col gap-4 p-7">
                                        <div className="flex items-center gap-3">
                                            <span className="grid size-12 place-items-center rounded-full border-2 border-base-content bg-info text-info-content">
                                                <IconBrandDiscord
                                                    size={26}
                                                    aria-hidden="true"
                                                />
                                            </span>
                                            <h3 className="font-display text-2xl font-extrabold">
                                                Discord
                                            </h3>
                                        </div>
                                        <p className="opacity-80">
                                            Ask a question, report a problem or
                                            talk with other players in the
                                            ThriftWalk Discord server.
                                        </p>
                                        <div className="card-actions mt-auto">
                                            <a
                                                href={discordUrl}
                                                target="_blank"
                                                rel="noopener noreferrer"
                                                className="btn btn-primary min-h-11"
                                            >
                                                Join the Discord
                                                <span className="sr-only">
                                                    {" "}
                                                    (opens in a new tab)
                                                </span>
                                            </a>
                                        </div>
                                    </div>
                                </article>
                            )}
                            {contactEmail && (
                                <article className="card card-border border-base-content bg-base-200 hard-shadow-sm">
                                    <div className="flex flex-1 flex-col gap-4 p-7">
                                        <div className="flex items-center gap-3">
                                            <span className="grid size-12 place-items-center rounded-full border-2 border-base-content bg-accent text-accent-content">
                                                <IconMail
                                                    size={26}
                                                    aria-hidden="true"
                                                />
                                            </span>
                                            <h3 className="font-display text-2xl font-extrabold">
                                                Email
                                            </h3>
                                        </div>
                                        <p className="opacity-80">
                                            For account problems, privacy
                                            requests (a copy of your data, or
                                            deleting your account) and legal
                                            questions.
                                        </p>
                                        <div className="card-actions mt-auto">
                                            <a
                                                href={`mailto:${contactEmail}`}
                                                className="btn btn-primary h-auto min-h-11 max-w-full py-2 break-all normal-case"
                                            >
                                                {contactEmail}
                                            </a>
                                        </div>
                                    </div>
                                </article>
                            )}
                        </div>
                    ) : (
                        <p className="mt-10 max-w-xl rounded-box border-2 border-base-content bg-base-200 p-6">
                            No contact details have been set up for this site.
                            The help pages below may answer your question.
                        </p>
                    )}
                    <p className="mt-8 max-w-2xl text-sm opacity-80">
                        Please don't send your password, in any message. Nobody
                        needs it to help you.
                    </p>
                </div>
            </section>

            <div className="tile-band" aria-hidden="true" />

            <section aria-labelledby="include" className="bg-base-200">
                <div className="mx-auto max-w-6xl px-6 py-16 lg:py-20">
                    <SectionHeading
                        eyebrow="Support requests"
                        title={<span id="include">What to include</span>}
                        lead="A few details let us find the problem without having to ask you twice."
                    />
                    <ol className="mt-10 grid gap-4 sm:grid-cols-2">
                        {include.map((item, i) => (
                            <li
                                key={item.title}
                                className="card card-border flex-row gap-4 border-base-content bg-base-100 p-5"
                            >
                                <span className="stall-number shrink-0">
                                    {String(i + 1).padStart(2, "0")}
                                </span>
                                <div>
                                    <h3 className="font-display text-lg font-extrabold">
                                        {item.title}
                                    </h3>
                                    <p className="mt-1 opacity-80">
                                        {item.body}
                                    </p>
                                </div>
                            </li>
                        ))}
                    </ol>
                </div>
            </section>

            <section
                aria-labelledby="first"
                className="border-t-2 border-base-content bg-base-100"
            >
                <div className="mx-auto max-w-6xl px-6 py-16 lg:py-20">
                    <SectionHeading
                        eyebrow="Before you write"
                        title={
                            <span id="first">It may already be answered</span>
                        }
                    />
                    <ul className="mt-10 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
                        {pointers.map((pointer) => (
                            <li key={pointer.href}>
                                <Link
                                    href={pointer.href}
                                    className="card card-border group h-full border-base-content bg-base-200 p-5 transition-transform hover:-translate-y-0.5 hover:shadow-[4px_4px_0_var(--hard-shadow)] motion-reduce:transition-none motion-reduce:hover:translate-y-0"
                                >
                                    <span className="flex items-center justify-between gap-2 font-display text-lg font-extrabold">
                                        {pointer.title}
                                        <IconArrowRight
                                            size={20}
                                            aria-hidden="true"
                                            className="shrink-0 transition-transform group-hover:translate-x-1 motion-reduce:transition-none"
                                        />
                                    </span>
                                    <span className="mt-1 block opacity-80">
                                        {pointer.body}
                                    </span>
                                </Link>
                            </li>
                        ))}
                    </ul>
                </div>
            </section>
        </main>
    );
}
