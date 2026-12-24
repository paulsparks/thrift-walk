import type { NextConfig } from "next";

// Game files that scripts/pack-game.ts prepared (in the Docker build): the name
// holds a hash of the contents, and each has a Brotli-compressed copy beside
// it. An export straight from Godot has neither, and none of this applies.
const packedGameFile = (extension: string) =>
    `/game/:file(index\\.[0-9a-f]{12}\\.(?:[a-z.]+\\.)?${extension})`;
const PACKED_TYPES = {
    wasm: "application/wasm",
    pck: "application/octet-stream",
    js: "text/javascript; charset=utf-8",
};
const TAKES_BROTLI = [
    {
        type: "header" as const,
        key: "accept-encoding",
        value: ".*\\bbr\\b.*",
    },
];

const nextConfig: NextConfig = {
    output: "standalone",
    // Allow an isolated build directory for development smoke tests.
    distDir: process.env.NEXT_DIST_DIR || ".next",
    // No "X-Powered-By: Next.js" on every page: visitors have no use for it.
    poweredByHeader: false,
    experimental: {
        // Next reads the whole body of every non-GET request that proxy.ts
        // sees into memory, up to this size, before the route runs (anything
        // over it is silently cut off). That happens before anyone is signed
        // in, so keep it small. The large uploads (POST /api/scan, POST
        // /api/market/upload and /api/scan-transfer/*) skip proxy.ts (see its
        // matcher) and stream their bodies instead. Caddy refuses larger
        // bodies first (deploy/Caddyfile).
        proxyClientMaxBodySize: "1mb",
    },
    // proxy.ts still checks the session first, on the name that was asked for.
    async headers() {
        return [
            {
                source: packedGameFile("(?:wasm|pck|js|png)"),
                headers: [
                    {
                        // Private: only members may fetch the game.
                        key: "Cache-Control",
                        value: "private, max-age=31536000, immutable",
                    },
                    { key: "Vary", value: "Accept-Encoding" },
                ],
            },
            ...Object.entries(PACKED_TYPES).map(([extension, type]) => ({
                source: packedGameFile(extension),
                has: TAKES_BROTLI,
                headers: [
                    { key: "Content-Encoding", value: "br" },
                    { key: "Content-Type", value: type },
                ],
            })),
        ];
    },
    async rewrites() {
        return {
            beforeFiles: Object.keys(PACKED_TYPES).map((extension) => ({
                source: packedGameFile(extension),
                has: TAKES_BROTLI,
                destination: "/game/:file.br",
            })),
            afterFiles: [],
            fallback: [],
        };
    },
};

export default nextConfig;
