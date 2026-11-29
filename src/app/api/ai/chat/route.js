/**
 * AI 对话 API 路由 (流式响应)
 */

import { chatStream } from '@/lib/ai';

export async function POST(request) {
  try {
    const { messages, documentContext } = await request.json();
    if (!messages || !Array.isArray(messages)) {
      return new Response(JSON.stringify({ error: '缺少消息参数' }), {
        status: 400,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    const generator = chatStream(messages, documentContext);
    const iterator = generator[Symbol.asyncIterator]();

    // 预拉取首个文本块，若 API Key 未配置或请求失败则直接返回 HTTP 500 JSON
    const firstChunk = await iterator.next();

    const encoder = new TextEncoder();
    const customStream = new ReadableStream({
      async start(controller) {
        try {
          if (!firstChunk.done && firstChunk.value) {
            controller.enqueue(encoder.encode(firstChunk.value));
          }
          while (!firstChunk.done) {
            const { done, value } = await iterator.next();
            if (done) break;
            if (value) {
              controller.enqueue(encoder.encode(value));
            }
          }
          controller.close();
        } catch (err) {
          console.error('流式对话生成出错:', err);
          controller.error(err);
        }
      },
      async cancel() {
        if (typeof iterator.return === 'function') {
          try { await iterator.return(); } catch {}
        }
      }
    });

    return new Response(customStream, {
      headers: {
        'Content-Type': 'text/event-stream; charset=utf-8',
        'Cache-Control': 'no-cache, no-transform',
        'Connection': 'keep-alive',
      },
    });
  } catch (error) {
    console.error('AI 对话初始化错误:', error);
    return new Response(JSON.stringify({ error: error.message || 'AI 对话初始化失败' }), {
      status: 500,
      headers: { 'Content-Type': 'application/json' },
    });
  }
}
