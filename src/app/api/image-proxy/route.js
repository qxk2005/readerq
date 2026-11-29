/**
 * ReaderQ 图片防爬虫/防盗链代理 API
 * 用于处理带特殊后缀 (!ys)、防盗链或 Referer 限制的图片
 */

import { NextResponse } from 'next/server';
import net from 'net';

export const dynamic = 'force-dynamic';

/**
 * 严格校验目标 URL 是否为安全的公网 HTTP(S) 地址，拦截 SSRF 内网/回环/链路本地探测
 */
function isSafeExternalUrl(urlObj) {
  if (!urlObj || (urlObj.protocol !== 'http:' && urlObj.protocol !== 'https:')) {
    return false;
  }

  // 移除 IPv6 方括号并统一小写，剥离末尾点号
  let host = (urlObj.hostname || '').toLowerCase().replace(/^\[|\]$/g, '').replace(/\.$/, '');
  if (!host) return false;

  if (
    host === 'localhost' ||
    host.endsWith('.localhost') ||
    host.endsWith('.local') ||
    host === '0.0.0.0' ||
    host === '::' ||
    host === '::1' ||
    host === '0:0:0:0:0:0:0:1' ||
    host === '0:0:0:0:0:0:0:0'
  ) {
    return false;
  }

  // 处理 IPv4-mapped IPv6 地址 (如 ::ffff:127.0.0.1 或 ::ffff:7f00:1)
  if (host.startsWith('::ffff:')) {
    const v4Part = host.slice(7);
    if (net.isIPv4(v4Part)) {
      host = v4Part;
    } else {
      // 16进制形式的 IPv4-mapped IPv6（一律拦截或转换验证）
      const hexMatch = v4Part.match(/^([0-9a-f]{1,4}):([0-9a-f]{1,4})$/i);
      if (hexMatch) {
        const hi = parseInt(hexMatch[1], 16);
        const lo = parseInt(hexMatch[2], 16);
        host = `${(hi >> 8) & 0xff}.${hi & 0xff}.${(lo >> 8) & 0xff}.${lo & 0xff}`;
      } else {
        return false;
      }
    }
  }

  // 检查 IPv4 私有/保留网段（含八进制/十进制整数 IP 绕过防御）
  if (/^\d+$/.test(host) || /^0x[0-9a-f]+$/i.test(host) || /^0\d+\./.test(host)) {
    return false;
  }

  if (net.isIPv4(host)) {
    const parts = host.split('.').map(Number);
    const [a, b] = parts;
    if (
      a === 0 ||                                // 0.0.0.0/8
      a === 10 ||                               // 10.0.0.0/8
      a === 127 ||                              // 127.0.0.0/8
      (a === 169 && b === 254) ||               // 169.254.0.0/16 (Link-local / Cloud Metadata)
      (a === 172 && b >= 16 && b <= 31) ||      // 172.16.0.0/12
      (a === 192 && b === 168) ||               // 192.168.0.0/16
      (a === 100 && b >= 64 && b <= 127)        // 100.64.0.0/10 (CGNAT)
    ) {
      return false;
    }
    return true;
  }

  if (net.isIPv6(host)) {
    // 拦截 fc00::/7 (Unique Local: fc00:: ~ fdff::) 与 fe80::/10 (Link-Local: fe80:: ~ febf::)
    if (/^f[cd][0-9a-f]{0,2}:/i.test(host) || /^fe[89ab][0-9a-f]?:?/i.test(host)) {
      return false;
    }
    return true;
  }

  return true;
}

async function safeFetchImage(urlStr, headers, maxRedirects = 3) {
  let currentUrl = urlStr;
  for (let hop = 0; hop <= maxRedirects; hop++) {
    let parsed;
    try {
      parsed = new URL(currentUrl);
    } catch {
      throw new Error('无效的图片 URL');
    }
    if (!isSafeExternalUrl(parsed)) {
      const err = new Error('禁止访问内网、本地或非 HTTP(S) 地址');
      err.status = 403;
      throw err;
    }

    const resp = await fetch(currentUrl, {
      headers,
      redirect: 'manual',
      signal: AbortSignal.timeout(15000),
    });

    if ([301, 302, 303, 307, 308].includes(resp.status)) {
      const loc = resp.headers.get('location');
      if (!loc) return resp;
      currentUrl = new URL(loc, currentUrl).toString();
      continue;
    }
    return resp;
  }
  throw new Error('图片重定向次数过多');
}

export async function GET(request) {
  // 拒绝跨站盗用代理
  const secFetchSite = request.headers.get('sec-fetch-site');
  if (secFetchSite === 'cross-site') {
    return NextResponse.json({ error: '禁止跨站调用图片代理' }, { status: 403 });
  }

  const origin = request.headers.get('origin');
  const hostHeader = request.headers.get('host');
  if (origin && hostHeader) {
    try {
      const originUrl = new URL(origin);
      const isLocalOrigin = ['localhost', '127.0.0.1', '[::1]'].includes(originUrl.hostname);
      if (!isLocalOrigin && originUrl.host !== hostHeader) {
        return NextResponse.json({ error: '禁止非同源调用图片代理' }, { status: 403 });
      }
    } catch {
      return NextResponse.json({ error: '无效的 Origin 请求头' }, { status: 403 });
    }
  }

  const { searchParams } = new URL(request.url);
  const targetUrl = searchParams.get('url');

  if (!targetUrl) {
    return NextResponse.json({ error: '缺少 url 参数' }, { status: 400 });
  }

  try {
    let finalUrl = targetUrl.trim();
    if (finalUrl.startsWith('//')) {
      finalUrl = `https:${finalUrl}`;
    }

    let parsedUrl;
    try {
      parsedUrl = new URL(finalUrl);
    } catch {
      return NextResponse.json({ error: 'URL 格式无效' }, { status: 400 });
    }

    if (!isSafeExternalUrl(parsedUrl)) {
      return NextResponse.json({ error: '禁止访问非公网 HTTP(S) 地址' }, { status: 403 });
    }

    const domain = parsedUrl.hostname;

    const headers = {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      'Accept': 'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8',
    };

    // 针对常见防盗链域名进行 Referer 伪造
    if (domain.includes('aixq.cc') || domain.includes('tu.aixq')) {
      headers['Referer'] = 'https://www.aixq.cc/';
    } else if (domain.includes('qpic.cn') || domain.includes('weixin')) {
      headers['Referer'] = 'https://mp.weixin.qq.com/';
    } else if (domain.includes('zhimg.com')) {
      headers['Referer'] = 'https://www.zhihu.com/';
    } else {
      headers['Referer'] = `${parsedUrl.origin}/`;
    }

    let response = await safeFetchImage(finalUrl, headers);

    // 如果带 !ys 等后缀的 URL 返回 404 或 403，自动剥离 !... 后缀重试原图
    if (!response.ok && /![a-zA-Z0-9_-]+$/.test(finalUrl)) {
      const cleanUrl = finalUrl.replace(/![a-zA-Z0-9_-]+$/, '');
      const retryResp = await safeFetchImage(cleanUrl, headers);
      if (retryResp.ok) {
        response = retryResp;
      }
    }

    if (!response.ok) {
      return NextResponse.json(
        { error: `图片抓取失败 (HTTP ${response.status})` },
        { status: response.status }
      );
    }

    const contentType = response.headers.get('content-type') || 'image/png';
    const buffer = await response.arrayBuffer();

    return new NextResponse(buffer, {
      status: 200,
      headers: {
        'Content-Type': contentType,
        'Cache-Control': 'private, max-age=86400',
        'X-Content-Type-Options': 'nosniff',
      },
    });
  } catch (err) {
    const status = err.status || 500;
    return NextResponse.json({ error: err.message || '代理拉取图片异常' }, { status });
  }
}
