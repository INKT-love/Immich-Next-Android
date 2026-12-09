BEGIN;
CREATE SCHEMA IF NOT EXISTS immich_gallery_sync;
REVOKE ALL ON SCHEMA immich_gallery_sync FROM PUBLIC;

CREATE TABLE IF NOT EXISTS immich_gallery_sync.deleted_photo (
    owner_id uuid NOT NULL,
    asset_id uuid NOT NULL,
    checksum bytea NOT NULL,
    deleted_at timestamptz NOT NULL,
    PRIMARY KEY (owner_id, asset_id)
);
CREATE INDEX IF NOT EXISTS gallery_sync_deleted_photo_checksum
    ON immich_gallery_sync.deleted_photo (owner_id, checksum);

CREATE TABLE IF NOT EXISTS immich_gallery_sync.sync_profile (
    owner_id uuid PRIMARY KEY,
    upload boolean NOT NULL,
    download boolean NOT NULL,
    mirror boolean NOT NULL,
    saved_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE OR REPLACE FUNCTION immich_gallery_sync.track_photo_deletion() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF OLD.type::text IN ('IMAGE', 'VIDEO') AND octet_length(OLD.checksum) = 20 THEN
            INSERT INTO immich_gallery_sync.deleted_photo AS d (owner_id, asset_id, checksum, deleted_at)
            VALUES (OLD."ownerId", OLD.id, OLD.checksum, COALESCE(OLD."deletedAt", clock_timestamp()))
            ON CONFLICT (owner_id, asset_id) DO UPDATE
            SET checksum = EXCLUDED.checksum, deleted_at = GREATEST(d.deleted_at, EXCLUDED.deleted_at);
        END IF;
        RETURN OLD;
    END IF;

    IF NEW."deletedAt" IS DISTINCT FROM OLD."deletedAt"
        AND NEW.type::text IN ('IMAGE', 'VIDEO') AND octet_length(NEW.checksum) = 20 THEN
        IF NEW."deletedAt" IS NULL THEN
            DELETE FROM immich_gallery_sync.deleted_photo
              WHERE owner_id = NEW."ownerId" AND asset_id = NEW.id;
        ELSE
            INSERT INTO immich_gallery_sync.deleted_photo (owner_id, asset_id, checksum, deleted_at)
            VALUES (NEW."ownerId", NEW.id, NEW.checksum, NEW."deletedAt")
            ON CONFLICT (owner_id, asset_id) DO UPDATE
            SET checksum = EXCLUDED.checksum, deleted_at = EXCLUDED.deleted_at;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION immich_gallery_sync.track_photo_deletion() FROM PUBLIC;
DROP TRIGGER IF EXISTS gallery_sync_track_photo_deletion ON public.asset;
CREATE TRIGGER gallery_sync_track_photo_deletion
AFTER UPDATE OF "deletedAt" OR DELETE ON public.asset
FOR EACH ROW EXECUTE FUNCTION immich_gallery_sync.track_photo_deletion();

INSERT INTO immich_gallery_sync.deleted_photo (owner_id, asset_id, checksum, deleted_at)
SELECT "ownerId", id, checksum, "deletedAt"
FROM public.asset
WHERE "deletedAt" IS NOT NULL AND type::text IN ('IMAGE', 'VIDEO') AND octet_length(checksum) = 20
ON CONFLICT (owner_id, asset_id) DO NOTHING;
COMMIT;
