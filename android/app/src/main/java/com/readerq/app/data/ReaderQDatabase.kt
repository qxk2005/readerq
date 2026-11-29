package com.readerq.app.data

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

@Database(
    entities = [DocumentEntity::class, HighlightEntity::class, SettingEntity::class],
    version = 4,
    exportSchema = false
)
abstract class ReaderQDatabase : RoomDatabase() {

    abstract fun documentDao(): DocumentDao
    abstract fun highlightDao(): HighlightDao
    abstract fun settingDao(): SettingDao

    companion object {
        @Volatile
        private var INSTANCE: ReaderQDatabase? = null

        val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                try {
                    db.execSQL("ALTER TABLE highlights ADD COLUMN created_at TEXT")
                } catch (_: Exception) {
                    // 字段可能已存在，安全忽略
                }
            }
        }

        val MIGRATION_2_3 = object : Migration(2, 3) {
            override fun migrate(db: SupportSQLiteDatabase) {
                try {
                    db.execSQL("ALTER TABLE highlights ADD COLUMN document_title TEXT")
                } catch (_: Exception) {}
                try {
                    db.execSQL("ALTER TABLE highlights ADD COLUMN author TEXT")
                } catch (_: Exception) {}
            }
        }

        val MIGRATION_3_4 = object : Migration(3, 4) {
            override fun migrate(db: SupportSQLiteDatabase) {
                try {
                    db.execSQL("ALTER TABLE documents ADD COLUMN blog_content TEXT")
                } catch (_: Exception) {
                    // 表可能已经包含 blog_content 字段，忽略异常
                }
            }
        }

        private fun ensureIndexes(db: SupportSQLiteDatabase) {
            val indexStatements = listOf(
                "CREATE INDEX IF NOT EXISTS idx_documents_location ON documents(location)",
                "CREATE INDEX IF NOT EXISTS idx_documents_created_at ON documents(created_at DESC)",
                "CREATE INDEX IF NOT EXISTS idx_documents_updated_at ON documents(updated_at DESC)",
                "CREATE INDEX IF NOT EXISTS idx_documents_source_url ON documents(source_url)",
                "CREATE INDEX IF NOT EXISTS idx_documents_url ON documents(url)",
                "CREATE INDEX IF NOT EXISTS idx_documents_title ON documents(title)",
                "CREATE INDEX IF NOT EXISTS idx_highlights_document_id ON highlights(document_id)",
                "CREATE INDEX IF NOT EXISTS idx_highlights_readwise_highlight_id ON highlights(readwise_highlight_id)",
                "CREATE INDEX IF NOT EXISTS idx_highlights_created_at ON highlights(created_at DESC)"
            )
            for (sql in indexStatements) {
                try {
                    db.execSQL(sql)
                } catch (_: Exception) {}
            }
        }

        fun getDatabase(context: Context): ReaderQDatabase {
            return INSTANCE ?: synchronized(this) {
                val instance = Room.databaseBuilder(
                    context.applicationContext,
                    ReaderQDatabase::class.java,
                    "readerq_database"
                )
                .addMigrations(MIGRATION_1_2, MIGRATION_2_3, MIGRATION_3_4)
                .fallbackToDestructiveMigrationOnDowngrade()
                .addCallback(object : RoomDatabase.Callback() {
                    override fun onCreate(db: SupportSQLiteDatabase) {
                        super.onCreate(db)
                        ensureIndexes(db)
                    }

                    override fun onOpen(db: SupportSQLiteDatabase) {
                        super.onOpen(db)
                        ensureIndexes(db)
                    }
                })
                .build()
                INSTANCE = instance
                instance
            }
        }
    }
}
