import type { NextConfig } from "next";

const nextConfig: NextConfig = {
    output: "standalone",
    // Allow an isolated build directory for development smoke tests.
    distDir: process.env.NEXT_DIST_DIR || ".next",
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
};

export default nextConfig;
