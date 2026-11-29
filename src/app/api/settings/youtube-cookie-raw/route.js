/**
 * 内部 API：获取完整的（未脱敏的）YouTube Cookie
 * 专供 Electron 主进程使用，用于注入到 Electron session 中
 * 使播放器 iframe 能携带用户的 Google 登录凭证
 * 
 * GET /api/settings/youtube-cookie-raw
 */

import { NextResponse } from 'next/server';
import { getSetting } from '@/lib/db';

function isLocalHostname(hostname) {
  if (!hostname) return false;
  const clean = hostname.toLowerCase().replace(/^\[|\]$/g, '');
  return clean === 'localhost' || clean === '127.0.0.1' || clean === '::1';
}

export async function GET(request) {
  try {
    // 严格拒绝跨站或非本地来源的浏览器请求，防止恶意网页窃取原始 YouTube Cookie
    const secFetchSite = request.headers.get('sec-fetch-site');
    if (secFetchSite && secFetchSite !== 'same-origin' && secFetchSite !== 'none') {
      return NextResponse.json({ error: '禁止跨源访问敏感凭证' }, { status: 403 });
    }

    const origin = request.headers.get('origin');
    if (origin) {
      try {
        const originUrl = new URL(origin);
        if (!isLocalHostname(originUrl.hostname)) {
          return NextResponse.json({ error: '仅允许本地同源访问' }, { status: 403 });
        }
      } catch {
        return NextResponse.json({ error: '无效的 Origin 请求头' }, { status: 403 });
      }
    }

    const referer = request.headers.get('referer');
    if (referer) {
      try {
        const refUrl = new URL(referer);
        if (!isLocalHostname(refUrl.hostname)) {
          return NextResponse.json({ error: '仅允许本地同源访问' }, { status: 403 });
        }
      } catch {
        return NextResponse.json({ error: '无效的 Referer 请求头' }, { status: 403 });
      }
    }

    const cookie = getSetting('youtube_cookie') || '';
    return NextResponse.json(
      { youtube_cookie: cookie },
      {
        headers: {
          'Cache-Control': 'no-store, no-cache, must-revalidate',
        },
      }
    );
  } catch (error) {
    console.error('获取 YouTube Cookie 失败:', error);
    return NextResponse.json({ error: error.message }, { status: 500 });
  }
}
