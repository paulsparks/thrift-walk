import { escapeHtml } from "@/lib/email";
import { boundedBody, MarketError } from "@/lib/market/validation";
import {
    clientIp,
    confirmRejoin,
    isRejoinToken,
    isUnsubscribeToken,
    limitUnsubscribe,
    unsubscribe,
} from "@/lib/newsletter";
import { plainPage } from "@/lib/plain-page";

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

const MAX_BODY_BYTES = 4096;

type Page = {
    title: string;
    /** Paragraphs of plain text. */
    body: string[];
    /** Shows a button that posts this token back here. */
    action?: { name: "token" | "rejoin"; token: string; button: string };
};

function page({ title, body, action }: Page, status = 200) {
    const button = action
        ? `<form method="post" action="/api/newsletter/unsubscribe">
<input type="hidden" name="${action.name}" value="${escapeHtml(action.token)}">
<button type="submit">${escapeHtml(action.button)}</button>
</form>`
        : `<p><a class="button" href="/">Go to ThriftWalk</a></p>`;
    return plainPage({ sign: "Mailing list", title, body, button }, status);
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
