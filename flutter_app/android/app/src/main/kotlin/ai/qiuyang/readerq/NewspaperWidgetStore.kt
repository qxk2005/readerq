package ai.qiuyang.readerq

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.security.MessageDigest

data class NewspaperWidgetItem(
    val id: String,
    val title: String,
    val author: String?,
    val siteName: String?,
    val sourceUrl: String?,
    val imageUrl: String?,
    val readingTime: String?,
    val wordCount: Int?,
    val readingProgress: Double,
    val location: String?,
    val category: String?,
    val highlightsCount: Int,
    val publishedAt: String?,
    val summary: String?,
) {
    val sourceLabel: String
        get() {
            if (!siteName.isNullOrBlank()) {
                val cleaned = cleanSourceName(siteName)
                if (cleaned.isNotEmpty()) return cleaned
            }
            if (!sourceUrl.isNullOrBlank()) {
                try {
                    val host = URI(sourceUrl).host
                    if (!host.isNullOrBlank()) {
                        val cleanedHost = host.removePrefix("www.").removePrefix("m.")
                        if (cleanedHost.equals("twitter.com", ignoreCase = true) ||
                            cleanedHost.equals("x.com", ignoreCase = true)
                        ) {
                            return "X"
                        }
                        return cleanedHost
                    }
                } catch (_: Exception) {
                }
            }
            if (!author.isNullOrBlank()) return cleanSourceName(author)
            return "ReaderQ"
        }

    val compactSourceLabel: String
        get() {
            val base = sourceLabel
            return when {
                base.equals("twitter.com", ignoreCase = true) ||
                    base.equals("x.com", ignoreCase = true) -> "X"
                base.equals("Standard Ebooks", ignoreCase = true) -> "Std Ebooks"
                base.equals("The New Yorker", ignoreCase = true) -> "New Yorker"
                else -> base
            }
        }

    private fun cleanSourceName(raw: String): String {
        var s = raw.trim()
        // Strip parenthetical qualifiers such as "X (formerly Twitter)" or "站点（中文）"
        val enParen = s.indexOf(" (")
        if (enParen > 0) s = s.substring(0, enParen).trim()
        val cnParen = s.indexOf("（")
        if (cnParen > 0) s = s.substring(0, cnParen).trim()
        if (s.equals("Twitter", ignoreCase = true) ||
            s.equals("X / Twitter", ignoreCase = true) ||
            s.equals("X (formerly Twitter)", ignoreCase = true)
        ) {
            return "X"
        }
        if (s.startsWith("www.", ignoreCase = true)) {
            s = s.substring(4)
        }
        return s
    }

    val progressPercent: Int
        get() = (readingProgress.coerceIn(0.0, 1.0) * 100.0).toInt()

    val isReading: Boolean
        get() = highlightsCount > 0 || readingProgress >= 0.02

    val cleanSummarySnippet: String?
        get() {
            val raw = summary
                ?.replace("\r\n", " ")
                ?.replace("\n", " ")
                ?.replace("\r", " ")
                ?.replace(Regex("\\s+"), " ")
                ?.trim()
                ?: return null
            return if (raw.length < 6) null else raw
        }

    val editorialByline: String
        get() {
            val parts = mutableListOf<String>()
            val a = author?.trim().orEmpty()
            val s = compactSourceLabel
            if (a.isNotEmpty() && !a.equals(s, ignoreCase = true) && !a.equals("ReaderQ", ignoreCase = true)) {
                parts.add(a)
            }
            if (s.isNotEmpty()) {
                parts.add(s)
            }
            val rt = readingTime?.trim().orEmpty()
            if (rt.isNotEmpty()) {
                parts.add(rt)
            }
            return if (parts.isEmpty()) "ReaderQ" else parts.joinToString(" · ")
        }
}

data class NewspaperSnapshot(
    val generatedAtEpoch: Long,
    val theme: String,
    val readwiseToken: String?,
    val inProgressCount: Int,
    val inboxCount: Int,
    val readingItems: List<NewspaperWidgetItem>,
    val latestItems: List<NewspaperWidgetItem>,
) {
    val leadItem: NewspaperWidgetItem?
        get() = readingItems.firstOrNull() ?: latestItems.firstOrNull()
}

/**
 * Shared snapshot persistence, thumbnail downsampling cache, and silent Readwise V3 refresher
 * backing the "读客日报 · ReaderQ" Android AppWidget.
 */
object NewspaperWidgetStore {
    private const val PREFS_NAME = "readerq_newspaper_widget"
    private const val KEY_SNAPSHOT_JSON = "snapshot_v1"
    private const val KEY_LAST_REFRESH_EPOCH = "last_refresh_epoch"

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun saveSnapshotJson(context: Context, jsonStr: String) {
        prefs(context).edit()
            .putString(KEY_SNAPSHOT_JSON, jsonStr)
            .putLong(KEY_LAST_REFRESH_EPOCH, System.currentTimeMillis() / 1000L)
            .apply()
    }

    fun readSnapshot(context: Context): NewspaperSnapshot? {
        val raw = prefs(context).getString(KEY_SNAPSHOT_JSON, null) ?: return null
        return try {
            parseSnapshot(JSONObject(raw))
        } catch (_: Exception) {
            null
        }
    }

    fun readSnapshotArticle(context: Context, docId: String): Map<String, Any>? {
        val raw = prefs(context).getString(KEY_SNAPSHOT_JSON, null) ?: return null
        return try {
            val root = JSONObject(raw)
            val reading = root.optJSONArray("reading_items") ?: JSONArray()
            val latest = root.optJSONArray("latest_items") ?: JSONArray()
            findInArray(reading, docId) ?: findInArray(latest, docId)
        } catch (_: Exception) {
            null
        }
    }

    private fun findInArray(arr: JSONArray, docId: String): Map<String, Any>? {
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            if (obj.optString("id") == docId) {
                return jsonObjectToMap(obj)
            }
        }
        return null
    }

    private fun jsonObjectToMap(obj: JSONObject): Map<String, Any> {
        val out = mutableMapOf<String, Any>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val value = obj.opt(key)
            if (value != null && value !== JSONObject.NULL) {
                out[key] = value
            }
        }
        return out
    }

    private fun parseSnapshot(root: JSONObject): NewspaperSnapshot {
        val token = root.optString("readwise_token").takeIf { it.isNotBlank() && it != "null" }
        return NewspaperSnapshot(
            generatedAtEpoch = root.optLong("generated_at_epoch", System.currentTimeMillis() / 1000L),
            theme = root.optString("theme", "system"),
            readwiseToken = token,
            inProgressCount = root.optInt("in_progress_count", 0),
            inboxCount = root.optInt("inbox_count", 0),
            readingItems = parseItemList(root.optJSONArray("reading_items")),
            latestItems = parseItemList(root.optJSONArray("latest_items")),
        )
    }

    private fun parseItemList(arr: JSONArray?): List<NewspaperWidgetItem> {
        if (arr == null) return emptyList()
        val list = mutableListOf<NewspaperWidgetItem>()
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            val id = obj.optString("id")
            val title = obj.optString("title")
            if (id.isBlank() || title.isBlank()) continue
            list.add(
                NewspaperWidgetItem(
                    id = id,
                    title = title,
                    author = optNonNullString(obj, "author"),
                    siteName = optNonNullString(obj, "site_name"),
                    sourceUrl = optNonNullString(obj, "source_url"),
                    imageUrl = optNonNullString(obj, "image_url"),
                    readingTime = optNonNullString(obj, "reading_time"),
                    wordCount = if (obj.has("word_count") && !obj.isNull("word_count")) obj.optInt("word_count") else null,
                    readingProgress = obj.optDouble("reading_progress", 0.0),
                    location = optNonNullString(obj, "location"),
                    category = optNonNullString(obj, "category"),
                    highlightsCount = obj.optInt("highlights_count", 0),
                    publishedAt = optNonNullString(obj, "published_at"),
                    summary = optNonNullString(obj, "summary"),
                )
            )
        }
        return list
    }

    private fun optNonNullString(obj: JSONObject, key: String): String? {
        if (!obj.has(key) || obj.isNull(key)) return null
        val v = obj.optString(key).trim()
        return if (v.isEmpty() || v.equals("null", ignoreCase = true)) null else v
    }

    private fun cacheDir(context: Context): File {
        val dir = File(context.applicationContext.filesDir, "widget_cache")
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    private fun thumbnailFile(context: Context, imageUrl: String): File {
        val digest = MessageDigest.getInstance("SHA-256").digest(imageUrl.toByteArray())
        val hex = digest.take(8).joinToString("") { "%02x".format(it) }
        return File(cacheDir(context), "lead_$hex.jpg")
    }

    fun loadCachedThumbnail(context: Context, imageUrl: String?): Bitmap? {
        if (imageUrl.isNullOrBlank()) return null
        val file = thumbnailFile(context, imageUrl)
        if (!file.exists() || file.length() == 0L) return null
        return decodeSampledBitmap(file, 420, 280)
    }

    fun loadRoundedCachedThumbnail(
        context: Context,
        imageUrl: String?,
        cornerRadiusDp: Float = 10f,
    ): Bitmap? {
        val raw = loadCachedThumbnail(context, imageUrl) ?: return null
        return try {
            val w = raw.width
            val h = raw.height
            if (w <= 0 || h <= 0) return raw
            val density = context.resources.displayMetrics.density
            val maxRadius = (minOf(w, h) / 4f).coerceAtLeast(1f)
            val radiusPx = (cornerRadiusDp * density).coerceIn(1f, maxRadius)
            val output = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(output)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                shader = BitmapShader(raw, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
            }
            canvas.drawRoundRect(RectF(0f, 0f, w.toFloat(), h.toFloat()), radiusPx, radiusPx, paint)
            output
        } catch (_: Throwable) {
            raw
        }
    }

    fun downloadThumbnailIfNeeded(context: Context, imageUrl: String?): Boolean {
        if (imageUrl.isNullOrBlank()) return false
        if (!imageUrl.startsWith("http://") && !imageUrl.startsWith("https://")) return false
        val target = thumbnailFile(context, imageUrl)
        if (target.exists() && target.length() > 1024L) return true
        return try {
            val conn = (URL(imageUrl).openConnection() as HttpURLConnection).apply {
                connectTimeout = 8000
                readTimeout = 10000
                instanceFollowRedirects = true
                setRequestProperty(
                    "User-Agent",
                    "Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36",
                )
                setRequestProperty("Accept", "image/*,*/*;q=0.8")
            }
            conn.connect()
            if (conn.responseCode !in 200..299) {
                conn.disconnect()
                return false
            }
            val bytes = conn.inputStream.use { it.readBytes() }
            conn.disconnect()
            val bmp = decodeSampledBitmapBytes(bytes, 420, 280) ?: return false
            target.outputStream().use { out ->
                bmp.compress(Bitmap.CompressFormat.JPEG, 82, out)
            }
            pruneOldThumbnails(context, keepName = target.name)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun pruneOldThumbnails(context: Context, keepName: String) {
        try {
            val files = cacheDir(context).listFiles() ?: return
            for (f in files) {
                if (f.name != keepName && f.name.startsWith("lead_")) {
                    f.delete()
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun decodeSampledBitmap(file: File, reqWidth: Int, reqHeight: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        val opts = BitmapFactory.Options().apply {
            inSampleSize = calculateInSampleSize(bounds, reqWidth, reqHeight)
        }
        return BitmapFactory.decodeFile(file.absolutePath, opts)
    }

    private fun decodeSampledBitmapBytes(bytes: ByteArray, reqWidth: Int, reqHeight: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val opts = BitmapFactory.Options().apply {
            inSampleSize = calculateInSampleSize(bounds, reqWidth, reqHeight)
        }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
    }

    private fun calculateInSampleSize(bounds: BitmapFactory.Options, reqWidth: Int, reqHeight: Int): Int {
        var inSampleSize = 1
        while (bounds.outHeight / inSampleSize > reqHeight || bounds.outWidth / inSampleSize > reqWidth) {
            inSampleSize *= 2
        }
        return inSampleSize
    }

    /**
     * Performs a lightweight background refresh from Readwise V3 API using the token synced
     * into the local snapshot. Merges freshly fetched curated items while preserving existing
     * `reading_items` from the main app. Never logs the token.
     */
    fun fetchFreshReadwiseSnapshotIfPossible(context: Context): Boolean {
        val existingRaw = prefs(context).getString(KEY_SNAPSHOT_JSON, null) ?: return false
        val root = try {
            JSONObject(existingRaw)
        } catch (_: Exception) {
            return false
        }
        val token = root.optString("readwise_token").trim()
        if (token.isEmpty() || token.equals("null", ignoreCase = true)) {
            return false
        }

        var conn: HttpURLConnection? = null
        return try {
            conn = (URL("https://readwise.io/api/v3/list/?page_size=24").openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 10000
                readTimeout = 15000
                setRequestProperty("Authorization", "Token $token")
                setRequestProperty("Accept", "application/json")
            }
            conn.connect()
            if (conn.responseCode !in 200..299) return false

            val body = conn.inputStream.bufferedReader().use { it.readText() }
            val apiJson = JSONObject(body)
            val results = apiJson.optJSONArray("results") ?: return false

            val readingIds = mutableSetOf<String>()
            val existingReading = root.optJSONArray("reading_items") ?: JSONArray()
            for (i in 0 until existingReading.length()) {
                val id = existingReading.optJSONObject(i)?.optString("id").orEmpty()
                if (id.isNotBlank()) readingIds.add(id)
            }

            val sourceCounts = mutableMapOf<String, Int>()
            val mergedLatest = JSONArray()
            for (i in 0 until results.length()) {
                val d = results.optJSONObject(i) ?: continue
                val parentId = optNonNullString(d, "parent_id")
                if (parentId != null) continue
                val location = optNonNullString(d, "location") ?: "new"
                if (location == "trash" || location == "archive") continue
                val id = optNonNullString(d, "id") ?: continue
                val title = optNonNullString(d, "title") ?: continue
                if (readingIds.contains(id)) continue

                val site = optNonNullString(d, "site_name")
                val sourceUrl = optNonNullString(d, "source_url") ?: optNonNullString(d, "url")
                val bucket = (site ?: sourceUrl ?: id).lowercase()
                val used = sourceCounts[bucket] ?: 0
                if (used >= 2) continue
                sourceCounts[bucket] = used + 1

                val item = JSONObject().apply {
                    put("id", id)
                    put("title", title)
                    put("author", optNonNullString(d, "author"))
                    put("site_name", site)
                    put("source_url", sourceUrl)
                    put("image_url", optNonNullString(d, "image_url"))
                    put("reading_time", optNonNullString(d, "reading_time"))
                    if (d.has("word_count") && !d.isNull("word_count")) {
                        put("word_count", d.optInt("word_count"))
                    }
                    put("reading_progress", d.optDouble("reading_progress", 0.0))
                    put("location", location)
                    put("category", optNonNullString(d, "category") ?: "article")
                    put("highlights_count", d.optInt("highlights_count", 0))
                    put("published_at", optNonNullString(d, "published_date") ?: optNonNullString(d, "created_at"))
                    val rawSummary = optNonNullString(d, "summary")
                    put("summary", rawSummary?.take(140))
                }
                mergedLatest.put(item)
                if (mergedLatest.length() >= 12) break
            }

            if (mergedLatest.length() > 0) {
                root.put("latest_items", mergedLatest)
            }
            root.put("generated_at_epoch", System.currentTimeMillis() / 1000L)
            saveSnapshotJson(context, root.toString())

            val leadImg = parseSnapshot(root).leadItem?.imageUrl
            downloadThumbnailIfNeeded(context, leadImg)
            true
        } catch (_: Exception) {
            false
        } finally {
            try {
                conn?.disconnect()
            } catch (_: Exception) {
            }
        }
    }
}
