-- New approval codes are ten characters without 0, O, 1, I and L. Six-digit
-- codes that were already handed out keep working.
ALTER TABLE "approval_code" DROP CONSTRAINT "approval_code_code_check";
ALTER TABLE "approval_code" ADD CONSTRAINT "approval_code_code_check"
    CHECK ("code" ~ '^([0-9]{6}|[2-9A-HJKMNP-Z]{10})$');
