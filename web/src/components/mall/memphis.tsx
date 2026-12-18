/**
 * The shapes painted on the mall's walls: a teal circle, a coral triangle,
 * denim and coral zigzags. Decoration only, so always hidden from screen
 * readers. Position the wrapper yourself (usually `absolute`, inside a
 * `relative overflow-hidden` section).
 */
export function WallShapes({
    className = "",
    flip = false,
}: {
    className?: string;
    /** Mirror the group, for the right-hand side of a section. */
    flip?: boolean;
}) {
    return (
        <svg
            viewBox="0 0 220 150"
            className={`pointer-events-none select-none ${className}`}
            style={flip ? { transform: "scaleX(-1)" } : undefined}
            aria-hidden="true"
        >
            <path
                d="M8 40l14-14 14 14 14-14 14 14 14-14 14 14"
                fill="none"
                stroke="#457b9d"
                strokeWidth="7"
                strokeLinecap="round"
                strokeLinejoin="round"
            />
            <circle cx="150" cy="52" r="30" fill="#00a896" />
            <circle cx="196" cy="16" r="9" fill="#ff4b4b" />
            <path d="M40 120l74-34v52z" fill="#ff4b4b" />
            <path
                d="M118 134l12-12 12 12 12-12 12 12 12-12"
                fill="none"
                stroke="#ff4b4b"
                strokeWidth="6"
                strokeLinecap="round"
                strokeLinejoin="round"
            />
        </svg>
    );
}

/** A single zigzag rule, like the one under the lettering on the mall sign. */
export function Zigzag({
    className = "",
    color = "currentColor",
}: {
    className?: string;
    color?: string;
}) {
    return (
        <svg
            viewBox="0 0 120 12"
            className={`pointer-events-none ${className}`}
            preserveAspectRatio="none"
            aria-hidden="true"
        >
            <path
                d="M2 10l8-8 8 8 8-8 8 8 8-8 8 8 8-8 8 8 8-8 8 8 8-8 8 8 8-8 8 8"
                fill="none"
                stroke={color}
                strokeWidth="2.5"
                strokeLinecap="round"
                strokeLinejoin="round"
            />
        </svg>
    );
}
