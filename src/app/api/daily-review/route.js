import { NextResponse } from 'next/server';
import { getServerReadwiseClient } from '@/lib/readwise';
import { getReviewStatsData, recordReviewAction, getFallbackDailyReviewHighlights, getSetting } from '@/lib/db';

/**
 * GET /api/daily-review
 * 获取今日每日回顾高亮卡片与打卡统计
 */
export async function GET() {
  try {
    const statsData = getReviewStatsData();
    let userTarget = getSetting('daily_review_target') || 'auto';
    let highlights = [];

    // 1. 尝试从 Readwise 官方 API 获取 Daily Review 推荐
    try {
      const client = getServerReadwiseClient();
      const readwiseData = await client.getDailyReview();
      const items = readwiseData?.highlights || readwiseData?.review_items || readwiseData?.results;

      if (Array.isArray(items) && items.length > 0) {
        highlights = items.map(item => {
          const hl = item.highlight || item;
          const rawTags = hl.tags || item.tags;
          return {
            id: String(hl.id || item.id),
            text: hl.text || '',
            note: hl.note || '',
            color: hl.color || 'yellow',
            title: item.title || item.book_title || hl.title || 'Readwise Review',
            author: item.author || item.book_author || hl.author || '',
            source_url: item.source_url || item.url || hl.source_url || hl.url || '',
            image_url: item.image_url || item.cover_image_url || hl.image_url || '',
            category: item.category || item.source_type || 'article',
            tags: rawTags
              ? (Array.isArray(rawTags) ? rawTags.map(t => t?.name || t).filter(Boolean) : Object.keys(rawTags))
              : [],
          };
        });
      }
    } catch (apiErr) {
      console.warn('[DailyReview API] 调取 Readwise 官方 Review 接口失败，使用本地数据库智能抽样备用:', apiErr.message);
    }

    // 2. 如果官方 API 未返回或未配置 Token，从本地数据库智能抽取指定数量 (默认 15 条)
    const targetLimit = userTarget === 'auto' ? 15 : (parseInt(userTarget, 10) || 15);
    if (!highlights || highlights.length === 0) {
      highlights = getFallbackDailyReviewHighlights(targetLimit);
    }

    // 3. 动态将 statsData.targetCount 与实际回顾条数完全对齐 (优先使用配置的目标数 15)
    statsData.targetCount = targetLimit;

    return NextResponse.json({
      success: true,
      highlights,
      stats: statsData,
    });
  } catch (error) {
    console.error('[DailyReview GET] 异常:', error);
    return NextResponse.json(
      { error: error.message || '获取每日回顾失败' },
      { status: 500 }
    );
  }
}

/**
 * POST /api/daily-review
 * 提交单条回顾操作 (reviewed / favorite / discard)
 */
export async function POST(request) {
  try {
    const body = await request.json();
    const { highlightId, action, reviewDate, targetCount } = body;

    if (!highlightId) {
      return NextResponse.json({ error: '缺少 highlightId' }, { status: 400 });
    }

    const todayDate = reviewDate || new Date().toISOString().split('T')[0];
    const act = action || 'reviewed';
    const normalizedHighlightId = String(highlightId).trim();

    // 1. 记录到本地数据库并更新打卡与 Streak
    // （注：Readwise 公开 API v2 仅提供只读 GET /api/v2/review/，不存在 /review/action/ 与 /review/complete/ 写端点，故不发起无效 404 请求）
    const statResult = recordReviewAction(todayDate, normalizedHighlightId, act, targetCount);

    return NextResponse.json({
      success: true,
      syncedToReadwise: false,
      statResult,
    });
  } catch (error) {
    console.error('[DailyReview POST] 异常:', error);
    return NextResponse.json(
      { error: error.message || '提交回顾操作失败' },
      { status: 500 }
    );
  }
}
