import { type EmailMessage, escapeHtml } from "./email";
import { SCAN_MAX_PHOTOS, SCAN_MIN_PHOTOS } from "./scan-config";
import type { SiteConfig } from "./site-config";

// The welcome email: the first issue of the mailing list, sent once to each
// address when it joins (see sendWelcome in lib/newsletter.ts), and as a test
// copy from the admin page.
//
// Mail clients can't load the site's pictures (nearly every page needs a
// signed-in member, see src/proxy.ts), so the email has no images at all:
// the mall look comes from table cells in the palette. Table layout and
// inline styles for old clients, 600px wide, no web fonts, no scripts. The
// <style> block only adds a dark version for clients that honour
// prefers-color-scheme and tightens the padding on phones.

export const WELCOME_SUBJECT = "Welcome to the ThriftWalk list";

export type WelcomeInput = {
    /** The site's public origin, such as https://thriftwalk.example. */
    origin: string;
    /** This address's own unsubscribe link (unsubscribeUrl in newsletter.ts). */
    unsubscribeUrl: string;
    contact: SiteConfig;
    /** A copy an administrator sent to themselves from the admin page. */
    test?: boolean;
};

const NAVY = "#1E222A";
const TEAL = "#00A896";
const CORAL = "#FF4B4B";
const CREAM = "#F4F1DE";
const DENIM = "#457B9D";
const WALL = "#EAE6CC";

const SANS = "Arial, Helvetica, sans-serif";
const DISPLAY = "'Arial Black', Arial, Helvetica, sans-serif";
const MONO = "'Courier New', Courier, monospace";

/** The headers that let mail apps offer their own unsubscribe button. */
export function unsubscribeHeaders(unsubscribeUrl: string) {
    return {
        "List-Unsubscribe": `<${unsubscribeUrl}>`,
        // RFC 8058: the app POSTs this body to the link above, which
        // /api/newsletter/unsubscribe accepts without a page in between.
        "List-Unsubscribe-Post": "List-Unsubscribe=One-Click",
    };
}

type Step = { title: string; text: string; path: string; button: string };

const STEPS: Step[] = [
    {
        title: "Enter the mall",
        text: "Walk the concourse past ten stalls, chat with whoever else is inside and look closely at the items on display. It plays in a browser tab, with nothing to install.",
        path: "/play",
        button: "Enter the mall",
    },
    {
        title: "Open a store and claim a stall",
        text: "On My Stores, make a store (up to three) and add items with a photo and the link to your listing. Then in the mall, walk up to a free stall’s sign, press E and pick the store to open there.",
        path: "/my-store",
        button: "Go to My Stores",
    },
    {
        title: "Scan an item in 3D",
        text: `Upload ${SCAN_MIN_PHOTOS} to ${SCAN_MAX_PHOTOS} photos of one item, taken from every side. The scanner builds a 3D model you can stand on a table in your stall.`,
        path: "/my-store/upload",
        button: "Start a 3D scan",
    },
];

const INTRO = [
    "ThriftWalk is a retro shopping mall you walk through in your browser, with other shoppers around you.",
    "Members set out things they sell in stalls, whether new, made by hand or second-hand, and every item links to the seller’s own listing, where the sale happens.",
];

const SIGN_IN_NOTE =
    "The links ask you to sign in first. A new account is unlocked with an approval code from the ThriftWalk team.";

const LIST_PURPOSE =
    "Now and then we’ll email news about new stalls and features in the mall. There is no fixed schedule.";

function hostOf(origin: string) {
    return new URL(origin).host;
}

/** The welcome email for one address, as HTML and plain text. */
export function welcomeEmail(
    input: WelcomeInput,
): Omit<EmailMessage, "to"> & { headers: Record<string, string> } {
    return {
        subject: input.test ? `[Test] ${WELCOME_SUBJECT}` : WELCOME_SUBJECT,
        html: welcomeHtml(input),
        text: welcomeText(input),
        headers: unsubscribeHeaders(input.unsubscribeUrl),
    };
}

function link(origin: string, path: string) {
    return new URL(path, origin).href;
}

/**
 * Two rows of cream and denim cells, like the mall's checkered floor.
 * Percentage widths, so the band narrows with the email on a phone.
 */
function checkerBand() {
    const cells = Array.from(
        { length: 40 },
        (_, i) =>
            `<td width="2.5%" height="15" bgcolor="${i % 2 ? DENIM : CREAM}" style="width:2.5%;height:15px;line-height:15px;font-size:0;background:${i % 2 ? DENIM : CREAM};">&nbsp;</td>`,
    );
    const row = (shift: boolean) =>
        `<tr>${(shift ? [...cells.slice(1), cells[0]] : cells).join("")}</tr>`;
    return `<tr><td style="padding:0;border-top:2px solid ${NAVY};border-bottom:2px solid ${NAVY};">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;border-collapse:collapse;table-layout:fixed;">
${row(false)}
${row(true)}
</table>
</td></tr>`;
}

function rails() {
    return `<tr><td height="6" bgcolor="${TEAL}" style="height:6px;line-height:6px;font-size:0;background:${TEAL};">&nbsp;</td></tr>
<tr><td height="6" bgcolor="${CORAL}" style="height:6px;line-height:6px;font-size:0;background:${CORAL};">&nbsp;</td></tr>`;
}

function contactLines(contact: SiteConfig) {
    const lines: { label: string; href: string; text: string }[] = [];
    if (contact.discordUrl)
        lines.push({
            label: "Discord",
            href: contact.discordUrl,
            text: "Join the ThriftWalk Discord",
        });
    if (contact.contactEmail)
        lines.push({
            label: "Email",
            href: `mailto:${contact.contactEmail}`,
            text: contact.contactEmail,
        });
    return lines;
}

/**
 * The email that asks someone who unsubscribed to confirm they want to be
 * back on the list (sendRejoin in lib/newsletter.ts). It has no unsubscribe
 * link: the address is off the list and stays off unless they confirm.
 */
export function rejoinEmail(url: string): Omit<EmailMessage, "to"> {
    const e = escapeHtml;
    const subject = "Confirm you’re rejoining the ThriftWalk list";
    const lead =
        "Someone signed in to ThriftWalk with this email address asked to put it back on the mailing list. If that was you, open the link and press the button there. The link works for 24 hours.";
    const ignore =
        "If that wasn’t you, ignore this email. This address stays off the list.";
    const para = (text: string) =>
        `<p class="tw-ink" style="margin:0 0 20px 0;font:17px/1.55 ${SANS};color:${NAVY};">${e(text)}</p>`;
    return {
        subject,
        text: [
            "THRIFT WALK MALL",
            "",
            "BACK ON THE LIST?",
            "",
            lead,
            "",
            url,
            "",
            ignore,
            "",
        ].join("\n"),
        html: `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="supported-color-schemes" content="light dark">
<title>${e(subject)}</title>
<style>
@media (prefers-color-scheme:dark){
.tw-page{background:#14171C !important;}
.tw-paper{background:${NAVY} !important;}
.tw-ink{color:${CREAM} !important;}
.tw-btn{background:${TEAL} !important;color:${NAVY} !important;}
}
</style>
</head>
<body class="tw-page" style="margin:0;padding:0;background:${WALL};">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="tw-page" bgcolor="${WALL}" style="width:100%;background:${WALL};">
<tr><td align="center" style="padding:24px 12px;">
<table role="presentation" width="600" cellpadding="0" cellspacing="0" border="0" class="tw-paper" bgcolor="${CREAM}" style="width:100%;max-width:600px;border:2px solid ${NAVY};background:${CREAM};">
<tr><td bgcolor="${NAVY}" align="center" style="background:${NAVY};padding:24px 20px;">
<span style="font:bold 22px/1.1 ${MONO};letter-spacing:4px;color:${CORAL};">THRIFT&nbsp;WALK</span><span style="font:bold 22px/1.1 ${MONO};letter-spacing:4px;color:${TEAL};">&nbsp;MALL</span>
</td></tr>
${rails()}
<tr><td class="tw-ink" style="padding:30px 32px 10px 32px;font:17px/1.55 ${SANS};color:${NAVY};">
<h1 class="tw-ink" style="margin:0 0 14px 0;font:900 28px/1.15 ${DISPLAY};color:${NAVY};">Back on the list?</h1>
${para(lead)}
<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr><td class="tw-btn" bgcolor="${NAVY}" style="background:${NAVY};border-radius:22px;">
<a class="tw-btn" href="${e(url)}" style="display:inline-block;padding:12px 22px;font:bold 16px/1.2 ${SANS};color:${CREAM};text-decoration:none;border-radius:22px;">Rejoin the list</a>
</td></tr></table>
<p class="tw-ink" style="margin:20px 0 6px 0;font:15px/1.5 ${SANS};color:${NAVY};">If the button doesn’t work, copy this link into your browser:</p>
<p class="tw-ink" style="margin:0 0 20px 0;font:14px/1.5 ${MONO};color:${NAVY};word-break:break-all;">${e(url)}</p>
${para(ignore)}
</td></tr>
</table>
</td></tr>
</table>
</body>
</html>
`,
    };
}

function welcomeHtml({ origin, unsubscribeUrl, contact, test }: WelcomeInput) {
    const e = escapeHtml;
    const host = hostOf(origin);
    const steps = STEPS.map(
        (step, i) => `<tr><td style="padding:0 0 16px 0;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="tw-card" bgcolor="${WALL}" style="width:100%;border:2px solid ${NAVY};border-radius:12px;background:${WALL};">
<tr>
<td width="56" valign="top" style="width:56px;padding:18px 0 18px 18px;">
<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr><td align="center" width="38" height="38" bgcolor="${NAVY}" style="width:38px;height:38px;background:${NAVY};border:2px solid ${TEAL};border-radius:6px;font:bold 18px/38px ${MONO};color:${CORAL};">${i + 1}</td></tr></table>
</td>
<td valign="top" class="tw-ink" style="padding:18px 18px 18px 14px;font:16px/1.5 ${SANS};color:${NAVY};">
<h2 class="tw-ink" style="margin:0 0 6px 0;font:900 19px/1.25 ${DISPLAY};color:${NAVY};">${e(step.title)}</h2>
<p class="tw-ink" style="margin:0 0 14px 0;font:16px/1.5 ${SANS};color:${NAVY};">${e(step.text)}</p>
<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr><td class="tw-btn" bgcolor="${NAVY}" style="background:${NAVY};border-radius:22px;">
<a class="tw-btn" href="${e(link(origin, step.path))}" style="display:inline-block;padding:11px 20px;font:bold 15px/1.2 ${SANS};color:${CREAM};text-decoration:none;border-radius:22px;">${e(step.button)} &rarr;</a>
</td></tr></table>
</td>
</tr>
</table>
</td></tr>`,
    ).join("\n");
    const contacts = contactLines(contact)
        .map(
            (c) =>
                `<p class="tw-ink" style="margin:0 0 6px 0;font:16px/1.5 ${SANS};color:${NAVY};"><strong>${e(c.label)}:</strong> <a class="tw-ink" href="${e(c.href)}" style="color:${NAVY};text-decoration:underline;">${e(c.text)}</a></p>`,
        )
        .join("\n");
    const testNote = test
        ? `<p style="margin:0 0 18px 0;padding:10px 14px;border:2px dashed ${CORAL};border-radius:8px;font:bold 15px/1.4 ${SANS};color:${NAVY};" class="tw-ink">Test copy, sent from the mailing list admin page to your own address. Members who join the list get this email once.</p>\n`
        : "";
    const heading = (text: string) =>
        `<h2 class="tw-ink" style="margin:28px 0 10px 0;font:900 22px/1.25 ${DISPLAY};color:${NAVY};">${e(text)}</h2>`;
    const para = (text: string) =>
        `<p class="tw-ink" style="margin:0 0 14px 0;font:17px/1.55 ${SANS};color:${NAVY};">${e(text)}</p>`;

    return `<!DOCTYPE html>
<html lang="en" xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="X-UA-Compatible" content="IE=edge">
<meta name="color-scheme" content="light dark">
<meta name="supported-color-schemes" content="light dark">
<title>${e(WELCOME_SUBJECT)}</title>
<style>
body{margin:0;padding:0;}
a{color:inherit;}
@media (max-width:620px){
.tw-pad{padding-left:18px !important;padding-right:18px !important;}
.tw-outer{padding:0 !important;}
.tw-sign{font-size:20px !important;letter-spacing:3px !important;}
}
@media (prefers-color-scheme:dark){
.tw-page{background:#14171C !important;}
.tw-paper{background:${NAVY} !important;}
.tw-card{background:#272C37 !important;border-color:${TEAL} !important;}
.tw-ink{color:${CREAM} !important;}
.tw-btn{background:${TEAL} !important;color:${NAVY} !important;}
}
</style>
</head>
<body class="tw-page" style="margin:0;padding:0;background:${WALL};">
<div style="display:none;max-height:0;overflow:hidden;mso-hide:all;font-size:1px;line-height:1px;color:${WALL};">What ThriftWalk is, and three things you can do there today.</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="tw-page" bgcolor="${WALL}" style="width:100%;background:${WALL};">
<tr><td align="center" class="tw-outer" style="padding:24px 12px;">
<table role="presentation" width="600" cellpadding="0" cellspacing="0" border="0" class="tw-paper" bgcolor="${CREAM}" style="width:100%;max-width:600px;border:2px solid ${NAVY};background:${CREAM};">

<tr><td bgcolor="${NAVY}" align="center" style="background:${NAVY};padding:30px 20px 24px 20px;">
<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr><td bgcolor="#14171C" style="background:#14171C;border:3px solid ${TEAL};border-radius:8px;padding:12px 20px;">
<span class="tw-sign" style="font:bold 26px/1.1 ${MONO};letter-spacing:5px;color:${CORAL};">THRIFT&nbsp;WALK</span><span class="tw-sign" style="font:bold 26px/1.1 ${MONO};letter-spacing:5px;color:${TEAL};">&nbsp;MALL</span>
</td></tr></table>
<p style="margin:14px 0 0 0;font:bold 13px/1.4 ${MONO};letter-spacing:3px;color:${CREAM};">MAILING LIST &middot; WELCOME ISSUE</p>
</td></tr>
${rails()}
${checkerBand()}

<tr><td class="tw-pad tw-ink" style="padding:32px 36px 12px 36px;font:17px/1.55 ${SANS};color:${NAVY};">
${testNote}<h1 class="tw-ink" style="margin:0 0 14px 0;font:900 30px/1.15 ${DISPLAY};color:${NAVY};">Welcome to the list</h1>
${para("Thanks for joining. This address is now on the ThriftWalk mailing list.")}
${INTRO.map(para).join("\n")}
${heading("Three things to do now")}
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="width:100%;">
${steps}
</table>
<p class="tw-ink" style="margin:0 0 14px 0;font:15px/1.5 ${SANS};color:${NAVY};">${e(SIGN_IN_NOTE)}</p>
${heading("What this list is for")}
${para(LIST_PURPOSE)}
${contacts ? `${heading("Questions")}\n${para("Ask us any time.")}\n${contacts}` : ""}
</td></tr>

<tr><td style="padding:20px 0 0 0;font-size:0;line-height:0;">&nbsp;</td></tr>
${checkerBand()}
${rails()}
<tr><td bgcolor="${NAVY}" class="tw-pad" style="background:${NAVY};padding:24px 36px 28px 36px;font:14px/1.6 ${SANS};color:${CREAM};">
<p style="margin:0 0 10px 0;font:14px/1.6 ${SANS};color:${CREAM};">Sent by ThriftWalk (<a href="${e(origin)}" style="color:${CREAM};text-decoration:underline;">${e(host)}</a>). You got this email because this address was added to the ThriftWalk mailing list with the “Join the market” form at the bottom of the site. If that wasn’t you, unsubscribe and the address comes off the list.</p>
<p style="margin:0;font:bold 15px/1.6 ${SANS};color:${CREAM};"><a href="${e(unsubscribeUrl)}" style="color:${CREAM};text-decoration:underline;">Unsubscribe from the ThriftWalk list</a></p>
</td></tr>

</table>
</td></tr>
</table>
</body>
</html>
`;
}

function welcomeText({ origin, unsubscribeUrl, contact, test }: WelcomeInput) {
    const host = hostOf(origin);
    const lines: string[] = [];
    if (test)
        lines.push(
            "TEST COPY, sent from the mailing list admin page to your own address. Members who join the list get this email once.",
            "",
        );
    lines.push(
        "THRIFT WALK MALL",
        "Mailing list - welcome issue",
        "",
        "WELCOME TO THE LIST",
        "",
        "Thanks for joining. This address is now on the ThriftWalk mailing list.",
        "",
        INTRO.join(" "),
        "",
        "THREE THINGS TO DO NOW",
        "",
    );
    STEPS.forEach((step, i) => {
        lines.push(
            `${i + 1}. ${step.title}`,
            `   ${step.text}`,
            `   ${link(origin, step.path)}`,
            "",
        );
    });
    lines.push(SIGN_IN_NOTE, "", "WHAT THIS LIST IS FOR", "", LIST_PURPOSE, "");
    const contacts = contactLines(contact);
    if (contacts.length) {
        lines.push("QUESTIONS", "", "Ask us any time.");
        for (const c of contacts)
            lines.push(`${c.label}: ${c.label === "Email" ? c.text : c.href}`);
        lines.push("");
    }
    lines.push(
        "--",
        `Sent by ThriftWalk (${host}). You got this email because this address was added to the ThriftWalk mailing list with the "Join the market" form at the bottom of the site. If that wasn't you, unsubscribe and the address comes off the list.`,
        "",
        `Unsubscribe: ${unsubscribeUrl}`,
        "",
    );
    return lines.join("\n");
}
