"use client";

import { IconCopy, IconDownload } from "@tabler/icons-react";
import { useState } from "react";

export type SubscriberRow = {
    email: string;
    /** ISO date and time the address joined. */
    joined: string;
    /** ISO date and time the welcome email went out, or null. */
    welcomed: string | null;
    unsubscribeUrl: string;
};

const dateFormat = new Intl.DateTimeFormat("en-US", {
    dateStyle: "medium",
    timeZone: "UTC",
});

const csvField = (value: string) => `"${value.replaceAll('"', '""')}"`;

function toCsv(rows: SubscriberRow[]) {
    const lines = [
        ["email", "joined_utc", "welcome_sent_utc", "unsubscribe_url"],
        ...rows.map((r) => [
            r.email,
            r.joined,
            r.welcomed ?? "",
            r.unsubscribeUrl,
        ]),
    ];
    return `${lines.map((line) => line.map(csvField).join(",")).join("\r\n")}\r\n`;
}

/**
 * The admin mailing list: Copy all and CSV download, then one row per
 * address with the date it joined, when its welcome email went out, and its
 * unsubscribe link.
 */
export function SubscriberList({ rows }: { rows: SubscriberRow[] }) {
    const [status, setStatus] = useState("");

    async function copy(text: string, done: string) {
        try {
            await navigator.clipboard.writeText(text);
            setStatus(done);
        } catch {
            setStatus("Couldn’t copy. Your browser blocked the clipboard.");
        }
    }

    function download() {
        const blob = new Blob([toCsv(rows)], {
            type: "text/csv;charset=utf-8",
        });
        const url = URL.createObjectURL(blob);
        const link = document.createElement("a");
        link.href = url;
        link.download = `thriftwalk-mailing-list-${new Date().toISOString().slice(0, 10)}.csv`;
        link.click();
        setTimeout(() => URL.revokeObjectURL(url), 0);
        setStatus("Downloaded the list as a CSV file.");
    }

    if (rows.length === 0)
        return (
            <p className="card card-border mt-8 border-base-content bg-base-200 p-6">
                No addresses are on the list right now. They appear here when
                members use the “Join the market” form at the bottom of any
                page.
            </p>
        );

    return (
        <div className="mt-8">
            <div className="flex flex-wrap items-center gap-3">
                <button
                    type="button"
                    className="btn btn-primary min-h-11"
                    onClick={() =>
                        copy(
                            rows.map((r) => r.email).join(", "),
                            rows.length === 1
                                ? "Copied 1 address."
                                : `Copied ${rows.length.toLocaleString("en-US")} addresses, separated by commas.`,
                        )
                    }
                >
                    <IconCopy size={20} aria-hidden="true" />
                    Copy all
                </button>
                <button
                    type="button"
                    className="btn btn-outline min-h-11"
                    onClick={download}
                >
                    <IconDownload size={20} aria-hidden="true" />
                    Download CSV
                </button>
                <p
                    role="status"
                    aria-live="polite"
                    className="min-h-6 text-base font-semibold"
                >
                    {status}
                </p>
            </div>

            {/* A table from tablet width up; a list of cards on a phone. */}
            <div className="card card-border hard-shadow-sm mt-6 hidden overflow-x-auto border-base-content bg-base-200 md:block">
                <table className="table text-base">
                    <caption className="sr-only">
                        Addresses on the mailing list, oldest first
                    </caption>
                    <thead className="font-sign text-sm uppercase tracking-widest text-base-content">
                        <tr className="border-base-content">
                            <th scope="col">Email</th>
                            <th scope="col">Joined (UTC)</th>
                            <th scope="col">Welcome email (UTC)</th>
                            <th scope="col">Unsubscribe link</th>
                        </tr>
                    </thead>
                    <tbody>
                        {rows.map((row) => (
                            <tr
                                key={row.email}
                                className="border-base-content/30"
                            >
                                <td className="font-semibold wrap-anywhere">
                                    {row.email}
                                </td>
                                <td className="whitespace-nowrap">
                                    <Joined iso={row.joined} />
                                </td>
                                <td className="whitespace-nowrap">
                                    <Welcomed iso={row.welcomed} />
                                </td>
                                <td>
                                    <UnsubscribeLink row={row} copy={copy} />
                                </td>
                            </tr>
                        ))}
                    </tbody>
                </table>
            </div>
            <ul
                className="mt-6 space-y-4 md:hidden"
                aria-label="Addresses on the mailing list, oldest first"
            >
                {rows.map((row) => (
                    <li
                        key={row.email}
                        className="card card-border hard-shadow-sm border-base-content bg-base-200 p-4"
                    >
                        <p className="font-semibold wrap-anywhere">
                            {row.email}
                        </p>
                        <p className="mt-1 text-base opacity-80">
                            Joined <Joined iso={row.joined} /> (UTC)
                        </p>
                        <p className="mt-1 text-base opacity-80">
                            Welcome email: <Welcomed iso={row.welcomed} />
                            {row.welcomed ? " (UTC)" : ""}
                        </p>
                        <div className="mt-2">
                            <UnsubscribeLink row={row} copy={copy} />
                        </div>
                    </li>
                ))}
            </ul>
        </div>
    );
}

function Joined({ iso }: { iso: string }) {
    return <time dateTime={iso}>{dateFormat.format(new Date(iso))}</time>;
}

const timeFormat = new Intl.DateTimeFormat("en-US", {
    dateStyle: "medium",
    timeStyle: "short",
    timeZone: "UTC",
});

function Welcomed({ iso }: { iso: string | null }) {
    if (!iso) return <>Not sent</>;
    return <time dateTime={iso}>{timeFormat.format(new Date(iso))}</time>;
}

function UnsubscribeLink({
    row,
    copy,
}: {
    row: SubscriberRow;
    copy: (text: string, done: string) => void;
}) {
    return (
        <div className="flex items-center gap-2">
            <a
                href={row.unsubscribeUrl}
                className="link min-w-0 max-w-80 truncate font-sign text-sm"
                title={row.unsubscribeUrl}
                rel="noreferrer"
            >
                {row.unsubscribeUrl}
            </a>
            <button
                type="button"
                className="btn btn-ghost btn-sm min-h-11 min-w-11 shrink-0 shadow-none!"
                aria-label={`Copy the unsubscribe link for ${row.email}`}
                onClick={() =>
                    copy(
                        row.unsubscribeUrl,
                        `Copied the unsubscribe link for ${row.email}.`,
                    )
                }
            >
                <IconCopy size={18} aria-hidden="true" />
            </button>
        </div>
    );
}
