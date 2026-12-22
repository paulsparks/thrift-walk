/**
 * The ThriftWalk mark: the same circle, triangle, zigzag and bar as the
 * game's icon and the shapes painted on the mall's walls.
 */
export function ThriftWalkLogo({
    size,
    className,
}: {
    size: number;
    className?: string;
}) {
    return (
        <svg
            width={size}
            height={size}
            viewBox="0 0 512 512"
            className={className}
            aria-hidden="true"
        >
            {/* The thin cream edge keeps the navy plate visible on the night
                theme's navy background. */}
            <rect
                x="8"
                y="8"
                width="496"
                height="496"
                rx="92"
                fill="#1e222a"
                stroke="#f4f1de"
                strokeOpacity="0.35"
                strokeWidth="16"
            />
            <circle cx="176" cy="196" r="74" fill="#00a896" />
            <path fill="#ff4b4b" d="M276 270 404 122v148z" />
            <path
                fill="none"
                stroke="#457b9d"
                strokeWidth="26"
                strokeLinecap="round"
                strokeLinejoin="round"
                d="m108 372 50-50 50 50 50-50 50 50 50-50 50 50"
            />
            <path fill="#f4f1de" d="M108 404h296v22H108z" />
        </svg>
    );
}
