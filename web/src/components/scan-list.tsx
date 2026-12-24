"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import Link from "next/link";
import { useEffect, useRef, useState } from "react";

import { ScanThumbnail } from "@/components/scan-thumbnail";
import { errorText } from "@/lib/error-text";
import {
    isScanActive,
    SCAN_MAX_ACTIVE_PER_USER,
    SCAN_MAX_STORED_PER_USER,
    SCANS_QUERY_KEY,
    type ScanStatus,
    type ScanSummary,
    scanModelUrl,
} from "@/lib/scan-config";

const POLL_MS = 3000;
const POLL_AFTER_ERROR_MS = 30_000;

class ScansError extends Error {
    constructor(
        public status: number,
        message: string,
    ) {
        super(message);
    }
}

function isSignedOut(error: Error | null) {
    return error instanceof ScansError && error.status === 401;
}

export async function fetchScans(): Promise<ScanSummary[]> {
    const res = await fetch("/api/scan", { cache: "no-store" });
    if (res.status === 401)
        throw new ScansError(401, "Your session ended. Sign in again.");
    if (!res.ok) throw new ScansError(res.status, "Could not load your scans.");
    const data = (await res.json()) as { scans: ScanSummary[] };
    return data.scans;
}

async function failure(res: Response, fallback: string) {
    const data = (await res.json().catch(() => null)) as {
        error?: string;
    } | null;
    return new Error(data?.error ?? fallback);
}

async function deleteScan(id: string): Promise<void> {
    const res = await fetch(`/api/scan/${encodeURIComponent(id)}`, {
        method: "DELETE",
    });
    // 404 means it is already gone, which is what the user wanted.
    if (!res.ok && res.status !== 404)
        throw await failure(res, "Could not delete that scan.");
}

/** Stops a waiting or running scan and keeps it in the list as canceled. */
async function cancelScan(id: string): Promise<void> {
    const res = await fetch(`/api/scan/${encodeURIComponent(id)}`, {
        method: "POST",
    });
    if (!res.ok) throw await failure(res, "Could not cancel that scan.");
}

/** How each stage of a scan's life (lib/scan-lifecycle.ts) reads here. */
const STATUS_DISPLAY: Record<
    ScanStatus,
    { label: string; bar: string; sign: string }
> = {
    Pending: {
        label: "Waiting in the queue",
        bar: "progress-info",
        sign: "sign-cream",
    },
    Processing: {
        label: "Building the 3D model",
        bar: "progress-secondary",
        sign: "sign-teal",
    },
    Completed: { label: "Ready", bar: "progress-success", sign: "sign-teal" },
    Cancelled: {
        label: "Canceled",
        bar: "progress-warning",
        sign: "sign-cream",
    },
    Failed: { label: "Scan failed", bar: "progress-error", sign: "" },
};

function statusLabel(scan: ScanSummary) {
    return scan.status === "Processing" && scan.progress <= 1
        ? "Waiting for the scanner to start"
        : STATUS_DISPLAY[scan.status].label;
}

const uploadedAt = new Intl.DateTimeFormat("en-US", {
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
});

export function ScanList() {
    const queryClient = useQueryClient();
    const {
        data: scans,
        error,
        isPending,
        refetch,
        isFetching,
    } = useQuery({
        queryKey: SCANS_QUERY_KEY,
        queryFn: fetchScans,
        // Poll only while something is still waiting or being processed, more
        // slowly after an error and not at all once the session has ended.
        refetchInterval: ({ state }) => {
            if (
                isSignedOut(state.error) ||
                !state.data?.some((scan) => isScanActive(scan.status))
            )
                return false;
            return state.error ? POLL_AFTER_ERROR_MS : POLL_MS;
        },
        retry: (failures, e) => !isSignedOut(e) && failures < 3,
    });
    const [confirming, setConfirming] = useState("");
    const [announcement, setAnnouncement] = useState("");
    const previous = useRef<Map<string, ScanStatus> | null>(null);

    const refreshList = () =>
        queryClient.invalidateQueries({ queryKey: SCANS_QUERY_KEY });
    const remove = useMutation({
        mutationFn: deleteScan,
        onSuccess: () => setConfirming(""),
        onSettled: refreshList,
    });
    const cancel = useMutation({
        mutationFn: cancelScan,
        onSettled: refreshList,
    });
    const working = remove.isPending || cancel.isPending;
    // Both share one error message, so a new action clears the old one.
    const clearErrors = () => {
        remove.reset();
        cancel.reset();
    };

    // Say when a scan finishes, so a screen reader hears it without
    // re-reading the whole list on every poll.
    useEffect(() => {
        if (!scans) return;
        const before = previous.current;
        previous.current = new Map(scans.map((s) => [s.id, s.status]));
        if (!before) return;
        const done = scans.find(
            (s) =>
                before.get(s.id) &&
                before.get(s.id) !== s.status &&
                (s.status === "Completed" || s.status === "Failed"),
        );
        if (done)
            setAnnouncement(
                done.status === "Completed"
                    ? `“${done.name}” is ready.`
                    : `“${done.name}” failed.`,
            );
    }, [scans]);

    const activeCount =
        scans?.filter((scan) => isScanActive(scan.status)).length ?? 0;
    const mutationError = remove.error ?? cancel.error;

    return (
        <section aria-labelledby="scans-heading">
            <div className="flex flex-wrap items-end justify-between gap-4">
                <div>
                    <p className="sign sign-teal text-xs">The scanner</p>
                    <h2
                        id="scans-heading"
                        className="mt-4 font-display text-3xl font-extrabold tracking-tight sm:text-4xl"
                    >
                        Your scans
                    </h2>
                </div>
                {scans && (
                    <dl className="flex flex-wrap gap-3 font-sign text-sm uppercase tracking-widest">
                        <div className="rounded-box border-2 border-base-content bg-base-100 px-3 py-1.5">
                            <dt className="sr-only">In progress</dt>
                            <dd>
                                {activeCount} of {SCAN_MAX_ACTIVE_PER_USER} in
                                progress
                            </dd>
                        </div>
                        <div className="rounded-box border-2 border-base-content bg-base-100 px-3 py-1.5">
                            <dt className="sr-only">Kept</dt>
                            <dd>
                                {scans.length} of {SCAN_MAX_STORED_PER_USER}{" "}
                                kept
                            </dd>
                        </div>
                    </dl>
                )}
            </div>

            <p aria-live="polite" className="sr-only">
                {announcement}
            </p>

            {isPending && (
                <p
                    role="status"
                    className="mt-6 flex items-center gap-3 text-base-content/80"
                >
                    <span className="loading loading-spinner loading-sm" />
                    <span>Loading your scans…</span>
                </p>
            )}

            {error && (
                <div
                    role="alert"
                    className="alert alert-error mt-6 flex flex-wrap border-2 border-base-content"
                >
                    <span className="flex-1">{errorText(error)}</span>
                    <button
                        type="button"
                        className="btn btn-sm max-sm:h-11"
                        disabled={isFetching}
                        onClick={() => void refetch()}
                    >
                        Retry
                    </button>
                </div>
            )}

            {mutationError && (
                <div
                    role="alert"
                    className="alert alert-error mt-6 border-2 border-base-content"
                >
                    <span>{errorText(mutationError)}</span>
                </div>
            )}

            {scans && scans.length === 0 && (
                <div className="mt-6 rounded-box border-2 border-dashed border-base-content/60 px-6 py-10 text-center">
                    <p className="font-display text-xl font-bold">
                        No scans yet
                    </p>
                    <p className="mt-2 text-base-content/80">
                        Upload photos above and your scan shows up here while it
                        is built.
                    </p>
                </div>
            )}

            {scans && scans.length > 0 && (
                <ul className="mt-6 grid gap-4">
                    {scans.map((scan) => {
                        const display = STATUS_DISPLAY[scan.status];
                        const active = isScanActive(scan.status);
                        const waiting =
                            scan.status === "Pending" ||
                            (scan.status === "Processing" &&
                                scan.progress <= 1);
                        const label = statusLabel(scan);
                        return (
                            <li
                                key={scan.id}
                                className="card card-border min-w-0 border-base-content bg-base-100 p-4 sm:p-5"
                            >
                                <div className="flex min-w-0 flex-wrap items-start gap-4 sm:flex-nowrap sm:gap-5">
                                    <ScanThumbnail
                                        id={scan.id}
                                        name={scan.name}
                                        hasPreview={scan.status === "Completed"}
                                    />
                                    <div className="min-w-0 flex-1">
                                        <div className="flex flex-wrap items-center gap-x-3 gap-y-2">
                                            <h3 className="min-w-0 break-words font-display text-lg font-extrabold">
                                                {scan.name}
                                            </h3>
                                            <span
                                                className={`sign ${display.sign} text-[0.65rem]`}
                                            >
                                                {label}
                                            </span>
                                        </div>
                                        <p className="mt-1 text-sm text-base-content/80">
                                            Uploaded{" "}
                                            <time dateTime={scan.createdAt}>
                                                {uploadedAt.format(
                                                    new Date(scan.createdAt),
                                                )}
                                            </time>
                                        </p>
                                        {active && (
                                            <div className="mt-3">
                                                {waiting ? (
                                                    <progress
                                                        className={`progress ${display.bar} w-full`}
                                                        aria-label={`${scan.name}: ${label}`}
                                                    />
                                                ) : (
                                                    <progress
                                                        className={`progress ${display.bar} w-full`}
                                                        value={scan.progress}
                                                        max={100}
                                                        aria-label={`${scan.name}: ${label}`}
                                                    />
                                                )}
                                                {!waiting && (
                                                    <p className="mt-1 text-right font-sign text-xs uppercase tracking-widest text-base-content/80">
                                                        {scan.progress}% done
                                                    </p>
                                                )}
                                            </div>
                                        )}
                                        {scan.status === "Failed" &&
                                            scan.error && (
                                                <p className="mt-2 text-sm font-semibold">
                                                    {scan.error}
                                                </p>
                                            )}
                                        {scan.status === "Completed" && (
                                            <p className="mt-2 text-sm">
                                                Add it to an item in{" "}
                                                <Link
                                                    href="/my-store"
                                                    className="link font-semibold"
                                                >
                                                    My stores
                                                </Link>{" "}
                                                as a 3D model.
                                            </p>
                                        )}
                                    </div>
                                    <div className="flex w-full flex-wrap items-center justify-end gap-2 sm:w-auto sm:shrink-0 sm:flex-col sm:items-stretch">
                                        {scan.status === "Completed" && (
                                            <a
                                                href={scanModelUrl(scan.id)}
                                                download
                                                className="btn btn-ghost-outline btn-sm border-base-content max-sm:h-11"
                                                aria-label={`Download ${scan.name} as a .glb file`}
                                            >
                                                Download .glb
                                            </a>
                                        )}
                                        {active && (
                                            <button
                                                type="button"
                                                className="btn btn-ghost-outline btn-sm border-base-content max-sm:h-11"
                                                disabled={working}
                                                onClick={() => {
                                                    clearErrors();
                                                    cancel.mutate(scan.id);
                                                }}
                                                aria-label={`Cancel ${scan.name}`}
                                            >
                                                {cancel.isPending &&
                                                cancel.variables === scan.id
                                                    ? "Canceling…"
                                                    : "Cancel"}
                                            </button>
                                        )}
                                        {confirming !== scan.id && (
                                            <button
                                                type="button"
                                                className="btn btn-ghost-outline btn-sm border-base-content max-sm:h-11"
                                                disabled={working}
                                                onClick={() => {
                                                    clearErrors();
                                                    setConfirming(scan.id);
                                                }}
                                                aria-label={`Delete ${scan.name}`}
                                            >
                                                Delete
                                            </button>
                                        )}
                                    </div>
                                </div>
                                {confirming === scan.id && (
                                    <div className="mt-4 flex flex-wrap items-center gap-3 rounded-box border-2 border-error p-3">
                                        <p className="flex-1 text-sm font-semibold">
                                            {active
                                                ? `Stop and permanently delete “${scan.name}”?`
                                                : `Permanently delete “${scan.name}”?`}
                                        </p>
                                        <button
                                            type="button"
                                            className="btn btn-error btn-sm max-sm:h-11"
                                            disabled={working}
                                            onClick={() => {
                                                clearErrors();
                                                remove.mutate(scan.id);
                                            }}
                                        >
                                            {remove.isPending && (
                                                <span className="loading loading-spinner loading-xs" />
                                            )}
                                            <span>Delete scan</span>
                                        </button>
                                        <button
                                            type="button"
                                            className="btn btn-ghost-outline btn-sm border-base-content max-sm:h-11"
                                            disabled={working}
                                            onClick={() => setConfirming("")}
                                        >
                                            Keep it
                                        </button>
                                    </div>
                                )}
                            </li>
                        );
                    })}
                </ul>
            )}
        </section>
    );
}
