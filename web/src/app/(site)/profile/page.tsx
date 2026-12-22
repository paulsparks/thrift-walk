import {
    IconBuildingStore,
    IconCamera,
    IconDownload,
    IconHeart,
    IconLogout,
    IconMail,
    IconPencil,
    IconPlus,
    IconScan,
} from "@tabler/icons-react";
import { headers } from "next/headers";
import Link from "next/link";
import { redirect } from "next/navigation";
import { Fragment, type ReactNode } from "react";

import { ApprovalCodes } from "@/components/approval-forms";
import { ItemPrice } from "@/components/item-price";
import { ItemThumbnail } from "@/components/item-thumbnail";
import { LocalDate } from "@/components/local-date";
import { SectionHeading, WallShapes } from "@/components/mall";
import { ProfileAvatar } from "@/components/profile-avatar";
import { ScanThumbnail } from "@/components/scan-thumbnail";
import { WishlistRemoveButton } from "@/components/wishlist-remove-button";
import { listCodes } from "@/lib/approval";
import { XP_PER_SCAN, XP_PER_TOKEN } from "@/lib/level";
import { getProfileData, type ProfileData } from "@/lib/profile";
import { scanModelUrl } from "@/lib/scan-config";
import { getSessionDb } from "@/lib/session-db";
import { DAILY_GRANT } from "@/lib/tokens/procedures";

export const metadata = {
    title: "Profile",
    description: "Your inventory, wishlist, scans, and stores on ThriftWalk.",
};

const number = (value: number) => value.toLocaleString("en-US");

function plural(count: number, singular: string, plural: string) {
    return count === 1 ? singular : plural;
}

/** An item card for the Inventory and Wishlist tabs. */
function ItemCard({
    item,
    badge,
    meta,
    empty,
    children,
}: {
    item: {
        name: string;
        details: string;
        priceCents: number | null;
        externalUrl: string | null;
        imageAssetId: string | null;
        scanJobId: string | null;
    };
    badge?: ReactNode;
    meta?: ReactNode;
    /** What the picture area says when the item has no photo or scan. */
    empty: string;
    children: ReactNode;
}) {
    return (
        <li className="card card-border hard-shadow-sm min-w-0 overflow-hidden border-base-content bg-base-200">
            <ItemThumbnail
                item={item}
                sizes="(max-width: 639px) 100vw, (max-width: 1023px) 50vw, 33vw"
                empty={empty}
            >
                {badge && (
                    <span className="sign sign-cream absolute top-3 left-3 text-[0.65rem]">
                        {badge}
                    </span>
                )}
            </ItemThumbnail>
            <div className="card-body gap-1 p-4">
                <h3 className="font-display text-lg leading-tight font-extrabold break-words">
                    {item.name}
                </h3>
                {meta}
                {item.details && (
                    <p className="line-clamp-3 text-sm break-words opacity-80">
                        {item.details}
                    </p>
                )}
                <p className="mt-2 font-sign text-lg font-bold">
                    <ItemPrice
                        priceCents={item.priceCents}
                        externalUrl={item.externalUrl}
                    />
                </p>
                <div className="mt-auto pt-2">{children}</div>
            </div>
        </li>
    );
}

/** The dashed box shown when a tab has nothing in it yet. */
function EmptyState({
    icon,
    title,
    children,
    action,
}: {
    icon: ReactNode;
    title: string;
    children: ReactNode;
    action: ReactNode;
}) {
    return (
        <div className="rounded-box border-2 border-dashed border-base-content/50 bg-base-200 px-6 py-12 text-center">
            <div className="mx-auto grid size-16 place-items-center rounded-full border-2 border-base-content bg-base-100">
                {icon}
            </div>
            <h3 className="mt-4 font-display text-2xl font-extrabold">
                {title}
            </h3>
            <p className="mx-auto mt-2 max-w-md opacity-80">{children}</p>
            <div className="mt-6">{action}</div>
        </div>
    );
}

function InventoryPanel({
    inventory,
}: {
    inventory: ProfileData["inventory"];
}) {
    if (inventory.length === 0) {
        return (
            <EmptyState
                icon={<IconBuildingStore size={32} aria-hidden="true" />}
                title="No items yet"
                action={
                    <Link
                        href="/my-store"
                        className="btn btn-primary max-sm:h-11"
                    >
                        Add an item
                    </Link>
                }
            >
                Add an item to one of your stores: something new, something you
                made, or a second-hand find. Give it a photo or a 3D scan and
                the link to where you sell it. Then claim a stall in the mall
                and put it on display.
            </EmptyState>
        );
    }
    return (
        <ul className="grid gap-6 sm:grid-cols-2 lg:grid-cols-3">
            {inventory.map((item) => (
                <ItemCard
                    key={item.id}
                    item={item}
                    empty="No picture or scan yet. Manage the item to add one."
                    badge={item.placement ? "On display" : "Not on display"}
                    meta={
                        <p className="font-sign text-xs tracking-wider break-words uppercase opacity-70">
                            {item.storeName}
                        </p>
                    }
                >
                    <Link
                        href={`/my-store?store=${encodeURIComponent(item.storeId)}`}
                        className="btn btn-outline btn-sm btn-block max-sm:h-11"
                    >
                        Manage item
                    </Link>
                </ItemCard>
            ))}
            <li>
                <Link
                    href="/my-store"
                    className="card flex h-full min-h-32 w-full sm:aspect-square flex-col items-center justify-center rounded-box border-2 border-dashed border-base-content/50 text-base-content/70 transition-colors hover:border-base-content hover:bg-base-200 hover:text-base-content"
                >
                    <IconPlus size={40} aria-hidden="true" />
                    <span className="mt-2 font-sign text-sm font-bold tracking-widest uppercase">
                        Add item
                    </span>
                </Link>
            </li>
        </ul>
    );
}

function WishlistPanel({ entries }: { entries: ProfileData["wishlist"] }) {
    if (entries.length === 0) {
        return (
            <EmptyState
                icon={<IconHeart size={32} aria-hidden="true" />}
                title="Your wishlist is empty"
                action={
                    // A plain link: /play is a route handler that redirects
                    // to the game, not a page.
                    <a href="/play" className="btn btn-secondary max-sm:h-11">
                        Enter the mall
                    </a>
                }
            >
                Walk the mall, open an item on display and choose Add to
                wishlist. It will be saved here so you can find it again.
            </EmptyState>
        );
    }
    return (
        <ul className="grid gap-6 sm:grid-cols-2 lg:grid-cols-3">
            {entries.map(({ itemId, item }) => (
                <ItemCard
                    key={itemId}
                    item={item}
                    empty="No picture or scan for this item."
                >
                    <WishlistRemoveButton itemId={itemId} name={item.name} />
                </ItemCard>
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
            <EmptyState
                icon={<IconScan size={32} aria-hidden="true" />}
                title="No 3D scans yet"
                action={
                    <Link
                        href="/my-store/upload"
                        className="btn btn-primary max-sm:h-11"
                    >
                        Scan an item
                    </Link>
                }
            >
                Your finished 3D scans will show up here, ready to download.
            </EmptyState>
        );
    }

    return (
        <>
            {total > scans.length && (
                <p className="mb-4 text-sm opacity-80">
                    Showing the {scans.length} most recent of your{" "}
                    {number(total)} scans.
                </p>
            )}
            <ul className="grid gap-4 lg:grid-cols-2">
                {scans.map((scan) => {
                    const name = scan.name.trim() || "Untitled scan";

                    return (
                        <li
                            key={scan.id}
                            className="card card-border hard-shadow-sm min-w-0 flex-row flex-wrap items-center gap-4 border-base-content bg-base-200 p-4 sm:flex-nowrap sm:gap-5 sm:p-5"
                        >
                            <ScanThumbnail
                                id={scan.id}
                                name={name}
                                hasPreview={scan.hasPreview}
                            />
                            <div className="min-w-0 flex-1">
                                <h3
                                    className="truncate font-display text-lg font-extrabold"
                                    title={name}
                                >
                                    {name}
                                </h3>
                                <p className="text-sm opacity-80">
                                    Completed{" "}
                                    <LocalDate
                                        iso={scan.completedAt.toISOString()}
                                    />
                                </p>
                            </div>
                            <a
                                href={scanModelUrl(scan.id)}
                                download
                                className="btn btn-outline btn-sm max-sm:h-11 max-sm:w-full sm:shrink-0"
                                aria-label={`Download ${name} as a .glb file`}
                            >
                                <IconDownload size={16} aria-hidden="true" />
                                Download .glb
                            </a>
                        </li>
                    );
                })}
            </ul>
        </>
    );
}

function StoresPanel({ stores }: { stores: ProfileData["stores"] }) {
    if (stores.length === 0) {
        return (
            <EmptyState
                icon={<IconBuildingStore size={32} aria-hidden="true" />}
                title="No stores yet"
                action={
                    <Link
                        href="/my-store"
                        className="btn btn-primary max-sm:h-11"
                    >
                        Create a store
                    </Link>
                }
            >
                A store holds the items you sell. You can have up to three.
                Create one, add items, then open it in a stall in the mall.
            </EmptyState>
        );
    }
    return (
        <ul className="grid gap-6 sm:grid-cols-2 lg:grid-cols-3">
            {stores.map((store) => (
                <li
                    key={store.id}
                    className="card card-border hard-shadow-sm min-w-0 overflow-hidden border-base-content bg-base-200"
                >
                    <div className="border-b-2 border-secondary bg-[var(--sign-board)] px-5 py-3">
                        <h3 className="line-clamp-2 font-sign text-lg break-words font-bold tracking-wider text-[var(--neon-coral)] uppercase [text-shadow:0_0_10px_rgb(255_75_75/0.55)]">
                            {store.name}
                        </h3>
                    </div>
                    <div className="card-body gap-3 p-5">
                        <p>
                            <span className="font-sign text-2xl font-bold">
                                {number(store.items.length)}
                            </span>{" "}
                            {plural(store.items.length, "item", "items")}
                        </p>
                        <Link
                            href={`/my-store?store=${encodeURIComponent(store.id)}`}
                            className="btn btn-outline max-sm:h-11"
                            aria-label={`Manage ${store.name}`}
                        >
                            Manage store
                        </Link>
                    </div>
                </li>
            ))}
        </ul>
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
            label: `Inventory (${number(inventory.length)})`,
            panel: <InventoryPanel inventory={inventory} />,
        },
        {
            id: "wishlist",
            label: `Wishlist (${number(wishlist.length)})`,
            panel: <WishlistPanel entries={wishlist} />,
        },
        {
            id: "scans",
            label: `Scan history (${number(scanCount)})`,
            panel: <ScanHistoryPanel scans={scans} total={scanCount} />,
        },
        {
            id: "stall",
            label: `My stores (${number(stores.length)})`,
            panel: <StoresPanel stores={stores} />,
        },
    ];
}

/** The admin tab's way to the mailing list page. */
function MailingListCard() {
    return (
        <section
            aria-labelledby="mailing-list-title"
            className="card card-border hard-shadow-sm max-w-2xl border-base-content bg-base-200"
        >
            <div className="card-body gap-5 text-base">
                <div>
                    <h2
                        id="mailing-list-title"
                        className="font-display text-2xl font-extrabold tracking-tight"
                    >
                        Mailing list
                    </h2>
                    <p className="mt-2 opacity-80">
                        The addresses people added with the “Join the market”
                        form at the bottom of every page. Copy them or download
                        them as a CSV file there.
                    </p>
                </div>
                <div>
                    <Link
                        href="/admin/newsletter"
                        className="btn btn-outline max-sm:h-11 max-sm:w-full"
                    >
                        <IconMail size={18} aria-hidden="true" />
                        Open the mailing list
                    </Link>
                </div>
            </div>
        </section>
    );
}

/** The coin the game draws beside the token count: teal with a cream ring. */
function TokenCoin({ className = "" }: { className?: string }) {
    return (
        <svg viewBox="0 0 22 22" className={className} aria-hidden="true">
            <circle cx="11" cy="11" r="11" fill="#00a896" />
            <circle
                cx="11"
                cy="11"
                r="6.5"
                fill="none"
                stroke="#f4f1de"
                strokeWidth="2"
            />
        </svg>
    );
}

/** The token counter, drawn like the one in the corner of the game. */
function TokenCounter({ balance }: { balance: number }) {
    return (
        <p className="inline-flex items-center gap-2.5 rounded-lg border-2 border-base-content bg-[var(--sign-board)] py-2 pr-4 pl-3 text-[#f4f1de]">
            <TokenCoin className="size-6 shrink-0" />
            <span className="font-sign text-2xl leading-none font-bold">
                {number(balance)}
            </span>
            <span className="text-sm opacity-80">
                {plural(balance, "token", "tokens")}
            </span>
        </p>
    );
}

export default async function Profile({
    searchParams,
}: {
    searchParams: Promise<{ tab?: string }>;
}) {
    const session = await getSessionDb();
    if (!session) redirect("/sign-in?redirect=/profile");

    const data = await getProfileData(session.db, session.user.id);
    const { level, user } = data;
    const nextLevel = number(level.level + 1);
    const xpLeft = level.xpForNextLevel - level.xpIntoLevel;
    const stats = [
        {
            value: data.inventory.length,
            label: plural(data.inventory.length, "Item", "Items"),
        },
        {
            value: data.stores.length,
            label: plural(data.stores.length, "Store", "Stores"),
        },
        {
            value: data.scanCount,
            label: plural(data.scanCount, "3D scan", "3D scans"),
        },
        {
            value: data.wishlist.length,
            label: "On wishlist",
        },
    ];

    const tabs = buildTabs(data);
    if (session.user.role === "Admin") {
        const codes = await listCodes(await headers());
        tabs.push({
            id: "approval-codes",
            label: "Admin",
            panel: (
                <div className="grid gap-6">
                    <ApprovalCodes codes={codes} />
                    <MailingListCard />
                </div>
            ),
        });
    }
    const { tab } = await searchParams;
    const activeTab = tabs.some((t) => t.id === tab) ? tab : "inventory";

    return (
        <main>
            <section className="relative overflow-hidden bg-base-200">
                <div className="relative mx-auto max-w-6xl px-6 py-12 lg:py-16">
                    <WallShapes
                        flip
                        className="absolute top-3 right-6 hidden w-36 lg:block"
                    />
                    <p className="sign text-sm">Member card</p>

                    <div className="mt-6 grid gap-8 lg:grid-cols-[minmax(0,1fr)_16rem] lg:items-start">
                        {/* The member card */}
                        <article className="card hard-shadow overflow-hidden border-2 border-base-content bg-base-100">
                            <div className="flex flex-wrap items-center justify-between gap-3 border-b-2 border-base-content bg-[var(--sign-board)] px-5 py-3 sm:px-6">
                                <p className="font-sign text-sm font-bold tracking-[0.2em] text-[var(--neon-coral)] uppercase [text-shadow:0_0_10px_rgb(255_75_75/0.55)]">
                                    ThriftWalk{" "}
                                    <span className="text-[var(--neon-teal)] [text-shadow:0_0_10px_rgb(0_168_150/0.6)]">
                                        Mall
                                    </span>
                                </p>
                                <p className="flex items-center gap-2 font-sign text-sm font-bold tracking-widest text-[#f4f1de] uppercase">
                                    Level
                                    <span className="stall-number">
                                        {number(level.level)}
                                    </span>
                                </p>
                            </div>

                            <div className="flex flex-col gap-6 p-5 sm:flex-row sm:p-8">
                                <div className="relative size-32 shrink-0 self-start sm:size-40">
                                    <div className="size-full overflow-hidden rounded-2xl border-2 border-base-content">
                                        <ProfileAvatar
                                            src={user.image}
                                            alt={`${user.name}’s profile photo`}
                                        />
                                    </div>
                                    <Link
                                        href="/profile/edit"
                                        className="btn btn-secondary btn-circle absolute -right-3 -bottom-3 size-11"
                                        aria-label="Change profile photo"
                                        title="Change profile photo"
                                    >
                                        <IconCamera
                                            size={20}
                                            aria-hidden="true"
                                        />
                                    </Link>
                                </div>

                                <div className="min-w-0 flex-1">
                                    <h1 className="font-display text-4xl leading-tight font-extrabold tracking-tight break-words sm:text-5xl">
                                        {user.name}
                                    </h1>
                                    <p className="mt-2 font-sign text-sm font-bold tracking-widest text-base-content uppercase night:text-[var(--neon-teal)]">
                                        Level {number(level.level)} ·{" "}
                                        {level.title}
                                    </p>
                                    {user.bio ? (
                                        <p className="mt-4 max-w-xl whitespace-pre-wrap break-words opacity-90">
                                            {user.bio}
                                        </p>
                                    ) : (
                                        <p className="mt-4 max-w-xl opacity-70">
                                            No bio yet.{" "}
                                            <Link
                                                href="/profile/edit"
                                                className="link font-semibold"
                                            >
                                                Add one
                                            </Link>
                                        </p>
                                    )}

                                    <div className="mt-6 max-w-md">
                                        <div className="flex items-baseline justify-between gap-3 font-sign text-sm font-bold">
                                            <span>
                                                {number(level.xpIntoLevel)} /{" "}
                                                {number(level.xpForNextLevel)}{" "}
                                                XP
                                            </span>
                                            <span className="opacity-80">
                                                {number(xpLeft)} to level{" "}
                                                {nextLevel}
                                            </span>
                                        </div>
                                        <progress
                                            className="progress progress-secondary mt-2 block h-4 w-full rounded-full border-2 border-base-content"
                                            value={level.xpIntoLevel}
                                            max={level.xpForNextLevel}
                                            aria-label={`Progress to level ${nextLevel}`}
                                        />
                                        <p className="mt-2 text-sm opacity-80">
                                            {XP_PER_SCAN} XP for each 3D scan
                                            you finish, {XP_PER_TOKEN} XP for
                                            each token you earn.
                                        </p>
                                    </div>
                                </div>
                            </div>

                            <div className="flex flex-wrap items-center gap-x-5 gap-y-3 border-t-2 border-base-content bg-base-200 px-5 py-4 sm:px-8">
                                <TokenCounter balance={data.tokenBalance} />
                                <p className="max-w-sm text-sm opacity-80">
                                    {DAILY_GRANT} free tokens the first time you
                                    enter the mall each day. Play with them in
                                    the casino.
                                </p>
                            </div>
                        </article>

                        {/* Actions */}
                        <nav aria-label="Profile actions">
                            <ul className="grid gap-3 sm:grid-cols-2 lg:grid-cols-1">
                                <li>
                                    <Link
                                        href="/profile/edit"
                                        className="btn btn-primary btn-block h-12"
                                    >
                                        <IconPencil
                                            size={18}
                                            aria-hidden="true"
                                        />
                                        Edit profile
                                    </Link>
                                </li>
                                <li>
                                    <Link
                                        href="/my-store"
                                        className="btn btn-secondary btn-block h-12"
                                    >
                                        <IconBuildingStore
                                            size={18}
                                            aria-hidden="true"
                                        />
                                        Open My Stores
                                    </Link>
                                </li>
                                <li>
                                    <Link
                                        href="/my-store/upload"
                                        className="btn btn-outline btn-block h-12"
                                    >
                                        <IconScan
                                            size={18}
                                            aria-hidden="true"
                                        />
                                        Scan an item
                                    </Link>
                                </li>
                                <li>
                                    {/* A POST: the proxy signs out only on a
                                        same-site POST to /sign-out. */}
                                    <form method="post" action="/sign-out">
                                        <button
                                            type="submit"
                                            className="btn btn-outline btn-block h-12"
                                        >
                                            <IconLogout
                                                size={18}
                                                aria-hidden="true"
                                            />
                                            Sign out
                                        </button>
                                    </form>
                                </li>
                            </ul>
                        </nav>
                    </div>

                    <dl className="mt-10 grid grid-cols-2 gap-4 md:grid-cols-4">
                        {stats.map((s) => (
                            <div
                                key={s.label}
                                className="card card-border hard-shadow-sm flex flex-col-reverse border-base-content bg-base-100 px-5 py-4"
                            >
                                <dt className="font-sign text-xs font-bold tracking-widest uppercase opacity-80">
                                    {s.label}
                                </dt>
                                <dd className="font-sign text-4xl font-bold">
                                    {number(s.value)}
                                </dd>
                            </div>
                        ))}
                    </dl>
                </div>
                <div className="wall-stripes" aria-hidden="true" />
                <div className="border-b-2 border-base-content" />
            </section>

            <section className="bg-base-100 py-14 lg:py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        eyebrow="Your shelf"
                        title="Items, saves and scans"
                        lead="Everything you sell, save and scan on ThriftWalk."
                    />
                    <div
                        role="tablist"
                        aria-label="Profile sections"
                        className="tabs tabs-border mt-10"
                    >
                        {tabs.map((t) => (
                            <Fragment key={t.id}>
                                <input
                                    type="radio"
                                    name="profile_tabs"
                                    className="tab h-12 font-sign text-sm font-bold tracking-wider uppercase not-checked:text-base-content/75 hover:text-base-content sm:text-base"
                                    aria-label={t.label}
                                    defaultChecked={t.id === activeTab}
                                />
                                <div className="tab-content pt-8">
                                    {t.panel}
                                </div>
                            </Fragment>
                        ))}
                    </div>
                </div>
            </section>
        </main>
    );
}
