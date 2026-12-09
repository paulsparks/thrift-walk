-- Placements are now stored in their display surface's local space instead of
-- world space, so surfaces can be moved in the game scene without breaking
-- saved placements. Convert existing rows using the surfaces' world positions
-- as of this migration (both unrotated):
--   lobby-table at (0, 0, 2.4)
--   demo-board  at (0, 1.8, -2)
UPDATE item_placement
SET z = ROUND((z - 2.4)::numeric, 6)::double precision
WHERE "surfaceId" = 'lobby-table';

UPDATE item_placement
SET y = ROUND((y - 1.8)::numeric, 6)::double precision,
    z = ROUND((z + 2)::numeric, 6)::double precision
WHERE "surfaceId" = 'demo-board';
-- The placement_revision trigger bumps world_revision, so game servers reload.
