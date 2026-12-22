import { db } from "@/lib/db";

import { tokenBalance } from "./procedures";

export type TokenSummary = {
    /** Tokens the player can spend now. */
    balance: number;
    /** Every token they have been given or have won; spending never lowers it. */
    lifetimeEarned: number;
};

/**
 * A player's tokens, for pages rendered on the server (both are 0 for someone
 * who has never joined the game). Token rows have no access policies, so this
 * reads with the unscoped server client: pass the ID of the signed-in user,
 * or of a player whose totals the page is meant to show, never one taken
 * unchecked from a request.
 */
export function getTokenSummary(userId: string): Promise<TokenSummary> {
    return tokenBalance(db, userId);
}
