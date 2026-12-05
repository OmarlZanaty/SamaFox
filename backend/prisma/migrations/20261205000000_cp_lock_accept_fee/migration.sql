-- CP: real per-user lock, editable relationship start (2026-12-05)
ALTER TABLE "users" ADD COLUMN IF NOT EXISTS "cpLocked" BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE "users" ADD COLUMN IF NOT EXISTS "cpLockedAt" TIMESTAMP(3);
ALTER TABLE "users" ADD COLUMN IF NOT EXISTS "cpLockedById" INTEGER;
ALTER TABLE "cp_pairs" ADD COLUMN IF NOT EXISTS "startedAt" TIMESTAMP(3);
