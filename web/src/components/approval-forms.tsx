"use client";

import { IconCheck, IconCopy, IconPlus, IconTrash } from "@tabler/icons-react";
import { useActionState, useState } from "react";

import { enter } from "@/app/(auth)/_components/enter";
import { FormError, SubmitButton } from "@/app/(auth)/_components/fields";
import {
    deleteApprovalCode,
    generateApprovalCode,
    submitApprovalCode,
} from "@/lib/approval-actions";
import { callAction } from "@/lib/call-action";

/** The invite code form on /approval, for a signed-in, unapproved account. */
export function ApprovalForm({ redirectTo }: { redirectTo: string }) {
    const [last, action, pending] = useActionState(
        async (_last: { code: string; error: string }, data: FormData) => {
            const code = String(data.get("code") ?? "");
            try {
                const error = await callAction(
                    () => submitApprovalCode(redirectTo, "", data),
                    (message) => message,
                );
                return { code, error };
            } catch {
                // Only a redirect gets here: the code was right. The router
                // still holds pages made for someone who isn't a member yet,
                // with "Sign in" in place of the menu, so load afresh.
                enter(redirectTo);
                return { code, error: "" };
            }
        },
        { code: "", error: "" },
    );
    return (
        <form action={action} className="flex flex-col gap-5">
            <div className="flex flex-col gap-1.5">
                <label htmlFor="approval-code" className="font-semibold">
                    Invite code
                </label>
                <input
                    id="approval-code"
                    name="code"
                    type="text"
                    inputMode="text"
                    // React empties a form once its action is done. This
                    // keeps a code that didn't work, to correct or resend.
                    defaultValue={last.code}
                    // Spaces, dashes and lower case are fine: the server
                    // tidies the code (lib/approval.ts, normalizeCode).
                    pattern="[A-Za-z0-9\s\p{Pd}]{6,30}"
                    title="10 letters and digits (older codes are six digits)"
                    minLength={6}
                    maxLength={30}
                    autoCapitalize="characters"
                    autoCorrect="off"
                    spellCheck={false}
                    autoComplete="one-time-code"
                    aria-describedby="approval-code-hint"
                    className="input h-14 w-full border-base-content/70 text-center font-sign text-2xl uppercase tracking-[0.15em]"
                    required
                />
                <p id="approval-code-hint" className="text-sm opacity-80">
                    10 letters and digits. Older codes are six digits. Capitals,
                    spaces and dashes don&apos;t matter.
                </p>
            </div>
            <FormError message={last.error} />
            <SubmitButton
                busy={pending}
                label="Approve my account"
                busyLabel="Checking code…"
            />
        </form>
    );
}

function CopyButton({ code }: { code: string }) {
    const [copied, setCopied] = useState(false);
    const [message, setMessage] = useState("");
    async function copy() {
        try {
            await navigator.clipboard.writeText(code);
            setCopied(true);
            setMessage(`Copied ${code}`);
            setTimeout(() => setCopied(false), 2000);
        } catch {
            setMessage("Clipboard unavailable. Select the code to copy it.");
        }
    }
    return (
        <>
            <button
                type="button"
                className="btn btn-ghost-outline btn-sm border-base-content max-sm:h-11 max-sm:min-w-11"
                onClick={copy}
                aria-label={`Copy code ${code}`}
            >
                {copied ? (
                    <IconCheck size={16} aria-hidden="true" />
                ) : (
                    <IconCopy size={16} aria-hidden="true" />
                )}
                <span className="max-sm:sr-only">
                    {copied ? "Copied" : "Copy"}
                </span>
            </button>
            <span role="status" className="sr-only">
                {message}
            </span>
            {message && !copied && (
                <span
                    className="order-last basis-full text-sm"
                    aria-hidden="true"
                >
                    {message}
                </span>
            )}
        </>
    );
}

function ApprovalCodeRow({ code, isNew }: { code: string; isNew: boolean }) {
    const [error, remove, pending] = useActionState(
        () =>
            callAction(
                () => deleteApprovalCode(code),
                (message) => message,
            ),
        "",
    );
    return (
        <li className="border-base-content/20 border-t-2 py-3 first:border-t-0">
            <form action={remove} className="flex flex-wrap items-center gap-2">
                <code className="mr-auto select-all font-sign text-2xl font-bold tracking-[0.15em] tabular-nums">
                    {code}
                </code>
                {isNew && (
                    <span className="badge badge-secondary font-sign font-bold uppercase">
                        New
                    </span>
                )}
                <CopyButton code={code} />
                <button
                    type="submit"
                    className="btn btn-ghost-outline btn-sm border-base-content hover:border-error hover:bg-error hover:text-error-content max-sm:h-11 max-sm:min-w-11"
                    disabled={pending}
                    aria-label={`Delete code ${code}`}
                >
                    {pending ? (
                        <span
                            className="loading loading-spinner loading-xs"
                            aria-hidden="true"
                        />
                    ) : (
                        <IconTrash size={16} aria-hidden="true" />
                    )}
                    <span className="max-sm:sr-only">Delete</span>
                </button>
            </form>
            {error && (
                <p role="alert" className="mt-2 text-sm font-semibold">
                    {error}
                </p>
            )}
        </li>
    );
}

/** Admin tool on the profile page: issue, copy and delete unused codes. */
export function ApprovalCodes({ codes }: { codes: string[] }) {
    const [result, action, pending] = useActionState(
        () =>
            callAction(generateApprovalCode, (error) => ({ code: "", error })),
        { code: "", error: "" },
    );
    return (
        <section
            aria-labelledby="approval-codes-title"
            className="card card-border hard-shadow-sm max-w-2xl border-base-content bg-base-200"
        >
            <div className="card-body gap-5 text-base">
                <div>
                    <h2
                        id="approval-codes-title"
                        className="font-display text-2xl font-extrabold tracking-tight"
                    >
                        Approval codes
                    </h2>
                    <p className="mt-2 opacity-80">
                        New accounts can&apos;t enter until they redeem one of
                        these codes, which the sign-up and approval pages call
                        an invite code. New codes are 10 letters and digits.
                        Each code approves one account and stays valid until it
                        is used or deleted.
                    </p>
                </div>
                <form action={action}>
                    <button
                        type="submit"
                        className="btn btn-secondary max-sm:h-11 max-sm:w-full"
                        disabled={pending}
                    >
                        {pending ? (
                            <span
                                className="loading loading-spinner loading-sm"
                                aria-hidden="true"
                            />
                        ) : (
                            <IconPlus size={18} aria-hidden="true" />
                        )}
                        <span>Generate a code</span>
                    </button>
                </form>
                <FormError message={result.error} />
                <p role="status" className="sr-only">
                    {result.code && `Generated code ${result.code}`}
                </p>
                {codes.length ? (
                    <div>
                        <h3 className="font-sign text-sm font-bold uppercase tracking-[0.14em] opacity-80">
                            Unused codes ({codes.length})
                        </h3>
                        <ul className="mt-2">
                            {codes.map((code) => (
                                <ApprovalCodeRow
                                    key={code}
                                    code={code}
                                    isNew={code === result.code}
                                />
                            ))}
                        </ul>
                    </div>
                ) : (
                    <p className="rounded-box border-2 border-dashed border-base-content/40 p-4">
                        No unused codes. Generate one when someone needs to get
                        in.
                    </p>
                )}
            </div>
        </section>
    );
}
