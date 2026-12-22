import { boundedBody, MarketError } from "@/lib/market/validation";
import {
    clientIp,
    confirmRejoin,
    isRejoinToken,
    isUnsubscribeToken,
    limitUnsubscribe,
    unsubscribe,
} from "@/lib/newsletter";

import { createHash } from "node:crypto";

export const runtime = "nodejs";

// The unsubscribe link in every newsletter email:
//   /api/newsletter/unsubscribe?token=...
// It is reachable signed out (see PUBLIC_PAGES in src/proxy.ts), since people
// open it from their inbox.
//
// GET only shows a page with an Unsubscribe button and changes nothing: mail
// scanners and link previews fetch links in emails, and must not take anyone
// off the list. The button POSTs back here. A POST is also how mail clients
// unsubscribe in one click (RFC 8058): emails send the header
//   List-Unsubscribe-Post: List-Unsubscribe=One-Click
// and the client POSTs that body to this URL. The token is the only
// credential: it is random, one per address, and only ever in that address's
// emails, so there is no session or origin check.
//
// The link that confirms rejoining after unsubscribing works the same way:
//   /api/newsletter/unsubscribe?rejoin=...
// Its token is signed and expires (sendRejoin in lib/newsletter.ts). It lives
// here because it needs the same signed-out access, page and rate limit.
//
// The page is plain HTML with its own small stylesheet in the site's two
// themes, as it is not part of the app's layout.

const MAX_BODY_BYTES = 4096;

const STYLE = `
:root{--paper:#f4f1de;--wall:#eae6cc;--ink:#1e222a;--shadow:#1e222a;--tile-a:#f4f1de;--tile-b:#457b9d;color-scheme:light}
:root[data-theme=thriftwalk-night]{--paper:#1e222a;--wall:#272c37;--ink:#f4f1de;--shadow:#00a896;--tile-a:#272c37;color-scheme:dark}
@media (prefers-color-scheme:dark){:root:not([data-theme]){--paper:#1e222a;--wall:#272c37;--ink:#f4f1de;--shadow:#00a896;--tile-a:#272c37;color-scheme:dark}}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:flex;flex-direction:column;background:var(--paper);color:var(--ink);font:1.125rem/1.6 system-ui,-apple-system,"Segoe UI",sans-serif}
header{background:#14171c;padding:.875rem 1.5rem;border-bottom:4px solid #00a896;box-shadow:0 4px 0 #ff4b4b}
.sign{display:inline-block;background:#14171c;color:#ff6b6b;font:700 .95rem/1.2 ui-monospace,"Courier New",monospace;letter-spacing:.14em;text-transform:uppercase;padding:.35rem .8rem;border:2px solid #00a896;border-radius:.375rem;text-shadow:0 0 10px rgb(255 75 75/.55)}
header a.sign{font-size:1.125rem;text-decoration:none;min-height:44px;display:inline-flex;align-items:center}
.tiles{height:1.5rem;background-color:var(--tile-a);background-image:conic-gradient(var(--tile-b) 25%,transparent 0 50%,var(--tile-b) 0 75%,transparent 0);background-size:1.5rem 1.5rem;border-bottom:2px solid var(--ink)}
main{flex:1;display:grid;place-items:center;padding:3rem 1.5rem}
.card{width:100%;max-width:34rem;background:var(--wall);border:2px solid var(--ink);border-radius:1.25rem;box-shadow:6px 6px 0 var(--shadow);padding:2rem}
h1{font:800 clamp(1.75rem,5vw,2.25rem)/1.15 "Arial Black",Impact,system-ui,sans-serif;margin:1rem 0 .75rem}
p{margin:0 0 1rem}
form{margin-top:1.5rem}
button,.button{display:inline-flex;align-items:center;justify-content:center;min-height:44px;padding:.5rem 1.5rem;border-radius:2rem;border:2px solid var(--ink);background:var(--ink);color:var(--paper);font:inherit;font-weight:700;text-decoration:none;cursor:pointer;box-shadow:3px 3px 0 var(--shadow)}
button:hover,.button:hover{transform:translate(2px,2px);box-shadow:1px 1px 0 var(--shadow)}
a{color:inherit;text-underline-offset:3px}
:focus-visible{outline:3px solid #00a896;outline-offset:2px}
.rails{height:.75rem;background:linear-gradient(#00a896 0 50%,#ff4b4b 0)}
@media (prefers-reduced-motion:reduce){button:hover,.button:hover{transform:none}}
`;

// Picks the same theme as the rest of the site (the toggle saves it in
// localStorage, which this page shares), before anything is painted.
const SCRIPT = `try{var t=localStorage.getItem("tw-theme");if(t==="thriftwalk"||t==="thriftwalk-night")document.documentElement.dataset.theme=t}catch(e){}`;

const hash = (text: string) =>
    `'sha256-${createHash("sha256").update(text).digest("base64")}'`;

const HEADERS = {
    "Content-Type": "text/html; charset=utf-8",
    "Cache-Control": "no-store",
    // The token is in the URL: never send it on to another site.
    "Referrer-Policy": "no-referrer",
    "X-Robots-Tag": "noindex",
    "X-Content-Type-Options": "nosniff",
    "Content-Security-Policy": [
        "default-src 'none'",
        `style-src ${hash(STYLE)}`,
        `script-src ${hash(SCRIPT)}`,
        "form-action 'self'",
        "base-uri 'none'",
        // No one can frame the button and trick a click on it.
        "frame-ancestors 'none'",
    ].join("; "),
};

const escapeHtml = (text: string) =>
    text.replace(
        /[&<>"']/g,
        (c) =>
            ({
                "&": "&amp;",
                "<": "&lt;",
                ">": "&gt;",
                '"': "&quot;",
                "'": "&#39;",
            })[c] as string,
    );

type Page = {
    title: string;
    /** Paragraphs of plain text. */
    body: string[];
    /** Shows a button that posts this token back here. */
    action?: { name: "token" | "rejoin"; token: string; button: string };
};

function page({ title, body, action }: Page, status = 200) {
    const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<meta name="color-scheme" content="light dark">
<title>${escapeHtml(title)} | ThriftWalk</title>
<script>${SCRIPT}</script>
<style>${STYLE}</style>
</head>
<body>
<header><a class="sign" href="/">ThriftWalk</a></header>
<div class="tiles" aria-hidden="true"></div>
<main>
<div class="card">
<p class="sign">Mailing list</p>
<h1>${escapeHtml(title)}</h1>
${body.map((p) => `<p>${escapeHtml(p)}</p>`).join("\n")}
${
    action
        ? `<form method="post" action="/api/newsletter/unsubscribe">
<input type="hidden" name="${action.name}" value="${escapeHtml(action.token)}">
<button type="submit">${escapeHtml(action.button)}</button>
</form>`
        : `<p><a class="button" href="/">Go to ThriftWalk</a></p>`
}
</div>
</main>
<div class="rails" aria-hidden="true"></div>
</body>
</html>`;
    return new Response(html, { status, headers: HEADERS });
}

const INVALID: Page = {
    title: "This link doesn’t work",
    body: [
        "This unsubscribe link is incomplete or isn’t one of ours. Copy the whole link from the email and try again.",
    ],
};

const INVALID_REJOIN: Page = {
    title: "This link doesn’t work",
    body: [
        "This link is incomplete, has expired or was already used. If you’re not on the mailing list and want to be, sign in and join again from the bottom of any page on the site.",
    ],
};

const COMING_BACK =
    "If you change your mind and this is the email address of your ThriftWalk account, sign in and join again from the bottom of any page on the site. We’ll email you a link to confirm. Any other address stays off the list once it has left, so nobody can sign it up again for you.";

/** Shows the confirmation page. Changes nothing. */
export function GET(req: Request) {
    const params = new URL(req.url).searchParams;
    const rejoin = params.get("rejoin");
    if (rejoin !== null) {
        if (!isRejoinToken(rejoin)) return page(INVALID_REJOIN, 400);
        return page({
            title: "Back on the mailing list?",
            body: [
                "Press the button to get ThriftWalk product update emails at this address again.",
                "If you didn’t ask for this, close this page. The address stays off the list.",
            ],
            action: { name: "rejoin", token: rejoin, button: "Rejoin" },
        });
    }
    const token = params.get("token");
    if (!isUnsubscribeToken(token)) return page(INVALID, 400);
    return page({
        title: "Leave the mailing list?",
        body: [
            "Press the button to stop getting ThriftWalk product update emails at this address.",
            COMING_BACK,
        ],
        action: { name: "token", token, button: "Unsubscribe" },
    });
}

async function readForm(req: Request): Promise<URLSearchParams | FormData> {
    const type = req.headers.get("content-type") ?? "";
    const bytes = await boundedBody(req, MAX_BODY_BYTES);
    if (/^multipart\/form-data/i.test(type))
        return new Response(new Blob([new Uint8Array(bytes)]), {
            headers: { "content-type": type },
        }).formData();
    return new URLSearchParams(new TextDecoder().decode(bytes));
}

/** Either page's button, or a mail client's one-click unsubscribe. */
export async function POST(req: Request) {
    let oneClick = false;
    try {
        const form = await readForm(req).catch((e) => {
            if (e instanceof MarketError) throw e;
            return new URLSearchParams();
        });
        oneClick = form.get("List-Unsubscribe") === "One-Click";
        const rejoin = form.get("rejoin");
        if (rejoin !== null && !oneClick) {
            if (!isRejoinToken(rejoin)) return page(INVALID_REJOIN, 400);
            await limitUnsubscribe(clientIp(req.headers));
            if (!(await confirmRejoin(rejoin)))
                return page(INVALID_REJOIN, 404);
            return page({
                title: "You’re back on the list",
                body: [
                    "This address will get ThriftWalk product update emails again. Every email has a link to unsubscribe.",
                ],
            });
        }
        const fromForm = form.get("token");
        const token =
            typeof fromForm === "string" && fromForm
                ? fromForm
                : new URL(req.url).searchParams.get("token");
        if (!isUnsubscribeToken(token))
            return oneClick
                ? new Response("Invalid unsubscribe link.", { status: 400 })
                : page(INVALID, 400);
        await limitUnsubscribe(clientIp(req.headers));
        const found = await unsubscribe(token);
        if (oneClick)
            return new Response(found ? "Unsubscribed." : "Not found.", {
                status: found ? 200 : 404,
                headers: { "Cache-Control": "no-store" },
            });
        if (!found) return page(INVALID, 404);
        return page({
            title: "You’re unsubscribed",
            body: [
                "This address won’t get ThriftWalk product update emails any more.",
                COMING_BACK,
            ],
        });
    } catch (e) {
        const limited = e instanceof MarketError && e.status === 429;
        const tooLarge = e instanceof MarketError && e.status === 422;
        if (!(e instanceof MarketError))
            console.error("newsletter unsubscribe", e);
        const status = limited ? 429 : tooLarge ? 413 : 503;
        const message = limited
            ? "Too many requests. Try again in a minute."
            : tooLarge
              ? "Request is too large."
              : "Something went wrong on our side. Try the link again in a moment.";
        if (oneClick) return new Response(message, { status });
        return page(
            {
                title: limited ? "Slow down a little" : "That didn’t work",
                body: [message],
            },
            status,
        );
    }
}
