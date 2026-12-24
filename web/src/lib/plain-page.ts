import { escapeHtml } from "./email";
import { createHash } from "node:crypto";

// A whole page in one plain HTML answer, with its own small stylesheet in the
// site's two themes. For the few pages that are not part of the app's layout:
// the ones the links in newsletter emails open, and the one proxy.ts shows
// while the site can't reach its database.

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
    // A newsletter link has a token in its URL: never send it on to another
    // site.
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

type PlainPage = {
    /** The small sign above the title. */
    sign: string;
    title: string;
    /** Paragraphs of plain text. */
    body: string[];
    /** HTML for the button under the text. */
    button: string;
};

export function plainPage(
    { sign, title, body, button }: PlainPage,
    status = 200,
    headers: Record<string, string> = {},
) {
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
<p class="sign">${escapeHtml(sign)}</p>
<h1>${escapeHtml(title)}</h1>
${body.map((p) => `<p>${escapeHtml(p)}</p>`).join("\n")}
${button}
</div>
</main>
<div class="rails" aria-hidden="true"></div>
</body>
</html>`;
    return new Response(html, { status, headers: { ...HEADERS, ...headers } });
}
