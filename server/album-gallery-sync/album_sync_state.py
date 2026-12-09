"""Per-account deletion records and opt-in sync defaults for the Immich mobile client."""
import os
from urllib.parse import parse_qs

from psycopg2 import connect

PATH = "/album-download/api/sync-state"
PROFILE_FIELDS = ("upload", "download", "mirror")
PAGE_SIZE = 4000


def handle(method, request, credentials, read_json, api, asset_id, error_type):
    # Resolve the principal from the same Immich credentials that authenticated this request.
    account = asset_id(api("/users/me", credentials)["id"])
    if method == "PUT":
        data = read_json()
        if not isinstance(data, dict) or set(data) != set(PROFILE_FIELDS) or any(type(data[k]) is not bool for k in PROFILE_FIELDS):
            raise error_type(400, "Invalid sync settings")
        if data["mirror"] and not (data["upload"] and data["download"]):
            raise error_type(400, "Mirror requires both directions")
        with connect(os.environ["GALLERY_SYNC_DSN"], connect_timeout=3) as conn, conn.cursor() as cursor:
            cursor.execute(
                """
                INSERT INTO immich_gallery_sync.sync_profile (owner_id, upload, download, mirror)
                VALUES (%s, %s, %s, %s)
                ON CONFLICT (owner_id) DO UPDATE SET
                    upload=EXCLUDED.upload, download=EXCLUDED.download, mirror=EXCLUDED.mirror, saved_at=clock_timestamp()
                """,
                (account, *(data[k] for k in PROFILE_FIELDS)),
            )
        return {"profile": data}

    raw_cursor = parse_qs(request.query).get("after", [None])[0]
    after = asset_id(raw_cursor) if raw_cursor else None
    with connect(os.environ["GALLERY_SYNC_DSN"], connect_timeout=3) as conn, conn.cursor() as cursor:
        cursor.execute(
            "SELECT upload,download,mirror FROM immich_gallery_sync.sync_profile WHERE owner_id=%s",
            (account,),
        )
        row = cursor.fetchone()
        profile = dict(zip(PROFILE_FIELDS, row)) if row else None
        if parse_qs(request.query).get("profile") == ["1"]:
            return {"profile": profile}
        cursor.execute(
            """
            SELECT asset_id::text, encode(checksum,'base64'), deleted_at
            FROM immich_gallery_sync.deleted_photo
            WHERE owner_id=%s AND (%s::uuid IS NULL OR asset_id > %s::uuid)
            ORDER BY asset_id LIMIT %s
            """,
            (account, after, after, PAGE_SIZE + 1),
        )
        rows = cursor.fetchall()
    return {
        "profile": profile,
        "deleted": [{"id": identifier, "hash": checksum, "at": timestamp.isoformat()} for identifier, checksum, timestamp in rows[:PAGE_SIZE]],
        "next": rows[PAGE_SIZE - 1][0] if len(rows) > PAGE_SIZE else None,
    }
