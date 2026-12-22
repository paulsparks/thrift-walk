import type { ReactNode } from "react";

/** A section's heading: optional sign-board eyebrow, the h2, optional lead. */
export function SectionHeading({
    eyebrow,
    title,
    lead,
    center = false,
    className = "",
}: {
    eyebrow?: string;
    title: ReactNode;
    lead?: ReactNode;
    center?: boolean;
    className?: string;
}) {
    return (
        <div className={`${center ? "text-center" : ""} ${className}`}>
            {eyebrow && (
                <p className="sign sign-teal mb-4 text-xs">{eyebrow}</p>
            )}
            <h2 className="font-display text-4xl font-extrabold tracking-tight sm:text-5xl">
                {title}
            </h2>
            {lead && (
                <p
                    className={`mt-3 max-w-xl opacity-80 ${center ? "mx-auto" : ""}`}
                >
                    {lead}
                </p>
            )}
        </div>
    );
}
