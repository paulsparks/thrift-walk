/**
 * /play opens the game. The web build lives at /game/index.html and reads
 * the server's address from its own URL, so this only redirects there.
 *
 * A route handler rather than a page: a page under (site) renders inside
 * the loading boundary, which turns redirect() into a 200 with a client-side
 * redirect. This answers with a plain 307, which is what the game's web app
 * manifest (start_url "/play") and the "Enter the mall" links want.
 */
export function GET() {
    return new Response(null, {
        status: 307,
        headers: { Location: "/game/index.html", "Cache-Control": "no-store" },
    });
}
