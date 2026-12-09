
package app.alextran.immich

import android.Manifest
import app.alextran.immich.background.BackgroundWorkerApiImpl
import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.annotation.TargetApi
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.attribute.FileTime
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors
import android.util.Base64
import android.webkit.MimeTypeMap

internal class AlbumFolderChannel(
  private val context: Context,
  messenger: BinaryMessenger,
  private val activity: MainActivity? = null,
) {
  private val channel = MethodChannel(messenger, "app.immich/album_folder")
  private val main = Handler(Looper.getMainLooper())
  private var selection: MethodChannel.Result? = null
  private var writeConsent: MethodChannel.Result? = null
  private var folder: Uri? = null
  private var gallery: String? = null
  private var legacyGallery: String? = null
  private val galleryNameCache = mutableMapOf<String, MutableSet<String>>()
  private val galleryNameCacheAge = mutableMapOf<String, Long>()
  private val resolver get() = context.contentResolver
  private val preferences get() = context.getSharedPreferences("immich-album-folders", 0)

  private class DestinationError(val code: String, message: String) : IOException(message)

  init {
    channel.setMethodCallHandler { call, result ->
      when (call.method) {
        "downloadLocation" -> worker(result) {
          preferences.getString(DOWNLOAD_NAME, null)
        }
        "useGallery" -> worker(result) {
          preferences.edit().remove(DOWNLOAD_TREE).remove(DOWNLOAD_NAME).apply()
          null
        }
        "openDestination" -> worker(result) {
          val key = requireNotNull(call.argument<String>("key"))
          val name = requireNotNull(call.argument<String>("name"))
          check(name.isNotBlank() && !name.contains('/') && name != "." && name != "..")
          val tree = preferences.getString(DOWNLOAD_TREE, null)?.let(Uri::parse)
          folder = null
          gallery = null
          legacyGallery = null
          if (tree == null) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
                context.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
              throw DestinationError("legacy_storage", "Storage permission required")
            }
            val binding = "gallery:$key"
            val remembered = preferences.getString(binding, null)
            val dcim = Environment.DIRECTORY_DCIM
            val relativePath = remembered?.takeIf { it.startsWith("$dcim/") } ?: "$dcim/Immich Downloads/$name/"
            val pictures = Environment.DIRECTORY_PICTURES
            val legacyBinding = "legacy:$binding"
            legacyGallery = remembered?.takeIf { it.startsWith("$pictures/Immich Downloads/") }
              ?: preferences.getString(legacyBinding, null)
            if (relativePath != remembered) {
              preferences.edit().putString(binding, relativePath).putString(legacyBinding, legacyGallery).apply()
            }
            gallery = relativePath
            relativePath.trimEnd('/').substringAfterLast('/')
          } else {
            try {
              val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
              val binding = "$key:$tree"
              val remembered = preferences.getString(binding, null)?.let(Uri::parse)
                ?: preferences.getString(key, null)?.let(Uri::parse)?.takeIf {
                  DocumentsContract.getTreeDocumentId(it) == DocumentsContract.getTreeDocumentId(tree) &&
                    it.authority == tree.authority
                }
              val destination = remembered?.takeIf { runCatching { children(it) }.isSuccess }
                ?: getOrCreateDirectory(getOrCreateDirectory(parent, "Immich Downloads"), name)
              preferences.edit().putString(binding, destination.toString()).apply()
              folder = destination
              displayName(destination)
            } catch (error: Exception) {
              throw DestinationError("download_folder", "Selected folder unavailable")
            }
          }
        }
        "chooseDownloadFolder" -> {
          if (selection != null) {
            result.error("folder", "Folder picker unavailable", null)
          } else {
            selection = result
            try {
              requireNotNull(activity).startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(ACCESS_FLAGS or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
              }, REQUEST)
            } catch (e: Exception) {
              selection = null
              result.error("folder", "Could not open folder picker", null)
            }
          }
        }
        "existing" -> worker(result) {
          val files = requireNotNull(call.arguments as? Map<*, *>)
          val wanted = files.keys.filterIsInstance<String>().toSet()
          val sizes = files.values.filterIsInstance<Number>().map { it.toLong() }.toSet()
          val unknownSize = files.values.any { it == null }
          val path = gallery
          val inDestination = if (path != null && Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            val directories = listOfNotNull(path, legacyGallery).distinct().map { it to legacyDirectory(it).listFiles().orEmpty() }
            rememberGalleryNames(
              "gallery:$path",
              directories.first().second.mapTo(mutableSetOf()) { it.name.lowercase() },
            )
            directories.asSequence().flatMap { it.second.asSequence() }
              .filter { it.isFile && !it.name.endsWith(".part") && (unknownSize || it.length() in sizes) }
              .map { it.inputStream().use(::digest) }
              .filter { it in wanted }
              .distinct()
              .toList()
          } else {
            val entries = if (path == null) {
              val destination = requireNotNull(folder)
              children(destination).also { current ->
                rememberGalleryNames(
                  "document:$destination",
                  current.mapTo(mutableSetOf()) { it.name.lowercase() },
                )
              }
            } else {
              val current = galleryEntries(path)
              rememberGalleryNames("gallery:$path", current.mapTo(mutableSetOf()) { it.name.lowercase() })
              val legacy = legacyGallery?.takeIf { it != path }?.let(::galleryEntries).orEmpty()
              current + legacy
            }
            entries.asSequence().filter { it.mime != DocumentsContract.Document.MIME_TYPE_DIR && !temporaryName.matches(it.name) }
              .filter { it.size == null || (it.size > 0 && (unknownSize || it.size in sizes)) }
              .mapNotNull { digest(it.uri) }
              .filter { it in wanted }
              .distinct()
              .toList()
          }
          (inDestination + wanted.mapNotNull { checksum ->
            if (findExistingPhoto(checksum) != null) checksum else null
          }).distinct()
        }
        "save" -> worker(result) {
          val path = requireNotNull(call.argument<String>("path"))
          val name = requireNotNull(call.argument<String>("name"))
          val suffix = requireNotNull(call.argument<String>("suffix"))
          val local = File(path).canonicalFile
          check(local.toPath().startsWith(context.cacheDir.canonicalFile.toPath()) && local.isFile)
          val checksum = call.argument<String>("checksum")
          val image = call.argument<String>("type") != "VIDEO"
          if (image && checksum != null && findExistingPhoto(checksum) != null) {
            return@worker false
          }
          val pathInGallery = gallery
          if (pathInGallery == null) {
            save(requireNotNull(folder), local, name, suffix)
          } else {
            val saved = saveToGallery(pathInGallery, local, name, suffix, call.argument("type"), call.argument<Number>("date")?.toLong())
            if (checksum != null && saved != null && image) {
              rememberHash(saved, checksum)
              rememberKnownPhoto(saved, checksum)
            }
          }
          true
        }
        "syncSchedule" -> {
          BackgroundWorkerApiImpl.enqueueBackgroundWorkerWhenConnected(context)
          result.success(null)
        }
        "syncAvailable" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.R)
        "syncAcquire" -> {
          val now = android.os.SystemClock.elapsedRealtime()
          val token = synchronized(syncMutex) {
            if (syncOwner != null && now - syncStarted < 8 * 60_000) null else UUID.randomUUID().toString().also {
              syncOwner = it
              syncOwnerIsBackground = activity == null
              syncStarted = now
            }
          }
          result.success(token)
        }
        "syncRenew" -> {
          val renewed = synchronized(syncMutex) {
            if (syncOwner == call.arguments) {
              syncStarted = android.os.SystemClock.elapsedRealtime()
              true
            } else {
              false
            }
          }
          result.success(renewed)
        }
        "syncRelease" -> {
          synchronized(syncMutex) {
            if (syncOwner == call.arguments) {
              syncOwner = null
              syncOwnerIsBackground = false
              syncStarted = 0L
            }
          }
          result.success(null)
        }
        "syncScan" -> worker(result) { scanPhotoFolders(call.arguments == true) }
        "syncMirrorAvailable" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
        "syncCleanupOnly" -> worker(result) {
          val ids = requireNotNull(call.arguments as? List<*>)
          val notes = preferences.edit()
          for (id in ids.filterIsInstance<String>()) {
            val checksum = originalDigest(syncMediaUri(id)) ?: continue
            notes.putString("cleanupOnly:$id", checksum)
          }
          check(notes.commit())
          null
        }
        "syncTrash" -> worker(result) {
          val changes = requireNotNull(call.arguments as? List<*>)
          val blocked = mutableListOf<String>()
          for (item in changes) {
            val change = requireNotNull(item as? Map<*, *>)
            val id = requireNotNull(change["id"] as? String)
            val checksum = requireNotNull(change["hash"] as? String)
            val trash = requireNotNull(change["trash"] as? Boolean)
            val uri = syncMediaUri(id)
            val current = trashFlag(uri) ?: continue
            if (current == trash) continue
            if (originalDigest(uri) != checksum) {
              blocked.add(id)
              continue
            }
            try {
              val values = ContentValues().apply { put(MediaStore.MediaColumns.IS_TRASHED, if (trash) 1 else 0) }
              if (resolver.update(uri, values, null, null) != 1) blocked.add(id)
            } catch (_: SecurityException) {
              blocked.add(id)
            }
          }
          blocked
        }
        "syncDownloadedIds" -> worker(result) {
          val candidates = requireNotNull(call.arguments as? Map<*, *>)
          candidates.entries.filter { (id, hash) ->
            id is String && hash is String && preferences.getString("syncedPhoto:$id", null) == hash
          }.map { it.key }
        }
        "syncRestoreDates" -> worker(result) {
          val items = requireNotNull(call.arguments as? List<*>)
          var failed = 0
          val changed = mutableListOf<String>()
          val columns = arrayOf(MediaStore.MediaColumns.DATA, MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.MediaColumns.DATE_ADDED, MediaStore.MediaColumns.OWNER_PACKAGE_NAME)
          for (item in items) {
            val entry = requireNotNull(item as? Map<*, *>)
            val id = requireNotNull(entry["id"] as? String)
            val checksum = requireNotNull(entry["hash"] as? String)
            val date = requireNotNull(entry["date"] as? Number).toLong()
            if (preferences.getString("syncedPhoto:$id", null) != checksum) continue
            try {
              val uri = syncMediaUri(id)
              val file = resolver.query(uri, columns, null, null, null)?.use {
                if (it.moveToFirst() && it.getString(3) == context.packageName &&
                  isDownloadDate(it.getLong(1), it.getLong(2)) && it.getLong(1) != Math.floorDiv(date, 1000L)) {
                  it.getString(0)?.let(::File)
                } else null
              } ?: continue
              Files.setLastModifiedTime(file.toPath(), FileTime.fromMillis(date))
              changed.add(file.path)
            } catch (error: Exception) {
              android.util.Log.w("AlbumFolderChannel", "Could not restore capture date for media $id", error)
              failed++
            }
          }
          if (changed.isNotEmpty()) MediaScannerConnection.scanFile(context, changed.toTypedArray(), null, null)
          failed
        }
        "syncPruneCopies" -> worker(result) {
          val changes = requireNotNull(call.arguments as? List<*>)
          val blocked = mutableListOf<String>()
          for (item in changes) {
            val change = requireNotNull(item as? Map<*, *>)
            val id = requireNotNull(change["id"] as? String)
            val keepId = requireNotNull(change["keepId"] as? String)
            val checksum = requireNotNull(change["hash"] as? String)
            val uri = syncMediaUri(id)
            val kept = syncMediaUri(keepId)
            if (id == keepId || preferences.getString("syncedPhoto:$id", null) != checksum ||
                trashFlag(kept) != false || originalDigest(kept) != checksum || originalDigest(uri) != checksum) {
              blocked.add(id)
              continue
            }
            try {
              check(preferences.edit().putString("cleanupOnly:$id", checksum).commit())
              val values = ContentValues().apply { put(MediaStore.MediaColumns.IS_TRASHED, 1) }
              if (resolver.update(uri, values, null, null) != 1) {
                preferences.edit().remove("cleanupOnly:$id").apply()
                blocked.add(id)
              }
            } catch (_: SecurityException) {
              preferences.edit().remove("cleanupOnly:$id").apply()
              blocked.add(id)
            }
          }
          blocked
        }
        "syncSave" -> worker(result) {
          val destination = syncPath(requireNotNull(call.argument<String>("destination")))
          check(destination.startsWith(Environment.DIRECTORY_DCIM + "/"))
          val source = File(requireNotNull(call.argument<String>("path"))).canonicalFile
          val checksum = requireNotNull(call.argument<String>("checksum"))
          val name = requireNotNull(call.argument<String>("name"))
          val type = call.argument<String>("type") ?: "IMAGE"
          check(type == "IMAGE" || type == "VIDEO")
          check(source.toPath().startsWith(context.cacheDir.canonicalFile.toPath()) && source.isFile)
          check(name.isNotBlank() && !name.contains('/') && !name.contains('\\'))
          findExistingPhoto(checksum)?.let { existing ->
            rememberHash(syncMediaUri(existing.id), checksum)
            preferences.edit().putString("syncedPhoto:" + existing.id, checksum).apply()
            return@worker mapOf("id" to existing.id, "path" to existing.path)
          }
          val uri = saveToGallery(destination, source, name, requireNotNull(call.argument<String>("suffix")),
            type, call.argument<Number>("date")?.toLong())
            ?: throw IOException("Could not publish original")
          // Persist de-duplication records after MediaStore has published the complete original.
          rememberHash(uri, checksum)
          preferences.edit().putString("syncedPhoto:" + uri.lastPathSegment, checksum).apply()
          rememberKnownPhoto(uri, checksum)
          mapOf("id" to requireNotNull(uri.lastPathSegment), "path" to destination)
        }
        "syncMove" -> worker(result) {
          val moves = requireNotNull(call.arguments as? List<*>)
          val denied = mutableListOf<String>()
          for (raw in moves) {
            val move = requireNotNull(raw as? Map<*, *>)
            val id = requireNotNull(move["id"] as? String)
            val source = syncPath(requireNotNull(move["source"] as? String))
            val target = syncPath(requireNotNull(move["target"] as? String))
            val uri = syncMediaUri(id)
            val current = readPath(uri) ?: continue
            if (current == target) continue
            check(current == source)
            val checksum = move["hash"] as? String
            if (checksum == null || originalDigest(uri) != checksum) {
              denied.add(id)
              continue
            }
            try {
              val currentName = resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: continue
              val names = galleryNames(target)
              val name = availableName(currentName, id, names)
              val values = ContentValues().apply {
                put(MediaStore.MediaColumns.RELATIVE_PATH, target)
                if (name != currentName) put(MediaStore.MediaColumns.DISPLAY_NAME, name)
              }
              check(resolver.update(uri, values, null, null) == 1)
              names.add(name.lowercase())
            } catch (_: SecurityException) {
              denied.add(id)
            }
          }
          denied
        }
        "syncAuthorize" -> {
          val host = activity
          val ids = call.argument<List<String>>("ids")
          val automatic = call.argument<Boolean>("automatic") == true
          val silent = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && MediaStore.canManageMedia(context) &&
            context.checkSelfPermission(Manifest.permission.ACCESS_MEDIA_LOCATION) == PackageManager.PERMISSION_GRANTED
          if (host == null || host.isFinishing || Build.VERSION.SDK_INT < Build.VERSION_CODES.R ||
            (automatic && (!silent || !host.hasWindowFocus())) || ids.isNullOrEmpty() || writeConsent != null) {
            result.success(false)
          } else {
            try {
              val uris = ids.distinct().take(2000).map(::syncMediaUri)
              val intent = MediaStore.createWriteRequest(resolver, uris)
              writeConsent = result
              host.startIntentSenderForResult(intent.intentSender, WRITE_REQUEST, null, 0, 0, 0)
            } catch (_: Exception) {
              writeConsent = null
              result.success(false)
            }
          }
        }
        "close" -> worker(result) {
          folder = null
          gallery = null
          legacyGallery = null
          null
        }
        else -> result.notImplemented()
      }
    }
  }

  fun onActivityResult(request: Int, resultCode: Int, data: Intent?): Boolean {
    if (request == WRITE_REQUEST) {
      writeConsent?.success(resultCode == android.app.Activity.RESULT_OK)
      writeConsent = null
      return true
    }
    if (request != REQUEST) return false
    val result = selection ?: return true
    selection = null
    val uri = data?.data
    if (resultCode != android.app.Activity.RESULT_OK || uri == null) {
      result.success(null)
    } else {
      worker(result) {
        val parent = DocumentsContract.buildDocumentUriUsingTree(uri, DocumentsContract.getTreeDocumentId(uri))
        val name = displayName(parent)
        val flags = data.flags and ACCESS_FLAGS
        check(flags == ACCESS_FLAGS)
        resolver.takePersistableUriPermission(uri, flags)
        preferences.edit().putString(DOWNLOAD_TREE, uri.toString()).putString(DOWNLOAD_NAME, name).apply()
        name
      }
    }
    return true
  }

  private fun worker(result: MethodChannel.Result, work: () -> Any?) {
    io.execute {
      try {
        val data = work()
        main.post { result.success(data) }
      } catch (e: DestinationError) {
        main.post { result.error(e.code, e.message, null) }
      } catch (e: Exception) {
        main.post { result.error("folder", "Could not access album folder", null) }
      }
    }
  }

  private fun getOrCreateDirectory(parent: Uri, name: String): Uri {
    val match = children(parent).firstOrNull { it.name.equals(name, ignoreCase = true) }
    if (match != null) {
      check(match.mime == DocumentsContract.Document.MIME_TYPE_DIR)
      return match.uri
    }
    return DocumentsContract.createDocument(resolver, parent, DocumentsContract.Document.MIME_TYPE_DIR, name)
      ?: throw IOException("Could not create album folder")
  }

  private fun displayName(uri: Uri): String {
    return resolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
      if (it.moveToFirst()) it.getString(0) else null
    } ?: throw IOException("Could not read folder name")
  }

  private data class Entry(val uri: Uri, val name: String, val mime: String, val size: Long?)

  private fun children(parent: Uri): List<Entry> {
    val keys = arrayOf(
      DocumentsContract.Document.COLUMN_DOCUMENT_ID,
      DocumentsContract.Document.COLUMN_DISPLAY_NAME,
      DocumentsContract.Document.COLUMN_MIME_TYPE,
      DocumentsContract.Document.COLUMN_SIZE,
    )
    val path = DocumentsContract.buildChildDocumentsUriUsingTree(parent, DocumentsContract.getDocumentId(parent))
    return resolver.query(path, keys, null, null, null)?.use { cursor ->
      buildList {
        while (cursor.moveToNext()) {
          add(Entry(
            DocumentsContract.buildDocumentUriUsingTree(parent, cursor.getString(0)),
            cursor.getString(1),
            cursor.getString(2),
            if (cursor.isNull(3)) null else cursor.getLong(3),
          ))
        }
      }
    } ?: throw IOException("Could not list album folder")
  }

  private fun digest(uri: Uri): String? {
    val input = resolver.openInputStream(uri) ?: return null
    return input.use(::digest)
  }

  private fun digest(input: InputStream): String {
    val hash = MessageDigest.getInstance("SHA-1")
    val buffer = ByteArray(128 * 1024)
    while (true) {
      val n = input.read(buffer)
      if (n < 0) break
      hash.update(buffer, 0, n)
    }
    return Base64.encodeToString(hash.digest(), Base64.NO_WRAP)
  }

  @TargetApi(Build.VERSION_CODES.Q)
  private fun galleryEntries(path: String): List<Entry> {
    val columns = arrayOf(
      MediaStore.MediaColumns._ID,
      MediaStore.MediaColumns.DISPLAY_NAME,
      MediaStore.MediaColumns.MIME_TYPE,
      MediaStore.MediaColumns.SIZE,
    )
    return listOf(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
      .flatMap { collection ->
        resolver.query(collection, columns, "${MediaStore.MediaColumns.RELATIVE_PATH} = ?", arrayOf(path), null)
          ?.use { cursor ->
            buildList {
              while (cursor.moveToNext()) {
                add(Entry(
                  ContentUris.withAppendedId(collection, cursor.getLong(0)),
                  cursor.getString(1),
                  cursor.getString(2) ?: "application/octet-stream",
                  if (cursor.isNull(3)) null else cursor.getLong(3),
                ))
              }
            }
          } ?: throw IOException("Could not read the photo library")
      }
  }

  private fun syncMediaUri(id: String): Uri {
    check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
    val file = ContentUris.withAppendedId(
      MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), id.toLong(),
    )
    val args = Bundle().apply {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
      }
    }
    val type = resolver.query(file, arrayOf(MediaStore.Files.FileColumns.MEDIA_TYPE), args, null)
      ?.use { if (it.moveToFirst()) it.getInt(0) else null }
    val collection = if (type == MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO) {
      MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    } else {
      MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    }
    return ContentUris.withAppendedId(
      collection, id.toLong(),
    )
  }

  private fun syncPath(path: String): String {
    val parts = path.trimEnd('/').split('/')
    check(path.endsWith('/') && parts.size >= 2 && parts.none { it.isBlank() || it.startsWith('.') || it.contains('\\') })
    check(parts.first() in setOf(Environment.DIRECTORY_PICTURES, Environment.DIRECTORY_DCIM, Environment.DIRECTORY_DOWNLOADS))
    return path
  }

  @TargetApi(Build.VERSION_CODES.Q)
  private fun originalDigest(uri: Uri): String? =
    runCatching { digest(MediaStore.setRequireOriginal(uri)) }.getOrNull()

  private fun readPath(uri: Uri): String? =
    resolver.query(uri, arrayOf(MediaStore.MediaColumns.RELATIVE_PATH), null, null, null)?.use {
      if (it.moveToFirst()) it.getString(0) else null
    }

  private fun signature(uri: Uri): String? {
    val columns = arrayOf(MediaStore.MediaColumns.DATE_MODIFIED, MediaStore.MediaColumns.SIZE)
    return resolver.query(uri, columns, null, null, null)?.use {
      if (it.moveToFirst()) "${it.getLong(0)}:${it.getLong(1)}" else null
    }
  }

  private data class ExistingPhoto(val id: String, val path: String)

  private fun rememberKnownPhoto(uri: Uri, checksum: String) {
    if (!uri.toString().contains("/images/media/") && !uri.toString().contains("/video/media/")) return
    val id = uri.lastPathSegment ?: return
    preferences.edit().putString("photoByHash:$checksum", id).apply()
  }

  private fun findExistingPhoto(checksum: String): ExistingPhoto? {
    val indexKey = "photoByHash:$checksum"
    val id = preferences.getString(indexKey, null)
    if (id == null || id.toLongOrNull() == null) return null
    val uri = syncMediaUri(id)
    val trashed = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && trashFlag(uri) == true
    val path = readPath(uri)
    if (path == null && !trashed) {
      preferences.edit().remove(indexKey).apply()
      return null
    }
    // A previously trashed copy still represents this checksum. Reusing its MediaStore
    // item avoids silently restoring a second copy of a photo the user moved to trash.
    val currentSignature = signature(uri)
    val cachedHash = context.getSharedPreferences("immich-gallery-sync-hashes", 0).getString(id, null)
    val cachedChecksum = if (currentSignature != null && cachedHash?.startsWith("$currentSignature:") == true) {
      cachedHash.removePrefix("$currentSignature:")
    } else {
      null
    }
    if (cachedChecksum != checksum && originalDigest(uri) != checksum) {
      preferences.edit()
        .remove(indexKey)
        .remove("syncedPhoto:$id")
        .apply()
      return null
    }
    if (cachedChecksum == null) rememberHash(uri, checksum)
    return ExistingPhoto(id, path ?: "DCIM/Immich/")
  }

  private fun rememberHash(uri: Uri, checksum: String) {
    signature(uri)?.let {
      context.getSharedPreferences("immich-gallery-sync-hashes", 0)
        .edit().putString(uri.lastPathSegment, "$it:$checksum").apply()
    }
  }

  @TargetApi(Build.VERSION_CODES.R)
  private fun trashFlag(uri: Uri): Boolean? {
    val args = Bundle().apply { putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE) }
    return resolver.query(uri, arrayOf(MediaStore.MediaColumns.IS_TRASHED), args, null)
      ?.use { if (it.moveToFirst()) it.getInt(0) == 1 else null }
  }

  @TargetApi(Build.VERSION_CODES.R)
  private fun scanPhotoFolders(includeTrash: Boolean): List<Map<String, String>> {
    galleryNameCache.clear()
    galleryNameCacheAge.clear()
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
      throw DestinationError("unsupported", "Android 11 or later required")
    }
    val permissions = if (Build.VERSION.SDK_INT >= 33) {
      listOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)
    } else {
      listOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    }
    if (permissions.any { context.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }) {
      throw DestinationError("photos_permission", "Full photo and video access required")
    }
    val hashCache = context.getSharedPreferences("immich-gallery-sync-hashes", 0)
    val changed = hashCache.edit()
    val seen = mutableSetOf<String>()
    val photoIndex = preferences.edit()
    val collection = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    val columns = arrayOf(
      MediaStore.MediaColumns._ID,
      MediaStore.MediaColumns.RELATIVE_PATH,
      MediaStore.MediaColumns.DATE_MODIFIED,
      MediaStore.MediaColumns.SIZE,
      MediaStore.MediaColumns.IS_TRASHED,
      MediaStore.Files.FileColumns.MEDIA_TYPE,
      MediaStore.MediaColumns.DATE_ADDED,
      MediaStore.MediaColumns.OWNER_PACKAGE_NAME,
    )
    val args = Bundle().apply {
      putString(ContentResolver.QUERY_ARG_SQL_SELECTION,
        "${MediaStore.MediaColumns.IS_PENDING} = 0 AND " +
          "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (" +
          "${MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE}, ${MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO})")
      if (includeTrash) putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
    }
    val photos: List<Map<String, String>> = resolver.query(collection, columns, args, null)
      ?.use { cursor ->
        buildList {
          while (cursor.moveToNext()) {
            val id = cursor.getString(0)
            val path = cursor.getString(1) ?: continue
            if (runCatching { syncPath(path) }.isFailure || cursor.getLong(3) <= 0L) continue
            seen.add(id)
            val signature = "${cursor.getLong(2)}:${cursor.getLong(3)}:"
            val old = hashCache.getString(id, null)
            val trashed = cursor.getInt(4) == 1
            val mediaCollection = if (cursor.getInt(5) == MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO) {
              MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            } else {
              MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            }
            val uri = ContentUris.withAppendedId(mediaCollection, id.toLong())
            val checksum: String? = old?.takeIf { it.startsWith(signature) }?.removePrefix(signature)
              ?: originalDigest(uri)?.also { changed.putString(id, "$signature$it") }
            checksum?.let { photoIndex.putString("photoByHash:$it", id) }
            val cleanupOnly = trashed && checksum != null && preferences.getString("cleanupOnly:$id", null) == checksum
            add(buildMap {
              put("id", id)
              put("path", path)
              put("hash", checksum ?: "")
              put("state", if (cleanupOnly) "cleanup" else if (trashed) "trash" else "present")
              val modified = cursor.getLong(2)
              if (!trashed && checksum != null && cursor.getString(7) == context.packageName &&
                isDownloadDate(modified, cursor.getLong(6)) &&
                preferences.getString("syncedPhoto:$id", null) == checksum) {
                put("downloadDate", modified.toString())
              }
            })
          }
        }
      } ?: throw IOException("Could not read photo library")
    if (includeTrash) {
      for (id in hashCache.all.keys - seen) changed.remove(id)
    }
    changed.apply()
    photoIndex.apply()
    return photos
  }

  @Suppress("DEPRECATION")
  private fun legacyDirectory(path: String): File = File(Environment.getExternalStorageDirectory(), path)

  // MediaStore inserts the row before the file is written, so the two times can differ.
  private fun isDownloadDate(modified: Long, added: Long): Boolean =
    added > 0 && modified in added..(added + 10)

  private fun saveToGallery(path: String, source: File, name: String, suffix: String, type: String?, date: Long?): Uri? {
    val video = type == "VIDEO"
    val extension = name.substringAfterLast('.', "").lowercase()
    val expectedMime = if (video) "video/" else "image/"
    val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)?.takeIf { it.startsWith(expectedMime) }
      ?: if (video) "video/mp4" else "image/jpeg"
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
      val directory = legacyDirectory(path)
      check(directory.isDirectory || directory.mkdirs())
      val names = galleryNames(path)
      val candidate = availableName(name, suffix, names)
      names.add(candidate.lowercase())
      val destination = File(directory, candidate)
      val temp = File.createTempFile(".immich-", ".part", directory)
      var committed = false
      try {
        source.copyTo(temp, overwrite = true)
        date?.let { Files.setLastModifiedTime(temp.toPath(), FileTime.fromMillis(it)) }
        check(!destination.exists() && temp.renameTo(destination))
        MediaScannerConnection.scanFile(context, arrayOf(destination.path), arrayOf(mime), null)
        committed = true
      } finally {
        temp.delete()
        if (!committed) names.remove(candidate.lowercase())
      }
      return null
    }

    val names = galleryNames(path)
    val candidate = availableName(name, suffix, names)
    names.add(candidate.lowercase())
    val collection = if (video) MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
      else MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    val values = ContentValues().apply {
      put(MediaStore.MediaColumns.DISPLAY_NAME, candidate)
      put(MediaStore.MediaColumns.MIME_TYPE, mime)
      put(MediaStore.MediaColumns.RELATIVE_PATH, path)
      put(MediaStore.MediaColumns.IS_PENDING, 1)
    }
    val uri = try {
      resolver.insert(collection, values) ?: throw IOException("Could not create original")
    } catch (error: Exception) {
      names.remove(candidate.lowercase())
      throw error
    }
    var committed = false
    try {
      val output = resolver.openOutputStream(uri, "w") ?: throw IOException("Could not open original")
      output.use { stream -> source.inputStream().use { it.copyTo(stream, 128 * 1024) } }
      // Publishing triggers a media scan. The scanner uses the file time when embedded
      // capture metadata is missing or needs a timezone, and can overwrite DATE_TAKEN.
      if (date != null) {
        val file = resolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)
          ?.use { if (it.moveToFirst()) it.getString(0)?.let(::File) else null }
          ?: throw IOException("Could not locate pending original")
        Files.setLastModifiedTime(file.toPath(), FileTime.fromMillis(date))
      }
      val publish = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
      check(resolver.update(uri, publish, null, null) == 1)
      committed = true
    } finally {
      if (!committed) {
        runCatching { resolver.delete(uri, null, null) }
        names.remove(candidate.lowercase())
      }
    }
    return uri
  }

  private fun galleryNames(path: String): MutableSet<String> =
    cachedGalleryNames("gallery:$path") {
      if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
        legacyDirectory(path).list().orEmpty().mapTo(mutableSetOf()) { it.lowercase() }
      } else {
        galleryEntries(path).mapTo(mutableSetOf()) { it.name.lowercase() }
      }
    }

  private fun documentNames(parent: Uri): MutableSet<String> =
    cachedGalleryNames("document:$parent") {
      children(parent).mapTo(mutableSetOf()) { it.name.lowercase() }
    }

  private fun cachedGalleryNames(cacheKey: String, load: () -> MutableSet<String>): MutableSet<String> {
    val refreshedAt = android.os.SystemClock.elapsedRealtime()
    val names = galleryNameCache[cacheKey]
    val cachedAt = galleryNameCacheAge[cacheKey]
    if (names != null && cachedAt != null && refreshedAt - cachedAt < GALLERY_NAME_CACHE_TTL_MS) {
      return names
    }
    return load().also { rememberGalleryNames(cacheKey, it, refreshedAt) }
  }

  private fun rememberGalleryNames(cacheKey: String, names: MutableSet<String>, refreshedAt: Long = android.os.SystemClock.elapsedRealtime()) {
    galleryNameCache[cacheKey] = names
    galleryNameCacheAge[cacheKey] = refreshedAt
  }

  private fun availableName(name: String, suffix: String, names: Set<String>): String {
    if (name.lowercase() !in names) return name
    val dot = name.lastIndexOf('.')
    val stem = if (dot > 0) name.substring(0, dot) else name
    val extension = if (dot > 0) name.substring(dot) else ""
    var index = 0
    while (true) {
      val marker = if (index == 0) suffix else "$suffix-$index"
      val candidate = "$stem ($marker)$extension"
      if (candidate.lowercase() !in names) return candidate
      index++
    }
  }

  private fun save(parent: Uri, source: File, name: String, suffix: String) {
    val cacheKey = "document:$parent"
    val names = documentNames(parent)
    val extension = name.substringAfterLast('.', "").lowercase()
    val tempExtension = if (extension.isEmpty()) "" else ".$extension"
    var candidate = availableName(name, suffix, names)
    val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
      ?: "application/octet-stream"
    // The system downloads provider derives the extension from MIME type for known types.
    // Creating with that MIME type keeps the file type correct after the final rename.
    val created = DocumentsContract.createDocument(resolver, parent, mime, ".immich-album-${UUID.randomUUID()}-part$tempExtension")
      ?: throw IOException("Could not create temporary file")
    var committed = false
    try {
      val output = resolver.openOutputStream(created, "w") ?: throw IOException("Could not open original file")
      output.use { stream -> source.inputStream().use { it.copyTo(stream, 128 * 1024) } }
      var renamed = DocumentsContract.renameDocument(resolver, created, candidate)
      if (renamed == null) {
        names.addAll(children(parent).map { it.name.lowercase() })
        rememberGalleryNames(cacheKey, names)
        candidate = availableName(name, suffix, names)
        renamed = DocumentsContract.renameDocument(resolver, created, candidate)
      }
      if (renamed == null) {
        throw IOException("Could not finish saving original")
      }
      names.add(candidate.lowercase())
      committed = true
    } finally {
      if (!committed) runCatching { DocumentsContract.deleteDocument(resolver, created) }
    }
  }

  companion object {
    private val io = Executors.newSingleThreadExecutor()
    private val syncMutex = Any()
    private var syncOwner: String? = null
    private var syncOwnerIsBackground = false
    private var syncStarted = 0L

    internal fun releaseBackgroundSync(): Boolean = synchronized(syncMutex) {
      if (!syncOwnerIsBackground) {
        false
      } else {
        syncOwner = null
        syncOwnerIsBackground = false
        syncStarted = 0L
        true
      }
    }
    private const val GALLERY_NAME_CACHE_TTL_MS = 30_000L
    private const val REQUEST = 48321
    private const val WRITE_REQUEST = 48322
    private const val DOWNLOAD_TREE = "downloadLocation.tree"
    private const val DOWNLOAD_NAME = "downloadLocation.name"
    private const val ACCESS_FLAGS = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    private val temporaryName = Regex("^\\.immich-album-[0-9a-f-]{36}-part(?:\\..+)?$")
  }
}
