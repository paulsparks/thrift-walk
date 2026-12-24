"use client";
import { useQuery } from "@tanstack/react-query";
import Image from "next/image";
import Link from "next/link";
import {
    type FormEvent,
    useCallback,
    useEffect,
    useId,
    useRef,
    useState,
} from "react";

import { ItemThumbnail } from "@/components/item-thumbnail";
import { fetchScans } from "@/components/scan-list";
import { SessionEnded } from "@/components/session-ended";
import { errorText } from "@/lib/error-text";
import { formatPrice, itemThumbnailUrl } from "@/lib/format";
import {
    SCAN_MAX_PHOTOS,
    SCAN_MIN_PHOTOS,
    SCANS_QUERY_KEY,
    scanPreviewUrl,
} from "@/lib/scan-config";

type Store = { id: string; name: string };
type Item = {
    id: string;
    name: string;
    details: string;
    priceCents?: number | null;
    externalUrl: string | null;
    imageAssetId: string | null;
    scanJobId: string | null;
    placementId: string | null;
};

// Limits enforced by the market service (lib/market/procedures.ts,
// lib/market/service.ts, lib/market/media.ts).
const STORE_LIMIT = 3;
const NAME_MAX = 120;
const DETAILS_MAX = 5000;
const URL_MAX = 2048;
const IMAGE_MAX_BYTES = 10 * 1024 * 1024;
const IMAGE_TYPES = ["image/jpeg", "image/png", "image/webp"];

class ApiError extends Error {
    constructor(
        public status: number,
        message: string,
    ) {
        super(message);
    }
}

async function readJson(r: Response) {
    try {
        return await r.json();
    } catch {
        return null;
    }
}

/**
 * An answer of 401 leaves the page as it is, since there may be a half-typed
 * item on it: ErrorText says how to sign in again without losing that.
 */
const SESSION_ENDED = "Your session ended.";
function sessionEnded(): never {
    throw new ApiError(401, SESSION_ENDED);
}
function ErrorText({
    message,
    task = "try again",
}: {
    message: string;
    /** What to come back for once signed in again. */
    task?: string;
}) {
    return message === SESSION_ENDED ? (
        <SessionEnded back="/my-store" task={task} />
    ) : (
        message
    );
}

async function api(path: string, method = "GET", body?: unknown) {
    const r = await fetch(`/api/market/${path}`, {
        method,
        credentials: "same-origin",
        cache: "no-store",
        headers: body ? { "Content-Type": "application/json" } : undefined,
        body: body ? JSON.stringify(body) : undefined,
    });
    if (r.status === 401) sessionEnded();
    const data = await readJson(r);
    if (!r.ok || !data)
        throw new ApiError(
            r.status,
            data?.message || "Something went wrong. Try again.",
        );
    return data;
}

/**
 * The same rules the server applies to a listing link (listingUrl in
 * lib/market/validation.ts), checked first so the seller sees them inline.
 */
export function listingUrlProblem(value: string) {
    const raw = value.trim();
    if (!raw) return "Enter the link to your listing.";
    if (raw.length > URL_MAX)
        return `Keep the link to ${URL_MAX} characters or fewer.`;
    let url: URL;
    try {
        url = new URL(raw);
    } catch {
        return "Enter the full link, starting with https://";
    }
    if (url.protocol !== "https:")
        return "Use a secure link that starts with https://";
    if (url.username || url.password)
        return "Remove the username or password from the link.";
    // The server stores this form, in which "é" becomes "%C3%A9".
    if (url.href.length > URL_MAX)
        return `This link is too long. Links can have ${URL_MAX} characters, and accented or non-Latin letters count as several.`;
    return "";
}

/**
 * A stored listing link as it may be put in an href: only a plain HTTPS link
 * (no user name or password), as the game and the server's rules allow.
 * Older items may hold anything, so anything else is treated as no link.
 */
function safeListing(url: string | null) {
    if (!url) return null;
    try {
        const parsed = new URL(url);
        if (parsed.protocol !== "https:" || parsed.username || parsed.password)
            return null;
        return {
            href: parsed.href,
            host: parsed.hostname.replace(/^www\./, ""),
        };
    } catch {
        return null;
    }
}

export function OwnerInventory({
    name,
    itemLimit,
}: {
    name: string;
    /** The most items one store may hold. */
    itemLimit: number;
}) {
    const [stores, setStores] = useState<Store[]>([]),
        [selected, setSelected] = useState("");
    // The items last loaded, and the store they belong to.
    const [inventory, setInventory] = useState<{
            storeId: string;
            items: Item[];
        } | null>(null),
        [loadError, setLoadError] = useState(""),
        [actionError, setActionError] = useState(""),
        [notice, setNotice] = useState(""),
        [busy, setBusy] = useState(false),
        [loading, setLoading] = useState(true),
        [loaded, setLoaded] = useState(false);
    const [editing, setEditing] = useState<Partial<Item> | null>(null);
    const [storeName, setStoreName] = useState(`${name}’s Store`);
    const [creating, setCreating] = useState(false);
    const [deleting, setDeleting] = useState<Store | null>(null);
    const [confirmRemove, setConfirmRemove] = useState("");
    const deleteRequest = useRef({ storeId: "", id: "" });
    const generation = useRef(0),
        selectedRef = useRef(""),
        createRequest = useRef({ name: "", id: "" });
    const deleteRef = useRef<HTMLElement>(null);

    /**
     * Reloads the stores and the selected store's items. A silent refresh
     * (when the window regains focus) leaves the controls enabled, so the
     * click that focused the window still lands.
     */
    const refresh = useCallback(async ({ silent = false } = {}) => {
        const version = ++generation.current;
        if (!silent) setLoading(true);
        try {
            const data = await api("stores");
            if (version !== generation.current) return;
            setStores(data.stores);
            setLoaded(true);
            const context =
                selectedRef.current ||
                new URLSearchParams(window.location.search).get("store") ||
                "";
            const id =
                data.stores.find((s: Store) => s.id === context)?.id ||
                data.stores[0]?.id ||
                "";
            selectedRef.current = id;
            setSelected(id);
            if (id) {
                const inv = await api(
                    `inventory?storeId=${encodeURIComponent(id)}`,
                );
                if (version !== generation.current) return;
                setInventory({ storeId: id, items: inv.items });
            } else setInventory(null);
            setLoadError("");
        } catch (e) {
            if (version === generation.current) setLoadError(errorText(e));
        } finally {
            if (version === generation.current) setLoading(false);
        }
    }, []);
    useEffect(() => {
        void refresh();
        const focus = () => {
            void refresh({ silent: true });
        };
        window.addEventListener("focus", focus);
        return () => {
            generation.current++;
            window.removeEventListener("focus", focus);
        };
    }, [refresh]);
    // A status message reads once and then clears.
    useEffect(() => {
        if (!notice) return;
        const timer = window.setTimeout(() => setNotice(""), 6000);
        return () => window.clearTimeout(timer);
    }, [notice]);
    useEffect(() => {
        if (deleting) deleteRef.current?.focus();
    }, [deleting]);

    // Runs one store/item change with the shared busy and error handling.
    async function mutate(
        fn: () => Promise<void>,
        onError?: () => Promise<void>,
    ) {
        setBusy(true);
        setActionError("");
        setNotice("");
        try {
            await fn();
        } catch (e) {
            setActionError(errorText(e));
            await onError?.();
        } finally {
            setBusy(false);
        }
    }
    async function createStore(e: FormEvent) {
        e.preventDefault();
        const name = storeName.trim();
        if (busy || !name) return;
        if (createRequest.current.name !== name)
            createRequest.current = {
                name,
                id: crypto.randomUUID(),
            };
        await mutate(async () => {
            const s = await api("stores", "POST", {
                name,
                requestId: createRequest.current.id,
            });
            selectedRef.current = s.id;
            setEditing(null);
            setDeleting(null);
            await refresh();
            createRequest.current = { name: "", id: "" };
            setCreating(false);
            setStoreName("");
            setNotice(`Created “${name}”. Add your first item next.`);
        });
    }
    async function remove(item: Item) {
        if (busy) return;
        await mutate(
            async () => {
                await api("item", "DELETE", {
                    id: item.id,
                    storeId: selected,
                    requestId: crypto.randomUUID(),
                });
                setConfirmRemove("");
                if (editing?.id === item.id) setEditing(null);
                await refresh();
                setNotice(`Removed “${item.name}”.`);
            },
            () => refresh({ silent: true }),
        );
    }
    async function deleteStore() {
        if (!deleting || busy) return;
        const store = deleting;
        if (deleteRequest.current.storeId !== store.id)
            deleteRequest.current = {
                storeId: store.id,
                id: crypto.randomUUID(),
            };
        await mutate(async () => {
            await api("stores", "DELETE", {
                id: store.id,
                requestId: deleteRequest.current.id,
            });
            setDeleting(null);
            setEditing(null);
            setConfirmRemove("");
            selectedRef.current = "";
            setSelected("");
            setInventory(null);
            await refresh();
            setNotice(`Deleted “${store.name}”.`);
        });
    }
    function selectStore(id: string) {
        if (id === selected) return;
        selectedRef.current = id;
        setSelected(id);
        setInventory(null);
        setEditing(null);
        setDeleting(null);
        setConfirmRemove("");
        void refresh();
    }

    const store = stores.find((s) => s.id === selected);
    // A failed load is not an empty store, so the two are kept apart.
    const itemsLoaded = !!selected && inventory?.storeId === selected;
    const items = itemsLoaded ? inventory.items : [];
    const full = items.length >= itemLimit;
    const showEmpty = itemsLoaded && !loading && !items.length && !editing;
    const onDisplay = items.filter((item) => item.placementId).length;
    const needsLink = items.filter(
        (item) => !safeListing(item.externalUrl),
    ).length;
    const atLimit = stores.length >= STORE_LIMIT;
    const showCreate = creating || (loaded && !stores.length);

    return (
        <>
            <div className="bg-base-100">
                <div className="mx-auto max-w-6xl space-y-10 px-6 py-10 sm:py-14">
                    <p
                        role="status"
                        aria-live="polite"
                        className={
                            notice
                                ? "alert alert-success border-2 border-base-content"
                                : "sr-only"
                        }
                    >
                        {notice}
                    </p>
                    {loadError && (
                        <div
                            role="alert"
                            className="alert alert-error flex flex-wrap border-2 border-base-content"
                        >
                            <span className="flex-1">
                                {loaded
                                    ? "Could not refresh your stores."
                                    : "Could not load your stores."}{" "}
                                <ErrorText message={loadError} />
                            </span>
                            <button
                                type="button"
                                className="btn btn-sm max-sm:h-11"
                                disabled={loading}
                                onClick={() => void refresh()}
                            >
                                Retry
                            </button>
                            {loaded && (
                                <button
                                    type="button"
                                    className="btn btn-sm max-sm:h-11"
                                    onClick={() => setLoadError("")}
                                >
                                    Dismiss
                                </button>
                            )}
                        </div>
                    )}
                    {actionError && (
                        <div
                            role="alert"
                            className="alert alert-error flex flex-wrap border-2 border-base-content"
                        >
                            <span className="flex-1">
                                <ErrorText message={actionError} />
                            </span>
                            <button
                                type="button"
                                className="btn btn-sm max-sm:h-11"
                                onClick={() => setActionError("")}
                            >
                                Dismiss
                            </button>
                        </div>
                    )}

                    {!loaded && loading && (
                        <p
                            role="status"
                            className="flex items-center gap-3 font-sign uppercase tracking-widest text-base-content/80"
                        >
                            <span className="loading loading-spinner" />
                            <span>Loading your stores…</span>
                        </p>
                    )}

                    {loaded && !stores.length && (
                        <section
                            aria-labelledby="first-store-heading"
                            className="space-y-6"
                        >
                            <div>
                                <p className="sign sign-teal text-xs">
                                    Step 1 of 4
                                </p>
                                <h2
                                    id="first-store-heading"
                                    className="mt-4 font-display text-3xl font-extrabold tracking-tight sm:text-4xl"
                                >
                                    Start with a store
                                </h2>
                                <p className="mt-2 max-w-2xl text-base-content/80">
                                    A store holds the items you show in the
                                    mall. Its name goes on your stall’s name
                                    board when you open it there. You can have
                                    up to {STORE_LIMIT}.
                                </p>
                            </div>
                        </section>
                    )}

                    {stores.length > 0 && (
                        <section
                            aria-labelledby="stores-heading"
                            className="space-y-5"
                        >
                            <div className="flex flex-wrap items-baseline justify-between gap-3">
                                <h2
                                    id="stores-heading"
                                    className="font-display text-2xl font-extrabold tracking-tight"
                                >
                                    Choose a store
                                </h2>
                                <p className="font-sign text-sm uppercase tracking-widest text-base-content/80">
                                    {stores.length} of {STORE_LIMIT} stores
                                </p>
                            </div>
                            <ul className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
                                {stores.map((s, i) => {
                                    const active = s.id === selected;
                                    return (
                                        <li key={s.id} className="min-w-0">
                                            <button
                                                type="button"
                                                aria-pressed={active}
                                                disabled={busy}
                                                onClick={() =>
                                                    selectStore(s.id)
                                                }
                                                className={`card card-border flex h-full w-full min-w-0 flex-col items-start gap-3 border-base-content p-4 text-left transition-colors disabled:cursor-not-allowed disabled:opacity-60 ${active ? "bg-base-300 hard-shadow-sm" : "bg-base-200 hover:bg-base-300"}`}
                                            >
                                                <span className="flex w-full items-center justify-between gap-2 font-sign text-xs uppercase tracking-widest text-base-content/80">
                                                    Store {i + 1}
                                                    {active && (
                                                        <span className="badge badge-secondary badge-sm font-sans normal-case tracking-normal">
                                                            Open below
                                                        </span>
                                                    )}
                                                </span>
                                                <span className="sign max-w-full text-sm">
                                                    <span className="truncate">
                                                        {s.name}
                                                    </span>
                                                </span>
                                            </button>
                                        </li>
                                    );
                                })}
                                <li className="min-w-0">
                                    <button
                                        type="button"
                                        aria-expanded={creating}
                                        aria-controls="create-store"
                                        disabled={busy || atLimit}
                                        onClick={() => {
                                            setCreating(!creating);
                                            setActionError("");
                                        }}
                                        className="flex h-full min-h-24 w-full flex-col items-start justify-center gap-1 rounded-box border-2 border-dashed border-base-content/60 p-4 text-left transition-colors hover:bg-base-200 disabled:cursor-not-allowed"
                                    >
                                        <span className="font-display text-lg font-bold">
                                            {creating
                                                ? "Cancel new store"
                                                : "+ New store"}
                                        </span>
                                        <span className="text-sm text-base-content/80">
                                            {atLimit
                                                ? `You have ${STORE_LIMIT} of ${STORE_LIMIT}. Delete one to make another.`
                                                : `${STORE_LIMIT - stores.length} more ${STORE_LIMIT - stores.length === 1 ? "store" : "stores"} allowed`}
                                        </span>
                                    </button>
                                </li>
                            </ul>
                        </section>
                    )}

                    {showCreate && (
                        <form
                            id="create-store"
                            onSubmit={createStore}
                            className="card card-border hard-shadow-sm border-base-content bg-base-200 p-5 sm:p-6"
                        >
                            <h2 className="font-display text-xl font-bold">
                                {stores.length
                                    ? "Make another store"
                                    : "Name your store"}
                            </h2>
                            <div className="mt-4 flex flex-col gap-4 sm:flex-row sm:items-end">
                                <label className="grid flex-1 gap-2">
                                    <span className="text-sm font-semibold">
                                        Store name
                                    </span>
                                    <input
                                        className="input w-full border-base-content"
                                        value={storeName}
                                        maxLength={NAME_MAX}
                                        required
                                        aria-describedby="store-name-help"
                                        onChange={(e) =>
                                            setStoreName(e.target.value)
                                        }
                                        disabled={busy || atLimit}
                                    />
                                </label>
                                <button
                                    type="submit"
                                    className="btn btn-primary max-sm:h-11"
                                    disabled={
                                        busy ||
                                        loading ||
                                        atLimit ||
                                        !storeName.trim()
                                    }
                                >
                                    {busy && (
                                        <span className="loading loading-spinner loading-sm" />
                                    )}
                                    <span>Create store</span>
                                </button>
                            </div>
                            <p
                                id="store-name-help"
                                className="mt-2 text-sm text-base-content/80"
                            >
                                Up to {NAME_MAX} characters. Everyone in the
                                mall sees it on your stall’s name board.
                            </p>
                        </form>
                    )}

                    {store && (
                        <section
                            aria-labelledby="store-heading"
                            className="space-y-6"
                        >
                            <div className="flex flex-wrap items-end justify-between gap-4 border-b-2 border-base-content pb-5">
                                <div className="min-w-0">
                                    <p className="font-sign text-xs uppercase tracking-widest text-base-content/80">
                                        Items in
                                    </p>
                                    <h2
                                        id="store-heading"
                                        className="break-words font-display text-3xl font-extrabold tracking-tight"
                                    >
                                        {store.name}
                                    </h2>
                                    <p className="mt-1 text-sm text-base-content/80">
                                        {itemsLoaded
                                            ? `${items.length} of ${itemLimit} items · ${onDisplay} on display in the mall`
                                            : "Items not loaded yet"}
                                        {needsLink > 0 &&
                                            ` · ${needsLink} ${needsLink === 1 ? "needs" : "need"} a listing link`}
                                    </p>
                                    {full && (
                                        <p className="mt-1 text-sm font-semibold">
                                            This store is full. Remove an item
                                            to add another.
                                        </p>
                                    )}
                                </div>
                                <div className="flex flex-wrap gap-3">
                                    <button
                                        type="button"
                                        className="btn btn-ghost-outline border-base-content max-sm:h-11"
                                        disabled={busy || loading}
                                        onClick={() => void refresh()}
                                    >
                                        Refresh
                                    </button>
                                    <button
                                        type="button"
                                        className="btn btn-primary max-sm:h-11"
                                        disabled={
                                            busy || loading || !!editing || full
                                        }
                                        onClick={() => {
                                            setActionError("");
                                            setEditing({});
                                        }}
                                    >
                                        Add item
                                    </button>
                                </div>
                            </div>

                            {editing && (
                                <ItemForm
                                    key={`${selected}:${editing.id || "new"}`}
                                    item={editing}
                                    storeId={selected}
                                    onCancel={() => setEditing(null)}
                                    onGone={() =>
                                        setInventory(
                                            inventory && {
                                                ...inventory,
                                                items: items.filter(
                                                    (i) => i.id !== editing.id,
                                                ),
                                            },
                                        )
                                    }
                                    onSaved={(title) => {
                                        const wasEdit = !!editing.id;
                                        setEditing(null);
                                        setNotice(
                                            wasEdit
                                                ? `Saved changes to “${title}”.`
                                                : `Added “${title}”.`,
                                        );
                                        void refresh();
                                    }}
                                />
                            )}

                            {loading && (
                                <p
                                    role="status"
                                    className="flex items-center gap-3 text-base-content/80"
                                >
                                    <span className="loading loading-spinner loading-sm" />
                                    <span>Loading items…</span>
                                </p>
                            )}

                            {showEmpty && (
                                <div className="rounded-box border-2 border-dashed border-base-content/60 px-6 py-12 text-center">
                                    <h3 className="font-display text-2xl font-bold">
                                        Room for your first item
                                    </h3>
                                    <p className="mx-auto mt-2 max-w-md text-base-content/80">
                                        Add an item with a picture or a finished
                                        3D scan and the link to where it is for
                                        sale.
                                    </p>
                                    <button
                                        type="button"
                                        className="btn btn-primary mt-6 max-sm:h-11"
                                        disabled={busy}
                                        onClick={() => setEditing({})}
                                    >
                                        Add an item
                                    </button>
                                </div>
                            )}

                            {items.length > 0 && (
                                <ul className="grid gap-6 sm:grid-cols-2 lg:grid-cols-3">
                                    {items.map((item) => (
                                        <ItemCard
                                            key={item.id}
                                            item={item}
                                            disabled={busy || loading}
                                            confirming={
                                                confirmRemove === item.id
                                            }
                                            onEdit={() => {
                                                setActionError("");
                                                setConfirmRemove("");
                                                setEditing(item);
                                            }}
                                            onAskRemove={() =>
                                                setConfirmRemove(item.id)
                                            }
                                            onCancelRemove={() =>
                                                setConfirmRemove("")
                                            }
                                            onRemove={() => void remove(item)}
                                        />
                                    ))}
                                </ul>
                            )}

                            <div className="flex flex-wrap items-center justify-between gap-3 border-t-2 border-base-content/20 pt-6">
                                <p className="text-sm text-base-content/80">
                                    Deleting a store removes its items and frees
                                    its stall.
                                </p>
                                <button
                                    type="button"
                                    className="btn btn-ghost-outline border-base-content max-sm:h-11"
                                    disabled={busy || !!deleting}
                                    onClick={() => setDeleting(store)}
                                >
                                    Delete this store
                                </button>
                            </div>

                            {deleting && (
                                <section
                                    ref={deleteRef}
                                    tabIndex={-1}
                                    className="card card-border border-error bg-base-200 p-5 sm:p-6"
                                    aria-labelledby="delete-store-heading"
                                >
                                    <h3
                                        id="delete-store-heading"
                                        className="break-words font-display text-xl font-bold"
                                    >
                                        Delete “{deleting.name}”?
                                    </h3>
                                    <p className="my-3">
                                        All items in this store are removed and
                                        taken off display in the mall. If the
                                        store is open in a stall, the stall is
                                        freed. This cannot be undone.
                                    </p>
                                    <div className="flex flex-wrap gap-3">
                                        <button
                                            type="button"
                                            className="btn btn-error max-sm:h-11"
                                            disabled={busy}
                                            onClick={() => void deleteStore()}
                                        >
                                            {busy && (
                                                <span className="loading loading-spinner loading-sm" />
                                            )}
                                            <span>
                                                {busy
                                                    ? "Deleting…"
                                                    : "Delete store permanently"}
                                            </span>
                                        </button>
                                        <button
                                            type="button"
                                            className="btn btn-ghost-outline border-base-content max-sm:h-11"
                                            disabled={busy}
                                            onClick={() => setDeleting(null)}
                                        >
                                            Keep it
                                        </button>
                                    </div>
                                </section>
                            )}
                        </section>
                    )}
                </div>
            </div>
            <NextSteps
                current={
                    loaded && !stores.length
                        ? 1
                        : !itemsLoaded
                          ? 0
                          : !items.length
                            ? 2
                            : 3
                }
            />
        </>
    );
}

function ItemCard({
    item,
    disabled,
    confirming,
    onEdit,
    onAskRemove,
    onCancelRemove,
    onRemove,
}: {
    item: Item;
    disabled: boolean;
    confirming: boolean;
    onEdit: () => void;
    onAskRemove: () => void;
    onCancelRemove: () => void;
    onRemove: () => void;
}) {
    const hasMedia = !!(item.imageAssetId || item.scanJobId);
    const listing = safeListing(item.externalUrl);
    return (
        <li className="card card-border hard-shadow-sm flex min-w-0 flex-col overflow-hidden border-base-content bg-base-200">
            <ItemThumbnail
                item={item}
                sizes="(max-width: 639px) 100vw, (max-width: 1023px) 50vw, 33vw"
                empty="No picture or scan yet. Edit to add one."
            >
                <span className="sign sign-cream absolute left-3 top-3 text-[0.65rem]">
                    {item.scanJobId ? "3D model" : "Picture"}
                </span>
            </ItemThumbnail>
            <div className="flex flex-1 flex-col gap-3 p-5">
                <div className="flex flex-wrap items-center gap-2">
                    <span
                        className={`badge badge-sm border-base-content ${item.placementId ? "badge-secondary" : "badge-outline"}`}
                    >
                        {item.placementId ? "On display" : "Not on display"}
                    </span>
                    {item.priceCents != null && (
                        <span className="badge badge-sm badge-outline border-base-content font-sign">
                            {formatPrice(item.priceCents)}
                        </span>
                    )}
                </div>
                <h3 className="break-words font-display text-xl font-bold">
                    {item.name}
                </h3>
                <p className="line-clamp-3 whitespace-pre-wrap break-words text-sm text-base-content/80">
                    {item.details}
                </p>
                {listing ? (
                    <p className="text-sm">
                        <span className="text-base-content/80">Listed on </span>
                        <a
                            className="link font-semibold break-all"
                            href={listing.href}
                            target="_blank"
                            rel="noopener noreferrer"
                            aria-label={`View the listing for ${item.name} on ${listing.host} (opens in a new tab)`}
                        >
                            {listing.host} <span aria-hidden="true">↗</span>
                        </a>
                    </p>
                ) : (
                    <p className="rounded-field border-2 border-dashed border-base-content/60 px-3 py-2 text-sm">
                        {item.externalUrl
                            ? "This listing link is not a secure https:// link. Edit the item to fix it before you set it out in the mall."
                            : "No listing link yet. Add one before you set this item out in the mall."}
                    </p>
                )}
                {!hasMedia && (
                    <p className="rounded-field border-2 border-dashed border-base-content/60 px-3 py-2 text-sm">
                        Needs a picture or a 3D scan before it can go on
                        display.
                    </p>
                )}
                <div className="mt-auto pt-3">
                    {confirming ? (
                        <div className="rounded-box border-2 border-error p-3">
                            <p className="text-sm font-semibold">
                                Remove this item?
                                {item.placementId
                                    ? " It also comes off display in the mall."
                                    : ""}
                            </p>
                            <div className="mt-3 flex flex-wrap gap-2">
                                <button
                                    type="button"
                                    className="btn btn-error btn-sm max-sm:h-11"
                                    disabled={disabled}
                                    onClick={onRemove}
                                >
                                    {disabled && (
                                        <span className="loading loading-spinner loading-xs" />
                                    )}
                                    <span>Remove item</span>
                                </button>
                                <button
                                    type="button"
                                    className="btn btn-ghost-outline border-base-content btn-sm max-sm:h-11"
                                    disabled={disabled}
                                    onClick={onCancelRemove}
                                >
                                    Keep it
                                </button>
                            </div>
                        </div>
                    ) : (
                        <div className="flex gap-3">
                            <button
                                type="button"
                                className="btn btn-ghost-outline border-base-content flex-1 max-sm:h-11"
                                disabled={disabled}
                                onClick={onEdit}
                                aria-label={`Edit ${item.name}`}
                            >
                                Edit
                            </button>
                            <button
                                type="button"
                                className="btn btn-ghost-outline border-base-content flex-1 max-sm:h-11"
                                disabled={disabled}
                                onClick={onAskRemove}
                                aria-label={`Remove ${item.name}`}
                            >
                                Remove
                            </button>
                        </div>
                    )}
                </div>
            </div>
        </li>
    );
}

/** The real order of getting an item from this page onto a stall. */
const STEPS = [
    {
        title: "Create a store",
        text: `Here, on this page. You can have up to ${STORE_LIMIT} stores, each with its own items.`,
    },
    {
        title: "Add items",
        text: "Each needs a title, a description, a picture or a finished 3D scan, and an https link to where it is for sale.",
    },
    {
        title: "Claim a stall",
        text: "Enter the mall, walk up to a free stall’s sign and press E (USE on a phone), then pick the store to open there.",
    },
    {
        title: "Set your items out",
        text: "Open your bag (Tab, or BAG on a phone) and choose Place. Pictures hang on the wall boards; 3D models stand on the tables.",
    },
];

function NextSteps({ current }: { current: number }) {
    return (
        <section aria-labelledby="next-steps-heading" className="section-dark">
            <div className="tile-band" aria-hidden="true" />
            <div className="mx-auto max-w-6xl px-6 py-12 sm:py-14">
                <div className="flex flex-wrap items-end justify-between gap-4">
                    <div>
                        <p className="sign sign-teal text-xs">
                            From here to the mall
                        </p>
                        <h2
                            id="next-steps-heading"
                            className="mt-4 font-display text-3xl font-extrabold tracking-tight"
                        >
                            How your items get on display
                        </h2>
                    </div>
                    {/* A plain link: /play is a route handler that redirects
                        to the game, not a page. */}
                    <a href="/play" className="btn btn-secondary max-sm:h-11">
                        Enter the mall
                    </a>
                </div>
                <ol className="mt-8 grid gap-6 sm:grid-cols-2 lg:grid-cols-4">
                    {STEPS.map((step, i) => (
                        <li
                            key={step.title}
                            aria-current={
                                i + 1 === current ? "step" : undefined
                            }
                            className={`rounded-box border-2 p-5 ${i + 1 === current ? "border-secondary" : "border-neutral-content/30"}`}
                        >
                            <span className="stall-number text-sm">
                                {String(i + 1).padStart(2, "0")}
                            </span>
                            <h3 className="mt-3 font-display text-lg font-bold">
                                {step.title}
                            </h3>
                            <p className="mt-1 text-sm text-neutral-content/80">
                                {step.text}
                            </p>
                        </li>
                    ))}
                </ol>
                <p className="mt-6 text-sm text-neutral-content/80">
                    Giving up a stall, or leaving the mall for more than two
                    minutes, takes your items off display. The store remembers
                    where they were and puts them back the next time you open it
                    in a stall.
                </p>
            </div>
        </section>
    );
}

function ItemForm({
    item,
    storeId,
    onCancel,
    onGone,
    onSaved,
}: {
    item: Partial<Item>;
    storeId: string;
    onCancel: () => void;
    /** The item was deleted somewhere else, such as in another tab. */
    onGone: () => void;
    onSaved: (title: string) => void;
}) {
    const ids = useId();
    const [busy, setBusy] = useState(false),
        [error, setError] = useState("");
    // Retain exactly the same request after an ambiguous network failure.
    const pending = useRef<{ fingerprint: string; requestId: string } | null>(
            null,
        ),
        imageId = useRef(item.imageAssetId || "");
    const uploadedFile = useRef("");
    const [mediaType, setMediaType] = useState(
        item.scanJobId ? "model" : "image",
    );
    const [scanJobId, setScanJobId] = useState(item.scanJobId || "");
    const [urlProblem, setUrlProblem] = useState("");
    const [imageProblem, setImageProblem] = useState("");
    const [preview, setPreview] = useState("");
    const [detailsLength, setDetailsLength] = useState(
        item.details?.length ?? 0,
    );
    const formRef = useRef<HTMLFormElement>(null);
    const titleRef = useRef<HTMLInputElement>(null);
    const errorRef = useRef<HTMLDivElement>(null);
    const scans = useQuery({
        queryKey: SCANS_QUERY_KEY,
        queryFn: fetchScans,
        enabled: mediaType === "model",
    });
    const completedScans = (scans.data || []).filter(
        (scan) => scan.status === "Completed",
    );

    useEffect(() => {
        formRef.current?.scrollIntoView({ block: "nearest" });
        titleRef.current?.focus({ preventScroll: true });
    }, []);
    // Free the chosen picture's preview once it is replaced or the form closes.
    useEffect(() => {
        if (!preview) return;
        return () => URL.revokeObjectURL(preview);
    }, [preview]);
    useEffect(() => {
        if (error) errorRef.current?.focus();
    }, [error]);

    function chooseImage(file: File | undefined) {
        setPreview(file?.size ? URL.createObjectURL(file) : "");
        if (!file?.size) {
            // Back to the item's own picture, even if a save that failed had
            // already uploaded another one.
            imageId.current = item.imageAssetId || "";
            uploadedFile.current = "";
            return setImageProblem("");
        }
        if (!IMAGE_TYPES.includes(file.type))
            return setImageProblem("Choose a JPEG, PNG or WebP image.");
        if (file.size > IMAGE_MAX_BYTES)
            return setImageProblem(
                "That image is larger than 10 MB. Choose a smaller one.",
            );
        setImageProblem("");
    }

    async function submit(e: FormEvent<HTMLFormElement>) {
        e.preventDefault();
        if (busy) return;
        const form = new FormData(e.currentTarget);
        const problem = listingUrlProblem(String(form.get("externalUrl")));
        setUrlProblem(problem);
        if (problem || (mediaType === "image" && imageProblem)) {
            setError("Fix the highlighted fields, then save again.");
            return;
        }
        setBusy(true);
        setError("");
        try {
            const image = mediaType === "image" ? form.get("image") : null;
            const fileKey =
                image instanceof File
                    ? `${image.name}:${image.size}:${image.lastModified}`
                    : "";
            if (
                image instanceof File &&
                image.size &&
                uploadedFile.current !== fileKey
            ) {
                const data = new FormData();
                data.set("image", image);
                const r = await fetch("/api/market/upload", {
                    method: "POST",
                    body: data,
                });
                if (r.status === 401) sessionEnded();
                const uploaded = await readJson(r);
                if (!r.ok || !uploaded?.id)
                    throw new Error(
                        uploaded?.message ||
                            "The picture did not upload. Try again.",
                    );
                imageId.current = uploaded.id;
                uploadedFile.current = fileKey;
            }
            if (mediaType === "image" && !imageId.current)
                throw new Error("Choose a picture of the item.");
            if (mediaType === "model" && !scanJobId)
                throw new Error("Choose a finished 3D scan.");
            const title = String(form.get("name") ?? "").trim();
            const body = {
                id: item.id,
                storeId,
                name: form.get("name"),
                details: form.get("details"),
                externalUrl: String(form.get("externalUrl") ?? "").trim(),
                imageAssetId: mediaType === "image" ? imageId.current : null,
                scanJobId: mediaType === "model" ? scanJobId : null,
            };
            const fingerprint = JSON.stringify(body);
            if (pending.current?.fingerprint !== fingerprint)
                pending.current = {
                    fingerprint,
                    requestId: crypto.randomUUID(),
                };
            await api("item", "POST", {
                ...body,
                requestId: pending.current.requestId,
            });
            onSaved(title);
        } catch (e) {
            setError(errorText(e));
            if (e instanceof ApiError && e.status === 404) onGone();
        } finally {
            setBusy(false);
        }
    }

    const switching =
        !!item.id &&
        !!item.placementId &&
        (mediaType === "model") !== !!item.scanJobId;
    const currentImage =
        preview ||
        (item.imageAssetId && mediaType === "image"
            ? itemThumbnailUrl({
                  imageAssetId: item.imageAssetId,
                  scanJobId: null,
              })
            : "");
    const fieldClass = "grid gap-2";
    const labelClass = "text-sm font-semibold";
    const helpClass = "text-sm text-base-content/80";

    return (
        <form
            ref={formRef}
            onSubmit={submit}
            aria-labelledby={`${ids}-heading`}
            className="card card-border hard-shadow scroll-mt-24 border-base-content bg-base-200 p-5 sm:p-8"
        >
            <div className="flex flex-wrap items-center justify-between gap-3">
                <h3
                    id={`${ids}-heading`}
                    className="min-w-0 font-display text-2xl font-extrabold wrap-anywhere"
                >
                    {item.id ? `Edit “${item.name}”` : "Add an item"}
                </h3>
                <p className="sign sign-teal text-[0.65rem]">
                    {item.id ? "Editing" : "New item"}
                </p>
            </div>
            {error && (
                <div
                    ref={errorRef}
                    tabIndex={-1}
                    role="alert"
                    className="alert alert-error mt-4 border-2 border-base-content"
                >
                    <span>
                        <ErrorText message={error} task="save" />
                    </span>
                </div>
            )}
            {!item.id && (
                <p className={`mt-2 max-w-2xl ${helpClass}`}>
                    Other members can see the items in your stores, on display
                    or not.
                </p>
            )}
            <fieldset disabled={busy} className="mt-6 grid gap-6">
                <div className="grid gap-6 lg:grid-cols-2">
                    <div className="grid content-start gap-6">
                        <label className={fieldClass}>
                            <span className={labelClass}>Title</span>
                            <input
                                ref={titleRef}
                                name="name"
                                className="input w-full border-base-content"
                                required
                                maxLength={NAME_MAX}
                                defaultValue={item.name}
                                aria-describedby={`${ids}-name-help`}
                            />
                            <span id={`${ids}-name-help`} className={helpClass}>
                                Up to {NAME_MAX} characters. Shown when a
                                visitor looks at the item in the mall.
                            </span>
                        </label>
                        <label className={fieldClass}>
                            <span className={labelClass}>Description</span>
                            <textarea
                                name="details"
                                className="textarea min-h-32 w-full border-base-content"
                                required
                                maxLength={DETAILS_MAX}
                                defaultValue={item.details}
                                onChange={(e) =>
                                    setDetailsLength(e.target.value.length)
                                }
                                aria-describedby={`${ids}-details-help`}
                            />
                            <span
                                id={`${ids}-details-help`}
                                className={`${helpClass} flex justify-between gap-3`}
                            >
                                <span>
                                    Condition, size, era: whatever a buyer
                                    should know.
                                </span>
                                <span className="font-sign">
                                    {detailsLength}/{DETAILS_MAX}
                                </span>
                            </span>
                        </label>
                        <label className={fieldClass}>
                            <span className={labelClass}>Listing link</span>
                            <input
                                name="externalUrl"
                                type="url"
                                inputMode="url"
                                autoComplete="url"
                                placeholder="https://"
                                className={`input w-full ${urlProblem ? "input-error" : "border-base-content"}`}
                                required
                                maxLength={URL_MAX}
                                defaultValue={item.externalUrl || ""}
                                aria-invalid={!!urlProblem}
                                aria-describedby={`${ids}-url-help ${ids}-url-error`}
                                onBlur={(e) =>
                                    e.target.value &&
                                    setUrlProblem(
                                        listingUrlProblem(e.target.value),
                                    )
                                }
                                onChange={() => urlProblem && setUrlProblem("")}
                            />
                            <span id={`${ids}-url-help`} className={helpClass}>
                                The page where the item is for sale, such as
                                your listing on eBay, Etsy or Depop (examples
                                only). It must start with https://. Visitors
                                open it from View listing in the mall.
                            </span>
                            <span
                                id={`${ids}-url-error`}
                                className="text-sm font-semibold"
                            >
                                {urlProblem && `⚠ ${urlProblem}`}
                            </span>
                        </label>
                    </div>

                    <div className="grid content-start gap-5">
                        <fieldset className="grid gap-3">
                            <legend className={`${labelClass} mb-2`}>
                                Show it as
                            </legend>
                            <div className="grid gap-3 sm:grid-cols-2">
                                {(
                                    [
                                        [
                                            "image",
                                            "A picture",
                                            "Hangs in a frame on a stall wall.",
                                        ],
                                        [
                                            "model",
                                            "A 3D model",
                                            "Stands on a stall table. Needs a finished scan.",
                                        ],
                                    ] as const
                                ).map(([value, title, text]) => (
                                    <label
                                        key={value}
                                        className={`flex cursor-pointer gap-3 rounded-box border-2 p-4 ${mediaType === value ? "border-base-content bg-base-100" : "border-base-content/40"}`}
                                    >
                                        <input
                                            type="radio"
                                            name="mediaType"
                                            value={value}
                                            className="radio radio-sm mt-1"
                                            checked={mediaType === value}
                                            onChange={() => {
                                                setMediaType(value);
                                                // The file input is rebuilt empty.
                                                chooseImage(undefined);
                                            }}
                                        />
                                        <span>
                                            <span className="block font-semibold">
                                                {title}
                                            </span>
                                            <span
                                                className={`block ${helpClass}`}
                                            >
                                                {text}
                                            </span>
                                        </span>
                                    </label>
                                ))}
                            </div>
                        </fieldset>
                        {switching && (
                            <p className="rounded-box border-2 border-dashed border-base-content/60 p-3 text-sm">
                                This item is on display. Switching between a
                                picture and a 3D model takes it off display; set
                                it out again in the mall afterwards.
                            </p>
                        )}

                        {mediaType === "image" ? (
                            <div className="grid gap-3">
                                <label className={fieldClass}>
                                    <span className={labelClass}>Picture</span>
                                    <input
                                        name="image"
                                        type="file"
                                        accept="image/jpeg,image/png,image/webp"
                                        className={`file-input w-full ${imageProblem ? "file-input-error" : "border-base-content"}`}
                                        aria-invalid={!!imageProblem}
                                        aria-describedby={`${ids}-image-help ${ids}-image-error`}
                                        onChange={(e) =>
                                            chooseImage(e.target.files?.[0])
                                        }
                                    />
                                    <span
                                        id={`${ids}-image-help`}
                                        className={helpClass}
                                    >
                                        JPEG, PNG or WebP, up to 10 MB and 4096
                                        pixels on each side.
                                        {item.imageAssetId &&
                                            " Leave empty to keep the current picture."}
                                    </span>
                                    <span
                                        id={`${ids}-image-error`}
                                        className="text-sm font-semibold"
                                    >
                                        {imageProblem && `⚠ ${imageProblem}`}
                                    </span>
                                </label>
                                {currentImage && (
                                    <div className="relative aspect-[4/3] w-full max-w-xs overflow-hidden rounded-box border-2 border-base-content bg-base-100">
                                        {/* biome-ignore lint/performance/noImgElement: a local blob: preview cannot go through next/image. */}
                                        <img
                                            src={currentImage}
                                            alt={
                                                preview
                                                    ? "The picture you chose"
                                                    : "The current picture"
                                            }
                                            className="size-full object-contain p-3"
                                        />
                                    </div>
                                )}
                            </div>
                        ) : (
                            <div className="grid gap-3">
                                <label className={fieldClass}>
                                    <span className={labelClass}>
                                        Your finished 3D scans
                                    </span>
                                    <select
                                        className="select w-full border-base-content"
                                        value={scanJobId}
                                        required
                                        disabled={
                                            scans.isPending || !!scans.error
                                        }
                                        onChange={(e) =>
                                            setScanJobId(e.target.value)
                                        }
                                    >
                                        <option value="">
                                            Choose a 3D scan
                                        </option>
                                        {completedScans.map((scan) => (
                                            <option
                                                key={scan.id}
                                                value={scan.id}
                                            >
                                                {scan.name}
                                            </option>
                                        ))}
                                    </select>
                                </label>
                                {scanJobId && (
                                    <Image
                                        unoptimized
                                        src={scanPreviewUrl(scanJobId)}
                                        alt="Preview of the chosen 3D scan"
                                        width={200}
                                        height={200}
                                        className="rounded-box border-2 border-base-content bg-base-100 object-contain p-2"
                                    />
                                )}
                                {scans.isPending && (
                                    <p role="status" className={helpClass}>
                                        Loading your scans…
                                    </p>
                                )}
                                {scans.error && (
                                    <p role="alert" className="text-sm">
                                        Could not load your scans.{" "}
                                        <button
                                            type="button"
                                            className="link font-semibold"
                                            onClick={() => void scans.refetch()}
                                        >
                                            Retry
                                        </button>
                                    </p>
                                )}
                                {!scans.isPending &&
                                    !scans.error &&
                                    completedScans.length === 0 && (
                                        <p className="text-sm">
                                            No finished scans yet.{" "}
                                            <Link
                                                className="link font-semibold"
                                                href="/my-store/upload"
                                            >
                                                Scan an item
                                            </Link>{" "}
                                            from {SCAN_MIN_PHOTOS} to{" "}
                                            {SCAN_MAX_PHOTOS} photos, then come
                                            back here.
                                        </p>
                                    )}
                            </div>
                        )}
                    </div>
                </div>
                <div className="flex flex-wrap gap-3 border-t-2 border-base-content/20 pt-5">
                    <button
                        type="submit"
                        className="btn btn-primary max-sm:h-11"
                        disabled={
                            mediaType === "model" &&
                            (scans.isPending ||
                                !!scans.error ||
                                !completedScans.some(
                                    (scan) => scan.id === scanJobId,
                                ))
                        }
                    >
                        {busy && (
                            <span className="loading loading-spinner loading-sm" />
                        )}
                        <span>
                            {busy
                                ? "Saving…"
                                : item.id
                                  ? "Save changes"
                                  : "Add item"}
                        </span>
                    </button>
                    <button
                        type="button"
                        className="btn btn-ghost-outline border-base-content max-sm:h-11"
                        onClick={onCancel}
                    >
                        Cancel
                    </button>
                </div>
            </fieldset>
        </form>
    );
}
