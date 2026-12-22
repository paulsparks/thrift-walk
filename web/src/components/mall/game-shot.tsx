import Image from "next/image";

import { type ScreenName, screens } from "@/lib/screens";

/**
 * A screenshot of the game in the site's frame, with an optional sign-board
 * caption in the corner.
 */
export function GameShot({
    name,
    caption,
    priority = false,
    sizes = "(min-width: 1024px) 560px, 100vw",
    unoptimized = false,
    className = "",
}: {
    name: ScreenName;
    caption?: string;
    /** Set on the one image at the top of a page. */
    priority?: boolean;
    sizes?: string;
    /**
     * Serve the file as built instead of through /_next/image. The pages a
     * signed-out visitor sees need this: /_next/image is behind sign-in.
     */
    unoptimized?: boolean;
    className?: string;
}) {
    const shot = screens[name];
    return (
        <figure className={`shot relative ${className}`}>
            <Image
                src={shot.src}
                alt={shot.alt}
                sizes={sizes}
                priority={priority}
                unoptimized={unoptimized}
                placeholder="blur"
            />
            {caption && (
                <figcaption className="sign sign-teal absolute bottom-3 left-3 text-xs">
                    {caption}
                </figcaption>
            )}
        </figure>
    );
}
