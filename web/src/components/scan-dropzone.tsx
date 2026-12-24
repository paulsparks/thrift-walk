"use client";

import { IconCloudUpload, IconX } from "@tabler/icons-react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import {
    type ChangeEvent,
    type DragEvent,
    type ReactNode,
    type SubmitEvent,
    useEffect,
    useId,
    useRef,
    useState,
} from "react";

import { fetchScans } from "@/components/scan-list";
import { SessionEnded } from "@/components/session-ended";
import {
    isScanActive,
    SCAN_MAX_ACTIVE_PER_USER,
    SCAN_MAX_NAME_LENGTH,
    SCAN_MAX_PHOTO_BYTES,
    SCAN_MAX_PHOTOS,
    SCAN_MAX_STORED_PER_USER,
    SCAN_MIN_PHOTOS,
    SCAN_RECOMMENDED_MIN_PHOTOS,
    SCANS_QUERY_KEY,
} from "@/lib/scan-config";

const MAX_MB = SCAN_MAX_PHOTO_BYTES / 1024 / 1024;

type Photo = {
    file: File;
    key: string;
    /** A local preview, when the browser can show the format. */
    url: string;
};

/**
 * The formats POST /api/scan accepts. Browsers often report HEIC as "" or
 * application/octet-stream, so the file name decides when the type does not.
 */
function isScanPhoto(file: File) {
    if (
        ["image/jpeg", "image/png", "image/heic", "image/heif"].includes(
            file.type,
        )
    )
        return true;
    const extension = file.name.split(".").pop()?.toLowerCase() ?? "";
    return ["jpg", "jpeg", "png", "heic", "heif"].includes(extension);
}

/** JPEG and PNG preview everywhere; HEIC only in some browsers, so not shown. */
function canPreview(file: File) {
    return file.type === "image/jpeg" || file.type === "image/png";
}

function photoKey(file: File) {
    return `${file.name}:${file.size}:${file.lastModified}`;
}

/** Sends the upload with progress, which fetch cannot report. */
function sendScan(
    body: FormData,
    xhr: XMLHttpRequest,
    onProgress: (fraction: number) => void,
) {
    return new Promise<{ status: number; data: { error?: string } | null }>(
        (resolve, reject) => {
            xhr.open("POST", "/api/scan");
            xhr.upload.onprogress = (e) => {
                if (e.lengthComputable) onProgress(e.loaded / e.total);
            };
            xhr.onload = () => {
                let data = null;
                try {
                    data = JSON.parse(xhr.responseText);
                } catch {}
                resolve({ status: xhr.status, data });
            };
            xhr.onerror = () => reject(new Error("network"));
            xhr.onabort = () => reject(new DOMException("", "AbortError"));
            xhr.send(body);
        },
    );
}

export function ScanDropzone() {
    const ids = useId();
    const queryClient = useQueryClient();
    const [photos, setPhotos] = useState<Photo[]>([]);
    const [name, setName] = useState("");
    const [uploading, setUploading] = useState(false);
    const [progress, setProgress] = useState(0);
    const [error, setError] = useState<ReactNode>();
    const [notice, setNotice] = useState<string>();
    const [skipped, setSkipped] = useState<string[]>([]);
    const [dragging, setDragging] = useState(false);
    const inputRef = useRef<HTMLInputElement>(null);
    const xhrRef = useRef<XMLHttpRequest | null>(null);
    const photosRef = useRef(photos);
    useEffect(() => {
        photosRef.current = photos;
    }, [photos]);

    // The same list ScanList polls, for the per-account limits.
    const scans = useQuery({ queryKey: SCANS_QUERY_KEY, queryFn: fetchScans });
    const activeCount =
        scans.data?.filter((scan) => isScanActive(scan.status)).length ?? 0;
    const storedCount = scans.data?.length ?? 0;
    const blocked =
        activeCount >= SCAN_MAX_ACTIVE_PER_USER
            ? `You already have ${SCAN_MAX_ACTIVE_PER_USER} scans in progress. Start another when one of them finishes.`
            : storedCount >= SCAN_MAX_STORED_PER_USER
              ? `You can keep ${SCAN_MAX_STORED_PER_USER} scans. Delete one below to make room.`
              : "";

    // Free every preview when the page goes away.
    useEffect(
        () => () => {
            for (const photo of photosRef.current)
                if (photo.url) URL.revokeObjectURL(photo.url);
            xhrRef.current?.abort();
        },
        [],
    );

    function addFiles(list: FileList | File[]) {
        const known = new Set(photos.map((photo) => photo.key));
        const added: Photo[] = [];
        const rejected: string[] = [];
        for (const file of Array.from(list)) {
            const key = photoKey(file);
            if (known.has(key)) continue;
            if (!isScanPhoto(file)) {
                rejected.push(`${file.name} is not a JPG, PNG or HEIC photo.`);
                continue;
            }
            if (file.size > SCAN_MAX_PHOTO_BYTES) {
                rejected.push(`${file.name} is larger than ${MAX_MB} MB.`);
                continue;
            }
            if (photos.length + added.length >= SCAN_MAX_PHOTOS) {
                rejected.push(
                    `${file.name} was left out: a scan takes at most ${SCAN_MAX_PHOTOS} photos.`,
                );
                continue;
            }
            known.add(key);
            added.push({
                file,
                key,
                url: canPreview(file) ? URL.createObjectURL(file) : "",
            });
        }
        setPhotos([...photos, ...added]);
        setSkipped(rejected);
        setError(undefined);
        setNotice(undefined);
    }

    function onChange(e: ChangeEvent<HTMLInputElement>) {
        if (e.target.files) addFiles(e.target.files);
        // Let the same file be chosen again after it is removed.
        e.target.value = "";
    }

    function onDrop(e: DragEvent<HTMLDivElement>) {
        e.preventDefault();
        setDragging(false);
        if (uploading) return;
        if (e.dataTransfer.files.length) addFiles(e.dataTransfer.files);
    }

    function removePhoto(key: string) {
        const photo = photos.find((p) => p.key === key);
        if (photo?.url) URL.revokeObjectURL(photo.url);
        setPhotos(photos.filter((p) => p.key !== key));
        setSkipped([]);
    }

    function clear() {
        for (const photo of photos)
            if (photo.url) URL.revokeObjectURL(photo.url);
        setPhotos([]);
        setSkipped([]);
        setError(undefined);
    }

    async function onSubmit(e: SubmitEvent<HTMLFormElement>) {
        e.preventDefault();
        if (!canUpload || uploading) return;

        setUploading(true);
        setProgress(0);
        setError(undefined);
        setNotice(undefined);

        const body = new FormData();
        body.set("name", name.trim());
        for (const photo of photos) body.append("photos", photo.file);

        const xhr = new XMLHttpRequest();
        xhrRef.current = xhr;
        try {
            const res = await sendScan(body, xhr, setProgress);
            if (res.status === 401) {
                // The chosen photos stay on the page.
                setError(
                    <SessionEnded
                        back="/my-store/upload"
                        task="start the scan"
                    />,
                );
                return;
            }
            if (res.status < 200 || res.status >= 300) {
                setError(res.data?.error ?? "Upload failed. Please try again.");
                return;
            }

            clear();
            setName("");
            setNotice(
                "Photos uploaded. Your scan is waiting in the queue below.",
            );
        } catch (err) {
            setError(
                err instanceof DOMException && err.name === "AbortError"
                    ? "Upload canceled. Your photos are still here."
                    : "Upload failed. Check your connection and try again.",
            );
        } finally {
            xhrRef.current = null;
            setUploading(false);
            // Show the new job (or the current limits) right away.
            void queryClient.invalidateQueries({ queryKey: SCANS_QUERY_KEY });
        }
    }

    const count = photos.length;
    const totalMb = (
        photos.reduce((sum, p) => sum + p.file.size, 0) /
        1024 /
        1024
    ).toFixed(1);
    const enough = count >= SCAN_MIN_PHOTOS;
    const canUpload =
        enough && count <= SCAN_MAX_PHOTOS && !!name.trim() && !blocked;
    const countHint =
        count === 0
            ? `Add ${SCAN_MIN_PHOTOS} to ${SCAN_MAX_PHOTOS} photos of one item.`
            : !enough
              ? `Add at least ${SCAN_MIN_PHOTOS - count} more ${SCAN_MIN_PHOTOS - count === 1 ? "photo" : "photos"} to start a scan.`
              : count < SCAN_RECOMMENDED_MIN_PHOTOS
                ? `Enough to scan. ${SCAN_RECOMMENDED_MIN_PHOTOS} or more usually give a better model.`
                : count < SCAN_MAX_PHOTOS
                  ? `Ready to scan. You can add up to ${SCAN_MAX_PHOTOS - count} more.`
                  : "Ready to scan. That is the most one scan takes.";

    return (
        <form onSubmit={onSubmit} aria-labelledby={`${ids}-heading`}>
            <h2 id={`${ids}-heading`} className="sr-only">
                Upload photos
            </h2>
            {/* biome-ignore lint/a11y/noStaticElementInteractions: the drop target; the button inside opens the same picker by keyboard or touch. */}
            <div
                onDragEnter={(e) => {
                    e.preventDefault();
                    if (!uploading) setDragging(true);
                }}
                onDragOver={(e) => {
                    e.preventDefault();
                    e.dataTransfer.dropEffect = uploading ? "none" : "copy";
                }}
                onDragLeave={(e) => {
                    if (!e.currentTarget.contains(e.relatedTarget as Node))
                        setDragging(false);
                }}
                onDrop={onDrop}
                className={`relative flex flex-col items-center rounded-box border-2 border-dashed px-4 py-10 text-center transition-colors sm:px-6 sm:py-12 ${dragging ? "border-secondary bg-base-300" : "border-base-content/60 bg-base-200"}`}
            >
                <input
                    ref={inputRef}
                    id={`${ids}-photos`}
                    type="file"
                    multiple
                    accept="image/jpeg,image/png,image/heic,image/heif,.heic,.heif"
                    className="hidden"
                    onChange={onChange}
                    disabled={uploading}
                />
                <div className="grid size-16 place-items-center rounded-full border-2 border-base-content bg-secondary text-secondary-content">
                    <IconCloudUpload size={32} aria-hidden="true" />
                </div>
                <p className="mt-5 font-display text-2xl font-extrabold">
                    <span className="max-sm:hidden">Drop your photos here</span>
                    <span className="sm:hidden">Add your photos</span>
                </p>
                <p className="mt-2 max-w-md text-base-content/80">
                    {SCAN_MIN_PHOTOS} to {SCAN_MAX_PHOTOS} photos of one item,
                    taken from all around it. JPG, PNG or HEIC, up to {MAX_MB}{" "}
                    MB each.
                </p>
                <button
                    type="button"
                    className="btn btn-primary btn-lg mt-6"
                    onClick={() => inputRef.current?.click()}
                    disabled={uploading || count >= SCAN_MAX_PHOTOS}
                    aria-describedby={`${ids}-count`}
                >
                    {count ? "Add more photos" : "Choose photos"}
                </button>
                <p className="mt-3 text-sm text-base-content/80 sm:hidden">
                    On a phone you can take them with the camera from here.
                </p>
            </div>

            <output
                aria-live="polite"
                className={
                    notice
                        ? "alert alert-success mt-4 border-2 border-base-content"
                        : "sr-only"
                }
            >
                {notice}
            </output>

            {skipped.length > 0 && (
                <div
                    role="alert"
                    className="alert alert-warning mt-4 border-2 border-base-content"
                >
                    <ul className="list-inside list-disc text-sm">
                        {skipped.map((reason) => (
                            <li key={reason}>{reason}</li>
                        ))}
                    </ul>
                </div>
            )}

            <div className="card card-border hard-shadow-sm mt-6 border-base-content bg-base-100 p-5 sm:p-6">
                <div className="flex flex-wrap items-center justify-between gap-3">
                    <p
                        id={`${ids}-count`}
                        className="flex items-baseline gap-2"
                        aria-live="polite"
                    >
                        <span className="font-sign text-3xl font-bold">
                            {count}
                        </span>
                        <span className="font-sign text-sm uppercase tracking-widest text-base-content/80">
                            of {SCAN_MAX_PHOTOS} photos
                            {count > 0 && ` · ${totalMb} MB`}
                        </span>
                    </p>
                    {count > 0 && (
                        <button
                            type="button"
                            className="btn btn-ghost-outline btn-sm border-base-content max-sm:h-11"
                            onClick={clear}
                            disabled={uploading}
                        >
                            Remove all
                        </button>
                    )}
                </div>
                {/* Ticks at the minimum and the recommended count. */}
                <div className="relative mt-3" aria-hidden="true">
                    <div className="h-3 overflow-hidden rounded-full border-2 border-base-content bg-base-200">
                        <div
                            className={`h-full ${enough ? "bg-secondary" : "bg-accent"}`}
                            style={{
                                width: `${(count / SCAN_MAX_PHOTOS) * 100}%`,
                            }}
                        />
                    </div>
                    {[SCAN_MIN_PHOTOS, SCAN_RECOMMENDED_MIN_PHOTOS].map((n) => (
                        <span
                            key={n}
                            className="absolute top-0 h-3 w-0.5 bg-base-content"
                            style={{ left: `${(n / SCAN_MAX_PHOTOS) * 100}%` }}
                        />
                    ))}
                </div>
                <p className="mt-2 text-sm text-base-content/80">{countHint}</p>

                {count > 0 && (
                    <ul className="mt-5 grid grid-cols-3 gap-3 sm:grid-cols-5 lg:grid-cols-6">
                        {photos.map((photo, i) => (
                            <li
                                key={photo.key}
                                className="relative aspect-square overflow-hidden rounded-box border-2 border-base-content bg-base-200"
                            >
                                {photo.url ? (
                                    // biome-ignore lint/performance/noImgElement: a local blob: preview cannot go through next/image.
                                    <img
                                        src={photo.url}
                                        alt={photo.file.name}
                                        className="size-full object-cover"
                                    />
                                ) : (
                                    <span className="grid size-full place-items-center p-2 text-center font-sign text-xs break-all">
                                        {photo.file.name}
                                    </span>
                                )}
                                <span className="absolute bottom-1 left-1 rounded bg-[var(--sign-board)] px-1.5 font-sign text-xs text-[var(--neon-teal)]">
                                    {String(i + 1).padStart(2, "0")}
                                </span>
                                {i === 0 && (
                                    <span className="badge badge-secondary badge-sm absolute right-1 bottom-1 border-base-content font-semibold">
                                        Front
                                    </span>
                                )}
                                <button
                                    type="button"
                                    className="btn btn-circle btn-sm absolute right-1 top-1 size-9 border-base-content bg-base-100 shadow-none max-sm:size-11"
                                    onClick={() => removePhoto(photo.key)}
                                    disabled={uploading}
                                    aria-label={`Remove photo ${i + 1}${i === 0 ? " (the front)" : ""}, ${photo.file.name}`}
                                >
                                    <IconX size={16} aria-hidden="true" />
                                </button>
                            </li>
                        ))}
                    </ul>
                )}
                <p className="mt-3 text-sm text-base-content/80">
                    The first photo sets the model’s front, so start with the
                    side shoppers should see.
                </p>

                <label className="mt-6 grid gap-2">
                    <span className="text-sm font-semibold">Item name</span>
                    <input
                        type="text"
                        name="name"
                        value={name}
                        onChange={(e) => setName(e.target.value)}
                        placeholder="e.g. Ceramic table lamp"
                        maxLength={SCAN_MAX_NAME_LENGTH}
                        className="input w-full border-base-content"
                        disabled={uploading}
                        required
                        aria-describedby={`${ids}-name-help`}
                    />
                    <span
                        id={`${ids}-name-help`}
                        className="text-sm text-base-content/80"
                    >
                        Up to {SCAN_MAX_NAME_LENGTH} characters. You pick the
                        scan by this name when you add it to a store.
                    </span>
                </label>

                {blocked && (
                    <p className="mt-4 rounded-box border-2 border-dashed border-base-content/60 p-3 text-sm font-semibold">
                        {blocked}
                    </p>
                )}

                {error && (
                    <div
                        role="alert"
                        className="alert alert-error mt-4 border-2 border-base-content"
                    >
                        <span>{error}</span>
                    </div>
                )}

                {uploading && (
                    <div className="mt-5">
                        <div className="flex justify-between text-sm font-semibold">
                            <span>Uploading photos…</span>
                            <span className="font-sign">
                                {Math.round(progress * 100)}%
                            </span>
                        </div>
                        <progress
                            className="progress progress-secondary mt-1 w-full"
                            value={Math.round(progress * 100)}
                            max={100}
                            aria-label="Upload progress"
                        />
                    </div>
                )}

                <div className="mt-5 flex flex-wrap gap-3">
                    <button
                        type="submit"
                        className="btn btn-primary max-sm:h-11"
                        disabled={!canUpload || uploading}
                    >
                        {uploading && (
                            <span className="loading loading-spinner loading-sm" />
                        )}
                        <span>Start 3D scan</span>
                    </button>
                    {!uploading && enough && !name.trim() && !blocked && (
                        <p className="self-center text-sm text-base-content/80">
                            Name the item to start the scan.
                        </p>
                    )}
                    {uploading && (
                        <button
                            type="button"
                            className="btn btn-ghost-outline border-base-content max-sm:h-11"
                            onClick={() => xhrRef.current?.abort()}
                        >
                            Cancel upload
                        </button>
                    )}
                </div>
            </div>
        </form>
    );
}
