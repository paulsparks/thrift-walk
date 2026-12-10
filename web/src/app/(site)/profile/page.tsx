import {
    IconCamera,
    IconCube,
    IconPlus,
    IconUserFilled,
} from "@tabler/icons-react";
import { headers } from "next/headers";
import Image from "next/image";
import Link from "next/link";
import { redirect } from "next/navigation";
import { Fragment, type ReactNode } from "react";

import { ApprovalCodes } from "@/components/approval-forms";
import { ItemPrice } from "@/components/item-price";
import { LocalDate } from "@/components/local-date";
import { ShareButton } from "@/components/share-button";
import { WishlistRemoveButton } from "@/components/wishlist-remove-button";
import { listCodes } from "@/lib/approval";
import { itemThumbnailUrl } from "@/lib/format";
import { getProfileData, type ProfileData } from "@/lib/profile";
import { scanModelUrl, scanPreviewUrl } from "@/lib/scan-config";
import { getSessionDb } from "@/lib/session-db";

export const metadata = {
    title: "Profile | ThriftWalk",
    description: "Your inventory, wishlist, scans, and stores on ThriftWalk.",
};

function ItemPhoto({
    name,
    imageAssetId,
    scanJobId,
}: {
    name: string;
    imageAssetId: string | null;
    scanJobId: string | null;
}) {
    return imageAssetId || scanJobId ? (
        <Image
            unoptimized
            src={itemThumbnailUrl({ scanJobId, imageAssetId })}
            alt={name}
            fill
            sizes="(max-width: 639px) 100vw, (max-width: 1023px) 50vw, 25vw"
            className="object-contain p-4"
        />
    ) : (
        <IconCube size={96} aria-label="No item photo" role="img" />
    );
}

type WishlistEntry = ProfileData["wishlist"][number];

const wishlistTiles = [
    "bg-secondary text-secondary-content",
    "bg-accent text-accent-content",
    "bg-info text-info-content",
];

function WishlistPanel({ entries }: { entries: WishlistEntry[] }) {
    if (entries.length === 0) {
        return (
            <div className="rounded-box border-2 border-dashed border-base-content/40 p-12 text-center">
                <p className="opacity-70">
                    Items you save from the store will show up here.
                </p>
                <Link href="/play" className="btn btn-primary mt-6">
                    Explore the market
                </Link>
            </div>
        );
    }

    return (
        <ul className="grid gap-6 sm:grid-cols-2 lg:grid-cols-4">
            {entries.map(({ itemId, item }, index) => (
                <li
                    key={itemId}
                    className="card card-border border-base-content bg-base-100"
                >
                    <div
                        className={`relative flex aspect-square items-center justify-center rounded-t-[calc(var(--radius-box)-2px)] border-b-2 border-base-content ${wishlistTiles[index % wishlistTiles.length]}`}
                    >
                        <ItemPhoto
                            name={item.name}
                            imageAssetId={item.imageAssetId}
                            scanJobId={item.scanJobId}
                        />
                    </div>
                    <div className="card-body gap-1 p-4">
                        <div className="flex items-start justify-between gap-2">
                            <h3 className="font-display font-extrabold leading-tight">
                                {item.name}
                            </h3>
                            <span className="font-display font-extrabold">
                                <ItemPrice
                                    priceCents={item.priceCents}
                                    externalUrl={item.externalUrl}
                                />
                            </span>
                        </div>
                        <p className="text-sm opacity-70">{item.details}</p>
                        <WishlistRemoveButton
                            itemId={itemId}
                            name={item.name}
                        />
                    </div>
                </li>
            ))}
        </ul>
    );
}

/** The newest finished scans; `total` is how many the user has altogether. */
function ScanHistoryPanel({
    scans,
    total,
}: {
    scans: ProfileData["scans"];
    total: number;
}) {
    if (scans.length === 0) {
        return (
            <div className="rounded-box border-2 border-dashed border-base-content/40 p-12 text-center">
                <p className="opacity-70">
                    Your finished 3D scans will show up here, ready to download.
                </p>
                <Link href="/my-store/upload" className="btn btn-primary mt-6">
                    Scan an item
                </Link>
            </div>
        );
    }

    return (
        <>
            {total > scans.length && (
                <p className="mb-4 text-sm opacity-70">
                    Showing the {scans.length} most recent of your{" "}
                    {total.toLocaleString("en-US")} scans.
                </p>
            )}
            <ul className="grid gap-4 lg:grid-cols-2">
                {scans.map((scan) => {
                    const name = scan.name.trim() || "Untitled scan";

                    return (
                        <li
                            key={scan.id}
                            className="card card-border min-w-0 flex-row flex-wrap items-center gap-4 border-base-content bg-base-100 p-4 sm:flex-nowrap sm:gap-5 sm:p-5"
                        >
                            <div className="grid size-14 shrink-0 place-items-center overflow-hidden rounded-lg border-2 border-base-content bg-base-200 sm:size-16">
                                {scan.hasPreview ? (
                                    <Image
                                        unoptimized
                                        src={scanPreviewUrl(scan.id)}
                                        alt={`Preview of ${name}`}
                                        width={64}
                                        height={64}
                                        className="object-contain"
                                    />
                                ) : (
                                    <IconCube
                                        size={32}
                                        aria-label="No preview"
                                        role="img"
                                    />
                                )}
                            </div>
                            <div className="min-w-0 flex-1">
                                <h3
                                    className="truncate font-display text-lg font-extrabold"
                                    title={name}
                                >
                                    {name}
                                </h3>
                                <p className="text-sm opacity-70">
                                    Completed{" "}
                                    <LocalDate
                                        iso={scan.completedAt.toISOString()}
                                    />
                                </p>
                            </div>
                            <a
                                href={scanModelUrl(scan.id)}
                                download
                                className="btn btn-ghost-outline btn-sm max-sm:h-11 max-sm:w-full sm:shrink-0"
                                aria-label={`Download ${name} as a .glb file`}
                            >
                                Download .glb
                            </a>
                        </li>
                    );
                })}
            </ul>
        </>
    );
}

type Tab = { id: string; label: string; panel: ReactNode };

function buildTabs({
    wishlist,
    inventory,
    stores,
    scans,
    scanCount,
}: ProfileData): Tab[] {
    return [
        {
            id: "inventory",
            label: `Inventory (${inventory.length})`,
            panel: (
                <ul className="grid gap-6 sm:grid-cols-2 lg:grid-cols-4">
                    {inventory.map((item) => (
                        <li
                            key={item.id}
                            className="card card-border border-base-content bg-base-100"
                        >
                            <div
                                className={`relative flex aspect-square flex-col items-center justify-center gap-2 rounded-t-[calc(var(--radius-box)-2px)] border-b-2 border-base-content ${wishlistTiles[0]}`}
                            >
                                <ItemPhoto
                                    name={item.name}
                                    imageAssetId={item.imageAssetId}
                                    scanJobId={item.scanJobId}
                                />
                            </div>
                            <div className="card-body gap-1 p-4">
                                <span className="badge badge-outline badge-sm mb-2">
                                    {item.placement
                                        ? "On display"
                                        : "Available"}
                                </span>
                                <h3 className="font-display font-extrabold">
                                    {item.name}
                                </h3>
                                <p className="text-xs tracking-wide uppercase opacity-60">
                                    {item.storeName}
                                </p>
                                <p className="text-sm opacity-70">
                                    {item.details}
                                </p>
                                <div className="mt-3 flex flex-wrap items-center justify-between gap-2">
                                    <p className="text-sm font-semibold">
                                        <ItemPrice
                                            priceCents={item.priceCents}
                                            externalUrl={item.externalUrl}
                                        />
                                    </p>
                                    <Link
                                        href={`/my-store?store=${encodeURIComponent(item.storeId)}`}
                                        className="btn btn-ghost-outline btn-sm max-sm:h-11"
                                    >
                                        Manage item
                                    </Link>
                                </div>
                            </div>
                        </li>
                    ))}
                    <li className="self-start">
                        <Link
                            href="/my-store"
                            className="card aspect-square items-center justify-center border-2 border-dashed border-base-content/40 text-base-content/60 transition-colors hover:border-base-content hover:bg-base-200 hover:text-base-content"
                        >
                            <IconPlus size={40} aria-hidden="true" />
                            <span className="mt-2 text-sm font-semibold tracking-widest uppercase">
                                Add item
                            </span>
                        </Link>
                    </li>
                </ul>
            ),
        },
        {
            id: "wishlist",
            label: `Wishlist (${wishlist.length})`,
            panel: <WishlistPanel entries={wishlist} />,
        },
        {
            id: "scans",
            label: `Scan History (${scanCount.toLocaleString("en-US")})`,
            panel: <ScanHistoryPanel scans={scans} total={scanCount} />,
        },
        {
            id: "stall",
            label: `My Stores (${stores.length})`,
            panel: stores.length ? (
                <ul className="grid gap-6 sm:grid-cols-2 lg:grid-cols-3">
                    {stores.map((store) => (
                        <li
                            key={store.id}
                            className="card card-border border-base-content bg-base-100"
                        >
                            <div className="card-body">
                                <h3 className="font-display text-xl font-extrabold break-words">
                                    {store.name}
                                </h3>
                                <p>
                                    {store.items.length}{" "}
                                    {store.items.length === 1
                                        ? "item"
                                        : "items"}
                                </p>
                                <Link
                                    href={`/my-store?store=${encodeURIComponent(store.id)}`}
                                    className="btn btn-ghost-outline mt-3"
                                >
                                    Manage store
                                </Link>
                            </div>
                        </li>
                    ))}
                </ul>
            ) : (
                <div className="rounded-box border-2 border-dashed border-base-content/40 p-12 text-center">
                    <p className="opacity-70">
                        You haven’t created a store yet.
                    </p>
                    <Link href="/my-store" className="btn btn-primary mt-6">
                        Create a store
                    </Link>
                </div>
            ),
        },
    ];
}

export default async function Profile({
    searchParams,
}: {
    searchParams: Promise<{ tab?: string }>;
}) {
    const session = await getSessionDb();
    if (!session) redirect("/sign-in?redirect=/profile");

    const data = await getProfileData(session.db, session.user.id);
    const stats = [
        { value: data.inventory.length, label: "Items" },
        {
            value: data.scanCount.toLocaleString("en-US"),
            label: data.scanCount === 1 ? "3D scan" : "3D scans",
        },
        {
            value: data.tokenBalance.toLocaleString("en-US"),
            label: data.tokenBalance === 1 ? "Token" : "Tokens",
        },
    ];
    const { level } = data;
    const nextLevel = (level.level + 1).toLocaleString("en-US");
    const tabs = buildTabs(data);
    if (session.user.role === "Admin") {
        const codes = await listCodes(await headers());
        tabs.push({
            id: "approval-codes",
            label: "Approval Codes",
            panel: <ApprovalCodes codes={codes} />,
        });
    }
    const { tab } = await searchParams;
    const activeTab = tabs.some((t) => t.id === tab) ? tab : "inventory";

    return (
        <main className="py-12 lg:py-16">
            <div className="mx-auto max-w-6xl px-6">
                <section className="flex flex-wrap items-start gap-8 lg:flex-nowrap">
                    <div className="relative shrink-0">
                        <div className="grid size-32 place-items-center sm:size-40 overflow-hidden rounded-3xl border-2 border-base-content bg-base-200 shadow-[6px_6px_0_var(--color-base-content)]">
                            {data.user.image ? (
                                <Image
                                    unoptimized
                                    src={data.user.image}
                                    alt={`${data.user.name}’s profile photo`}
                                    width={160}
                                    height={160}
                                    className="size-full object-cover"
                                />
                            ) : (
                                <IconUserFilled
                                    size={112}
                                    className="opacity-40"
                                    role="img"
                                    aria-label="Default profile picture"
                                />
                            )}
                        </div>
                        <Link
                            href="/profile/edit"
                            className="btn btn-primary btn-circle btn-sm absolute -right-2 -bottom-2 max-sm:size-11"
                            aria-label="Change profile photo"
                        >
                            <IconCamera size={16} aria-hidden="true" />
                        </Link>
                    </div>

                    <div className="min-w-0 flex-1 max-sm:basis-full">
                        <div className="flex flex-wrap items-center gap-3">
                            <h1 className="font-display text-4xl font-extrabold tracking-tight break-words sm:text-5xl">
                                {data.user.name}
                            </h1>
                            <span className="badge badge-soft badge-lg font-semibold tracking-wide uppercase">
                                Level {level.level.toLocaleString("en-US")}{" "}
                                {level.title}
                            </span>
                        </div>
                        <div className="mt-3 max-w-xs">
                            <progress
                                className="progress progress-secondary block w-full"
                                value={level.xpIntoLevel}
                                max={level.xpForNextLevel}
                                aria-label={`Progress to level ${nextLevel}`}
                            />
                            <p className="mt-1.5 text-xs font-semibold tracking-wide opacity-60">
                                {level.xpIntoLevel.toLocaleString("en-US")} /{" "}
                                {level.xpForNextLevel.toLocaleString("en-US")}{" "}
                                XP to level {nextLevel}
                            </p>
                        </div>
                        {data.user.bio && (
                            <p className="mt-4 max-w-xl whitespace-pre-wrap break-words opacity-80">
                                {data.user.bio}
                            </p>
                        )}
                        <dl className="mt-6 flex flex-wrap gap-x-8 gap-y-4 sm:gap-10">
                            {stats.map((s) => (
                                <div
                                    key={s.label}
                                    className="flex flex-col-reverse"
                                >
                                    <dt className="text-xs font-semibold tracking-widest uppercase opacity-60">
                                        {s.label}
                                    </dt>
                                    <dd className="font-display text-3xl font-extrabold">
                                        {s.value}
                                    </dd>
                                </div>
                            ))}
                        </dl>
                    </div>

                    <div className="flex items-center gap-4 max-lg:basis-full lg:self-end">
                        <Link
                            href="/profile/edit"
                            className="btn btn-primary btn-lg"
                        >
                            Edit profile
                        </Link>
                        <ShareButton />
                    </div>
                </section>

                <section className="mt-14">
                    <div role="tablist" className="tabs tabs-border tabs-lg">
                        {tabs.map((t) => (
                            <Fragment key={t.id}>
                                <input
                                    type="radio"
                                    name="profile_tabs"
                                    className="tab"
                                    aria-label={t.label}
                                    defaultChecked={t.id === activeTab}
                                />
                                <div className="tab-content pt-8">
                                    {t.panel}
                                </div>
                            </Fragment>
                        ))}
                    </div>
                </section>
            </div>
        </main>
    );
}
