import {
    IconBuildingStore,
    IconExternalLink,
    IconLink,
    IconLock,
    IconWorldWww,
} from "@tabler/icons-react";
import Link from "next/link";
import type { ReactNode } from "react";

export const metadata = {
    title: "Connected Sites | ThriftWalk",
    description:
        "Every item in a ThriftWalk stall links back to the shop where it is actually for sale. Here is how those connections work.",
};

const steps: { title: string; text: string; icon: ReactNode }[] = [
    {
        title: "Add your listing link",
        text: "In My Stores, give each item the HTTPS address of its listing on the site where you already sell it.",
        icon: <IconLink size={28} aria-hidden="true" />,
    },
    {
        title: "Put it on display",
        text: "Add a photo or a finished 3D scan, then place the item in your stall. Items need a listing link before they can go on the floor.",
        icon: <IconBuildingStore size={28} aria-hidden="true" />,
    },
    {
        title: "Shoppers click through",
        text: "Anyone who stops at the item can choose “View listing” and finish the purchase on your shop’s own site, in a new tab.",
        icon: <IconExternalLink size={28} aria-hidden="true" />,
    },
];

// TODO: fill in. No official integrations exist yet: any HTTPS listing page
// works. Replace these placeholders with the sites you want to feature (or
// remove the section) once that is decided. Keep `placeholder: true` off real
// entries.
const sites: {
    name: string;
    domain: string;
    note: string;
    placeholder?: boolean;
}[] = [
    {
        name: "Site name",
        domain: "example.com",
        note: "Short description of the site.",
        placeholder: true,
    },
    {
        name: "Site name",
        domain: "example.org",
        note: "Short description of the site.",
        placeholder: true,
    },
    {
        name: "Site name",
        domain: "example.net",
        note: "Short description of the site.",
        placeholder: true,
    },
];

const rules = [
    "The link must start with https://.",
    "No usernames or passwords inside the address.",
    "Up to 2,048 characters.",
    "One link per item, pointing at that item’s own listing.",
];

export default function ConnectedSites() {
    return (
        <main>
            <section className="border-b-2 border-base-content bg-base-200 py-16 lg:py-24">
                <div className="mx-auto max-w-4xl px-6 text-center">
                    <h1 className="font-display text-5xl font-extrabold leading-tight tracking-tight sm:text-6xl lg:text-7xl">
                        Your shop,{" "}
                        <span className="inline-block -rotate-1 rounded-lg bg-secondary px-3 text-secondary-content">
                            connected
                        </span>
                    </h1>
                    <p className="mx-auto mt-6 max-w-2xl text-xl opacity-80">
                        ThriftWalk doesn’t take payments. Every item in a stall
                        links back to the site where it’s really for sale, so
                        you keep selling where you already sell.
                    </p>
                </div>
            </section>

            <section className="py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <h2 className="font-display text-4xl font-extrabold tracking-tight sm:text-5xl">
                        How the connection works
                    </h2>
                    <p className="mt-3 mb-14 max-w-lg opacity-80">
                        Three steps from your existing listing to a stall in the
                        mall.
                    </p>
                    <ol className="grid gap-10 md:grid-cols-3 md:gap-6">
                        {steps.map((s, i) => (
                            <li
                                key={s.title}
                                className="card card-border border-base-content bg-base-200"
                            >
                                <div className="card-body pt-8">
                                    <div className="badge badge-accent badge-lg absolute -top-4 left-5 font-display font-extrabold">
                                        {i + 1}
                                    </div>
                                    <div className="grid size-12 place-items-center rounded-full border-2 border-base-content bg-base-100">
                                        {s.icon}
                                    </div>
                                    <h3 className="card-title mt-2 font-display text-2xl font-extrabold">
                                        {s.title}
                                    </h3>
                                    <p className="opacity-80">{s.text}</p>
                                </div>
                            </li>
                        ))}
                    </ol>
                </div>
            </section>

            <section className="border-y-2 border-base-content bg-neutral py-20 text-neutral-content">
                <div className="mx-auto max-w-6xl px-6">
                    <div className="text-center">
                        <h2 className="font-display text-4xl font-extrabold tracking-tight sm:text-5xl">
                            Where sellers link to
                        </h2>
                        <p className="mx-auto mt-3 max-w-lg opacity-80">
                            There are no official integrations yet. Any shop
                            with a public HTTPS listing page works.
                        </p>
                    </div>
                    <ul className="mt-12 grid gap-5 sm:grid-cols-2 lg:grid-cols-3">
                        {sites.map((site) => (
                            <li
                                key={site.domain}
                                className={`card card-border border-neutral-content/40 ${site.placeholder ? "border-dashed" : ""}`}
                            >
                                <div className="card-body items-center text-center">
                                    <div className="grid size-16 place-items-center rounded-full bg-secondary text-secondary-content">
                                        <IconWorldWww
                                            size={32}
                                            aria-hidden="true"
                                        />
                                    </div>
                                    <h3 className="mt-2 font-display text-xl font-extrabold">
                                        {site.name}
                                    </h3>
                                    <p className="break-all text-sm opacity-70">
                                        {site.domain}
                                    </p>
                                    <p className="opacity-80">{site.note}</p>
                                    {site.placeholder && (
                                        <span className="badge badge-outline border-dashed">
                                            Placeholder
                                        </span>
                                    )}
                                </div>
                            </li>
                        ))}
                    </ul>
                </div>
            </section>

            <section className="py-20">
                <div className="mx-auto grid max-w-6xl items-start gap-12 px-6 lg:grid-cols-2">
                    <div>
                        <h2 className="font-display text-4xl font-extrabold tracking-tight sm:text-5xl">
                            What counts as a listing link
                        </h2>
                        <p className="mt-6 opacity-80">
                            We check every link when you save an item. Links
                            open in a new tab, and the purchase, payment and
                            shipping all happen on the other site under its own
                            terms.
                        </p>
                    </div>
                    <div className="rounded-box border-2 border-base-content bg-base-200 p-6 shadow-[8px_8px_0_var(--color-base-content)] sm:p-8">
                        <h3 className="flex items-center gap-3 font-display text-2xl font-extrabold">
                            <IconLock size={28} aria-hidden="true" />
                            Link rules
                        </h3>
                        <ul className="mt-5 space-y-3">
                            {rules.map((r) => (
                                <li key={r} className="flex gap-3">
                                    <span
                                        className="mt-2 size-2 shrink-0 rounded-full bg-accent"
                                        aria-hidden="true"
                                    />
                                    <span className="opacity-80">{r}</span>
                                </li>
                            ))}
                        </ul>
                    </div>
                </div>
            </section>

            <section className="border-t-2 border-base-content py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <div className="rounded-box border-2 border-base-content bg-base-200 p-8 text-center sm:p-10">
                        <h2 className="font-display text-2xl font-extrabold sm:text-3xl">
                            Ready to bring your shop in?
                        </h2>
                        <p className="mx-auto mt-3 max-w-md opacity-80">
                            Set up a stall, add your listing links and start
                            showing your items in 3D.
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
                                className="btn btn-ghost-outline btn-lg"
                            >
                                3D scanning FAQ
                            </Link>
                        </div>
                    </div>
                </div>
            </section>
        </main>
    );
}
