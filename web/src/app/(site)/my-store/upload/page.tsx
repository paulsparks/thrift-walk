import Link from "next/link";

import { ScanDropzone } from "@/components/scan-dropzone";
import { ScanList } from "@/components/scan-list";
import { StorePageHeader } from "@/components/store-page-header";
import {
    SCAN_MAX_ACTIVE_PER_USER,
    SCAN_MAX_PHOTOS,
    SCAN_MAX_STORED_PER_USER,
    SCAN_MIN_PHOTOS,
} from "@/lib/scan-config";

export const metadata = {
    title: "Scan an item",
    description: `Upload ${SCAN_MIN_PHOTOS} to ${SCAN_MAX_PHOTOS} photos of an item and get a 3D model to stand on a table in your stall.`,
};

const tips = [
    {
        title: "Go all the way around",
        text: "Take photos from every side and from a little above, so each one overlaps the one before.",
    },
    {
        title: "Even light, steady hands",
        text: "Avoid harsh shadows and glare. Blurry photos make messy models, so hold still or use a tripod.",
    },
    {
        title: "Stand it on a table or the floor",
        text: "The scanner removes the surface the item stands on and gives the model a flat base there.",
    },
    {
        title: "Make the item the subject",
        text: "Each photo’s item is outlined and what is around it is cut away, but the item should fill most of the frame.",
    },
];

export default function ScanPage() {
    return (
        <main>
            <StorePageHeader
                eyebrow="Scan an item"
                title="Turn photos into a 3D model"
                lead={`Upload ${SCAN_MIN_PHOTOS} to ${SCAN_MAX_PHOTOS} photos of one item. The scanner builds a 3D model you can stand on a table in your stall.`}
            >
                <Link
                    href="/my-store"
                    className="btn btn-ghost-outline border-base-content max-sm:h-11"
                >
                    Back to my stores
                </Link>
                <Link
                    href="/help/3d-scan"
                    className="btn btn-ghost-outline border-base-content max-sm:h-11"
                >
                    3D scan help
                </Link>
            </StorePageHeader>

            <div className="bg-base-100">
                <div className="mx-auto grid max-w-6xl gap-10 px-6 py-10 sm:py-14 lg:grid-cols-[minmax(0,1fr)_20rem]">
                    <ScanDropzone />
                    <aside
                        aria-labelledby="tips-heading"
                        className="card card-border hard-shadow-sm h-fit border-base-content bg-neutral p-6 text-neutral-content"
                    >
                        <p className="sign sign-teal self-start text-xs">
                            Before you shoot
                        </p>
                        <h2
                            id="tips-heading"
                            className="mt-4 font-display text-2xl font-extrabold"
                        >
                            Tips for a good scan
                        </h2>
                        <ol className="mt-5 grid gap-5">
                            {tips.map((tip, i) => (
                                <li key={tip.title} className="flex gap-3">
                                    <span className="stall-number shrink-0 text-sm">
                                        {i + 1}
                                    </span>
                                    <div>
                                        <h3 className="font-display font-bold">
                                            {tip.title}
                                        </h3>
                                        <p className="mt-1 text-sm text-neutral-content/80">
                                            {tip.text}
                                        </p>
                                    </div>
                                </li>
                            ))}
                        </ol>
                        <p className="mt-6 border-t-2 border-neutral-content/20 pt-4 text-sm text-neutral-content/80">
                            Up to {SCAN_MAX_ACTIVE_PER_USER} of your scans can
                            be in progress at once, and you can keep{" "}
                            {SCAN_MAX_STORED_PER_USER}. Your photos are deleted
                            once a scan finishes.
                        </p>
                        <Link
                            href="/help/3d-scan"
                            className="link mt-4 font-semibold"
                        >
                            More in the 3D scan help
                        </Link>
                    </aside>
                </div>
            </div>

            <div className="tile-band" aria-hidden="true" />
            <div className="bg-base-200">
                <div className="mx-auto max-w-6xl px-6 py-12 sm:py-14">
                    <ScanList />
                </div>
            </div>
        </main>
    );
}
