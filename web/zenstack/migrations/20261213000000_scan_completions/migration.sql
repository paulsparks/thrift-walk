-- A player's level counts every 3D scan they have ever finished, so deleting a
-- scan must not lower it. The scan's own row goes when it is deleted, so each
-- finished scan is also written down here, where nothing removes it.

-- One row for each scan that has ever reached Completed, kept after the scan
-- is deleted. "scanJobId" deliberately has no foreign key to scan_job for that
-- reason; being the primary key, it is what makes a scan count once however
-- many times it is marked Completed. A player's lifetime scan count is the
-- number of rows with their "userId". Rows go only with the player's account.
CREATE TABLE scan_completion (
 "scanJobId" TEXT PRIMARY KEY,
 "userId" TEXT NOT NULL REFERENCES "user"(id) ON DELETE CASCADE ON UPDATE CASCADE,
 "completedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX "scan_completion_userId_idx" ON scan_completion("userId");

-- Scans are marked Completed by the Python worker and the Runpod dispatcher in
-- plain SQL, not through the web app, so the database records the completion
-- itself: no writer, present or future, can forget to.
CREATE FUNCTION record_scan_completion() RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
 INSERT INTO scan_completion ("scanJobId", "userId") VALUES (NEW.id, NEW."ownerId")
 ON CONFLICT ("scanJobId") DO NOTHING;
 RETURN NULL;
END $$;
CREATE TRIGGER scan_job_completion AFTER INSERT OR UPDATE OF status ON scan_job
 FOR EACH ROW WHEN (NEW.status = 'Completed') EXECUTE FUNCTION record_scan_completion();

-- Count the scans that are already finished, dated when each one finished
-- (nothing moves a scan's "updatedAt" after that). Scans deleted before this
-- migration left no trace and cannot be counted.
-- This runs after CREATE TRIGGER on purpose: that statement locks scan_job
-- against writes until the migration commits, so a scan finishing while the
-- migration runs is either seen here or recorded by the trigger afterwards.
INSERT INTO scan_completion ("scanJobId", "userId", "completedAt")
SELECT id, "ownerId", "updatedAt" FROM scan_job WHERE status = 'Completed'
ON CONFLICT ("scanJobId") DO NOTHING;
