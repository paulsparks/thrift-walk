-- How a store's stall was arranged when it was last given up, so the next
-- stall claimed for that store starts with the same items in the same places.
-- "surface" is the surface within a stall ('table-left', 'wall-back'), without
-- the stall number: a layout fits whichever stall the store opens in next.
-- Rows go away with their item or their store.
CREATE TABLE stall_layout_item (
 "itemId" TEXT PRIMARY KEY REFERENCES item(id) ON DELETE CASCADE,
 "storeId" TEXT NOT NULL REFERENCES store(id) ON DELETE CASCADE,
 surface TEXT NOT NULL,
 x DOUBLE PRECISION NOT NULL,
 y DOUBLE PRECISION NOT NULL,
 z DOUBLE PRECISION NOT NULL,
 yaw DOUBLE PRECISION NOT NULL
);
CREATE INDEX "stall_layout_item_storeId_idx" ON stall_layout_item("storeId");
