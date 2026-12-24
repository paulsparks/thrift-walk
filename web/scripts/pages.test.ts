import { AppRouterContext } from "next/dist/shared/lib/app-router-context.shared-runtime";
import { redirect, unstable_rethrow } from "next/navigation";
import { createElement, type ReactElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";

import { enter } from "../src/app/(auth)/_components/enter";
import { SignInForm } from "../src/app/(auth)/sign-in/sign-in-form";
import { SignUpForm } from "../src/app/(auth)/sign-up/sign-up-form";
import { NewsletterForm } from "../src/components/newsletter-form";
import { listingUrlProblem } from "../src/components/owner-inventory";
import {
    RequestRecoveryForm,
    ResetPasswordForm,
} from "../src/components/password-recovery";
import { ProfileEditor } from "../src/components/profile-editor";
import { SessionEnded } from "../src/components/session-ended";
import { NIGHT, restoreTheme } from "../src/components/theme-script";
import { callAction } from "../src/lib/call-action";
import { errorText } from "../src/lib/error-text";
import { listingUrl } from "../src/lib/market/validation";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { afterEach, test } from "node:test";

// What the pages send to the browser, and the small helpers their forms use.
// Needs no database.

const html = (element: ReactElement) =>
    renderToStaticMarkup(
        createElement(
            AppRouterContext.Provider,
            // The forms only call the router after a click.
            { value: {} as never },
            element,
        ),
    );
/** The words of a page, without its tags. */
const words = (markup: string) => markup.replace(/<[^>]+>/g, "");

const realFetch = globalThis.fetch;
afterEach(() => {
    globalThis.fetch = realFetch;
    for (const name of ["window", "document", "localStorage"])
        Reflect.deleteProperty(globalThis, name);
});

test("a form sent before the JavaScript runs keeps the address clean", () => {
    const forms = {
        signIn: createElement(SignInForm, {
            redirectTo: "/",
            recoveryHref: "/forgot-password",
        }),
        signUp: createElement(SignUpForm, { redirectTo: "/" }),
        forgot: createElement(RequestRecoveryForm),
        reset: createElement(ResetPasswordForm, {
            token: "t",
            forgotHref: null,
        }),
        newsletter: createElement(NewsletterForm),
        profile: createElement(ProfileEditor, {
            user: { id: "u", name: "Ada", image: null, bio: "" },
        }),
    };
    for (const [name, element] of Object.entries(forms))
        assert.match(html(element), /<form[^>]* method="post"/, name);
});

test("the profile's fields wait for the JavaScript", () => {
    // It fills in the saved profile, over anything typed before.
    const page = html(
        createElement(ProfileEditor, {
            user: { id: "u", name: "Ada", image: null, bio: "Hello" },
        }),
    );
    assert.match(page, /<fieldset[^>]* disabled=""/);
});

test("a link to sign in again opens a new tab and comes back", () => {
    const page = html(
        createElement(SessionEnded, {
            back: "/profile?tab=scans",
            task: "save",
        }),
    );
    assert.match(page, /href="\/sign-in\?redirect=%2Fprofile%3Ftab%3Dscans"/);
    assert.match(page, /target="_blank"/);
    assert.match(words(page), /then come back here to save\.$/);
});

test("no answer from the server is told in plain words", () => {
    const unreachable = errorText(new TypeError("Failed to fetch"));
    assert.match(unreachable, /^Could not reach the server\./);
    assert.equal(errorText(new TypeError("Load failed")), unreachable);
    assert.equal(
        errorText(new Error("Choose a picture.")),
        "Choose a picture.",
    );
    assert.equal(errorText("?"), "Something went wrong. Try again.");
});

test("the form refuses the same listing links as the server", () => {
    const base = "https://a.com/";
    const links = {
        "https://example.com/item": true,
        "http://example.com/item": false,
        "example.com/item": false,
        "https://me:secret@example.com/": false,
        // The stored form is what counts: "é" takes six characters there.
        [`${base}${"a".repeat(2048 - base.length)}`]: true,
        [`${base}${"a".repeat(2048 - base.length - 6)}é`]: true,
        [`${base}${"a".repeat(2048 - base.length - 5)}é`]: false,
        [`https://example.jp/${"商品".repeat(400)}`]: false,
    };
    for (const [link, fine] of Object.entries(links)) {
        const problem = listingUrlProblem(link);
        assert.equal(problem === "", fine, `${link.slice(0, 40)}: ${problem}`);
        if (fine) assert.ok(listingUrl(link).length <= 2048);
        else assert.throws(() => listingUrl(link));
    }
    const long = `https://example.jp/${"商品".repeat(400)}`;
    assert.throws(() => listingUrl(long), {
        message: listingUrlProblem(long),
    });
});

test("a server action that fails leaves the page in place", async () => {
    const visited: string[] = [];
    const browser = (status: number | null) => {
        globalThis.fetch = async () => {
            if (status === null) throw new TypeError("Failed to fetch");
            return new Response("{}", { status });
        };
        Object.assign(globalThis, {
            window: {
                location: {
                    pathname: "/profile",
                    search: "?tab=approval-codes",
                    assign: (to: string) => visited.push(to),
                },
            },
        });
    };
    const failed = (message: string) => ({ message });
    const broken = async () => {
        throw new Error("An unexpected response was received.");
    };

    browser(200);
    const fine = { message: "Sent." };
    assert.equal(await callAction(async () => fine, failed), fine);

    // Offline, a server error, or an account that waits for approval (403).
    for (const status of [null, 500, 403, 200]) {
        browser(status);
        const { message } = await callAction(broken, failed);
        assert.match(message, /^That didn’t go through\./);
    }
    assert.deepEqual(visited, []);

    browser(401);
    assert.match((await callAction(broken, failed)).message, /session ended/);
    assert.deepEqual(visited, [
        "/sign-in?redirect=%2Fprofile%3Ftab%3Dapproval-codes",
    ]);

    // A redirect is not a failure: Next (or the caller) has to see it.
    await assert.rejects(
        callAction(async () => redirect("/play"), failed),
        (e) => {
            assert.throws(() => unstable_rethrow(e));
            return true;
        },
    );
});

test("signing in loads the next page anew", async () => {
    // The router still holds the answer it got before: "sign in first".
    const visited: string[] = [];
    Object.assign(globalThis, {
        window: { location: { replace: (to: string) => visited.push(to) } },
    });
    enter("/my-store?tab=items");
    assert.deepEqual(visited, ["/my-store?tab=items"]);
    for (const form of [
        "(auth)/sign-in/sign-in-form.tsx",
        "(auth)/sign-up/sign-up-form.tsx",
        "../components/approval-forms.tsx",
    ]) {
        const source = await readFile(`src/app/${form}`, "utf8");
        assert.match(source, /\benter\(redirectTo\)/, form);
        assert.doesNotMatch(source, /useRouter/, form);
    }
});

test("a page the browser builds by itself gets the saved theme", () => {
    // The 404 of the admin page, for one: the theme script doesn't run there.
    const themeAfter = (set: string | undefined, saved: string | null) => {
        const documentElement = { dataset: { theme: set } };
        for (const [name, value] of Object.entries({
            document: { documentElement },
            localStorage: { getItem: () => saved },
        }))
            Object.defineProperty(globalThis, name, {
                value,
                configurable: true,
            });
        restoreTheme();
        return documentElement.dataset.theme;
    };
    assert.equal(themeAfter(undefined, NIGHT), NIGHT);
    assert.equal(themeAfter("thriftwalk", NIGHT), "thriftwalk");
    // Nothing chosen, or something else saved: the system setting decides.
    assert.equal(themeAfter(undefined, null), undefined);
    assert.equal(themeAfter(undefined, "purple"), undefined);
});

test("the privacy page says what other members can see", async () => {
    // Items can be read by every member as soon as they are in a store (see
    // Item in zenstack/schema.zmodel), and the leaderboards show the numbers.
    const source = await readFile("src/app/(site)/privacy/page.tsx", "utf8");
    const page = source.replace(/\s+/g, " ");
    assert.match(page, /the items in your stores, on display or not/);
    assert.match(
        page,
        /show your level, how many 3D scans you have finished and how many tokens you hold/,
    );
});
