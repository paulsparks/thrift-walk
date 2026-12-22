import { createTransport } from "nodemailer";

import { randomUUID } from "node:crypto";
import { mkdir, writeFile } from "node:fs/promises";
import path from "node:path";

// The one way the site sends email. Which route a message takes is read from
// the environment on every call, so a changed setting needs only a restart:
//
// - SMTP_HOST set: send through that SMTP server (SMTP_PORT, default 587;
//   SMTP_SECURE=true for a TLS-only port such as 465; SMTP_USER and
//   SMTP_PASS when the server wants a login; EMAIL_FROM as the sender,
//   falling back to SMTP_USER).
// - Otherwise EMAIL_OUTBOX_DIR set: write each message as a .eml file there,
//   for development. A relative path starts at the repository root, like
//   SCAN_STORAGE_DIR (lib/scan-storage.ts).
// - Neither: nothing is sent and the caller gets { ok: false, reason:
//   "not-configured" }.
//
// Nothing here logs a password or a message body.

export type EmailMessage = {
    to: string;
    subject: string;
    html: string;
    text: string;
    /** Extra headers, such as List-Unsubscribe. */
    headers?: Record<string, string>;
};

export type EmailRoute = "smtp" | "outbox";

export type SendResult =
    | { ok: true; via: EmailRoute; path?: string }
    | { ok: false; reason: "not-configured" }
    | { ok: false; reason: "failed"; error: string };

/** How long to wait for the SMTP server at each step, in milliseconds. */
export const SMTP_CONNECT_TIMEOUT_MS = 10_000;
export const SMTP_SEND_TIMEOUT_MS = 20_000;

/** Where email would go right now, or null when nothing is set up. */
export function emailRoute(): EmailRoute | null {
    if (process.env.SMTP_HOST?.trim()) return "smtp";
    if (process.env.EMAIL_OUTBOX_DIR?.trim()) return "outbox";
    return null;
}

/** The absolute outbox folder, or null when EMAIL_OUTBOX_DIR is not set. */
export function outboxDir(): string | null {
    const dir = process.env.EMAIL_OUTBOX_DIR?.trim();
    return dir ? path.resolve(process.cwd(), "..", dir) : null;
}

function sender(): string | null {
    return (
        process.env.EMAIL_FROM?.trim() || process.env.SMTP_USER?.trim() || null
    );
}

function smtpTransport() {
    const port = Number(process.env.SMTP_PORT?.trim() || 587);
    const secure =
        process.env.SMTP_SECURE?.trim().toLowerCase() === "true" ||
        port === 465;
    const user = process.env.SMTP_USER?.trim();
    return createTransport({
        host: process.env.SMTP_HOST?.trim(),
        port,
        secure,
        // A login never goes over an unencrypted connection: on a STARTTLS
        // port such as 587 the upgrade must succeed first.
        requireTLS: Boolean(user) && !secure,
        auth: user ? { user, pass: process.env.SMTP_PASS ?? "" } : undefined,
        connectionTimeout: SMTP_CONNECT_TIMEOUT_MS,
        greetingTimeout: SMTP_CONNECT_TIMEOUT_MS,
        dnsTimeout: SMTP_CONNECT_TIMEOUT_MS,
        socketTimeout: SMTP_SEND_TIMEOUT_MS,
    });
}

/** A short reason for the log: never the message, never the password. */
function describe(error: unknown) {
    if (error && typeof error === "object") {
        const { code, responseCode } = error as {
            code?: unknown;
            responseCode?: unknown;
        };
        const parts = [code, responseCode].filter(
            (p) => typeof p === "string" || typeof p === "number",
        );
        if (parts.length) return parts.join(" ");
    }
    return error instanceof Error ? error.name : "unknown error";
}

/**
 * Sends one message by whichever route is configured. Never throws: a
 * failure comes back as { ok: false, reason: "failed" } and is logged
 * without the message's contents.
 */
export async function sendEmail(message: EmailMessage): Promise<SendResult> {
    const route = emailRoute();
    if (!route) return { ok: false, reason: "not-configured" };
    const mail = {
        to: message.to,
        subject: message.subject,
        html: message.html,
        text: message.text,
        headers: message.headers,
    };
    try {
        if (route === "smtp") {
            const from = sender();
            if (!from)
                return fail("EMAIL_FROM (or SMTP_USER) is not set", route);
            const transport = smtpTransport();
            try {
                await transport.sendMail({ ...mail, from });
            } finally {
                transport.close();
            }
            return { ok: true, via: route };
        }
        const dir = outboxDir() as string;
        // A development outbox has no real sender; .invalid is a reserved
        // domain that can never be delivered to.
        const from = sender() || "ThriftWalk <outbox@thriftwalk.invalid>";
        const built = await createTransport({
            streamTransport: true,
            buffer: true,
            newline: "unix",
        }).sendMail({ ...mail, from });
        await mkdir(dir, { recursive: true });
        const name = `${new Date().toISOString().replace(/[:.]/g, "-")}-${randomUUID().slice(0, 8)}.eml`;
        const file = path.join(dir, name);
        await writeFile(file, built.message as Buffer, { mode: 0o600 });
        return { ok: true, via: route, path: file };
    } catch (error) {
        return fail(describe(error), route);
    }
}

function fail(error: string, route: EmailRoute): SendResult {
    console.error(`email: sending by ${route} failed: ${error}`);
    return { ok: false, reason: "failed", error };
}

/** Escapes text for HTML, attribute values included. */
export function escapeHtml(text: string) {
    return text.replace(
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
}

/**
 * The password reset email (sendResetPassword in lib/auth.ts), in the same
 * look as the welcome email: no images, inline styles. `url` is the link
 * better-auth made; it works once and for an hour.
 */
export function passwordResetEmail(url: string): Omit<EmailMessage, "to"> {
    const e = escapeHtml;
    const sans = "Arial, Helvetica, sans-serif";
    const mono = "'Courier New', Courier, monospace";
    const lead =
        "Someone asked to reset the password for the ThriftWalk account with this email address. Use the button to choose a new one. The link works once, for one hour.";
    const ignore =
        "If you didn’t ask for this, ignore this email. Your password stays the same.";
    return {
        subject: "Reset your ThriftWalk password",
        text: [
            "THRIFT WALK MALL",
            "",
            "RESET YOUR PASSWORD",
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
<title>Reset your ThriftWalk password</title>
<style>
@media (prefers-color-scheme:dark){
.tw-page{background:#14171C !important;}
.tw-paper{background:#1E222A !important;}
.tw-ink{color:#F4F1DE !important;}
.tw-btn{background:#00A896 !important;color:#1E222A !important;}
}
</style>
</head>
<body class="tw-page" style="margin:0;padding:0;background:#EAE6CC;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="tw-page" bgcolor="#EAE6CC" style="width:100%;background:#EAE6CC;">
<tr><td align="center" style="padding:24px 12px;">
<table role="presentation" width="600" cellpadding="0" cellspacing="0" border="0" class="tw-paper" bgcolor="#F4F1DE" style="width:100%;max-width:600px;border:2px solid #1E222A;background:#F4F1DE;">
<tr><td bgcolor="#1E222A" align="center" style="background:#1E222A;padding:24px 20px;">
<span style="font:bold 22px/1.1 ${mono};letter-spacing:4px;color:#FF4B4B;">THRIFT&nbsp;WALK</span><span style="font:bold 22px/1.1 ${mono};letter-spacing:4px;color:#00A896;">&nbsp;MALL</span>
</td></tr>
<tr><td height="6" bgcolor="#00A896" style="height:6px;line-height:6px;font-size:0;background:#00A896;">&nbsp;</td></tr>
<tr><td height="6" bgcolor="#FF4B4B" style="height:6px;line-height:6px;font-size:0;background:#FF4B4B;">&nbsp;</td></tr>
<tr><td class="tw-ink" style="padding:30px 32px;font:17px/1.55 ${sans};color:#1E222A;">
<h1 class="tw-ink" style="margin:0 0 14px 0;font:900 28px/1.15 'Arial Black', ${sans};color:#1E222A;">Reset your password</h1>
<p class="tw-ink" style="margin:0 0 20px 0;font:17px/1.55 ${sans};color:#1E222A;">${e(lead)}</p>
<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr><td class="tw-btn" bgcolor="#1E222A" style="background:#1E222A;border-radius:22px;">
<a class="tw-btn" href="${e(url)}" style="display:inline-block;padding:12px 22px;font:bold 16px/1.2 ${sans};color:#F4F1DE;text-decoration:none;border-radius:22px;">Choose a new password</a>
</td></tr></table>
<p class="tw-ink" style="margin:20px 0 6px 0;font:15px/1.5 ${sans};color:#1E222A;">If the button doesn’t work, copy this link into your browser:</p>
<p class="tw-ink" style="margin:0 0 20px 0;font:14px/1.5 ${mono};color:#1E222A;word-break:break-all;">${e(url)}</p>
<p class="tw-ink" style="margin:0;font:15px/1.5 ${sans};color:#1E222A;">${e(ignore)}</p>
</td></tr>
</table>
</td></tr>
</table>
</body>
</html>
`,
    };
}
