import type { ReactNode } from "react";

/**
 * The card each auth page sits in: a sign-board eyebrow, the page's one h1,
 * an optional lead, the form, and an optional footer row for links.
 */
export function AuthCard({
    eyebrow,
    title,
    lead,
    children,
    footer,
}: {
    eyebrow: string;
    title: ReactNode;
    lead?: ReactNode;
    children: ReactNode;
    footer?: ReactNode;
}) {
    return (
        <div className="card card-border hard-shadow-sm w-full max-w-md border-base-content bg-base-200">
            <div className="card-body gap-6 p-6 text-base sm:p-8">
                <div>
                    <p className="sign sign-teal text-xs">{eyebrow}</p>
                    <h1 className="mt-4 font-display text-4xl font-extrabold leading-tight tracking-tight">
                        {title}
                    </h1>
                    {lead && <div className="mt-3 space-y-2">{lead}</div>}
                </div>
                {children}
                {footer && (
                    <div className="border-t-2 border-base-content/20 pt-5">
                        {footer}
                    </div>
                )}
            </div>
        </div>
    );
}
