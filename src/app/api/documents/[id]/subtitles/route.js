import { NextResponse } from 'next/server';
import { saveSubtitle, getSubtitle, deleteSubtitle, getCachedDocument, updateDocumentBlog, setSetting } from '@/lib/db';
import { parseSRT, parseBracketedSubtitles, buildSrtFromSegments, mergeSubtitlesSmartly } from '@/lib/subtitleParser';
import { translateSubtitlesToBilingual, convertSubtitlesToBlog } from '@/lib/ai';
import { uploadSubtitleToOss, downloadSubtitleFromOss, deleteSubtitleFromOss, uploadBlogToOss, validateOssConfig, getOssConfig } from '@/lib/oss';

/**
 * 检查 OSS 是否已配置
 */
function isOssAvailable() {
  try {
    const config = getOssConfig();
    return validateOssConfig(config).valid;
  } catch {
    return false;
  }
}

/**
 * 格式化 ISO 日期为人类可读的本地时间
 */
function formatVersionTime(isoStr) {
  if (!isoStr) return null;
  try {
    const d = new Date(isoStr);
    if (isNaN(d.getTime())) return null;
    return d.toISOString();
  } catch {
    return null;
  }
}

/**
 * GET /api/documents/[id]/subtitles
 * 获取指定文档的用户上传字幕
 * 优先从本地数据库获取；如本地无数据且 OSS 已配置，尝试从 OSS 回退获取
 * 使用时间戳对比（而非纯内容对比）判断是否有更新版本
 */
export async function GET(request, { params }) {
  try {
    const { id } = await params;

    // 1. 读取本地数据库的字幕
    const localSubtitle = getSubtitle(id);
    // 本地版本时间：优先 updated_at，回退到 created_at（必须在自愈逻辑调用 saveSubtitle 前初始化）
    const localUpdatedAt = localSubtitle?.updated_at || localSubtitle?.created_at || null;
    let localSegments = [];
    if (localSubtitle) {
      if (localSubtitle.bilingual_json) {
        try {
          const parsed = JSON.parse(localSubtitle.bilingual_json);
          if (Array.isArray(parsed) && parsed.length > 0) {
            // 🎯 自愈校验：如果前 5 项中包含 2 项以上 time 为 0（且 Segment 总数 > 1），说明是先前残留的受损旧缓存
            const zeroCount = parsed.slice(0, 5).filter(s => (s.time || 0) === 0).length;
            if (parsed.length > 1 && zeroCount >= 2) {
              console.warn('[subtitles/route.js] 发现受损的旧 bilingual_json 时间戳，自动清理并从 SRT 重新无损提取');
              localSegments = parseSRT(localSubtitle.srt_content);
              saveSubtitle(id, localSubtitle.srt_content, localSegments, localUpdatedAt);
            } else {
              localSegments = parsed;
            }
          }
        } catch { /* ignore */ }
      }
      if (!localSegments || localSegments.length === 0) {
        localSegments = parseSRT(localSubtitle.srt_content);
      }
    }

    // 2. 如果配置了 OSS，探索云端 OSS 是否包含最新上传/替换的字幕
    if (isOssAvailable()) {
      try {
        const ossResult = await downloadSubtitleFromOss(id);
        if (ossResult.success && ossResult.srtContent) {
          const ossSrt = ossResult.srtContent;
          const ossUpdatedAt = ossResult.lastModified || null;

          if (!localSubtitle) {
            // 本地无数据，云端有：自动同步入库（使用云端时间戳作为 updated_at）
            let segments = [];
            if (ossSrt.trim().startsWith('[')) {
              try { segments = JSON.parse(ossSrt); } catch { /* ignore */ }
            }
            if (!segments || segments.length === 0) {
              segments = parseSRT(ossSrt);
            }
            saveSubtitle(id, ossSrt, segments, ossUpdatedAt);
            return NextResponse.json({
              exists: true,
              subtitles: segments,
              source: 'oss',
              hasNewerVersion: false,
              localUpdatedAt: formatVersionTime(ossUpdatedAt),
              ossUpdatedAt: formatVersionTime(ossUpdatedAt),
            });
          } else {
            // 本地有数据，通过时间戳判断云端是否更新
            // 策略：如果 OSS 有时间戳且 > 本地时间戳 → 有新版本
            //       如果 OSS 无时间戳 → 回退到内容对比
            let hasNewer = false;
            if (ossUpdatedAt && localUpdatedAt) {
              const ossTime = new Date(ossUpdatedAt).getTime();
              const localTime = new Date(localUpdatedAt).getTime();
              // 云端时间比本地晚 2 秒以上才算有新版本（避免时间精度误差）
              hasNewer = ossTime > localTime + 2000;
            } else {
              // 回退：时间戳缺失时用内容对比
              const localHasZh = Array.isArray(localSegments) && localSegments.some(s => s.zh);
              const ossHasZh = ossSrt.includes('"zh"') || ossSrt.includes('zh:');
              hasNewer = (localSubtitle.srt_content || '').trim() !== ossSrt.trim() || (!localHasZh && ossHasZh);
            }

            if (hasNewer) {
              const localHasZh = Array.isArray(localSegments) && localSegments.some(s => s.zh);
              let ossSegments = [];
              if (ossSrt.trim().startsWith('[')) {
                try { ossSegments = JSON.parse(ossSrt); } catch { /* ignore */ }
              }
              if (!ossSegments || ossSegments.length === 0) {
                ossSegments = parseSRT(ossSrt);
              }
              const ossHasZh = Array.isArray(ossSegments) && ossSegments.some(s => s.zh);

              // 自动无缝升轨策略：若本地只有单语字幕而云端包含双语字幕，服务端直接自动落库并返回双语字幕
              if (!localHasZh && ossHasZh) {
                saveSubtitle(id, ossSrt, ossSegments, ossUpdatedAt);
                return NextResponse.json({
                  exists: true,
                  subtitles: ossSegments,
                  source: 'oss',
                  hasNewerVersion: false,
                  localUpdatedAt: formatVersionTime(ossUpdatedAt),
                  ossUpdatedAt: formatVersionTime(ossUpdatedAt),
                });
              }

              return NextResponse.json({
                exists: true,
                subtitles: localSegments,
                createdAt: localSubtitle.created_at,
                source: 'local',
                hasNewerVersion: true,
                newerSrtContent: ossSrt,
                localUpdatedAt: formatVersionTime(localUpdatedAt),
                ossUpdatedAt: formatVersionTime(ossUpdatedAt),
              });
            }
          }
        }
      } catch (ossErr) {
        console.warn('[字幕版本比对] 拉取 OSS 失败:', ossErr.message);
      }
    }

    if (localSubtitle) {
      return NextResponse.json({
        exists: true,
        subtitles: localSegments,
        createdAt: localSubtitle.created_at,
        source: 'local',
        hasNewerVersion: false,
        localUpdatedAt: formatVersionTime(localUpdatedAt),
        ossUpdatedAt: null,
      });
    }

    return NextResponse.json({ exists: false, subtitles: [], hasNewerVersion: false });
  } catch (error) {
    console.error('获取字幕失败:', error);
    return NextResponse.json(
      { error: error.message || '获取字幕失败' },
      { status: 500 }
    );
  }
}

/**
 * POST /api/documents/[id]/subtitles
 * 上传 SRT 字幕文件内容
 * 保存到本地数据库，进行 ≤10s 智能分段合并与 AI 中英文双语翻译，并在 OSS 可用时同步到 OSS 实现跨客户端共享
 * 
 * 支持额外参数：
 * - ossTimestamp: 当从云端切换最新字幕时，传入 OSS 版本时间戳作为 updated_at，
 *   确保本地时间戳 >= 云端时间戳，消除版本差异
 */
export async function POST(request, { params }) {
  try {
    const { id } = await params;

    const contentType = request.headers.get('content-type') || '';

    let srtContent;
    let ossTimestamp = null;

    if (contentType.includes('multipart/form-data')) {
      // 处理文件上传
      const formData = await request.formData();
      const file = formData.get('file');
      if (!file) {
        return NextResponse.json({ error: '没有接收到文件' }, { status: 400 });
      }
      srtContent = await file.text();
    } else {
      // 处理 JSON body
      const body = await request.json();
      srtContent = body.srtContent;
      ossTimestamp = body.ossTimestamp || null;
    }

    if (!srtContent || typeof srtContent !== 'string' || srtContent.trim().length === 0) {
      return NextResponse.json({ error: '字幕内容不能为空' }, { status: 400 });
    }

    // 检测内容格式：JSON 对象数组 vs SRT 原始字幕 vs [m:ss] 时间戳行
    const trimmedContent = srtContent.trim();
    const isJsonBilingual = /^\[\s*\{/.test(trimmedContent);

    let bilingualSegments;

    if (isJsonBilingual) {
      let parsedJson;
      try {
        parsedJson = JSON.parse(trimmedContent);
        if (!Array.isArray(parsedJson) || parsedJson.length === 0) {
          return NextResponse.json({ error: '无法解析双语字幕 JSON 数据' }, { status: 400 });
        }
      } catch (parseErr) {
        return NextResponse.json({ error: '字幕 JSON 格式错误: ' + parseErr.message }, { status: 400 });
      }

      const hasZhInJson = parsedJson.some(s => s.zh && s.zh.trim().length > 0);
      if (hasZhInJson || ossTimestamp) {
        // 来自 OSS 的 JSON 双语结构（切换最新字幕场景）：直接入库保存
        bilingualSegments = parsedJson;
        saveSubtitle(id, srtContent, bilingualSegments, ossTimestamp);
      } else {
        // 单语 JSON 段落：重构标准 SRT 并调用 AI 双语翻译
        const rebuiltSrt = buildSrtFromSegments(parsedJson, false) || srtContent;
        srtContent = rebuiltSrt;
        const mergedSegments = mergeSubtitlesSmartly(parsedJson, 10);
        bilingualSegments = mergedSegments;
        try {
          bilingualSegments = await translateSubtitlesToBilingual(mergedSegments, (_completed, _total, currentSegments) => {
            try {
              saveSubtitle(id, rebuiltSrt, currentSegments, ossTimestamp);
            } catch (_) {}
          });
        } catch (err) {
          console.warn('[字幕双语化] AI 翻译中途部分异常，保留当前已完成双语片段:', err.message);
        }
        saveSubtitle(id, rebuiltSrt, bilingualSegments, ossTimestamp);
      }
    } else {
      // 原始 SRT 格式或 [m:ss] 时间戳格式
      let rawSegments = parseSRT(srtContent);
      let effectiveSrtContent = srtContent;

      if (rawSegments.length === 0) {
        rawSegments = parseBracketedSubtitles(srtContent);
        if (rawSegments.length > 0) {
          const existingSub = getSubtitle(id);
          if (existingSub?.srt_content && existingSub.srt_content.includes('-->')) {
            effectiveSrtContent = existingSub.srt_content;
          } else {
            effectiveSrtContent = buildSrtFromSegments(rawSegments, false) || srtContent;
          }
          srtContent = effectiveSrtContent;
        }
      }

      if (rawSegments.length === 0) {
        return NextResponse.json({ error: '无法解析出有效的字幕内容，请检查文件格式是否正确' }, { status: 400 });
      }

      // 🎯 检测 SRT 是否已经具备中文双语翻译
      const hasZhInSrt = rawSegments.some(s => s.zh && s.zh.trim().length > 0);

      if (hasZhInSrt) {
        // ✅ 来自安卓或云端的已双语 SRT：直接无缝入库保存，极速返回，无需重复调用 AI 翻译
        bilingualSegments = rawSegments;
        saveSubtitle(id, effectiveSrtContent, bilingualSegments, ossTimestamp);
        console.log(`[subtitles/route.js] 极速同步完成：使用已包含双语的 SRT，共 ${bilingualSegments.length} 条记录`);
      } else {
        // 原始单语 SRT：调用 AI 大模型生成中英文双语对照
        const mergedSegments = mergeSubtitlesSmartly(rawSegments, 10);
        bilingualSegments = mergedSegments;
        try {
          bilingualSegments = await translateSubtitlesToBilingual(mergedSegments, (completed, total, currentSegments) => {
            try {
              saveSubtitle(id, effectiveSrtContent, currentSegments, ossTimestamp);
            } catch (_) {}
          });
        } catch (err) {
          console.warn('[字幕双语化] AI 翻译中途部分异常，保留当前已完成双语片段:', err.message);
        }

        // 全自动触发精选博客文章转换
        try {
          const doc = getCachedDocument(id);
          const blogHtml = await convertSubtitlesToBlog(bilingualSegments, doc?.title || '视频精选博客');
          if (blogHtml) {
            updateDocumentBlog(id, blogHtml);
            setSetting(`blog_updated_at_${id}`, new Date().toISOString());
            if (isOssAvailable()) {
              await uploadBlogToOss(id, blogHtml);
            }
          }
        } catch (blogErr) {
          console.warn('[字幕博客自动转换] 转换失败:', blogErr.message);
        }
        
        // 保存到本地数据库
        saveSubtitle(id, effectiveSrtContent, bilingualSegments, ossTimestamp);
      }
    }

    // 同步到 OSS（后台执行，不阻塞响应）
    // 注意：如果是从 OSS 切换过来的，不需要重复上传回 OSS
    let ossSynced = false;
    if (isOssAvailable() && !ossTimestamp) {
      try {
        // 💡 优先将包含中英文双语的 JSON 结构同步保存到 OSS，让 Android / 移动端拉取时能直接获得双语
        const contentToUpload = (Array.isArray(bilingualSegments) && bilingualSegments.some(s => s.zh))
          ? JSON.stringify(bilingualSegments)
          : srtContent;

        const ossResult = await uploadSubtitleToOss(id, contentToUpload);
        ossSynced = ossResult.success;
        if (!ossResult.success) {
          console.warn('[字幕OSS同步] 上传失败:', ossResult.error);
        }
      } catch (err) {
        console.warn('[字幕OSS同步] 上传异常:', err.message);
      }
    }

    return NextResponse.json({
      success: true,
      count: bilingualSegments.length,
      subtitles: bilingualSegments,
      ossSynced,
    });
  } catch (error) {
    console.error('上传字幕失败:', error);
    return NextResponse.json(
      { error: error.message || '上传字幕失败' },
      { status: 500 }
    );
  }
}

/**
 * DELETE /api/documents/[id]/subtitles
 * 删除指定文档的用户上传字幕
 * 同时删除本地数据库和 OSS 上的字幕文件
 */
export async function DELETE(request, { params }) {
  try {
    const { id } = await params;

    // 删除本地数据库记录
    deleteSubtitle(id);

    // 同时删除 OSS 上的文件
    if (isOssAvailable()) {
      try {
        await deleteSubtitleFromOss(id);
      } catch (err) {
        console.warn('[字幕OSS同步] 删除异常:', err.message);
      }
    }

    return NextResponse.json({ success: true });
  } catch (error) {
    console.error('删除字幕失败:', error);
    return NextResponse.json(
      { error: error.message || '删除字幕失败' },
      { status: 500 }
    );
  }
}
