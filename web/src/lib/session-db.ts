import { headers } from "next/headers";

import { auth } from "@/lib/auth";
import { authContext, dbWithAuth } from "@/lib/db";

/**
 * For server components: returns the signed-in user and a database client
 * that enforces the access policies for that user, or null if signed out.
 * Mirrors what the /api/model route does for client-side requests.
 */
export async function getSessionDb() {
    const session = await auth.api.getSession({ headers: await headers() });
    if (!session?.user.approved) return null;

    return {
        user: session.user,
        db: dbWithAuth.$setAuth(authContext(session)),
    };
}
