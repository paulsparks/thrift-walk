import { PageHero } from "@/components/mall";
import type { EmailRoute } from "@/lib/email";

import { SubscriberList, type SubscriberRow } from "./subscriber-list";
import { TestEmailButton } from "./test-email-button";

const ROUTE_NOTE: Record<EmailRoute | "none", string> = {
    smtp: "Email is set up: welcome emails go out through the SMTP server in SMTP_HOST.",
    outbox: "SMTP isn’t set up, so welcome emails are saved as .eml files in the outbox folder (EMAIL_OUTBOX_DIR) instead of being sent. That is for development only.",
    none: "Email isn’t set up on this server, so no welcome emails go out. Addresses that join now get theirs the next time they sign up after SMTP is set up (see deploy/README.md).",
};

/** The admin mailing list page, given the addresses on the list. */
export function MailingListView({
    rows,
    emailRoute,
}: {
    rows: SubscriberRow[];
    /** How this server sends email right now, or null if it can't. */
    emailRoute: EmailRoute | null;
}) {
    const count = rows.length;
    return (
        <main>
            <PageHero
                eyebrow="Admin"
                title="Mailing list"
                lead="The addresses members added with the “Join the market” form at the bottom of every page. Only administrators can see this page."
            />
            <section className="bg-base-100 py-12 lg:py-16">
                <div className="mx-auto max-w-6xl px-6">
                    <h2 className="font-display text-4xl font-extrabold tracking-tight">
                        {count === 1
                            ? "1 address"
                            : `${count.toLocaleString("en-US")} addresses`}
                    </h2>
                    <p className="mt-2 opacity-80">
                        On the list now, oldest first. Addresses that
                        unsubscribed are left out.
                    </p>
                    <SubscriberList rows={rows} />
                </div>
            </section>
            <section className="border-t-2 border-base-content bg-base-200 py-12 lg:py-16">
                <div className="mx-auto max-w-6xl px-6">
                    <h2 className="font-display text-3xl font-extrabold tracking-tight">
                        The welcome email
                    </h2>
                    <ul className="mt-4 max-w-3xl list-disc space-y-2 pl-6">
                        <li>
                            When an address joins the list for the first time,
                            the site sends it one welcome email: what ThriftWalk
                            is, links to the mall, My Stores and 3D scanning,
                            and its unsubscribe link.
                        </li>
                        <li>
                            Each address gets it once, ever. Joining again, even
                            after unsubscribing, doesn’t send another. If
                            sending fails, the next signup of that address tries
                            again.
                        </li>
                        <li>{ROUTE_NOTE[emailRoute ?? "none"]}</li>
                        <li>
                            <strong>Send me a test</strong> sends it to your own
                            account’s address only, marked as a test, and
                            doesn’t change the list. If your address isn’t on
                            the list, its unsubscribe link matches no address.
                        </li>
                    </ul>
                    <TestEmailButton />
                    <h2 className="mt-12 font-display text-3xl font-extrabold tracking-tight">
                        Emailing the list
                    </h2>
                    <ul className="mt-4 max-w-3xl list-disc space-y-2 pl-6">
                        <li>
                            Apart from the welcome email, nothing on the site
                            emails the list. Send updates yourself, or import
                            the CSV into a mail service.
                        </li>
                        <li>
                            Each email needs that person’s own unsubscribe link
                            (the CSV has a column for it), so send one email per
                            address and never show one person’s address to
                            another.
                        </li>
                        <li>
                            Opening a link only asks the person to confirm.
                            Pressing Unsubscribe takes the address off this
                            list.
                        </li>
                        <li>
                            If your mail service sets headers for each person,
                            add{" "}
                            <code className="font-sign text-base wrap-anywhere">
                                List-Unsubscribe: &lt;link&gt;
                            </code>{" "}
                            and{" "}
                            <code className="font-sign text-base wrap-anywhere">
                                List-Unsubscribe-Post:
                                List-Unsubscribe=One-Click
                            </code>{" "}
                            so mail apps can show their own unsubscribe button.
                        </li>
                    </ul>
                </div>
            </section>
        </main>
    );
}
