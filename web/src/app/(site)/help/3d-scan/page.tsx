import {
    IconArrowRight,
    IconBrandDiscord,
    IconMail,
} from "@tabler/icons-react";
import type { Metadata } from "next";
import Link from "next/link";
import type { ReactNode } from "react";

import {
    GameShot,
    PageHero,
    SectionHeading,
    Sticker,
    Zigzag,
} from "@/components/mall";
import {
    SCAN_MAX_ACTIVE_PER_USER,
    SCAN_MAX_NAME_LENGTH,
    SCAN_MAX_PER_DAY,
    SCAN_MAX_PHOTO_BYTES,
    SCAN_MAX_PHOTOS,
    SCAN_MAX_STORED_PER_USER,
    SCAN_MIN_PHOTOS,
    SCAN_RECOMMENDED_MIN_PHOTOS,
} from "@/lib/scan-config";
import { getSiteConfig } from "@/lib/site-config";

export const metadata: Metadata = {
    title: "3D scanning FAQ",
    description:
        "How ThriftWalk turns phone photos of an item into a 3D model for your stall, how to take photos that scan well, and what to do when a scan fails.",
};

// Every answer here is checked against the pipeline as it is today:
// limits from lib/scan-config.ts and api/scan/route.ts; the photo checks,
// outlines, carving and Poisson fallback from worker/pipeline.py,
// worker/outline.py, worker/volume.py and the README's "Worker (3D scanning)";
// the 5-minute limit and photo deletion from worker/run_worker.py; cancelling
// and deleting from api/scan/[id]/route.ts; placing from the README's
// "Store items from scans" and the game's input map (bag = Tab, use = E).

const MAX_MB = SCAN_MAX_PHOTO_BYTES / 1024 / 1024;
const SCAN_PAGE = "/my-store/upload";

const facts = [
    {
        value: `${SCAN_MIN_PHOTOS}–${SCAN_MAX_PHOTOS}`,
        label: "photos per scan",
    },
    { value: "JPG PNG HEIC", label: "photo formats" },
    { value: `${MAX_MB} MB`, label: "largest photo" },
    {
        value: String(SCAN_MAX_ACTIVE_PER_USER),
        label: "scans building at once",
    },
    {
        value: String(SCAN_MAX_STORED_PER_USER),
        label: "scans you can keep",
    },
];

const checklist: { title: string; body: ReactNode }[] = [
    {
        title: "Leave the item where it is and walk around it",
        body: "The scanner works out where each photo was taken from the item and what surrounds it, so both need to stay put while you move. Don't turn the item between photos.",
    },
    {
        title: "Start with the front",
        body: "Take the first photo of the side you want shoppers to see. The model faces the way that photo saw it, on the website and on your stall's table. Upload the photos in the order you took them.",
    },
    {
        title: "Go all the way round, twice",
        body: "Take one round level with the item and a second from higher up, looking down at it. Each photo should overlap the one before.",
    },
    {
        title: "Keep the whole item in every photo",
        body: "Stay at about the same distance each time, with a little space around the item. Close-ups of one part don't help.",
    },
    {
        title: "Stand it out in the open",
        body: "A table or floor with some pattern, or other things nearby, helps the scanner place the photos. The table and the things around the item are removed from the model. Avoid shooting it on a crowded shelf from one side.",
    },
    {
        title: "Use even light and hold the phone steady",
        body: "The model's colors come from your photos, so shadows and glare end up on it. Blurry photos make the shape lumpy.",
    },
    {
        title: "Skip the underside",
        body: "The model gets a flat base where the item stood, so there's no need to flip it over.",
    },
];

type Faq = { question: string; answer: ReactNode };

const groups: { title: string; faqs: Faq[] }[] = [
    {
        title: "Before you scan",
        faqs: [
            {
                question: "What do I need?",
                answer: (
                    <p>
                        A phone camera and the item. The model is built on our
                        server, so there's nothing to install. Upload the photos
                        on the{" "}
                        <Link href={SCAN_PAGE} className="link">
                            scan page
                        </Link>
                        , from your phone's browser or a computer.
                    </p>
                ),
            },
            {
                question: "How many photos, and what kind of files?",
                answer: (
                    <>
                        <p>
                            Each scan takes {SCAN_MIN_PHOTOS} to{" "}
                            {SCAN_MAX_PHOTOS} photos of one item, and{" "}
                            {SCAN_RECOMMENDED_MIN_PHOTOS} or more give better
                            results. More photos cover more of the item but take
                            longer to process, since the scanner compares every
                            photo with every other one.
                        </p>
                        <p>
                            Photos can be JPG, PNG or HEIC (the format iPhones
                            save in), up to {MAX_MB} MB each. Photos taken
                            sideways are turned upright for you. The item's name
                            can be up to {SCAN_MAX_NAME_LENGTH} characters.
                        </p>
                    </>
                ),
            },
            {
                question: "Do I need a tripod, a turntable or a matte spray?",
                answer: (
                    <p>
                        No. Walk around the item with your phone instead of
                        turning the item on a turntable: the scanner needs the
                        item and its surroundings to stay still. Hold the phone
                        steady for each photo so it comes out sharp.
                    </p>
                ),
            },
            {
                question: "How many scans can I have?",
                answer: (
                    <>
                        <p>
                            You can have {SCAN_MAX_ACTIVE_PER_USER} scans
                            waiting or building at once, and keep up to{" "}
                            {SCAN_MAX_STORED_PER_USER} scans in total. Delete
                            ones you no longer need to make room.
                        </p>
                        <p>
                            You can start {SCAN_MAX_PER_DAY} scans in 24 hours.
                            Ones you delete still count.
                        </p>
                        <p>
                            The scanner is shared by everyone. When too many
                            scans are waiting, a new upload is turned away with
                            "The scanner is busy right now". Try again a little
                            later.
                        </p>
                    </>
                ),
            },
        ],
    },
    {
        title: "While it builds",
        faqs: [
            {
                question: "How long does a scan take?",
                answer: (
                    <>
                        <p>
                            There's no set time. It depends on how many photos
                            you sent and how many scans are ahead of yours. The
                            list on the scan page shows each scan as waiting in
                            the queue, then building with a progress bar, then
                            ready.
                        </p>
                        <p>
                            Once the upload has finished you can leave the page:
                            the scan carries on. A scan still building after 5
                            minutes is stopped and marked as failed.
                        </p>
                    </>
                ),
            },
            {
                question: "Can I cancel a scan?",
                answer: (
                    <>
                        <p>
                            Yes. Press <strong>Cancel</strong> next to it in the
                            list on the scan page. A scan that is waiting or
                            building stops, its photos are deleted, and it stays
                            in the list marked as canceled until you delete it.
                        </p>
                        <p>
                            <strong>Delete</strong> stops a scan the same way
                            and removes it from the list altogether. To try
                            again, upload the photos again.
                        </p>
                    </>
                ),
            },
            {
                question: "What happens to my photos?",
                answer: (
                    <>
                        <p>
                            They're kept on our server while the scan waits and
                            builds, and deleted as soon as it finishes or is
                            canceled. What stays is the 3D model and a preview
                            picture of it. If a scan fails, its photos may be
                            kept with the failed scan until you delete it.
                        </p>
                        <p>
                            A finished scan is private to you until you use it
                            for an item in one of your stores. Then the model is
                            shown in your stall to everyone in the mall.
                        </p>
                    </>
                ),
            },
        ],
    },
    {
        title: "When it goes wrong",
        faqs: [
            {
                question: "Why did my scan fail?",
                answer: (
                    <>
                        <p>
                            The list on the scan page shows the reason. The
                            usual ones:
                        </p>
                        <ul className="list-disc space-y-2 pl-5">
                            <li>
                                <strong>
                                    "The photos could not be placed around the
                                    item"
                                </strong>
                                . The scanner decided every photo looks at the
                                item from the same side. Take them again all the
                                way round, with the whole item in each one, on a
                                surface with some pattern or other things
                                nearby.
                            </li>
                            <li>
                                <strong>
                                    "Too few 3D points were reconstructed"
                                </strong>
                                . The photos didn't overlap enough, the light
                                was poor, or the item is very shiny. Take more
                                photos closer together, in even light.
                            </li>
                            <li>
                                <strong>It ran out of time.</strong> A scan is
                                stopped after 5 minutes of building. Fewer
                                photos build faster.
                            </li>
                        </ul>
                        <p>
                            If one photo doesn't match the others, the scanner
                            leaves it out and carries on without it.
                        </p>
                        <p>
                            An upload can also be turned away before it starts:
                            fewer than {SCAN_MIN_PHOTOS} or more than{" "}
                            {SCAN_MAX_PHOTOS} photos, a file that isn't JPG, PNG
                            or HEIC, a photo over {MAX_MB} MB, or already having{" "}
                            {SCAN_MAX_ACTIVE_PER_USER} scans building,{" "}
                            {SCAN_MAX_STORED_PER_USER} kept or{" "}
                            {SCAN_MAX_PER_DAY} started in 24 hours.
                        </p>
                    </>
                ),
            },
            {
                question: "Why does my model look melted or lumpy?",
                answer: (
                    <>
                        <p>
                            Most often the photos disagree about the shape: some
                            are blurry, the item moved, or the light changed
                            partway. When that happens the scanner builds the
                            surface from its points alone, which rounds off thin
                            parts and fills in gaps.
                        </p>
                        <p>
                            Some of it is by design. Every model is smoothed and
                            simplified to a few thousand triangles so the mall
                            stays quick to load. Small details show in the
                            colors from your photos rather than in the shape.
                        </p>
                        <p>Some shapes are hard to scan today:</p>
                        <ul className="list-disc space-y-1 pl-5">
                            <li>
                                thin parts such as wheel spokes come out with
                                gaps
                            </li>
                            <li>
                                an open container with thin walls, like a cup,
                                comes out filled in
                            </li>
                            <li>thin fabric can come out too thick</li>
                        </ul>
                    </>
                ),
            },
            {
                question: "Can I scan glass or shiny things?",
                answer: (
                    <>
                        <p>
                            Clear glass often works. The scanner outlines the
                            item in every photo, and where the photos saw
                            straight through it, it fills the model out to those
                            outlines. That needs photos from all the way round,
                            and a surface under the item with some pattern:
                            clear glass on plain carpet is too hard to place.
                        </p>
                        <p>
                            Very shiny or mirror-like surfaces are harder,
                            because reflections confuse the depth. Soft, even
                            light helps. A glossy table that reflects the item
                            is fine.
                        </p>
                    </>
                ),
            },
            {
                question: "Does the background matter?",
                answer: (
                    <p>
                        A little. The scanner finds the table or floor, hard or
                        carpeted, and removes it, and it cuts away the backdrop
                        and things standing near the item. Some pattern or
                        clutter around the item actually helps it place the
                        photos. What still fails is an item among others on a
                        shelf, shot from one side only: move it somewhere you
                        can walk around it.
                    </p>
                ),
            },
        ],
    },
    {
        title: "When it's done",
        faqs: [
            {
                question: "How do I put a scan in my store?",
                answer: (
                    <ol className="list-decimal space-y-2 pl-5">
                        <li>
                            On{" "}
                            <Link href="/my-store" className="link">
                                My Stores
                            </Link>
                            , add an item (or edit one), choose{" "}
                            <strong>A 3D model</strong> and pick one of your
                            finished scans.
                        </li>
                        <li>
                            In the game, walk up to a free stall's sign, press E
                            and choose that store.
                        </li>
                        <li>
                            Open your bag (Tab on a keyboard) and pick the item.
                            Models go on the stall's tables; pictures go in
                            frames on its walls.
                        </li>
                        <li>
                            Scroll the mouse wheel to turn the model in 15°
                            steps (on a phone, use TURN L and TURN R), then
                            click to place it (PLACE on a phone).
                        </li>
                    </ol>
                ),
            },
            {
                question: "Can I download my model?",
                answer: (
                    <p>
                        Yes. A finished scan has a Download .glb button in the
                        list on the scan page. GLB is a standard 3D format that
                        most 3D viewers and editors open.
                    </p>
                ),
            },
            {
                question: "Can I delete a scan?",
                answer: (
                    <p>
                        Yes, from the list on the scan page. A scan that one of
                        your store items uses can't be deleted until you change
                        that item to another scan or a picture, or delete the
                        item.
                    </p>
                ),
            },
        ],
    },
];

const steps = [
    {
        title: "Take the photos",
        body: `${SCAN_MIN_PHOTOS} to ${SCAN_MAX_PHOTOS} of one item, all the way round.`,
    },
    {
        title: "Upload them",
        body: "Name the item and start the scan on the scan page.",
    },
    {
        title: "Wait for Ready",
        body: "The list shows progress. You can leave the page.",
    },
    {
        title: "Set it out",
        body: "Add it to a store, then place it on a table in your stall.",
    },
];

export default async function ScanFaq() {
    const { discordUrl } = await getSiteConfig();

    return (
        <main>
            <PageHero
                eyebrow="Help · 3D scanning"
                title={
                    <>
                        Scan an item <Sticker tone="secondary">in 3D</Sticker>
                    </>
                }
                lead={`Take ${SCAN_MIN_PHOTOS} to ${SCAN_MAX_PHOTOS} photos of an item with your phone, and the scanner builds a 3D model you can set out on a table in your stall.`}
            >
                <Link href={SCAN_PAGE} className="btn btn-primary btn-lg">
                    Scan an item
                    <IconArrowRight size={20} aria-hidden="true" />
                </Link>
                <a
                    href="#photos"
                    className="btn btn-ghost-outline btn-lg border-base-content"
                >
                    Taking good photos
                </a>
            </PageHero>

            {/* The limits at a glance, straight from the upload checks. */}
            <section aria-labelledby="limits" className="bg-base-100">
                <div className="mx-auto max-w-6xl px-6 py-12">
                    <h2 id="limits" className="sr-only">
                        Scan limits
                    </h2>
                    <dl className="grid grid-cols-2 gap-4 sm:grid-cols-3 lg:grid-cols-5">
                        {facts.map((fact, i) => (
                            <div
                                key={fact.label}
                                className={`card card-border border-base-content bg-base-200 p-5 hard-shadow-sm ${
                                    i === facts.length - 1
                                        ? "col-span-2 sm:col-span-1"
                                        : ""
                                }`}
                            >
                                <dt className="order-2 mt-1 text-sm opacity-80">
                                    {fact.label}
                                </dt>
                                <dd className="order-1 font-sign text-2xl font-bold tracking-wide">
                                    {fact.value}
                                </dd>
                            </div>
                        ))}
                    </dl>
                </div>
            </section>

            <div className="tile-band" aria-hidden="true" />

            <section
                id="photos"
                aria-labelledby="photos-title"
                className="scroll-mt-20 bg-base-200"
            >
                <div className="mx-auto grid max-w-6xl gap-12 px-6 py-16 lg:grid-cols-[1fr_1.1fr] lg:py-20">
                    <div className="lg:sticky lg:top-24 lg:self-start">
                        <SectionHeading
                            eyebrow="Checklist"
                            title={
                                <span id="photos-title">
                                    Taking good photos
                                </span>
                            }
                            lead="The scanner only knows what your photos show it. These are the things that make the difference."
                        />
                        <figure className="mt-10 grid gap-6 sm:grid-cols-2 lg:grid-cols-1 xl:grid-cols-2">
                            <TopDownDiagram />
                            <SideDiagram />
                            <figcaption className="text-sm opacity-80 sm:col-span-2 lg:col-span-1 xl:col-span-2">
                                Walk a full circle around the item, stopping for
                                a photo every few steps, then do it again from
                                higher up.
                            </figcaption>
                        </figure>
                    </div>
                    <ol className="grid content-start gap-4">
                        {checklist.map((item, i) => (
                            <li
                                key={item.title}
                                className="card card-border flex-row gap-4 border-base-content bg-base-100 p-5"
                            >
                                <span className="stall-number shrink-0">
                                    {String(i + 1).padStart(2, "0")}
                                </span>
                                <div>
                                    <h3 className="font-display text-lg font-extrabold">
                                        {item.title}
                                    </h3>
                                    <p className="mt-1 opacity-80">
                                        {item.body}
                                    </p>
                                </div>
                            </li>
                        ))}
                    </ol>
                </div>
            </section>

            <section
                aria-labelledby="questions"
                className="border-t-2 border-base-content bg-base-100"
            >
                <div className="mx-auto max-w-6xl px-6 py-16 lg:py-20">
                    <SectionHeading
                        eyebrow="FAQ"
                        title={<span id="questions">Questions</span>}
                        center
                    />
                    <div className="mx-auto mt-12 grid max-w-3xl gap-12">
                        {groups.map((group) => (
                            <div key={group.title}>
                                <h3 className="flex items-center gap-3 font-sign text-sm font-bold uppercase tracking-[0.14em]">
                                    {group.title}
                                    <Zigzag className="h-2 w-16 text-accent" />
                                </h3>
                                <div className="mt-4 grid gap-3">
                                    {group.faqs.map((faq) => (
                                        <details
                                            key={faq.question}
                                            className="collapse collapse-arrow border-2 border-base-content bg-base-200"
                                        >
                                            <summary className="collapse-title min-h-12 font-display text-lg font-extrabold">
                                                {faq.question}
                                            </summary>
                                            <div className="collapse-content space-y-3 opacity-90">
                                                {faq.answer}
                                            </div>
                                        </details>
                                    ))}
                                </div>
                            </div>
                        ))}
                    </div>
                </div>
            </section>

            <section aria-labelledby="flow" className="section-dark">
                <div className="mx-auto grid max-w-6xl items-center gap-12 px-6 py-16 lg:grid-cols-2 lg:py-20">
                    <div>
                        <p className="sign sign-teal text-xs">In the mall</p>
                        <h2
                            id="flow"
                            className="mt-4 font-display text-4xl font-extrabold tracking-tight sm:text-5xl"
                        >
                            From photos to your stall
                        </h2>
                        <ol className="mt-8 grid gap-5">
                            {steps.map((step, i) => (
                                <li key={step.title} className="flex gap-4">
                                    <span className="stall-number shrink-0">
                                        {i + 1}
                                    </span>
                                    <div>
                                        <h3 className="font-display text-lg font-extrabold">
                                            {step.title}
                                        </h3>
                                        <p className="opacity-80">
                                            {step.body}
                                        </p>
                                    </div>
                                </li>
                            ))}
                        </ol>
                    </div>
                    <GameShot
                        name="stallStocked"
                        caption="Scans on a stall's tables"
                    />
                </div>
            </section>

            <section
                aria-labelledby="more-help"
                className="border-t-2 border-base-content bg-base-200"
            >
                <div className="mx-auto max-w-3xl px-6 py-16 text-center lg:py-20">
                    <h2
                        id="more-help"
                        className="font-display text-3xl font-extrabold tracking-tight sm:text-4xl"
                    >
                        Still stuck?
                    </h2>
                    <p className="mx-auto mt-3 max-w-md opacity-80">
                        Tell us the scan's name and the message it showed, and
                        we'll take a look.
                    </p>
                    <div className="mt-8 flex flex-wrap justify-center gap-4">
                        {discordUrl && (
                            <a
                                href={discordUrl}
                                target="_blank"
                                rel="noopener noreferrer"
                                className="btn btn-primary btn-lg"
                            >
                                <IconBrandDiscord
                                    size={20}
                                    aria-hidden="true"
                                />
                                Ask on Discord
                                <span className="sr-only">
                                    {" "}
                                    (opens in a new tab)
                                </span>
                            </a>
                        )}
                        <Link
                            href="/contact"
                            className={`btn btn-lg ${discordUrl ? "btn-ghost-outline border-base-content" : "btn-primary"}`}
                        >
                            <IconMail size={20} aria-hidden="true" />
                            Contact support
                        </Link>
                    </div>
                </div>
            </section>
        </main>
    );
}

/* ----------------------------------------------------------------------- */
/* Diagrams. Ink is currentColor and paper is the page's base color, so     */
/* they read in both themes; teal, coral and denim are the mall's accents. */
/* ----------------------------------------------------------------------- */

const STOPS = 8;

function TopDownDiagram() {
    const cx = 150;
    const cy = 150;
    const ring = 100;
    return (
        <svg
            viewBox="0 0 300 300"
            role="img"
            aria-labelledby="diagram-top-title"
            className="w-full rounded-box border-2 border-base-content bg-base-100 text-base-content"
        >
            <title id="diagram-top-title">
                Seen from above: the item on a table in the middle, with eight
                numbered phone positions spaced evenly on a circle around it,
                each phone facing the item.
            </title>
            <text
                x="14"
                y="24"
                className="font-sign"
                fontSize="12"
                fontWeight="700"
                letterSpacing="1.5"
                fill="currentColor"
            >
                FROM ABOVE
            </text>
            {/* The path you walk. */}
            <circle
                cx={cx}
                cy={cy}
                r={ring}
                fill="none"
                stroke="#457b9d"
                strokeWidth="3"
                strokeDasharray="7 7"
            />
            {/* Direction arrow on the path. */}
            <path
                d={arc(cx, cy, ring + 16, -70, -20)}
                fill="none"
                stroke="#ff4b4b"
                strokeWidth="3"
                strokeLinecap="round"
            />
            <path d={arrowHead(cx, cy, ring + 16, -20)} fill="#ff4b4b" />
            {/* Table and item. */}
            <circle
                cx={cx}
                cy={cy}
                r="40"
                fill="var(--color-base-200)"
                stroke="currentColor"
                strokeWidth="2.5"
            />
            <circle
                cx={cx}
                cy={cy}
                r="17"
                fill="#00a896"
                stroke="currentColor"
                strokeWidth="2.5"
            />
            {Array.from({ length: STOPS }, (_, i) => {
                const angle = (360 / STOPS) * i;
                const label = polar(cx, cy, ring + 34, angle);
                return (
                    // biome-ignore lint/suspicious/noArrayIndexKey: fixed list
                    <g key={i}>
                        <g transform={`rotate(${angle} ${cx} ${cy})`}>
                            {/* A phone on the ring, its back to the outside. */}
                            <rect
                                x={cx - 9}
                                y={cy - ring - 14}
                                width="18"
                                height="28"
                                rx="4"
                                fill="var(--color-base-100)"
                                stroke="currentColor"
                                strokeWidth="2.5"
                            />
                            <circle
                                cx={cx}
                                cy={cy - ring + 6}
                                r="2.5"
                                fill="currentColor"
                            />
                            {/* Line of sight toward the item. */}
                            <path
                                d={`M${cx} ${cy - ring + 18}V${cy - 46}`}
                                stroke="currentColor"
                                strokeOpacity="0.35"
                                strokeWidth="1.5"
                                strokeDasharray="2 4"
                            />
                        </g>
                        <text
                            x={label.x}
                            y={label.y}
                            textAnchor="middle"
                            dominantBaseline="central"
                            className="font-sign"
                            fontSize="13"
                            fontWeight="700"
                            fill="currentColor"
                        >
                            {i + 1}
                        </text>
                    </g>
                );
            })}
        </svg>
    );
}

function SideDiagram() {
    return (
        <svg
            viewBox="0 0 300 300"
            role="img"
            aria-labelledby="diagram-side-title"
            className="w-full rounded-box border-2 border-base-content bg-base-100 text-base-content"
        >
            <title id="diagram-side-title">
                Seen from the side: one round of photos level with the item, and
                a second round from higher up looking down at it.
            </title>
            <text
                x="14"
                y="24"
                className="font-sign"
                fontSize="12"
                fontWeight="700"
                letterSpacing="1.5"
                fill="currentColor"
            >
                FROM THE SIDE
            </text>
            {/* Floor. */}
            <path
                d="M14 262H286"
                stroke="currentColor"
                strokeWidth="2.5"
                strokeLinecap="round"
            />
            {/* Table. */}
            <path
                d="M150 196H262M170 196V262M242 196V262"
                stroke="currentColor"
                strokeWidth="5"
                strokeLinecap="round"
            />
            {/* The item: a vase. */}
            <path
                d="M196 194c-10-14-10-34 2-46 3-3 3-8 0-12h14c-3 4-3 9 0 12 12 12 12 32 2 46z"
                fill="#00a896"
                stroke="currentColor"
                strokeWidth="2.5"
                strokeLinejoin="round"
            />
            {/* Round 1: level with the item. */}
            <Phone x={40} y={150} angle={0} />
            <path
                d="M62 164H180"
                stroke="#457b9d"
                strokeWidth="2.5"
                strokeDasharray="6 6"
            />
            <text
                x="40"
                y="200"
                textAnchor="middle"
                className="font-sign"
                fontSize="12"
                fontWeight="700"
                fill="currentColor"
            >
                ROUND 1
            </text>
            {/* Round 2: higher, looking down. */}
            <Phone x={78} y={56} angle={35} />
            <path
                d="M104 84L182 142"
                stroke="#ff4b4b"
                strokeWidth="2.5"
                strokeDasharray="6 6"
            />
            <text
                x="74"
                y="118"
                textAnchor="middle"
                className="font-sign"
                fontSize="12"
                fontWeight="700"
                fill="currentColor"
            >
                ROUND 2
            </text>
        </svg>
    );
}

/** A phone seen side-on, lens toward the right, turned down by `angle`. */
function Phone({ x, y, angle }: { x: number; y: number; angle: number }) {
    return (
        <g transform={`rotate(${angle} ${x + 10} ${y + 16})`}>
            <rect
                x={x}
                y={y}
                width="20"
                height="32"
                rx="4"
                fill="var(--color-base-100)"
                stroke="currentColor"
                strokeWidth="2.5"
            />
            <path
                d={`M${x + 20} ${y + 12}h5v8h-5`}
                fill="currentColor"
                stroke="currentColor"
                strokeWidth="1.5"
            />
        </g>
    );
}

function polar(cx: number, cy: number, r: number, degrees: number) {
    // 0 degrees is straight up, increasing clockwise.
    const radians = ((degrees - 90) * Math.PI) / 180;
    return {
        x: round(cx + r * Math.cos(radians)),
        y: round(cy + r * Math.sin(radians)),
    };
}

function arc(cx: number, cy: number, r: number, from: number, to: number) {
    const a = polar(cx, cy, r, from);
    const b = polar(cx, cy, r, to);
    return `M${a.x} ${a.y}A${r} ${r} 0 0 1 ${b.x} ${b.y}`;
}

/** A small triangle at `degrees` on the circle, pointing clockwise. */
function arrowHead(cx: number, cy: number, r: number, degrees: number) {
    const tip = polar(cx, cy, r, degrees + 7);
    const outer = polar(cx, cy, r + 7, degrees - 2);
    const inner = polar(cx, cy, r - 7, degrees - 2);
    return `M${tip.x} ${tip.y}L${outer.x} ${outer.y}L${inner.x} ${inner.y}Z`;
}

function round(n: number) {
    return Math.round(n * 100) / 100;
}
