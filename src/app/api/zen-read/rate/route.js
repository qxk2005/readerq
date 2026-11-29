import { NextResponse } from 'next/server';
import { saveZenReadRating, getZenReadExportData, importZenReadData } from '@/lib/db';
import { uploadZenReadProfileToOss, downloadZenReadProfileFromOss } from '@/lib/oss';

export async function POST(request) {
  try {
    const body = await request.json();
    const { documentId, rating, comment = '', feedbackTags = [] } = body;

    if (!documentId) {
      return NextResponse.json({ success: false, error: '缺少 documentId' }, { status: 400 });
    }

    // 1. 本地保存打分记录
    const result = saveZenReadRating({
      documentId,
      rating: rating || 5, // 1~5 星或 5(赞) / 1(踩)
      comment,
      feedbackTags
    });

    // 2. 异步先拉取合并云端偏好再导出上传至阿里云 OSS，防止多设备覆盖
    (async () => {
      try {
        const pullRes = await downloadZenReadProfileFromOss();
        if (pullRes.success && pullRes.data) {
          importZenReadData(pullRes.data);
        }
        const exportData = getZenReadExportData();
        await uploadZenReadProfileToOss(exportData);
      } catch (err) {
        console.warn('禅阅读评价后台同步 OSS 异常 (无碍本地操作):', err.message);
      }
    })();

    return NextResponse.json({
      success: true,
      message: '评分与评价已记录，AI 已吸收偏好并同步至云端',
      result
    });
  } catch (error) {
    console.error('保存禅阅读评分失败:', error);
    return NextResponse.json({ success: false, error: error.message }, { status: 500 });
  }
}
