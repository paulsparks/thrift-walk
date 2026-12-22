-- The demo store map is replaced by the retro mall, where items are placed in
-- stalls that players claim. The old shared table and wall no longer exist,
-- so every placement returns to its owner's inventory.
DELETE FROM item_placement;
-- Admission tickets are for the old world and expire within 30 seconds anyway.
DELETE FROM game_ticket;

-- The world has a new id. Keep counting revisions up from the old value.
UPDATE world_revision SET id = 'retro_mall', revision = revision + 1 WHERE id = 'demo_store';
INSERT INTO world_revision(id) VALUES ('retro_mall') ON CONFLICT (id) DO NOTHING;
CREATE OR REPLACE FUNCTION bump_market_world() RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN UPDATE world_revision SET revision = revision + 1 WHERE id = 'retro_mall'; RETURN NULL; END $$;

-- Who holds each stall, and which of their stores it shows. The primary key
-- allows one holder per stall; the unique "userId" allows one stall per player.
CREATE TABLE stall_claim (
 "stallId" TEXT PRIMARY KEY,
 "userId" TEXT NOT NULL UNIQUE REFERENCES "user"(id) ON DELETE CASCADE,
 "storeId" TEXT NOT NULL REFERENCES store(id) ON DELETE CASCADE,
 "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX "stall_claim_storeId_idx" ON stall_claim("storeId");
-- Claims are part of the world snapshot, so changing one tells the game to reload it.
CREATE TRIGGER stall_claim_revision AFTER INSERT OR UPDATE OR DELETE ON stall_claim
 FOR EACH STATEMENT EXECUTE FUNCTION bump_market_world();
