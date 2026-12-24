"use client";

import { IconAlertTriangle, IconCircleCheck } from "@tabler/icons-react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { type ReactNode, useEffect, useId, useState } from "react";

import { ProfileAvatar, safeAvatarUrl } from "@/components/profile-avatar";
import { SessionEnded } from "@/components/session-ended";
import { updateUser } from "@/lib/auth-client";
import { BIO_MAX_LENGTH, bioSchema } from "@/lib/profile-bio";

const NAME_MAX_LENGTH = 120;
const IMAGE_MAX_LENGTH = 2048;
const SAVE_FAILED = "Couldn’t save your profile. Please try again.";

type Values = { name: string; image: string; bio: string };
type Errors = Partial<Record<keyof Values, string>> & { form?: ReactNode };

function nameError(name: string) {
    const trimmed = name.trim();
    if (!trimmed) return "Enter a display name.";
    if (trimmed.length > NAME_MAX_LENGTH)
        return `Use ${NAME_MAX_LENGTH} characters or fewer.`;
    return undefined;
}

function imageError(image: string) {
    const trimmed = image.trim();
    if (!trimmed) return undefined;
    if (trimmed.length > IMAGE_MAX_LENGTH)
        return `Use a link of ${IMAGE_MAX_LENGTH} characters or fewer.`;
    if (!safeAvatarUrl(trimmed))
        return "Use a link that starts with https:// and has no user name or password in it.";
    return undefined;
}

function bioError(bio: string) {
    const result = bioSchema["~standard"].validate(bio);
    return result.issues?.[0]?.message;
}

const checks = { name: nameError, image: imageError, bio: bioError };

/** A field's error, with a coral mark (coral text is too faint on cream). */
function FieldError({ id, children }: { id: string; children: string }) {
    return (
        <p
            id={id}
            className="mt-2 flex items-start gap-1.5 text-sm font-semibold"
        >
            <IconAlertTriangle
                size={18}
                className="mt-px shrink-0 text-error"
                aria-hidden="true"
            />
            {children}
        </p>
    );
}

export function ProfileEditor({
    user,
}: {
    user: { id: string; name: string; image: string | null; bio: string };
}) {
    const router = useRouter();
    const id = useId();
    const [values, setValues] = useState<Values>({
        name: user.name,
        image: user.image ?? "",
        bio: user.bio,
    });
    const [errors, setErrors] = useState<Errors>({});
    const [busy, setBusy] = useState(false);
    // Off until the page's JavaScript runs: it fills in the saved profile, so
    // anything typed before that would be lost.
    const [ready, setReady] = useState(false);
    useEffect(() => setReady(true), []);
    const [saved, setSaved] = useState(false);
    // The photo link shown in the preview: follows the field after a short
    // pause, so typing doesn't fetch every partial URL.
    const [previewUrl, setPreviewUrl] = useState(() =>
        safeAvatarUrl(user.image),
    );
    // Whether the preview loaded, and for which link.
    const [previewStatus, setPreviewStatus] = useState<{
        url: string | null;
        status: "loaded" | "failed";
    } | null>(null);
    const previewFailed =
        previewStatus?.status === "failed" &&
        previewStatus.url === previewUrl &&
        previewUrl === safeAvatarUrl(values.image);

    useEffect(() => {
        const next = safeAvatarUrl(values.image);
        const timer = setTimeout(() => setPreviewUrl(next), 500);
        return () => clearTimeout(timer);
    }, [values.image]);

    function change(field: keyof Values, value: string) {
        setValues((current) => ({ ...current, [field]: value }));
        setSaved(false);
        // Clear a field's error as soon as it is fixed.
        if (errors[field] || errors.form) {
            setErrors((current) => ({
                ...current,
                [field]: current[field] ? checks[field](value) : undefined,
                form: undefined,
            }));
        }
    }

    function validateField(field: keyof Values) {
        setErrors((current) => ({
            ...current,
            [field]: checks[field](values[field]),
        }));
    }

    async function submit(event: React.FormEvent<HTMLFormElement>) {
        event.preventDefault();
        if (busy) return;
        const found: Errors = {
            name: nameError(values.name),
            image: imageError(values.image),
            bio: bioError(values.bio),
        };
        setErrors(found);
        setSaved(false);
        const first = (["name", "image", "bio"] as const).find(
            (field) => found[field],
        );
        if (first) {
            // After React has added the error, so it is read with the field.
            setTimeout(() =>
                document.getElementById(`${id}-${first}`)?.focus(),
            );
            return;
        }

        const name = values.name.trim();
        const image = values.image.trim();
        const checked = bioSchema["~standard"].validate(values.bio);
        const bio = checked.value ?? "";
        setBusy(true);
        try {
            // Someone may have signed in to another account since, in another
            // tab. This form must not be saved over that one's profile.
            const session = await fetch("/api/market/session", {
                cache: "no-store",
            });
            if (session.status === 401) {
                setErrors({
                    form: <SessionEnded back="/profile/edit" task="save" />,
                });
                return;
            }
            if (!session.ok) throw new Error(SAVE_FAILED);
            if ((await session.json()).user.id !== user.id) {
                setErrors({
                    form: (
                        <>
                            Another account is signed in now, so nothing was
                            saved.{" "}
                            <button
                                type="button"
                                className="link"
                                onClick={() => window.location.reload()}
                            >
                                Reload this page
                            </button>{" "}
                            to edit that account’s profile.
                        </>
                    ),
                });
                return;
            }
            const result = await updateUser({
                name,
                image: image || null,
                bio,
            });
            if (result.error) {
                setErrors({ form: result.error.message || SAVE_FAILED });
                return;
            }
            // Show what was actually stored (trimmed), and fetch the pages
            // again so the profile and header show the new details.
            setValues({ name, image, bio });
            setPreviewUrl(safeAvatarUrl(image));
            setSaved(true);
            router.refresh();
        } catch {
            setErrors({ form: SAVE_FAILED });
        } finally {
            setBusy(false);
        }
    }

    const describedBy = (field: keyof Values, help: string) =>
        [errors[field] ? `${id}-${field}-error` : "", `${id}-${help}`]
            .filter(Boolean)
            .join(" ");
    const bioLeft = BIO_MAX_LENGTH - values.bio.length;

    return (
        <form
            noValidate
            // Never puts what was typed in the page's address.
            method="post"
            onSubmit={submit}
            className="card card-border hard-shadow border-base-content bg-base-100"
        >
            <fieldset
                disabled={busy || !ready}
                className="card-body gap-8 p-6 sm:p-8"
            >
                <legend className="sr-only">Profile details</legend>

                <div>
                    <label
                        htmlFor={`${id}-name`}
                        className="font-sign text-sm font-bold tracking-widest uppercase"
                    >
                        Display name
                    </label>
                    <input
                        id={`${id}-name`}
                        name="name"
                        autoComplete="nickname"
                        value={values.name}
                        onChange={(e) => change("name", e.target.value)}
                        onBlur={() => validateField("name")}
                        required
                        maxLength={NAME_MAX_LENGTH}
                        aria-invalid={errors.name ? true : undefined}
                        aria-describedby={describedBy("name", "name-help")}
                        className={`input mt-2 h-12 w-full ${errors.name ? "input-error" : "border-base-content/60"}`}
                    />
                    {errors.name && (
                        <FieldError id={`${id}-name-error`}>
                            {errors.name}
                        </FieldError>
                    )}
                    <p
                        id={`${id}-name-help`}
                        className="mt-2 text-sm opacity-80"
                    >
                        Other players see it over your character in the mall, in
                        chat and on the leaderboards.
                    </p>
                </div>

                <div>
                    <label
                        htmlFor={`${id}-image`}
                        className="font-sign text-sm font-bold tracking-widest uppercase"
                    >
                        Profile photo link
                    </label>
                    <div className="mt-2 flex flex-col gap-4 sm:flex-row sm:items-start">
                        <div className="size-24 shrink-0 overflow-hidden rounded-2xl border-2 border-base-content">
                            <ProfileAvatar
                                key={previewUrl ?? "none"}
                                src={previewUrl}
                                alt="Preview of your profile photo"
                                onStatus={(status) =>
                                    setPreviewStatus((current) =>
                                        current?.url === previewUrl &&
                                        current.status === status
                                            ? current
                                            : { url: previewUrl, status },
                                    )
                                }
                            />
                        </div>
                        <div className="min-w-0 flex-1">
                            <input
                                id={`${id}-image`}
                                name="image"
                                type="url"
                                inputMode="url"
                                autoComplete="photo"
                                value={values.image}
                                onChange={(e) =>
                                    change("image", e.target.value)
                                }
                                onBlur={() => validateField("image")}
                                maxLength={IMAGE_MAX_LENGTH}
                                placeholder="https://"
                                aria-invalid={errors.image ? true : undefined}
                                aria-describedby={describedBy(
                                    "image",
                                    "image-help",
                                )}
                                className={`input h-12 w-full ${errors.image ? "input-error" : "border-base-content/60"}`}
                            />
                            {errors.image && (
                                <FieldError id={`${id}-image-error`}>
                                    {errors.image}
                                </FieldError>
                            )}
                            <p
                                id={`${id}-image-help`}
                                className="mt-2 text-sm opacity-80"
                            >
                                A direct link to a picture, starting with
                                https://. Leave it blank to use the default
                                avatar.
                            </p>
                            <p
                                aria-live="polite"
                                className="mt-1 text-sm font-semibold"
                            >
                                {previewFailed &&
                                    "That link didn’t load as a picture, so the default avatar will show. Check that it points straight to an image file."}
                            </p>
                        </div>
                    </div>
                </div>

                <div>
                    <div className="flex items-baseline justify-between gap-3">
                        <label
                            htmlFor={`${id}-bio`}
                            className="font-sign text-sm font-bold tracking-widest uppercase"
                        >
                            Bio
                        </label>
                        <span
                            id={`${id}-bio-count`}
                            className={`font-sign text-sm ${bioLeft <= 20 ? "font-bold" : "opacity-80"}`}
                        >
                            {values.bio.length} / {BIO_MAX_LENGTH}
                        </span>
                    </div>
                    <textarea
                        id={`${id}-bio`}
                        name="bio"
                        value={values.bio}
                        onChange={(e) => change("bio", e.target.value)}
                        onBlur={() => validateField("bio")}
                        maxLength={BIO_MAX_LENGTH}
                        rows={5}
                        aria-invalid={errors.bio ? true : undefined}
                        aria-describedby={`${describedBy("bio", "bio-help")} ${id}-bio-count`}
                        className={`textarea mt-2 w-full ${errors.bio ? "textarea-error" : "border-base-content/60"}`}
                        placeholder="What you make, collect or sell, and what you’re hunting for."
                    />
                    {errors.bio && (
                        <FieldError id={`${id}-bio-error`}>
                            {errors.bio}
                        </FieldError>
                    )}
                    <p
                        id={`${id}-bio-help`}
                        className="mt-2 text-sm opacity-80"
                    >
                        Up to {BIO_MAX_LENGTH} characters. It shows on your
                        profile.
                    </p>
                </div>

                <div className="flex flex-col">
                    <div role="alert">
                        {errors.form && (
                            <p className="mb-4 rounded-box border-2 border-error bg-error/10 px-4 py-3 font-semibold">
                                {errors.form}
                            </p>
                        )}
                    </div>
                    <div role="status">
                        {saved && (
                            <p className="mb-4 flex flex-wrap items-center gap-2 rounded-box border-2 border-secondary bg-secondary/15 px-4 py-3 font-semibold">
                                <IconCircleCheck size={20} aria-hidden="true" />
                                Profile saved.
                                <Link href="/profile" className="link">
                                    View your profile
                                </Link>
                            </p>
                        )}
                    </div>

                    <div className="flex flex-wrap gap-3">
                        <button
                            type="submit"
                            className="btn btn-primary h-12 px-6"
                        >
                            {busy ? "Saving…" : "Save changes"}
                        </button>
                        <Link
                            href="/profile"
                            className="btn btn-outline h-12 px-6"
                        >
                            {saved ? "Back to profile" : "Cancel"}
                        </Link>
                    </div>
                </div>
            </fieldset>
        </form>
    );
}
