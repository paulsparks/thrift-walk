-- Every listing picture request looks for the item its image is on, and
-- deleting an image does the same. The scan list and the upload limit look up
-- one owner's rows. None of these columns had an index, so each read the whole
-- table.
CREATE INDEX "item_imageAssetId_idx" ON "item"("imageAssetId");
CREATE INDEX "scan_job_ownerId_idx" ON "scan_job"("ownerId");
CREATE INDEX "image_asset_ownerId_idx" ON "image_asset"("ownerId");
