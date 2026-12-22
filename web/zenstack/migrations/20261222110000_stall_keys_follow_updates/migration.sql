-- The stall tables' foreign keys were written without the ON UPDATE CASCADE the
-- schema implies, so `zen migrate dev` would have added these changes to the
-- next migration. IDs never change, so nothing behaves differently.
ALTER TABLE "stall_claim"
    DROP CONSTRAINT "stall_claim_userId_fkey",
    DROP CONSTRAINT "stall_claim_storeId_fkey",
    ADD CONSTRAINT "stall_claim_userId_fkey" FOREIGN KEY ("userId") REFERENCES "user"("id") ON DELETE CASCADE ON UPDATE CASCADE,
    ADD CONSTRAINT "stall_claim_storeId_fkey" FOREIGN KEY ("storeId") REFERENCES "store"("id") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "stall_layout_item"
    DROP CONSTRAINT "stall_layout_item_itemId_fkey",
    DROP CONSTRAINT "stall_layout_item_storeId_fkey",
    ADD CONSTRAINT "stall_layout_item_itemId_fkey" FOREIGN KEY ("itemId") REFERENCES "item"("id") ON DELETE CASCADE ON UPDATE CASCADE,
    ADD CONSTRAINT "stall_layout_item_storeId_fkey" FOREIGN KEY ("storeId") REFERENCES "store"("id") ON DELETE CASCADE ON UPDATE CASCADE;
