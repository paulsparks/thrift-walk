ALTER TYPE "ScanStatus" ADD VALUE 'Cancelled';
-- Retain the remote ID after deletion, including a submit/delete race.
ALTER TABLE scan_runpod_dispatch DROP CONSTRAINT scan_runpod_dispatch_job_id_fkey;
ALTER TABLE scan_runpod_dispatch ADD COLUMN cancelled_at TIMESTAMPTZ;
