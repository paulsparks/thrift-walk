"use client";

import { IconAlertCircle, IconEye, IconEyeOff } from "@tabler/icons-react";
import { type ComponentProps, type ReactNode, useState } from "react";

type InputProps = Omit<ComponentProps<"input">, "id" | "className" | "type">;

/** A labelled text input, with an optional hint under it. */
export function TextField({
    id,
    label,
    hint,
    type = "text",
    ...input
}: InputProps & {
    id: string;
    label: string;
    hint?: ReactNode;
    type?: "text" | "email";
}) {
    const hintId = hint ? `${id}-hint` : undefined;
    return (
        <div className="flex flex-col gap-1.5">
            <label htmlFor={id} className="font-semibold">
                {label}
            </label>
            <input
                id={id}
                type={type}
                aria-describedby={hintId}
                className="input h-12 w-full border-base-content/70 text-base"
                {...input}
            />
            {hint && (
                <p id={hintId} className="text-sm opacity-80">
                    {hint}
                </p>
            )}
        </div>
    );
}

/**
 * A labelled password input with a button that shows what was typed.
 * `action` sits on the label's row (the "Forgot password?" link).
 */
export function PasswordField({
    id,
    label,
    hint,
    action,
    ...input
}: InputProps & {
    id: string;
    label: string;
    hint?: ReactNode;
    action?: ReactNode;
}) {
    const [shown, setShown] = useState(false);
    const hintId = hint ? `${id}-hint` : undefined;
    return (
        <div className="flex flex-col gap-1.5">
            <div className="flex flex-wrap items-end justify-between gap-x-3">
                <label htmlFor={id} className="font-semibold">
                    {label}
                </label>
                {action}
            </div>
            <div className="input h-12 w-full border-base-content/70 pe-0.5 text-base">
                <input
                    id={id}
                    type={shown ? "text" : "password"}
                    aria-describedby={hintId}
                    autoCapitalize="none"
                    autoCorrect="off"
                    spellCheck={false}
                    className="grow"
                    {...input}
                />
                <button
                    type="button"
                    onClick={() => setShown((value) => !value)}
                    aria-controls={id}
                    aria-pressed={shown}
                    aria-label={`Show ${label.toLowerCase()}`}
                    title={shown ? "Hide" : "Show"}
                    className="btn btn-ghost btn-circle size-11 shrink-0 shadow-none hover:transform-none"
                >
                    {shown ? (
                        <IconEyeOff size={20} aria-hidden="true" />
                    ) : (
                        <IconEye size={20} aria-hidden="true" />
                    )}
                </button>
            </div>
            {hint && (
                <p id={hintId} className="text-sm opacity-80">
                    {hint}
                </p>
            )}
        </div>
    );
}

/** An error from the last submit, read out as soon as it appears. */
export function FormError({ message }: { message?: string }) {
    if (!message) return null;
    return (
        <div role="alert" className="alert alert-error text-base">
            <IconAlertCircle
                size={20}
                aria-hidden="true"
                className="shrink-0"
            />
            <span>{message}</span>
        </div>
    );
}

/** The form's submit button: disabled, with a spinner, while it works. */
export function SubmitButton({
    busy,
    label,
    busyLabel,
}: {
    busy: boolean;
    label: string;
    busyLabel: string;
}) {
    return (
        <button
            type="submit"
            className="btn btn-primary h-12 w-full text-base"
            disabled={busy}
        >
            {busy && (
                <span
                    className="loading loading-spinner loading-sm"
                    aria-hidden="true"
                />
            )}
            {/* In an element of its own: a browser that translates the page
                swaps loose text for its own, and React then can't put the
                spinner in front of it. */}
            <span>{busy ? busyLabel : label}</span>
        </button>
    );
}
