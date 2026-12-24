"use client";

import { IconMailForward } from "@tabler/icons-react";
import { useState, useTransition } from "react";

import { callAction } from "@/lib/call-action";

import { sendTestWelcomeEmail } from "./actions";

/** Sends the welcome email to the signed-in administrator only. */
export function TestEmailButton() {
    const [pending, startTransition] = useTransition();
    const [result, setResult] = useState<{ ok: boolean; message: string }>();

    return (
        <div className="mt-6 flex flex-wrap items-center gap-3">
            <button
                type="button"
                className="btn btn-primary min-h-11"
                disabled={pending}
                onClick={() =>
                    startTransition(async () => {
                        setResult(
                            await callAction(
                                sendTestWelcomeEmail,
                                (message) => ({ ok: false, message }),
                            ),
                        );
                    })
                }
            >
                <IconMailForward size={20} aria-hidden="true" />
                {pending ? "Sending" : "Send me a test"}
            </button>
            <p
                role="status"
                aria-live="polite"
                className={`min-h-6 text-base font-semibold ${result && !result.ok ? "border-error border-l-4 pl-2 night:text-error" : ""}`}
            >
                {result?.message ?? ""}
            </p>
        </div>
    );
}
