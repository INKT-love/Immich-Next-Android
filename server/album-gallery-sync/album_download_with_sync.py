
import concurrent.futures
import album_sync_state
import psycopg2
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import threading
from urllib.parse import parse_qs, urlencode, urlsplit
from uuid import UUID

BIND = ("127.0.0.1", 2291)
UPSTREAM = ("127.0.0.1", 2284)
PLAN_SLOTS = threading.BoundedSemaphore(2)
MAX_ALBUM_ITEMS = 20000


class DownloadError(Exception):
    def __init__(self, status, detail):
        self.status = status
        self.detail = detail


def asset_id(value):
    try:
        return str(UUID(str(value)))
    except (ValueError, TypeError):
        raise DownloadError(400, "Invalid identifier") from None


def api(path, credentials):
    connection = http.client.HTTPConnection(*UPSTREAM, timeout=35)
    try:
        connection.request("GET", "/api" + path, headers={**credentials, "Accept-Encoding": "identity"})
        response = connection.getresponse()
        if response.status == 401:
            raise DownloadError(401, "Sign in to Immich")
        if response.status in (403, 404):
            raise DownloadError(response.status, "Album or photo unavailable")
        if response.status != 200:
            raise DownloadError(502, "Immich did not respond")
        return json.load(response)
    finally:
        connection.close()


def file_details(asset):
    metadata = asset.get("exifInfo") or {}
    size = metadata.get("fileSizeInByte")
    return {
        "id": asset_id(asset["id"]),
        "name": asset.get("originalFileName") or "original",
        "checksum": asset.get("checksum"),
        "size": size if isinstance(size, int) and size > 0 else None,
        "type": asset["type"],
        "date": asset.get("fileCreatedAt"),
    }


def album_files(credentials, album_id):
    album = api("/albums/" + album_id, credentials)
    order = "asc" if album.get("order") == "asc" else "desc"
    params = urlencode({"albumId": album_id, "order": order, "orderBy": "takenAt"})
    buckets = api("/timeline/buckets?" + params, credentials)
    if sum(bucket["count"] for bucket in buckets) > MAX_ALBUM_ITEMS:
        raise DownloadError(409, "Album exceeds download limit")
    paths = [
        "/timeline/bucket?" + params + "&" + urlencode({"timeBucket": bucket["timeBucket"]})
        for bucket in buckets
    ]
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        ordered_ids = list(dict.fromkeys(
            asset_id(item) for bucket in pool.map(lambda path: api(path, credentials), paths) for item in bucket["id"]
        ))
        assets = list(pool.map(lambda item: api("/assets/" + item, credentials), ordered_ids))
        by_id = {asset["id"]: asset for asset in assets}
        motion_ids = list(dict.fromkeys(
            asset_id(asset["livePhotoVideoId"]) for asset in assets
            if asset.get("livePhotoVideoId") and asset["livePhotoVideoId"] not in by_id
        ))

        def get_motion(item):
            try:
                return api("/assets/" + item, credentials)
            except DownloadError as error:
                if error.status in (403, 404):
                    return None
                raise

        for item, media in zip(motion_ids, pool.map(get_motion, motion_ids)):
            if media:
                by_id[item] = media
    files = []
    checksums = {}
    duplicates = {}
    skipped = 0
    for asset in assets:
        if asset.get("isOffline") or asset.get("isTrashed"):
            skipped += 1
            continue
        item = file_details(asset)
        motion = by_id.get(asset.get("livePhotoVideoId"))
        if motion and not motion.get("isOffline") and not motion.get("isTrashed"):
            item["motionFile"] = file_details(motion)
        elif asset.get("livePhotoVideoId"):
            item["motionMissing"] = True
        key = (item["checksum"] or item["id"], item.get("motionFile", {}).get("checksum") or asset.get("livePhotoVideoId"))
        if key in checksums:
            skipped += 1
            duplicates[item["id"]] = checksums[key]
            continue
        checksums[key] = item["id"]
        files.append(item)
    return {"albumName": album.get("albumName"), "items": files, "skipped": skipped, "duplicates": duplicates}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def respond(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def credentials(self):
        return {field: self.headers[field] for field in ("Cookie", "Authorization", "x-immich-user-token") if self.headers.get(field)}

    def sync_state(self, method, request):
        def read_json():
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 1024:
                raise DownloadError(400, "Invalid request size")
            return json.loads(self.rfile.read(size))
        try:
            credentials = self.credentials()
            if not credentials:
                raise DownloadError(401, "Sign in to Immich")
            self.respond(200, album_sync_state.handle(method, request, credentials, read_json, api, asset_id, DownloadError))
        except DownloadError as error:
            self.respond(error.status, {"error": error.detail})
        except (ValueError, TypeError):
            self.respond(400, {"error": "Invalid sync settings"})
        except (psycopg2.Error, ConnectionError, TimeoutError, OSError):
            self.respond(503, {"error": "Sync state temporarily unavailable"})

    def do_PUT(self):
        request = urlsplit(self.path)
        if request.path == album_sync_state.PATH:
            self.sync_state("PUT", request)
        else:
            self.respond(404, {"error": "Page not found"})

    def do_GET(self):
        try:
            request = urlsplit(self.path)
            if request.path == album_sync_state.PATH:
                return self.sync_state("GET", request)
            if request.path != "/album-download/api/plan":
                raise DownloadError(404, "Page not found")
            credentials = {}
            for field in ("Cookie", "Authorization", "x-immich-user-token"):
                value = self.headers.get(field)
                if value:
                    credentials[field] = value
            if not credentials:
                raise DownloadError(401, "Sign in to Immich")
            album_id = asset_id(parse_qs(request.query).get("album", [None])[0])
            if not PLAN_SLOTS.acquire(blocking=False):
                raise DownloadError(503, "Album lists are busy")
            try:
                files = album_files(credentials, album_id)
            finally:
                PLAN_SLOTS.release()
            self.respond(200, files)
        except DownloadError as error:
            self.respond(error.status, {"error": error.detail})
        except (ConnectionError, TimeoutError, ValueError, KeyError, TypeError, OSError):
            self.respond(502, {"error": "Could not read album"})

    def do_POST(self):
        self.respond(410, {"error": "Open the album and refresh to download originals individually."})


if __name__ == "__main__":
    ThreadingHTTPServer(BIND, Handler).serve_forever()
