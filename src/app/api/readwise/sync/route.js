/**
 * Readwise 同步 API 路由
 * POST: 触发全量或增量同步
 */

import { NextResponse } from 'next/server';
import { getServerReadwiseClient } from '@/lib/readwise';
import { upsertDocuments, upsertTags, upsertHighlights, updateHighlightNote, convertReadwiseDocToHighlight, setSyncState, getSyncState, clearAllData, findDocumentIdBySourceUrl, findDocumentIdByTitle, getHighlight, getCachedDocument } from '@/lib/db';

let isSyncRunning = false;

export async function POST(request) {
  try {
    if (isSyncRunning) {
      return NextResponse.json({
        success: true,
        status: 'already_syncing'
      });
    }

    const body = await request.json().catch(() => ({}));
    const fullSync = body.full === true;

    const client = getServerReadwiseClient();

    // 验证 Token
    const valid = await client.validateToken();
    if (!valid) {
      return NextResponse.json(
        { error: 'Readwise API Token 无效' },
        { status: 401 }
      );
    }

    if (isSyncRunning) {
      return NextResponse.json({
        success: true,
        status: 'already_syncing'
      });
    }

    isSyncRunning = true;

    // 重置状态
    setSyncState('sync_status', 'syncing');
    setSyncState('sync_error', '');
    setSyncState('sync_cancel_requested', 'false');
    setSyncState('sync_progress', JSON.stringify({ phase: 'starting', fetched: 0, total: 0 }));

    // 启动后台任务 (不 await)
    runSync(client, fullSync).catch(err => {
      console.error('后台同步异常:', err);
    });

    return NextResponse.json({
      success: true,
      status: 'started'
    });
  } catch (error) {
    isSyncRunning = false;
    console.error('启动同步错误:', error);
    return NextResponse.json(
      { error: error.message || '同步启动失败' },
      { status: 500 }
    );
  }
}

async function runSync(client, fullSync) {
  try {
    if (fullSync) {
      clearAllData();
    }
    
    // 在阶段 1 开始前记录本次同步起始时间，避免拉取过程中产生的新变更被漏掉
    const syncStartedAt = new Date().toISOString();

    // 统一使用全局游标，多设备增量同步绝不限制特定 location，保证跨目录归档/移动变动能全量同步
    const stateKey = 'lastDocumentSync';
    const rawLastSyncedAt = fullSync ? null : getSyncState(stateKey);
    
    // 给 updatedAfter 增加 60 秒的安全缓冲区，防多设备间系统时钟偏差或服务器时间不一致
    let lastSyncedAt = null;
    if (rawLastSyncedAt) {
      const d = new Date(rawLastSyncedAt);
      d.setSeconds(d.getSeconds() - 60);
      lastSyncedAt = d.toISOString();
    }

    // 定义检查取消的函数
    const checkCancel = () => {
      return getSyncState('sync_cancel_requested') === 'true';
    };

    // 阶段 1: 获取 V3 文档（不限制 location，拉取所有目录变更）
    setSyncState('sync_progress', JSON.stringify({ phase: 'documents', fetched: 0, total: 0 }));
    
    let localHighlightsCount = 0;
    
    const { fetchedCount: totalFetchedDocs, totalCount: remoteDocCount } = await client.fetchAllDocuments(
      { updatedAfter: lastSyncedAt },
      (progress) => {
        setSyncState('sync_progress', JSON.stringify({ phase: 'documents', fetched: progress.fetched, total: progress.total }));
      },
      checkCancel,
      async (batchResults) => {
        // 批处理逻辑
        const regularDocs = [];
        const highlightDocs = [];
        const noteDocs = [];

        for (const doc of batchResults) {
          if (doc.content) {
            doc.html_content = doc.content;
          }
          if (doc.category === 'highlight') {
            highlightDocs.push(doc);
          } else if (doc.category === 'note') {
            noteDocs.push(doc);
          } else {
            regularDocs.push(doc);
          }
        }

        if (regularDocs.length > 0) upsertDocuments(regularDocs);
        
        if (highlightDocs.length > 0) {
          const highlights = highlightDocs.map(convertReadwiseDocToHighlight);
          upsertHighlights(highlights);
          localHighlightsCount += highlightDocs.length;
        }

        // Readwise V3 中 category === 'note' 的 parent_id 指向对应 highlight 的 ID
        if (noteDocs.length > 0) {
          for (const noteDoc of noteDocs) {
            if (noteDoc.parent_id) {
              const noteText = (typeof noteDoc.content === 'string' ? noteDoc.content : noteDoc.content?.text) || noteDoc.notes || noteDoc.summary || '';
              if (noteText) {
                updateHighlightNote(noteDoc.parent_id, noteText);
              }
            }
          }
        }
      }
    );

    if (checkCancel()) throw new Error('Sync cancelled by user');

    // 阶段 2: 从 V2 Export API 拉取高亮
    const v2StateKey = 'lastV2HighlightSync';
    const rawLastV2SyncedAt = fullSync ? null : getSyncState(v2StateKey);
    let lastV2SyncedAt = null;
    if (rawLastV2SyncedAt) {
      const d = new Date(rawLastV2SyncedAt);
      d.setSeconds(d.getSeconds() - 60);
      lastV2SyncedAt = d.toISOString();
    }

    setSyncState('sync_progress', JSON.stringify({ phase: 'highlights', fetched: 0, total: 0 }));
    
    let v2HighlightsCount = 0;
    let v2SyncSucceeded = false;
    try {
      await client.fetchAllV2Highlights(
        { updatedAfter: lastV2SyncedAt },
        (progress) => {
          setSyncState('sync_progress', JSON.stringify({ phase: 'highlights', fetched: progress.fetched, total: progress.total }));
        },
        checkCancel,
        async (batchItems) => {
          for (const item of batchItems) {
            let documentId = findDocumentIdBySourceUrl(item.source_url);
            if (!documentId) {
              documentId = findDocumentIdByTitle(item.title);
            }
            if (!documentId) {
              // 针对 Kindle 书籍 / 播客等无对应 V3 URL 的条目，自动创建虚拟书籍文档以保留全部高亮
              const virtualBookId = `rw_book_${item.book_id}`;
              upsertDocuments([{
                id: virtualBookId,
                title: item.title || 'Readwise 摘录',
                author: item.author || null,
                category: 'book',
                location: 'archive',
                source_url: item.source_url || null,
                image_url: item.cover_image_url || null,
                created_at: item.highlights?.[0]?.created_at || syncStartedAt,
                updated_at: syncStartedAt,
              }]);
              documentId = virtualBookId;
            }

            const highlightsToInsert = item.highlights.map(h => {
              let finalDocId = documentId;
              const existingHl = getHighlight(h.id);
              if (existingHl?.document_id) {
                const existingDoc = getCachedDocument(existingHl.document_id);
                if (existingDoc && existingDoc.location !== 'trash') {
                  finalDocId = existingHl.document_id;
                }
              }
              return {
                ...h,
                document_id: finalDocId,
                location_start: h.location,
                location_end: null,
                readwise_highlight_id: h.readwise_highlight_id,
              };
            });

            if (highlightsToInsert.length > 0) {
              upsertHighlights(highlightsToInsert);
              v2HighlightsCount += highlightsToInsert.length;
            }
          }
        }
      );
      v2SyncSucceeded = true;
    } catch (v2Err) {
      if (v2Err.message === 'Sync cancelled by user') throw v2Err;
      console.warn('V2 高亮同步失败 (保留原游标以便下次重试):', v2Err.message);
    }

    localHighlightsCount += v2HighlightsCount;

    if (checkCancel()) throw new Error('Sync cancelled by user');

    // 阶段 3: 同步标签
    setSyncState('sync_progress', JSON.stringify({ phase: 'tags', fetched: 0, total: 0 }));
    await client.fetchAllTags(
      (progress) => {
        setSyncState('sync_progress', JSON.stringify({ phase: 'tags', fetched: progress.fetched, total: progress.total }));
      },
      checkCancel,
      async (batchTags) => {
        if (batchTags.length > 0) {
          upsertTags(batchTags);
        }
      }
    );

    // 成功后使用阶段 1 开始前记录的 syncStartedAt 更新游标；V2 失败则不推进 lastV2HighlightSync
    setSyncState('lastDocumentSync', syncStartedAt);
    if (v2SyncSucceeded) {
      setSyncState('lastV2HighlightSync', syncStartedAt);
    }
    
    // 更新云端总数记录
    if (fullSync) {
      setSyncState('remote_doc_count', remoteDocCount.toString());
    }

    setSyncState('sync_status', 'idle');
    setSyncState('sync_error', '');
    setSyncState('sync_progress', JSON.stringify({ phase: 'done', fetched: totalFetchedDocs, total: remoteDocCount, highlights: localHighlightsCount }));
  } catch (err) {
    console.error('同步过程错误:', err);
    if (err.message === 'Sync cancelled by user') {
      setSyncState('sync_status', 'canceled');
    } else {
      setSyncState('sync_status', 'error');
      setSyncState('sync_error', err.message);
    }
  } finally {
    isSyncRunning = false;
  }
}

