-- The leaderboards join items to their stores and wishlist saves to their
-- items. Neither column had an index, so each board read the whole table.
CREATE INDEX "item_storeId_idx" ON "item"("storeId");
CREATE INDEX "wishlist_item_itemId_idx" ON "wishlist_item"("itemId");
