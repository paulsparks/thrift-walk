import { open } from "node:fs/promises";

/**
 * Answers a request with a stored file that the browser may keep, but must ask
 * about each time it uses it: if its copy (If-None-Match) is still the file on
 * disk, the answer is a 304 with no body. Check that the caller may see the
 * file first, as a 304 shows it just as well. Throws if it cannot be read.
 */
export async function fileResponse(
    req: Request,
    file: string,
    headers: Record<string, string>,
): Promise<Response> {
    const handle = await open(file);
    try {
        const { size, mtimeMs } = await handle.stat();
        const etag = `"${size.toString(36)}-${Math.trunc(mtimeMs).toString(36)}"`;
        const caching = { ETag: etag, "Cache-Control": "private, no-cache" };
        // A proxy that compresses may have marked the tag as weak (W/).
        const kept = (req.headers.get("if-none-match") || "")
            .split(",")
            .map((tag) => tag.trim().replace(/^W\//, ""));
        if (kept.includes(etag))
            return new Response(null, { status: 304, headers: caching });
        return new Response(await handle.readFile(), {
            headers: { ...headers, ...caching },
        });
    } finally {
        await handle.close();
    }
}
