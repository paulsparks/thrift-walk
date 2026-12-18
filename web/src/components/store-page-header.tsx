import type { ReactNode } from "react";

import { WallShapes } from "@/components/mall";

/**
 * A shorter PageHero for the working pages (My stores, Scan an item): the
 * sign-board eyebrow, the h1 and lead on the left, actions on the right, and
 * the wall's teal and coral rails along the bottom.
 */
export function StorePageHeader({
    eyebrow,
    title,
    lead,
    children,
}: {
    eyebrow: string;
    title: ReactNode;
    lead?: ReactNode;
    /** Buttons or links beside the title. */
    children?: ReactNode;
}) {
    return (
        <header className="relative overflow-hidden bg-base-200">
            <WallShapes
                flip
                className="absolute -right-4 -top-2 hidden w-44 opacity-80 lg:block xl:right-10"
            />
            <div className="relative mx-auto flex max-w-6xl flex-wrap items-end justify-between gap-6 px-6 py-10 sm:py-12">
                <div className="min-w-0 max-w-2xl">
                    <p className="sign text-xs sm:text-sm">{eyebrow}</p>
                    <h1 className="mt-4 font-display text-4xl font-extrabold leading-tight tracking-tight sm:text-5xl">
                        {title}
                    </h1>
                    {lead && (
                        <p className="mt-3 text-lg text-base-content/80">
                            {lead}
                        </p>
                    )}
                </div>
                {children && (
                    <div className="flex flex-wrap gap-3 lg:mr-40 xl:mr-48">
                        {children}
                    </div>
                )}
            </div>
            <div className="wall-stripes" aria-hidden="true" />
            <div className="border-b-2 border-base-content" />
        </header>
    );
}
