package com.readerq.app.data

import androidx.room.*
import kotlinx.coroutines.flow.Flow

// Lightweight column projection (excludes html_content & blog_content to avoid CursorWindow overflow)
private const val DOC_LIST_COLUMNS = "id, url, source_url, title, author, source, category, location, site_name, word_count, reading_time, created_at, updated_at, published_date, summary, notes, image_url, reading_progress, NULL AS html_content, NULL AS blog_content, tags_json, synced_at"

@Dao
interface DocumentDao {
    @Query("SELECT $DOC_LIST_COLUMNS FROM documents WHERE location != 'trash' ORDER BY created_at DESC")
    fun getAllDocuments(): Flow<List<DocumentEntity>>

    @Query("SELECT $DOC_LIST_COLUMNS FROM documents")
    suspend fun getAllDocumentsSync(): List<DocumentEntity>

    @Query("SELECT $DOC_LIST_COLUMNS FROM documents WHERE location = :location ORDER BY CASE WHEN :location = 'archive' OR :location = 'trash' THEN coalesce(updated_at, created_at) ELSE created_at END DESC")
    fun getDocumentsByLocation(location: String): Flow<List<DocumentEntity>>

    @Query("SELECT $DOC_LIST_COLUMNS FROM documents WHERE location != 'trash' AND (title LIKE :query OR author LIKE :query OR summary LIKE :query) ORDER BY created_at DESC")
    fun searchAllDocuments(query: String): Flow<List<DocumentEntity>>

    @Query("SELECT $DOC_LIST_COLUMNS FROM documents WHERE location = :location AND (title LIKE :query OR author LIKE :query OR summary LIKE :query) ORDER BY CASE WHEN :location = 'archive' OR :location = 'trash' THEN coalesce(updated_at, created_at) ELSE created_at END DESC")
    fun searchDocumentsByLocation(location: String, query: String): Flow<List<DocumentEntity>>

    @Query("SELECT id FROM documents WHERE location = 'trash'")
    suspend fun getTrashDocumentIds(): List<String>

    @Query("SELECT id FROM documents")
    suspend fun getAllDocumentIdsSync(): List<String>

    @Query("SELECT * FROM documents WHERE id = :id LIMIT 1")
    suspend fun getDocumentById(id: String): DocumentEntity?

    @Query("SELECT $DOC_LIST_COLUMNS FROM documents WHERE id = :id LIMIT 1")
    suspend fun getDocumentMetaById(id: String): DocumentEntity?

    @Query("SELECT reading_progress FROM documents WHERE id = :id LIMIT 1")
    suspend fun getReadingProgressById(id: String): Float?

    @Query("SELECT blog_content FROM documents WHERE id = :id LIMIT 1")
    suspend fun getDocumentBlogContent(id: String): String?

    @Query("SELECT * FROM documents WHERE id = :id LIMIT 1")
    fun getDocumentByIdFlow(id: String): Flow<DocumentEntity?>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertDocument(document: DocumentEntity)

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertDocumentIgnore(document: DocumentEntity): Long

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertAll(documents: List<DocumentEntity>)

    @Query(
        """
        UPDATE documents SET
            url = :url,
            source_url = :sourceUrl,
            title = :title,
            author = :author,
            source = :source,
            category = :category,
            location = :location,
            site_name = :siteName,
            word_count = :wordCount,
            reading_time = :readingTime,
            created_at = :createdAt,
            updated_at = :updatedAt,
            published_date = :publishedDate,
            summary = :summary,
            notes = :notes,
            image_url = :imageUrl,
            reading_progress = MAX(COALESCE(reading_progress, 0.0), :readingProgress),
            html_content = COALESCE(:htmlContent, html_content),
            blog_content = COALESCE(:blogContent, blog_content),
            tags_json = :tagsJson,
            synced_at = :syncedAt
        WHERE id = :id
        """
    )
    suspend fun updateSyncedDocumentFields(
        id: String,
        url: String,
        sourceUrl: String?,
        title: String,
        author: String?,
        source: String?,
        category: String?,
        location: String,
        siteName: String?,
        wordCount: Int?,
        readingTime: String?,
        createdAt: String?,
        updatedAt: String?,
        publishedDate: String?,
        summary: String?,
        notes: String?,
        imageUrl: String?,
        readingProgress: Float,
        htmlContent: String?,
        blogContent: String?,
        tagsJson: String?,
        syncedAt: String?
    )

    @Transaction
    suspend fun upsertSyncedDocument(document: DocumentEntity) {
        val insertedRowId = insertDocumentIgnore(document)
        if (insertedRowId == -1L) {
            updateSyncedDocumentFields(
                id = document.id,
                url = document.url,
                sourceUrl = document.source_url,
                title = document.title,
                author = document.author,
                source = document.source,
                category = document.category,
                location = document.location,
                siteName = document.site_name,
                wordCount = document.word_count,
                readingTime = document.reading_time,
                createdAt = document.created_at,
                updatedAt = document.updated_at,
                publishedDate = document.published_date,
                summary = document.summary,
                notes = document.notes,
                imageUrl = document.image_url,
                readingProgress = document.reading_progress,
                htmlContent = document.html_content,
                blogContent = document.blog_content,
                tagsJson = document.tags_json,
                syncedAt = document.synced_at
            )
        }
    }

    @Transaction
    suspend fun upsertSyncedDocuments(documents: List<DocumentEntity>) {
        for (doc in documents) {
            upsertSyncedDocument(doc)
        }
    }

    @Query("UPDATE documents SET location = :location, updated_at = :updatedAt WHERE id = :id")
    suspend fun updateDocumentLocation(id: String, location: String, updatedAt: String)

    @Query("UPDATE documents SET notes = :notes, tags_json = :tagsJson, updated_at = :updatedAt WHERE id = :id")
    suspend fun updateDocumentMetadataFields(id: String, notes: String?, tagsJson: String?, updatedAt: String)

    @Query("UPDATE documents SET notes = :notes, updated_at = :updatedAt WHERE id = :id")
    suspend fun updateDocumentNotes(id: String, notes: String?, updatedAt: String)

    @Query("UPDATE documents SET tags_json = :tagsJson WHERE id = :id")
    suspend fun updateDocumentTags(id: String, tagsJson: String?)

    @Query("UPDATE documents SET html_content = :htmlContent WHERE id = :id")
    suspend fun updateDocumentHtmlContent(id: String, htmlContent: String?)

    @Query("UPDATE documents SET blog_content = :blogContent WHERE id = :id")
    suspend fun updateDocumentBlogContent(id: String, blogContent: String?)

    @Query("DELETE FROM documents WHERE id = :id")
    suspend fun deleteDocument(id: String)

    @Query("DELETE FROM documents")
    suspend fun deleteAll()

    @Query("SELECT COUNT(*) FROM documents")
    suspend fun getDocumentCount(): Int

    @Query("SELECT id FROM documents WHERE source_url = :url OR url = :url LIMIT 1")
    suspend fun findDocumentIdBySourceUrl(url: String): String?

    @Query("SELECT id FROM documents WHERE title = :title LIMIT 1")
    suspend fun findDocumentIdByTitle(title: String): String?

    @Query("SELECT $DOC_LIST_COLUMNS FROM documents WHERE id IN (SELECT DISTINCT document_id FROM highlights) ORDER BY updated_at DESC")
    fun getDocumentsWithHighlights(): Flow<List<DocumentEntity>>

    @Query("UPDATE documents SET reading_progress = MAX(COALESCE(reading_progress, 0.0), :progress) WHERE id = :docId")
    suspend fun updateReadingProgress(docId: String, progress: Float)
}

@Dao
interface HighlightDao {
    @Query("SELECT * FROM highlights ORDER BY created_at DESC")
    fun getAllHighlights(): Flow<List<HighlightEntity>>

    @Query("SELECT * FROM highlights ORDER BY created_at DESC")
    suspend fun getAllHighlightsSync(): List<HighlightEntity>

    @Query("SELECT * FROM highlights WHERE document_id = :documentId ORDER BY location ASC")
    fun getHighlightsForDocument(documentId: String): Flow<List<HighlightEntity>>

    @Query("SELECT * FROM highlights WHERE document_id = :documentId")
    suspend fun getHighlightsForDocumentSync(documentId: String): List<HighlightEntity>

    @Query("SELECT * FROM highlights WHERE document_id = :documentId AND trim(text) = :trimmedText LIMIT 1")
    suspend fun findHighlightByDocAndText(documentId: String, trimmedText: String): HighlightEntity?

    @Query("SELECT * FROM highlights WHERE id = :id OR readwise_highlight_id = :id OR id = 'readwise-v2-' || :id OR replace(id, 'readwise-v2-', '') = :id LIMIT 1")
    suspend fun getHighlightById(id: String): HighlightEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertHighlight(highlight: HighlightEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertAll(highlights: List<HighlightEntity>)

    @Query("DELETE FROM highlights WHERE id = :id")
    suspend fun deleteHighlight(id: String)

    @Query("DELETE FROM highlights WHERE document_id = :documentId")
    suspend fun deleteHighlightsForDocument(documentId: String)

    @Query("DELETE FROM highlights")
    suspend fun deleteAll()
}

@Dao
interface SettingDao {
    @Query("SELECT value FROM settings WHERE key = :key LIMIT 1")
    suspend fun getSetting(key: String): String?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun setSetting(setting: SettingEntity)

    @Query("DELETE FROM settings WHERE key = :key")
    suspend fun removeSetting(key: String)
}
