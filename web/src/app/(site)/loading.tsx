/**
 * Shown under the site header while a page's data loads: the shape of a
 * page (hero, then a row of cards) in quiet blocks, and a sign board that
 * says what is happening. The pulse stops for reduced motion.
 */
export default function Loading() {
    return (
        <main aria-busy="true">
            <section className="relative overflow-hidden bg-base-200">
                <div className="mx-auto flex max-w-4xl flex-col items-center px-6 py-16 text-center lg:py-24">
                    <p className="sign neon-flicker text-sm" role="status">
                        Loading
                    </p>
                    <div className="mt-8 h-12 w-4/5 max-w-xl rounded-box bg-base-300 motion-safe:animate-pulse sm:h-14" />
                    <div className="mt-6 h-5 w-3/5 max-w-md rounded-full bg-base-300 motion-safe:animate-pulse" />
                    <div className="mt-3 h-5 w-2/5 max-w-sm rounded-full bg-base-300 motion-safe:animate-pulse" />
                </div>
                <div className="wall-stripes" aria-hidden="true" />
                <div className="border-b-2 border-base-content" />
            </section>
            <div
                className="mx-auto grid max-w-6xl gap-6 px-6 py-14 sm:grid-cols-3"
                aria-hidden="true"
            >
                {[0, 1, 2].map((n) => (
                    <div
                        key={n}
                        className="card card-border h-40 border-base-content/30 bg-base-200 motion-safe:animate-pulse"
                    />
                ))}
            </div>
        </main>
    );
}
