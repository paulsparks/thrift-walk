import {
    type AuthType,
    type ClientContract,
    type ClientOptions,
    ZenStackClient,
} from "@zenstackhq/orm";
import { PostgresDialect } from "@zenstackhq/orm/dialects/postgres";
import { PolicyPlugin } from "@zenstackhq/plugin-policy";
import { Pool } from "pg";

import { type SchemaType, schema } from "~/zenstack/schema";

import type { auth } from "./auth";
import { marketProcedures } from "./market/procedures";
import { tokenProcedures } from "./tokens/procedures";

// Times are stored as UTC in columns without a time zone, and SQL that reads
// the clock (now(), CURRENT_TIMESTAMP defaults) does so in the session's zone.
// Pin it, or a server set to any other zone compares them hours apart.
const pool = new Pool({
    connectionString: process.env.DATABASE_URL,
    options: "-c timezone=UTC",
    // The website gives up on a statement after 15 seconds, so that no single
    // request can keep the database busy for long: its slowest pages need well
    // under one, and the game stops waiting after 12. Only the website: the
    // maintenance scripts, which Next.js does not run, may take their time.
    statement_timeout: process.env.NEXT_RUNTIME ? 15_000 : false,
});
// The database closes idle connections when it restarts. The pool replaces
// them, but Node counts an error nobody listens to as a crash.
pool.on("error", (e) => console.error("Database connection lost:", e.message));

export const db: ClientContract<SchemaType> = new ZenStackClient(schema, {
    procedures: { ...marketProcedures, ...tokenProcedures },
    dialect: new PostgresDialect({
        pool,
    }),
});

// The policy client backs generic queries; privileged marketplace procedures
// are available only on the internal client used by authenticated adapters.
const policyOptions: ClientOptions<SchemaType> = {
    ...db.$options,
    slicing: { includedProcedures: [] },
};
export const dbWithAuth = db
    .$setOptions(policyOptions)
    .$use(new PolicyPlugin());

// The $setAuth context for a Better Auth session.
export function authContext(
    session: typeof auth.$Infer.Session,
): AuthType<SchemaType> {
    return {
        ...session.user,
        bio: session.user.bio ?? "",
        sessions: [session.session],
    };
}
