import type { ReactNode } from "react";

import { PageHero } from "@/components/mall";
import type { SiteConfig } from "@/lib/site-config";

import { LegalToc } from "./legal-toc";

/** Underlined links that read as links in both themes. */
export const LINK =
    "font-medium underline decoration-secondary decoration-2 underline-offset-3 hover:decoration-accent";

export type LegalSection = { id: string; title: string; body: ReactNode };

/*
 * Printing: ink on paper whichever theme is showing, and no site header,
 * footer, contents list or decoration. Only rendered on the legal pages.
 */
const PRINT_CSS = `@media print {
  html, html[data-theme] {
    --color-base-100: #f4f1de !important;
    --color-base-200: #f4f1de !important;
    --color-base-300: #f4f1de !important;
    --color-base-content: #1e222a !important;
    --hard-shadow: transparent !important;
    color-scheme: light !important;
  }
  body header, body footer, .legal-noprint, main > section:first-of-type > svg { display: none !important; }
  .legal-section { break-inside: avoid-page; }
  .legal-section h2 { break-after: avoid; }
}`;

/** A link for reaching the team, worded to follow "contact us" or "tell us". */
export function ContactVia({ config }: { config: SiteConfig }) {
    if (config.contactEmail) {
        return (
            <>
                by email at{" "}
                <a href={`mailto:${config.contactEmail}`} className={LINK}>
                    {config.contactEmail}
                </a>
            </>
        );
    }
    if (config.discordUrl) {
        return (
            <>
                on{" "}
                <a
                    href={config.discordUrl}
                    rel="noopener noreferrer"
                    className={LINK}
                >
                    our Discord server
                </a>
            </>
        );
    }
    // Neither SITE_CONTACT_EMAIL nor SITE_DISCORD_URL is set. Say so rather
    // than link to /contact, which is for members only and would have
    // nothing to offer either.
    return <>(this site has not published a way to reach us yet)</>;
}

/** Every way to reach the team that this deployment has set up. */
export function ContactList({
    config,
    emailFor,
}: {
    config: SiteConfig;
    /** What email is best for, e.g. "privacy and account requests". */
    emailFor: string;
}) {
    const { contactEmail, discordUrl } = config;
    return (
        <ul className="grid gap-3 sm:grid-cols-2">
            {contactEmail && (
                <li className="card border-2 border-base-content bg-base-200 p-5">
                    <p className="sign sign-teal w-fit text-xs">Email</p>
                    <a
                        href={`mailto:${contactEmail}`}
                        className={`${LINK} mt-3 break-all font-semibold`}
                    >
                        {contactEmail}
                    </a>
                    <p className="mt-1 text-base opacity-80">
                        Best for {emailFor}.
                    </p>
                </li>
            )}
            {discordUrl && (
                <li className="card border-2 border-base-content bg-base-200 p-5">
                    <p className="sign sign-teal w-fit text-xs">Discord</p>
                    <a
                        href={discordUrl}
                        rel="noopener noreferrer"
                        className={`${LINK} mt-3 font-semibold`}
                    >
                        Join our Discord server
                    </a>
                    <p className="mt-1 text-base opacity-80">
                        For questions and help. Please don’t post private
                        details in public channels.
                    </p>
                </li>
            )}
            {!contactEmail && !discordUrl && (
                <li className="card border-2 border-base-content bg-base-200 p-5">
                    <p className="font-semibold">
                        This site has not published a way to reach us yet.
                    </p>
                </li>
            )}
        </ul>
    );
}

export function List({ children }: { children: ReactNode }) {
    return (
        <ul className="list-disc space-y-2 pl-6 marker:text-accent">
            {children}
        </ul>
    );
}

export function H3({ children }: { children: ReactNode }) {
    return (
        <h3 className="pt-2 font-display text-xl font-extrabold tracking-tight">
            {children}
        </h3>
    );
}

/**
 * The layout shared by the Terms and Privacy pages: the hero, a draft notice,
 * a short summary, the sections, and a contents list that stays in view on
 * wide screens.
 */
export function LegalPage({
    eyebrow,
    title,
    lead,
    updated,
    draftNote,
    summaryTitle = "The short version",
    summary,
    summaryNote,
    intro,
    sections,
}: {
    eyebrow: string;
    title: string;
    lead: ReactNode;
    updated: { iso: string; label: string };
    draftNote: ReactNode;
    summaryTitle?: string;
    summary: ReactNode[];
    summaryNote: ReactNode;
    intro?: ReactNode;
    sections: LegalSection[];
}) {
    const entries = sections.map(({ id, title }) => ({ id, title }));
    return (
        <main>
            <style>{PRINT_CSS}</style>
            <PageHero eyebrow={eyebrow} title={title} lead={lead}>
                <p className="font-sign text-sm uppercase tracking-[0.14em]">
                    Last updated{" "}
                    <time dateTime={updated.iso}>{updated.label}</time>
                </p>
            </PageHero>

            <div className="bg-base-100">
                <div className="mx-auto grid max-w-6xl gap-10 px-6 py-12 lg:grid-cols-[17rem_minmax(0,1fr)] lg:gap-14 lg:py-16">
                    <aside className="legal-noprint">
                        {/* Phones: a collapsible list above the text. */}
                        <details className="group card border-2 border-base-content bg-base-200 hard-shadow-sm lg:hidden">
                            <summary className="flex min-h-12 cursor-pointer list-none items-center gap-3 px-5 font-display text-lg font-extrabold [&::-webkit-details-marker]:hidden">
                                Contents
                                <span className="ml-auto font-sign text-sm font-bold opacity-70">
                                    {sections.length} sections
                                </span>
                                <svg
                                    aria-hidden="true"
                                    viewBox="0 0 24 24"
                                    className="size-5 shrink-0 transition-transform group-open:rotate-180 motion-reduce:transition-none"
                                    fill="none"
                                    stroke="currentColor"
                                    strokeWidth="2.5"
                                    strokeLinecap="round"
                                    strokeLinejoin="round"
                                >
                                    <path d="m6 9 6 6 6-6" />
                                </svg>
                            </summary>
                            <nav
                                aria-label={`${title}: contents`}
                                className="border-t-2 border-base-content px-3 py-3"
                            >
                                <LegalToc entries={entries} />
                            </nav>
                        </details>
                        {/* Wide screens: stays beside the text while it scrolls. */}
                        <nav
                            aria-labelledby="legal-contents"
                            className="card sticky top-28 hidden max-h-[calc(100dvh-8.5rem)] overflow-y-auto border-2 border-base-content bg-base-200 p-4 hard-shadow-sm lg:block"
                        >
                            <h2
                                id="legal-contents"
                                className="px-2 pb-3 font-display text-lg font-extrabold"
                            >
                                Contents
                            </h2>
                            <LegalToc entries={entries} />
                        </nav>
                    </aside>

                    <article className="min-w-0 max-w-[70ch] text-base-content">
                        <div
                            role="note"
                            className="flex flex-col gap-3 rounded-box border-2 border-dashed border-base-content bg-base-200 p-5 sm:flex-row sm:items-start sm:gap-4"
                        >
                            <p className="sign w-fit shrink-0 text-xs">Draft</p>
                            <div className="space-y-1 text-base">
                                <p className="font-semibold">
                                    Not yet reviewed by a lawyer.
                                </p>
                                <p>{draftNote}</p>
                            </div>
                        </div>

                        <section
                            aria-labelledby="legal-summary"
                            className="legal-section mt-8 rounded-box border-2 border-base-content bg-base-200 p-6 hard-shadow-sm sm:p-8"
                        >
                            <h2
                                id="legal-summary"
                                className="font-display text-2xl font-extrabold tracking-tight"
                            >
                                {summaryTitle}
                            </h2>
                            <ul className="mt-4 space-y-3">
                                {summary.map((point, i) => (
                                    <li
                                        // biome-ignore lint/suspicious/noArrayIndexKey: a fixed list
                                        key={i}
                                        className="flex gap-3"
                                    >
                                        <span
                                            aria-hidden="true"
                                            className="mt-2.5 size-2.5 shrink-0 rotate-45 bg-accent"
                                        />
                                        <span>{point}</span>
                                    </li>
                                ))}
                            </ul>
                            <p className="mt-5 border-t-2 border-base-content/15 pt-4 text-base opacity-80">
                                {summaryNote}
                            </p>
                        </section>

                        {intro && <div className="mt-10 text-xl">{intro}</div>}

                        <div className="mt-6">
                            {sections.map((s, i) => (
                                <section
                                    key={s.id}
                                    id={s.id}
                                    aria-labelledby={`${s.id}-heading`}
                                    className="legal-section scroll-mt-6 border-base-content/15 border-b-2 py-10 last:border-b-0"
                                >
                                    <h2
                                        id={`${s.id}-heading`}
                                        className="flex items-start gap-3 font-display text-2xl font-extrabold tracking-tight sm:text-3xl"
                                    >
                                        <span
                                            aria-hidden="true"
                                            className="mt-0.5 inline-grid h-8 min-w-10 shrink-0 place-items-center rounded-md border-2 border-base-content bg-accent px-1.5 font-sign text-base font-bold text-accent-content sm:mt-1"
                                        >
                                            {String(i + 1).padStart(2, "0")}
                                        </span>
                                        <span>{s.title}</span>
                                    </h2>
                                    <div className="legal-body mt-5 space-y-4 leading-relaxed">
                                        {s.body}
                                    </div>
                                </section>
                            ))}
                        </div>
                    </article>
                </div>
            </div>
        </main>
    );
}
