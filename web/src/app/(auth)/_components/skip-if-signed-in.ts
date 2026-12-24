import { headers } from "next/headers";
import { redirect } from "next/navigation";

import { currentSession } from "@/lib/approval";

/**
 * Sends a visitor who is already signed in (from another tab, for example) on
 * to the page they came for. `redirectTo` comes from getSafeRedirect, which
 * never answers with a page that calls this, so it can't go round in circles.
 */
export async function skipIfSignedIn(redirectTo: string) {
    // If the database can't be asked, show the form.
    const session = await currentSession(await headers()).catch(() => null);
    if (session) redirect(redirectTo);
}
