'use client';

import { useState, useEffect, useRef, useCallback, useMemo } from 'react';
import { useApp } from '@/context/AppContext';
import { useTheme } from '@/context/ThemeContext';
import { formatDate, extractDomain, CATEGORY_LABELS, formatLanguage } from '@/lib/utils';
import { getTextOffset, restoreHighlights } from '@/lib/highlight';
import { useTts } from '@/lib/useTts';
import GhostReader from '@/components/ai/GhostReader';
import HighlightEditor from '@/components/HighlightEditor';
import TagInput from '@/components/TagInput';
import VideoReadingPane from '@/components/video/VideoReadingPane';
import ParagraphPreviewDrawer from '@/components/common/ParagraphPreviewDrawer';
import GeneralBlogArticleRenderer from '@/components/common/GeneralBlogArticleRenderer';
import { BookOpen, Link, Info, Edit3, Bot, Loader2, ClipboardList, AlertTriangle, RefreshCw, CheckCircle2, XCircle, ImageIcon, Upload, Trash2, RotateCcw, Inbox, Clock, Archive, Volume2, Share2, Play, Pause, SkipBack, SkipForward, X, Copy, Check, ArrowUpDown, Target, ArrowLeft, Sparkles, FileText, Bookmark, MoreHorizontal, ExternalLink, PanelLeftOpen } from 'lucide-react';
import RssAiRecommendView from '@/components/home/RssAiRecommendView';
import { preprocessLatexFormulas, typesetMathJax } from '@/lib/mathjaxHelper';

const scrollToElement = (container, element) => {
  if (!container || !element) return;
  const containerRect = container.getBoundingClientRect();
  const elementRect = element.getBoundingClientRect();
  
  const relativeTop = elementRect.top - containerRect.top + container.scrollTop;
  const targetScrollTop = relativeTop - containerRect.height / 2 + elementRect.height / 2;
  
  const start = container.scrollTop;
  const change = targetScrollTop - start;
  const duration = 200;
  let startTime = null;
  
  const animateScroll = (timestamp) => {
    if (!startTime) startTime = timestamp;
    const elapsed = timestamp - startTime;
    const progress = Math.min(elapsed / duration, 1);
    
    // Ease out quad
    const ease = progress * (2 - progress);
    container.scrollTop = start + change * ease;
    
    if (elapsed < duration) {
      requestAnimationFrame(animateScroll);
    } else {
      container.scrollTop = targetScrollTop;
    }
  };
  requestAnimationFrame(animateScroll);
};

export default function ReadingPane() {
  const { 
    selectedDoc, 
    setSelectedDoc,
    rightPanelTab, 
    setRightPanelTab, 
    isContentLoading, 
    contentError, 
    fetchDocumentDetails, 
    updateDocumentLocally,
    batchMoveDocuments,
    batchDeleteDocuments,
    currentView,
    currentCategory,
    tags: allTags,
    sidebarCollapsed,
    setSidebarCollapsed,
  } = useApp();
  
  const { 
    fontSize, 
    lineHeight, 
    contentWidth, 
    fontFamily,
    chineseFont,
    englishFont,
    paddingX,
    paragraphSpacing
  } = useTheme();

  const [highlights, setHighlights] = useState([]);
  const [isLoadingHighlights, setIsLoadingHighlights] = useState(true);
  const [selection, setSelection] = useState(null);
  const [editingHighlight, setEditingHighlight] = useState(null);
  const [verifyingHlId, setVerifyingHlId] = useState(null);
  const [verifyStatus, setVerifyStatus] = useState({}); // { [id]: { synced: boolean, message: string } }
  const [docTags, setDocTags] = useState([]);
  const [docNote, setDocNote] = useState('');
  const [isSavingDocMetadata, setIsSavingDocMetadata] = useState(false);
  const [highlightsError, setHighlightsError] = useState(null);
  const [imageUploadStatus, setImageUploadStatus] = useState({}); // { [highlightId]: { status: 'uploading'|'success'|'error', images: [] } }
  const [sidebarEditingId, setSidebarEditingId] = useState(null);
  const [sidebarEditNote, setSidebarEditNote] = useState('');
  const [sidebarEditTags, setSidebarEditTags] = useState([]);
  const [shareCopied, setShareCopied] = useState(false);
  const [urlCopied, setUrlCopied] = useState(false);
  const [videoTabMode, setVideoTabMode] = useState('subtitle'); // 'subtitle' | 'blog'
  const [readingTabMode, setReadingTabMode] = useState('text'); // 'text' | 'blog'
  const [generalBlogContent, setGeneralBlogContent] = useState('');
  const [isBlogGenerating, setIsBlogGenerating] = useState(false);
  const [blogStreamProgress, setBlogStreamProgress] = useState('');
  const lastGeneratedBlogRef = useRef('');
  const blogAbortRef = useRef(null);
  const currentSelectedDocIdRef = useRef(selectedDoc?.id);

  const [previewDrawerOpen, setPreviewDrawerOpen] = useState(false);
  const [previewQuoteText, setPreviewQuoteText] = useState('');
  const [previewParagraphText, setPreviewParagraphText] = useState('');
  const [matchedAnchorQuery, setMatchedAnchorQuery] = useState('');
  const [highlightSortMode, setHighlightSortMode] = useState('position_asc'); // 'position_asc' | 'position_desc' | 'time_asc' | 'time_desc'
  const [highlightSourceFilter, setHighlightSourceFilter] = useState('all'); // 'all' | 'readerq' | 'readwise'

  // 🎯 点选高亮选择器 (Point-to-Point Highlight Picker) 状态
  const [isPickerMode, setIsPickerMode] = useState(false);
  const [pickerStart, setPickerStart] = useState(null); // { node, offset, rect, snippet }

  // 更多菜单 (···) 浮层状态与 DOM 引用
  const [isMoreMenuOpen, setIsMoreMenuOpen] = useState(false);
  const moreMenuRef = useRef(null);

  // 点击外部空白区域或按 ESC 键时自动关闭更多菜单
  useEffect(() => {
    if (!isMoreMenuOpen) return;
    const handleClickOutside = (e) => {
      if (moreMenuRef.current && !moreMenuRef.current.contains(e.target)) {
        setIsMoreMenuOpen(false);
      }
    };
    const handleKeyDown = (e) => {
      if (e.key === 'Escape') {
        setIsMoreMenuOpen(false);
      }
    };
    document.addEventListener('mousedown', handleClickOutside);
    document.addEventListener('keydown', handleKeyDown);
    return () => {
      document.removeEventListener('mousedown', handleClickOutside);
      document.removeEventListener('keydown', handleKeyDown);
    };
  }, [isMoreMenuOpen]);

  useEffect(() => {
    currentSelectedDocIdRef.current = selectedDoc?.id;
    if (blogAbortRef.current) {
      blogAbortRef.current.abort();
      blogAbortRef.current = null;
    }
    setIsBlogGenerating(false);
    setVideoTabMode('subtitle');
    setReadingTabMode('text');
    setIsPickerMode(false);
    setPickerStart(null);
    setPreviewDrawerOpen(false);
    setHighlightSourceFilter('all');
    setIsMoreMenuOpen(false);
    setUrlCopied(false);
    setGeneralBlogContent(selectedDoc?.blog_content || '');
    lastGeneratedBlogRef.current = selectedDoc?.blog_content || '';
    setBlogStreamProgress('');

    return () => {
      if (blogAbortRef.current) {
        blogAbortRef.current.abort();
        blogAbortRef.current = null;
      }
    };
  }, [selectedDoc?.id]);

  const isDocVideo = useMemo(() => {
    if (!selectedDoc) return false;
    if (selectedDoc.category === 'video') return true;
    const url = selectedDoc.source_url || selectedDoc.url || '';
    if (url.includes('youtube.com') || url.includes('youtu.be') || url.includes('bilibili.com')) return true;
    return false;
  }, [selectedDoc]);

  // 从原文章节点树或字符串中通过模糊算法检索匹配的段落
  const findMatchedParagraphText = useCallback((quoteQuery) => {
    if (!quoteQuery) return '';
    const cleanQuery = decodeURIComponent(quoteQuery).replace(/^#quote-/, '').trim();
    if (!cleanQuery) return '';

    if (articleRef.current) {
      const elements = articleRef.current.querySelectorAll('p, h1, h2, h3, h4, h5, h6, li, blockquote');
      let bestElText = '';
      let maxHit = 0;
      elements.forEach(el => {
        const text = (el.innerText || el.textContent || '').trim();
        if (text.includes(cleanQuery)) {
          bestElText = text;
          maxHit = 999;
        } else if (maxHit < 999) {
          let hits = 0;
          const chars = cleanQuery.split('');
          chars.forEach(c => { if (text.includes(c)) hits++; });
          if (hits / chars.length > 0.5 && hits > maxHit) {
            maxHit = hits;
            bestElText = text;
          }
        }
      });
      if (bestElText) return bestElText;
    }

    if (selectedDoc?.html_content) {
      const tempDiv = document.createElement('div');
      tempDiv.innerHTML = selectedDoc.html_content;
      const textBlocks = Array.from(tempDiv.querySelectorAll('p, h1, h2, h3, h4, h5, h6, li, blockquote'))
        .map(el => (el.innerText || el.textContent || '').trim())
        .filter(t => t.length > 5);

      for (const block of textBlocks) {
        if (block.includes(cleanQuery)) return block;
      }
      for (const block of textBlocks) {
        let hits = 0;
        const chars = cleanQuery.split('');
        chars.forEach(c => { if (block.includes(c)) hits++; });
        if (hits / chars.length > 0.5) return block;
      }
    }
    return selectedDoc?.summary || '未能在原文中找到完全匹配的段落。';
  }, [selectedDoc]);

  // 点击博客原文引用锚点的事件句柄
  const handleBlogQuoteClick = useCallback((quoteQuery) => {
    const matchedText = findMatchedParagraphText(quoteQuery);
    setPreviewQuoteText(quoteQuery.replace(/^#quote-/, ''));
    setPreviewParagraphText(matchedText);
    setMatchedAnchorQuery(quoteQuery);
    setPreviewDrawerOpen(true);
  }, [findMatchedParagraphText]);

  // 从浮动预览抽屉跳转回正文对应段落
  const handleJumpToOriginalFromDrawer = useCallback(() => {
    setReadingTabMode('text');
    setPreviewDrawerOpen(false);

    // 若正文 HTML 缺失，自动发起全网网页抓取与解析
    if (selectedDoc?.id && (!selectedDoc?.html_content || selectedDoc.html_content.trim().length < 20)) {
      if (fetchDocumentDetails) {
        fetchDocumentDetails(selectedDoc.id);
      }
    }

    const performJumpScroll = (attempts = 0) => {
      if (!articleRef.current || !matchedAnchorQuery) {
        if (attempts < 10) setTimeout(() => performJumpScroll(attempts + 1), 100);
        return;
      }

      const cleanQuery = decodeURIComponent(matchedAnchorQuery).replace(/^#quote-/, '').trim();
      if (!cleanQuery) return;

      const elements = articleRef.current.querySelectorAll('p, h1, h2, h3, h4, h5, h6, li, blockquote, div');
      let targetEl = null;

      // 1. 尝试精确定位包含匹配词句的 DOM
      for (let i = 0; i < elements.length; i++) {
        const el = elements[i];
        const text = (el.innerText || el.textContent || '').trim();
        if (text && text.includes(cleanQuery)) {
          targetEl = el;
          break;
        }
      }

      // 2. 若无完全匹配，按字符重合率模糊搜索最吻合段落
      if (!targetEl && cleanQuery.length > 2) {
        let maxHits = 0;
        const queryChars = cleanQuery.split('');
        elements.forEach(el => {
          const text = (el.innerText || el.textContent || '').trim();
          if (text.length > 5 && text.length < cleanQuery.length + 600) {
            let hits = 0;
            queryChars.forEach(c => { if (text.includes(c)) hits++; });
            const ratio = hits / queryChars.length;
            if (ratio > 0.35 && hits > maxHits) {
              maxHits = hits;
              targetEl = el;
            }
          }
        });
      }

      const scrollContainer = document.getElementById('article-scroll-container');
      if (targetEl && scrollContainer) {
        scrollToElement(scrollContainer, targetEl);
        targetEl.style.transition = 'background-color 0.4s ease';
        const originalBg = targetEl.style.backgroundColor;
        targetEl.style.backgroundColor = 'rgba(255, 215, 0, 0.4)';
        setTimeout(() => {
          targetEl.style.backgroundColor = originalBg;
        }, 1800);
      } else if (attempts < 8) {
        setTimeout(() => performJumpScroll(attempts + 1), 120);
      }
    };

    setTimeout(() => performJumpScroll(0), 80);
  }, [matchedAnchorQuery, selectedDoc, fetchDocumentDetails]);

  // 按需生成通用文章 AI 博客（仅在切换到博客标签页或手动重新生成时触发）
  const triggerGenerateBlog = useCallback((force = false) => {
    if (!selectedDoc?.id || isDocVideo) return;
    if (!force && selectedDoc.blog_content) {
      if (selectedDoc.id === currentSelectedDocIdRef.current) {
        setGeneralBlogContent(selectedDoc.blog_content);
        lastGeneratedBlogRef.current = selectedDoc.blog_content;
        setBlogStreamProgress('');
      }
      return;
    }

    const docId = selectedDoc.id;
    const contentText = selectedDoc.html_content || selectedDoc.summary || selectedDoc.title || '';
    if (!contentText.trim() || contentText.length < 30) return;

    if (blogAbortRef.current) {
      blogAbortRef.current.abort();
    }
    const controller = new AbortController();
    blogAbortRef.current = controller;

    setIsBlogGenerating(true);
    setBlogStreamProgress('⚡ 正在解析长文结构并连接 AI 大模型...');
    setGeneralBlogContent('');
    lastGeneratedBlogRef.current = '';

    fetch('/api/ai/blog-convert', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      signal: controller.signal,
      body: JSON.stringify({
        content: contentText,
        title: selectedDoc.title || '无标题文章',
        category: selectedDoc.category,
        isVideo: false
      })
    })
      .then(async (res) => {
        if (!res.ok) {
          const errData = await res.json().catch(() => ({}));
          throw new Error(errData.error || ('AI 博客转换 API 返回异常 status ' + res.status));
        }
        const reader = res.body.getReader();
        const decoder = new TextDecoder();
        let accumulatedMd = '';

        if (!controller.signal.aborted && docId === currentSelectedDocIdRef.current) {
          setBlogStreamProgress('🧠 AI 正在理解深层逻辑与生成要点拆解...');
        }

        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          if (controller.signal.aborted || docId !== currentSelectedDocIdRef.current) {
            try { await reader.cancel(); } catch {}
            return;
          }
          const chunk = decoder.decode(value, { stream: true });
          accumulatedMd += chunk;
          if (docId === currentSelectedDocIdRef.current) {
            lastGeneratedBlogRef.current = accumulatedMd;
            setGeneralBlogContent(accumulatedMd);
            setBlogStreamProgress(`✨ 正在流式生成 Markdown 导读... (已生成 ${accumulatedMd.length} 字)`);
          }
        }

        if (
          !controller.signal.aborted &&
          docId === currentSelectedDocIdRef.current &&
          accumulatedMd.trim() &&
          !accumulatedMd.includes('[博客转译出错:')
        ) {
          setBlogStreamProgress('💾 生成完毕，保存至本地与同步云端...');
          fetch(`/api/documents/${docId}/blog`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ blogContent: accumulatedMd })
          }).catch(() => {});
          if (updateDocumentLocally) {
            updateDocumentLocally(docId, { blog_content: accumulatedMd, has_blog: 1 });
          }
        }
      })
      .catch(err => {
        if (err?.name === 'AbortError' || controller.signal.aborted) return;
        console.error('生成 AI 博客出错:', err);
        if (docId === currentSelectedDocIdRef.current) {
          setBlogStreamProgress(`⚠️ 博客生成中断: ${err.message || '网络连接失败'}`);
        }
      })
      .finally(() => {
        if (blogAbortRef.current === controller) {
          blogAbortRef.current = null;
        }
        if (docId === currentSelectedDocIdRef.current) {
          setIsBlogGenerating(false);
        }
      });
  }, [selectedDoc?.id, selectedDoc?.html_content, selectedDoc?.summary, selectedDoc?.title, selectedDoc?.category, selectedDoc?.blog_content, isDocVideo, updateDocumentLocally]);

  useEffect(() => {
    if (selectedDoc?.id && !isDocVideo) {
      if (!selectedDoc.html_content || selectedDoc.html_content.trim() === '') {
        if (fetchDocumentDetails) {
          fetchDocumentDetails(selectedDoc.id);
        }
      }
      if (selectedDoc.blog_content) {
        if (lastGeneratedBlogRef.current !== selectedDoc.blog_content) {
          setGeneralBlogContent(selectedDoc.blog_content);
          lastGeneratedBlogRef.current = selectedDoc.blog_content;
        }
      } else if (!isBlogGenerating) {
        setGeneralBlogContent('');
        lastGeneratedBlogRef.current = '';
      }
    }
  }, [selectedDoc?.id, isDocVideo, selectedDoc?.blog_content, selectedDoc?.html_content, isBlogGenerating, fetchDocumentDetails]);

  // 仅当用户切换到 'blog' 标签页且尚无缓存博客内容时按需触发生成
  useEffect(() => {
    if (readingTabMode === 'blog' && selectedDoc?.id && !isDocVideo) {
      if (selectedDoc.blog_content) {
        if (!generalBlogContent) {
          setGeneralBlogContent(selectedDoc.blog_content);
          lastGeneratedBlogRef.current = selectedDoc.blog_content;
        }
      } else if (!generalBlogContent && !isBlogGenerating && !isContentLoading) {
        triggerGenerateBlog(false);
      }
    }
  }, [readingTabMode, selectedDoc?.id, selectedDoc?.blog_content, isDocVideo, generalBlogContent, isBlogGenerating, isContentLoading, triggerGenerateBlog]);

  // 稳定的重新生成博客回调，防止子组件无谓重渲染
  const handleRegenerateBlog = useCallback(() => {
    triggerGenerateBlog(true);
  }, [triggerGenerateBlog]);

  // 安全提取划线高亮标签名称列表 (兼容数组/对象/缺失，过滤掉杂质 '0')
  const extractTagNames = useCallback((tagsInput) => {
    if (!tagsInput) return [];
    if (Array.isArray(tagsInput)) {
      return tagsInput.map(t => String(t).trim().replace(/^#/, '')).filter(t => t && t !== '0');
    }
    if (typeof tagsInput === 'object') {
      return Object.keys(tagsInput).map(t => String(t).trim().replace(/^#/, '')).filter(t => t && t !== '0');
    }
    return [];
  }, []);

  // 将高亮中的段落文本与 Markdown 图片解析为在正文中穿插顺序一致的块
  const parseHighlightContentBlocks = useCallback((text) => {
    if (!text) return [];
    // 针对列表项符号与内容被意外插入换行的情况进行归一化清洗：将 "• \n文本" 或 "1. \n文本" 修复为 "• 文本"
    const normalizedText = text.replace(/([•·\-\*]|\d+\.)[ \t]*\n+[ \t]*/g, '$1 ');
    const mdImageRegex = /!\[([^\]]*)\]\(([^)]+)\)/g;
    const blocks = [];
    let lastIndex = 0;
    let match;

    while ((match = mdImageRegex.exec(normalizedText)) !== null) {
      const textBefore = normalizedText.slice(lastIndex, match.index)
        .replace(/\n{3,}/g, '\n\n')
        .trim();
      if (textBefore) {
        blocks.push({ type: 'text', content: textBefore });
      }
      blocks.push({
        type: 'image',
        alt: match[1] || '图片',
        url: match[2]
      });
      lastIndex = mdImageRegex.lastIndex;
    }

    const remainingText = normalizedText.slice(lastIndex)
      .replace(/\n{3,}/g, '\n\n')
      .trim();
    if (remainingText) {
      blocks.push({ type: 'text', content: remainingText });
    }

    return blocks;
  }, []);

  // 阅读进度
  const [readingProgress, setReadingProgress] = useState(0);
  const maxProgressRef = useRef(0);
  const progressSaveTimerRef = useRef(null);

  // 右侧面板自定义宽度状态 (以 px 为单位，使用惰性初始化避免级联渲染)
  const [rightPanelWidth, setRightPanelWidth] = useState(() => {
    if (typeof window !== 'undefined') {
      const saved = localStorage.getItem('readerq_rightpanel_width');
      return saved ? parseInt(saved, 10) : 320;
    }
    return 320;
  });
  const [isResizingRightPanel, setIsResizingRightPanel] = useState(false);

  useEffect(() => {
    fetch('/api/settings')
      .then(res => res.json())
      .then(data => {
        if (data && data.ui_rightpanel_width) {
          setRightPanelWidth(parseInt(data.ui_rightpanel_width, 10));
        }
      })
      .catch(() => {});
  }, []);

  // 拖拽调整右侧面板宽度
  const handleRightPanelResizeStart = (e) => {
    e.preventDefault();
    setIsResizingRightPanel(true);
    const startX = e.clientX;
    const startWidth = rightPanelWidth;

    const handleMouseMove = (moveEvent) => {
      const deltaX = moveEvent.clientX - startX;
      // 右侧栏在最右边，向左拖拽（deltaX为负）会让它变宽，所以是 startWidth - deltaX
      // 右侧面板宽度限制在 260px 到 600px 之间
      const newWidth = Math.max(260, Math.min(600, startWidth - deltaX));
      setRightPanelWidth(newWidth);
    };

    const handleMouseUp = () => {
      setIsResizingRightPanel(false);
      document.removeEventListener('mousemove', handleMouseMove);
      document.removeEventListener('mouseup', handleMouseUp);
    };

    document.addEventListener('mousemove', handleMouseMove);
    document.addEventListener('mouseup', handleMouseUp);
  };

  // 宽度变化并拖动结束时保存到 localStorage 和 数据库
  useEffect(() => {
    if (!isResizingRightPanel && rightPanelWidth !== 320) {
      localStorage.setItem('readerq_rightpanel_width', rightPanelWidth.toString());
      fetch('/api/settings', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ ui_rightpanel_width: rightPanelWidth.toString() }),
      }).catch(() => {});
    }
  }, [rightPanelWidth, isResizingRightPanel]);

  // TTS 语音朗读
  const { ttsState, startTts, startTtsFromDom, toggleTts, nextChunk, previousChunk, stopTts } = useTts();
  const prevTtsElementRef = useRef(null);  // 追踪上一个 TTS 高亮的 DOM 元素
  
  // 在渲染阶段同步检测文档切换，瞬间进入 Loading 状态并重置高亮，防止闪烁
  const [prevDocId, setPrevDocId] = useState(null);
  if (selectedDoc?.id !== prevDocId) {
    setPrevDocId(selectedDoc?.id);
    setIsLoadingHighlights(true);
    setHighlights([]);
    setHighlightsError(null);
    setEditingHighlight(null);
    setSelection(null);
    // 切换文档时重置进度到该文档的已有进度
    const initialProgress = selectedDoc?.reading_progress || 0;
    setReadingProgress(initialProgress);
    maxProgressRef.current = initialProgress;
  }

  const lastRenderedDocIdRef = useRef(null);
  const lastSyncedHlIdRef = useRef(null);
  const highlightPositionsRef = useRef({}); // { [hlId]: location_start } 缓存推算出的位置
  const [positionsReady, setPositionsReady] = useState(0); // 递增计数器，每次位置推算完成后+1触发重渲染
  const articleRef = useRef(null);

  // 文档切换时停止 TTS 朗读（useEffect 避免在渲染阶段触发外部副作用）
  const docIdForTtsRef = useRef(selectedDoc?.id);
  useEffect(() => {
    if (docIdForTtsRef.current !== selectedDoc?.id) {
      docIdForTtsRef.current = selectedDoc?.id;
      stopTts();
    }
  }, [selectedDoc?.id, stopTts]);

  // --- TTS 段落高亮与自动滚动 ---
  useEffect(() => {
    const prevEl = prevTtsElementRef.current;
    const curEl = ttsState.currentElement;

    // 移除上一个段落的高亮
    if (prevEl && prevEl !== curEl) {
      prevEl.classList.remove('tts-active-paragraph');
    }

    // 添加当前段落的高亮
    if (curEl) {
      curEl.classList.add('tts-active-paragraph');

      // 自动滚动到当前段落
      const scrollContainer = document.getElementById('article-scroll-container');
      if (scrollContainer) {
        scrollToElement(scrollContainer, curEl);
      }
    }

    prevTtsElementRef.current = curEl;

    // TTS 停止时清理所有高亮
    if (!ttsState.isActive) {
      if (prevEl) {
        prevEl.classList.remove('tts-active-paragraph');
      }
      prevTtsElementRef.current = null;
      // 全局清理：确保没有遗留的高亮类名
      if (articleRef.current) {
        articleRef.current.querySelectorAll('.tts-active-paragraph').forEach(el => {
          el.classList.remove('tts-active-paragraph');
        });
      }
    }
  }, [ttsState.currentElement, ttsState.isActive]);

  // --- 阅读进度跟踪 ---
  useEffect(() => {
    const scrollContainer = document.getElementById('article-scroll-container');
    if (!scrollContainer || !selectedDoc) return;

    const handleScroll = () => {
      const { scrollTop, scrollHeight, clientHeight } = scrollContainer;
      const scrollable = scrollHeight - clientHeight;
      if (scrollable <= 0) return;

      // 阈值检测：当距离底部不超过 5px 时视为 100%
      const rawProgress = (scrollTop + clientHeight >= scrollHeight - 5)
        ? 1
        : Math.min(scrollTop / scrollable, 1);
      const newProgress = Math.max(rawProgress, maxProgressRef.current);
      maxProgressRef.current = newProgress;
      setReadingProgress(newProgress);

      // 防抖：停止滚动 2 秒后持久化进度
      if (progressSaveTimerRef.current) {
        clearTimeout(progressSaveTimerRef.current);
      }
      progressSaveTimerRef.current = setTimeout(() => {
        if (!selectedDoc?.id || newProgress <= 0) return;
        // 乐观更新本地状态
        updateDocumentLocally(selectedDoc.id, { reading_progress: newProgress });
        // 持久化到后端
        fetch(`/api/documents/${selectedDoc.id}`, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ reading_progress: newProgress })
        }).catch(e => console.error('保存阅读进度失败:', e));
      }, 2000);
    };

    scrollContainer.addEventListener('scroll', handleScroll, { passive: true });
    return () => {
      scrollContainer.removeEventListener('scroll', handleScroll);
      if (progressSaveTimerRef.current) {
        clearTimeout(progressSaveTimerRef.current);
      }
    };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selectedDoc?.id, updateDocumentLocally]);

  // --- 正文滚动时防外层容器偏移 & 实时同步高亮浮条坐标 ---
  useEffect(() => {
    const scrollContainer = document.getElementById('article-scroll-container');
    if (!scrollContainer) return;

    const handleScrollAndSyncFloating = () => {
      // 1. 确保 window 与外层 app-layout 绝对归零，防止拖选大段落导致顶部 Header 被推到视口上方（解决问题 1）
      if (typeof window !== 'undefined' && window.scrollY !== 0) {
        window.scrollTo(0, 0);
      }
      const appLayout = document.querySelector('.app-layout');
      if (appLayout && appLayout.scrollTop !== 0) {
        appLayout.scrollTop = 0;
      }
      const readingPanel = document.querySelector('.reading-panel');
      if (readingPanel && readingPanel.scrollTop !== 0) {
        readingPanel.scrollTop = 0;
      }

      // 2. 如果存在选中文本（selection），从当前浏览器 Range 重新获取最新的 clientRect 坐标（解决问题 2）
      const sel = window.getSelection();
      if (sel && !sel.isCollapsed && sel.rangeCount > 0) {
        const range = sel.getRangeAt(0);
        const rect = range.getBoundingClientRect();
        setSelection(prev => prev ? {
          ...prev,
          rect: { top: rect.top, bottom: rect.bottom, left: rect.left, width: rect.width }
        } : null);
      }

      // 3. 如果正在编辑某个高亮（editingHighlight），重新获取正文中对应 mark 元素的坐标
      if (editingHighlight?.id) {
        const articleContainer = (selectedDoc?.category === 'video' || readingTabMode === 'blog')
          ? (document.querySelector('.blog-article') || articleRef.current)
          : articleRef.current;
        const mark = articleContainer?.querySelector(`mark[data-highlight-id="${editingHighlight.id}"]`);
        if (mark) {
          const rect = mark.getBoundingClientRect();
          setEditingHighlight(prev => prev ? {
            ...prev,
            rect: { top: rect.top, bottom: rect.bottom, left: rect.left, width: rect.width }
          } : null);
        }
      }
    };

    scrollContainer.addEventListener('scroll', handleScrollAndSyncFloating, { passive: true });
    return () => {
      scrollContainer.removeEventListener('scroll', handleScrollAndSyncFloating);
    };
  }, [editingHighlight?.id, selectedDoc?.category, readingTabMode]);

  // 加载文档的标签和备注
  useEffect(() => {
    if (selectedDoc) {
      // eslint-disable-next-line react-hooks/set-state-in-effect
      setDocTags(selectedDoc.tags ? Object.keys(selectedDoc.tags) : []);
      // eslint-disable-next-line react-hooks/set-state-in-effect
      setDocNote(selectedDoc.notes || '');
    }
  }, [selectedDoc]);

  // 内部的高亮获取函数，提取出来以便可以手动重试
  const fetchHighlights = async (docId, isMounted = { current: true }) => {
    console.log('[DEBUG] fetchHighlights running for:', docId);
    setIsLoadingHighlights(true);
    setHighlightsError(null);
    try {
      const res = await fetch(`/api/highlights?documentId=${docId}`);
      if (!res.ok) throw new Error(`HTTP error! status: ${res.status}`);
      const data = await res.json();
      console.log('[DEBUG] fetchHighlights data received:', data.highlights?.length);
      if (isMounted.current && data.highlights) {
        setHighlights(data.highlights);
      }
    } catch (e) {
      console.error('获取高亮失败', e);
      if (isMounted.current) {
        setHighlightsError(e.message || '获取高亮失败');
      }
    } finally {
      if (isMounted.current) setIsLoadingHighlights(false);
    }
  };

  // 获取高亮
  useEffect(() => {
    console.log('[DEBUG] useEffect for fetchHighlights triggered. selectedDoc:', selectedDoc?.id);
    if (!selectedDoc) return;
    const isMounted = { current: true };
    fetchHighlights(selectedDoc.id, isMounted);
    
    return () => {
      console.log('[DEBUG] useEffect cleanup for selectedDoc:', selectedDoc?.id);
      isMounted.current = false;
    };
  }, [selectedDoc?.id]);
  // 🎯 当侧边栏高亮处于选中或进入编辑态时，智能将其卷入视口，保证底部编辑栏、标签与操作按钮完全可见
  useEffect(() => {
    if (sidebarEditingId) {
      const timer = setTimeout(() => {
        const el = document.getElementById(`sidebar-hl-${sidebarEditingId}`);
        if (el) {
          el.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
        }
      }, 120);
      return () => clearTimeout(timer);
    }
  }, [sidebarEditingId]);

  // 清理文章 HTML：移除可能破坏全局布局的 <style> 和 <script> 标签，并净化反爬虫图片后缀
  const sanitizeArticleHtml = (html) => {
    if (!html) return html;
    // 移除 <style> 标签及其内容（防止文章内嵌 CSS 覆盖全局变量和 body 样式）
    let cleaned = html.replace(/<style[\s\S]*?<\/style>/gi, '');
    // 移除 <script> 标签及其内容（安全防护）
    cleaned = cleaned.replace(/<script[\s\S]*?<\/script>/gi, '');
    // 移除 <link rel="stylesheet"> 标签（防止加载外部样式表）
    cleaned = cleaned.replace(/<link[^>]*rel=["']stylesheet["'][^>]*\/?>/gi, '');
    
    // 清理防盗链/反爬虫尾缀 (如 !ys, !wm, !large, !preview)
    cleaned = cleaned.replace(/(<img[^>]+src=["'])([^"']+)(!ys|!wm|!large|!preview|![a-zA-Z0-9_-]+)(["'])/gi, '$1$2$4');
    // 处理 data-src / data-original 防盗链懒加载属性
    cleaned = cleaned.replace(/(<img[^>]+)(data-src|data-original)=["']([^"']+)["']/gi, (match, prefix, dataAttr, realUrl) => {
      if (!prefix.includes('src=')) {
        return `${prefix}src="${realUrl.replace(/![a-zA-Z0-9_-]+$/i, '')}" ${dataAttr}="${realUrl}"`;
      }
      return match;
    });

    return cleaned;
  };

  // 为 DOM 中的 <img> 绑定全局 onError 代理重试机制
  const attachImageErrorFallback = (container) => {
    if (!container) return;
    const images = container.querySelectorAll('img');
    images.forEach(img => {
      // 避免重复绑定
      if (img.dataset.hasProxyHandler) return;
      img.dataset.hasProxyHandler = 'true';

      img.addEventListener('error', function handleImgError() {
        const currentSrc = img.src;
        if (!currentSrc || currentSrc.includes('/api/image-proxy')) return;

        // 步骤 1: 如果链接包含 !ys 等反爬后缀，先尝试剥离后缀
        if (/![a-zA-Z0-9_-]+$/i.test(currentSrc)) {
          const cleanSrc = currentSrc.replace(/![a-zA-Z0-9_-]+$/i, '');
          img.src = cleanSrc;
          return;
        }

        // 步骤 2: 使用服务端代理 API 伪造 Referer 穿透防盗链
        const proxyUrl = `/api/image-proxy?url=${encodeURIComponent(currentSrc)}`;
        img.src = proxyUrl;
      });
    });
  };

  const hasBlogTag = (hl) => {
    if (!hl || !hl.tags) return false;
    if (Array.isArray(hl.tags)) {
      return hl.tags.some(t => typeof t === 'string' ? t.toLowerCase() === 'blog' : (t?.name || t?.key || '').toLowerCase() === 'blog');
    }
    if (typeof hl.tags === 'object') {
      return Object.keys(hl.tags).some(k => k.toLowerCase() === 'blog' || (hl.tags[k]?.name || '').toLowerCase() === 'blog');
    }
    if (typeof hl.tags === 'string') {
      try {
        const parsed = JSON.parse(hl.tags);
        return hasBlogTag({ tags: parsed });
      } catch (e) {
        return hl.tags.toLowerCase().includes('blog');
      }
    }
    return false;
  };

  const isOfficialHighlight = (hl) => {
    if (!hl) return false;
    // 1. 如果有 readerq 标签，则是 ReaderQ 本地创建的高亮
    let hasReaderqTag = false;
    if (hl.tags) {
      if (Array.isArray(hl.tags)) {
        hasReaderqTag = hl.tags.some(t => typeof t === 'string' ? t.toLowerCase() === 'readerq' : (t?.name || t?.key || '').toLowerCase() === 'readerq');
      } else if (typeof hl.tags === 'object') {
        hasReaderqTag = Object.keys(hl.tags).some(k => k.toLowerCase() === 'readerq' || (hl.tags[k]?.name || '').toLowerCase() === 'readerq');
      } else if (typeof hl.tags === 'string') {
        try {
          const parsed = JSON.parse(hl.tags);
          hasReaderqTag = Object.keys(parsed).some(k => k.toLowerCase() === 'readerq');
        } catch {
          hasReaderqTag = hl.tags.toLowerCase().includes('readerq');
        }
      }
    }
    if (hasReaderqTag) return false;

    // 2. 如果带有 readwise_highlight_id，或者 ID 格式是 Readwise 的 ULID / readwise-v2- 开头，且不带 readerq 标签，则判定为官方标注
    if (hl.readwise_highlight_id) return true;
    if (typeof hl.id === 'string' && (hl.id.startsWith('readwise-v2-') || hl.id.startsWith('01m') || /^[0-9a-z]{26}$/i.test(hl.id))) return true;

    return false;
  };

  // 博客模式高亮还原函数 — 由 GeneralBlogArticleRenderer 的 onRendered 回调驱动
  // 这解决了 ReactMarkdown 重新渲染会摧毁已注入 <mark> 的 React 声明式/命令式冲突
  const restoreBlogHighlightsToContainer = useCallback((container) => {
    if (!container || !highlights || highlights.length === 0) return;
    // 清理上一轮旧 mark 元素
    container.querySelectorAll('mark[data-highlight-id]').forEach(mark => {
      try {
        const parent = mark.parentNode;
        if (parent && parent.contains(mark)) {
          while (mark.firstChild) {
            parent.insertBefore(mark.firstChild, mark);
          }
          parent.removeChild(mark);
        }
      } catch (e) {
        // 忽略个别复杂跨节点 mark 的解包错误
      }
    });
    attachImageErrorFallback(container);
    const blogHighlights = highlights.filter(hl => hasBlogTag(hl) && !isOfficialHighlight(hl));
    const processed = restoreHighlights(container, blogHighlights, (hl, e) => {
      const rect = e.target.getBoundingClientRect();
      setEditingHighlight({ ...hl, rect });
    });
    if (processed) {
      const posMap = {};
      processed.forEach(h => { if (h.location_start != null) posMap[h.id] = h.location_start; });
      highlightPositionsRef.current = posMap;
      setPositionsReady(c => c + 1);
    }
  }, [highlights]);

  // 渲染高亮（仅处理正文模式；博客模式由 onRendered 回调驱动）
  useEffect(() => {
    let timerId = null;
    const isBlogActive = isDocVideo ? videoTabMode === 'blog' : readingTabMode === 'blog';

    const articleContainer = (isDocVideo || isBlogActive)
      ? document.querySelector('.blog-article')
      : articleRef.current;

    if (!isContentLoading && !isLoadingHighlights) {
      if (isBlogActive) {
        // 博客模式：高亮还原由 GeneralBlogArticleRenderer onRendered 回调驱动
        // 但当用户从正文切回博客时（DOM 已存在、不会触发 onRendered），需要这里兜底
        const activeBlogContent = isDocVideo ? selectedDoc?.blog_content : (generalBlogContent || selectedDoc?.blog_content);
        if (activeBlogContent) {
          timerId = setTimeout(() => {
            const activeContainer = document.querySelector('.blog-article');
            if (!activeContainer) return;
            restoreBlogHighlightsToContainer(activeContainer);
            typesetMathJax(activeContainer);
          }, 150);
        }
      } else if (articleContainer && selectedDoc?.html_content) {
        // 正文模式 (readingTabMode === 'text')：仅在正文模式下才装载原 HTML 并还原高亮（排除官方 Reader 高亮，保持正文洁净且解耦）
        const textHighlights = highlights.filter(hl => !hasBlogTag(hl) && !isOfficialHighlight(hl));
        const scrollContainer = document.getElementById('article-scroll-container');
        const shouldPreserveScroll = lastRenderedDocIdRef.current === selectedDoc?.id;
        const prevScrollTop = (shouldPreserveScroll && scrollContainer) ? scrollContainer.scrollTop : 0;
        
        lastRenderedDocIdRef.current = selectedDoc?.id;

        // 必须先重置 DOM 避免多次添加 <mark> 导致文本 offset 计算错误
        // 先进行智能 LaTeX 语法预处理，再进行 HTML 安全净化
        const processedHtml = preprocessLatexFormulas(selectedDoc.html_content);
        articleContainer.innerHTML = sanitizeArticleHtml(processedHtml);
        attachImageErrorFallback(articleContainer);
        // 立即调度 MathJax 进行即时数学排版（防止异步微任务或取消导致漏排）
        typesetMathJax(articleContainer);

        timerId = setTimeout(() => {
          if (!articleContainer) return;
          const processed = restoreHighlights(articleContainer, textHighlights, (hl, e) => {
            const rect = e.target.getBoundingClientRect();
            setEditingHighlight({ ...hl, rect });
          });
          // 高亮还原后再次确认排版
          typesetMathJax(articleContainer);

          // 缓存推算出的 location_start 到 ref，供侧边栏排序使用
          if (processed) {
            const posMap = {};
            processed.forEach(h => { if (h.location_start != null) posMap[h.id] = h.location_start; });
            highlightPositionsRef.current = posMap;
            setPositionsReady(c => c + 1);
          }
          if (shouldPreserveScroll && scrollContainer) {
            scrollContainer.scrollTop = prevScrollTop;
          } else if (!shouldPreserveScroll && scrollContainer && selectedDoc?.reading_progress > 0) {
            // 首次打开文档：恢复到保存的阅读进度位置
            requestAnimationFrame(() => {
              const scrollable = scrollContainer.scrollHeight - scrollContainer.clientHeight;
              if (scrollable > 0) {
                scrollContainer.scrollTop = scrollable * selectedDoc.reading_progress;
              }
            });
          }
        }, 50);
      }
    }
    return () => {
      if (timerId !== null) clearTimeout(timerId);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selectedDoc?.id, isContentLoading, isLoadingHighlights, highlights, selectedDoc?.category, selectedDoc?.blog_content, videoTabMode, readingTabMode, generalBlogContent]);

  // 当正文中选中或点击某个高亮段落时，同步展开并定位右侧边栏的对应项目
  useEffect(() => {
    if (editingHighlight) {
      if (lastSyncedHlIdRef.current === editingHighlight.id) {
        return;
      }
      lastSyncedHlIdRef.current = editingHighlight.id;

      if (rightPanelTab !== 'notebook') {
        setRightPanelTab('notebook');
      }
      setSidebarEditingId(editingHighlight.id);
      setSidebarEditNote(editingHighlight.note || '');
      setSidebarEditTags(extractTagNames(editingHighlight?.tags));
      
      const scrollTimer = setTimeout(() => {
        const card = document.getElementById(`sidebar-hl-${editingHighlight.id}`);
        if (card) {
          let container = card.parentElement;
          while (container && container !== document.body) {
            const style = window.getComputedStyle(container);
            if (style.overflowY === 'auto' || style.overflowY === 'scroll') {
              break;
            }
            container = container.parentElement;
          }
          if (container && container !== document.body) {
            scrollToElement(container, card);
          } else {
            card.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
          }
        }
      }, 150);
      return () => clearTimeout(scrollTimer);
    } else {
      lastSyncedHlIdRef.current = null;
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [editingHighlight]);

  // 从选区 Range 中提取包含的 <img> 元素 URL
  const extractImagesFromRange = (range) => {
    const fragment = range.cloneContents();
    const images = [];
    const imgElements = fragment.querySelectorAll('img');
    imgElements.forEach(img => {
      const src = img.getAttribute('src');
      if (src && (src.startsWith('http://') || src.startsWith('https://'))) {
        images.push({
          src,
          alt: img.getAttribute('alt') || '图片',
        });
      }
    });
    return images;
  };

  // 从选区中提取文本，保留块级元素边界的换行
  const extractSelectionText = (range) => {
    const BLOCK_ELEMENTS = new Set([
      'P', 'DIV', 'LI', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6',
      'BR', 'HR', 'BLOCKQUOTE', 'PRE', 'TR', 'DT', 'DD',
      'SECTION', 'ARTICLE', 'HEADER', 'FOOTER', 'FIGURE', 'FIGCAPTION'
    ]);
    
    const fragment = range.cloneContents();
    const parts = [];
    
    const walk = (node, olCounter = null, isDirectFirstChildOfLi = false) => {
      if (node.nodeType === Node.TEXT_NODE) {
        parts.push(node.textContent);
      } else if (node.nodeType === Node.ELEMENT_NODE) {
        const tagName = node.tagName;
        if (tagName === 'BR') {
          parts.push('\n');
          return;
        }
        // 处理 <img> 标签：直接提取为标准原位 Markdown 图片语法 ![alt](src)
        if (tagName === 'IMG') {
          const alt = node.getAttribute('alt') || '图片';
          const src = node.getAttribute('src') || '';
          if (src && (src.startsWith('http://') || src.startsWith('https://') || src.startsWith('data:'))) {
            parts.push(`\n\n![${alt}](${src})\n\n`);
          } else {
            parts.push(`[图片: ${alt}]`);
          }
          return;
        }
        const isBlock = BLOCK_ELEMENTS.has(tagName);
        // 在块级元素开头插入换行（如果前面已经有内容，且不是 LI 的首个直接子块级元素，避免在 • 后面立即换行）
        if (isBlock && !isDirectFirstChildOfLi && parts.length > 0 && parts[parts.length - 1] !== '\n') {
          parts.push('\n');
        }
        // 为列表项添加标记符号
        if (tagName === 'LI') {
          if (olCounter) {
            parts.push(`${olCounter.value++}. `);
          } else {
            parts.push('• ');
          }
        }
        // 有序列表：传递计数器给子节点
        const childCounter = (tagName === 'OL') ? { value: 1 } : olCounter;
        let isFirstChild = tagName === 'LI';
        for (const child of node.childNodes) {
          walk(child, childCounter, isFirstChild);
          // 仅首个有效元素或非空文本节点作为首子节点
          if (child.nodeType === Node.ELEMENT_NODE || (child.nodeType === Node.TEXT_NODE && child.textContent.trim())) {
            isFirstChild = false;
          }
        }
        // 在块级元素结尾插入换行
        if (isBlock && parts.length > 0 && parts[parts.length - 1] !== '\n') {
          parts.push('\n');
        }
      }
    };
    
    for (const child of fragment.childNodes) {
      walk(child);
    }
    
    return parts.join('').trim();
  };

  // 监听选中文本 & 高亮点击（事件委托）
  const handleMouseUp = (e) => {
    const articleContainer = (selectedDoc?.category === 'video' || readingTabMode === 'blog')
      ? (document.querySelector('.blog-article') || articleRef.current)
      : articleRef.current;

    // 检测是否点击了已有的高亮 <mark> 元素（事件委托模式）
    const clickedMark = e.target.closest('mark[data-highlight-id]');
    
    // macOS 环境下由于拖动微小偏移可能导致选区非塌陷，这里优化检测逻辑
    let isMarkClick = false;
    const sel = window.getSelection();
    
    if (clickedMark && articleContainer?.contains(clickedMark)) {
      if (!sel || sel.isCollapsed) {
        isMarkClick = true;
      } else {
        // 如果有选区，但起止点都在同一个 mark 内，或者包含关系，认为是点击（微小拖选）
        if (clickedMark.contains(sel.anchorNode) && clickedMark.contains(sel.focusNode)) {
          isMarkClick = true;
        }
      }
    }

    if (isMarkClick) {
      if (sel) sel.removeAllRanges(); // 强制清除意外产生的选区，防止触发下方的新建高亮逻辑
      const hlId = clickedMark.dataset.highlightId;
      const hl = highlights.find(h => String(h.id) === String(hlId));
      if (hl) {
        const rect = clickedMark.getBoundingClientRect();
        setEditingHighlight({ ...hl, rect });
        setSelection(null);
        return;
      }
    }

    // 非高亮点击：处理文本选区（新建高亮）
    if (!sel || sel.isCollapsed || !articleContainer) {
      if (selection) setSelection(null);
      return;
    }

    if (!articleContainer.contains(sel.anchorNode) && !articleContainer.contains(sel.focusNode) && !articleContainer.contains(sel.getRangeAt(0).startContainer)) return;

    const range = sel.getRangeAt(0);
    const rect = range.getBoundingClientRect();
    const text = extractSelectionText(range);
    const images = extractImagesFromRange(range);

    if (text || images.length > 0) {
      let location_start = getTextOffset(articleContainer, range.startContainer, range.startOffset);
      let location_end = getTextOffset(articleContainer, range.endContainer, range.endOffset);
      
      // 当选区起止点落在非文本节点（如 <img> 的父元素）上时，
      // getTextOffset 无法匹配到文本节点会返回 -1。
      // 此时通过遍历选区前后的文本节点来估算偏移量。
      if (location_start < 0) {
        const container = range.startContainer;
        if (container.nodeType === Node.ELEMENT_NODE) {
          const childNodes = container.childNodes;
          for (let i = range.startOffset - 1; i >= 0; i--) {
            const child = childNodes[i];
            if (child) {
              const walker = document.createTreeWalker(child, NodeFilter.SHOW_TEXT, null, false);
              let lastText = null;
              let n;
              while ((n = walker.nextNode())) lastText = n;
              if (lastText) {
                location_start = getTextOffset(articleContainer, lastText, lastText.textContent.length);
                break;
              }
            }
          }
          if (location_start < 0) {
            for (let i = range.startOffset; i < childNodes.length; i++) {
              const child = childNodes[i];
              if (child) {
                const walker = document.createTreeWalker(child, NodeFilter.SHOW_TEXT, null, false);
                const firstText = walker.nextNode();
                if (firstText) {
                  location_start = getTextOffset(articleContainer, firstText, 0);
                  break;
                }
              }
            }
          }
          // 无法确定精确位置时设为 null，让 restoreHighlights 的模糊匹配来定位
        }
      }

      if (location_end < 0) {
        const container = range.endContainer;
        if (container.nodeType === Node.ELEMENT_NODE) {
          const childNodes = container.childNodes;
          for (let i = range.endOffset; i < childNodes.length; i++) {
            const child = childNodes[i];
            if (child) {
              const walker = document.createTreeWalker(child, NodeFilter.SHOW_TEXT, null, false);
              const firstText = walker.nextNode();
              if (firstText) {
                location_end = getTextOffset(articleContainer, firstText, 0);
                break;
              }
            }
          }
          if (location_end < 0) {
            for (let i = range.endOffset - 1; i >= 0; i--) {
              const child = childNodes[i];
              if (child) {
                const walker = document.createTreeWalker(child, NodeFilter.SHOW_TEXT, null, false);
                let lastText = null;
                let n;
                while ((n = walker.nextNode())) lastText = n;
                if (lastText) {
                  location_end = getTextOffset(articleContainer, lastText, lastText.textContent.length);
                  break;
                }
              }
            }
          }
          // 无法确定精确位置时设为 null，让 restoreHighlights 的模糊匹配来定位
        }
      }

      // 如果仍无法确定偏移量（-1），设为 null 以触发 restoreHighlights 的模糊文本匹配
      if (location_start < 0) location_start = null;
      if (location_end < 0) location_end = null;
      
      setSelection({
        text: text || (images.length > 0 ? images.map(i => `[图片: ${i.alt}]`).join('\n') : ''),
        location_start,
        location_end,
        images,
        rect: { top: rect.top, bottom: rect.bottom, left: rect.left, width: rect.width }
      });
    }
  };

  // 判定 DOM 节点前后位置顺序
  const isNodeBefore = (nodeA, offsetA, nodeB, offsetB) => {
    if (nodeA === nodeB) return offsetA <= offsetB;
    const pos = nodeA.compareDocumentPosition(nodeB);
    return !!(pos & Node.DOCUMENT_POSITION_FOLLOWING);
  };

  // 根据坐标获取光标精确 Caret Range (支持 Desktop 鼠标与 Android 触屏 Touch 事件)
  const getCaretPointFromEvent = (e) => {
    let clientX = e.clientX;
    let clientY = e.clientY;

    if (e.changedTouches && e.changedTouches.length > 0) {
      clientX = e.changedTouches[0].clientX;
      clientY = e.changedTouches[0].clientY;
    } else if (e.touches && e.touches.length > 0) {
      clientX = e.touches[0].clientX;
      clientY = e.touches[0].clientY;
    }

    if (clientX === undefined || clientY === undefined) return null;

    let range = null;
    if (document.caretRangeFromPoint) {
      range = document.caretRangeFromPoint(clientX, clientY);
    } else if (document.caretPositionFromPoint) {
      const pos = document.caretPositionFromPoint(clientX, clientY);
      if (pos) {
        range = document.createRange();
        range.setStart(pos.offsetNode, pos.offset);
        range.collapse(true);
      }
    }
    return range;
  };

  // 点选高亮选择器 (Point Picker) 点击事件处理器
  const handleArticleClickForPicker = (e) => {
    if (!isPickerMode) return;

    // 🎯 当点选高亮模式开启时，强制阻止页面元素与 a 标签的默认跳转行为
    e.preventDefault();
    e.stopPropagation();

    // 跳过按钮、调色盘、弹窗点击 (允许点击 a 标签选字，阻止跳转)
    if (e.target.closest('.highlight-popup') || e.target.closest('.picker-hud-banner') || e.target.closest('button')) {
      return;
    }

    const articleContainer = (selectedDoc?.category === 'video' || readingTabMode === 'blog')
      ? (document.querySelector('.blog-article') || articleRef.current)
      : articleRef.current;

    if (!articleContainer || !articleContainer.contains(e.target)) return;

    const caretRange = getCaretPointFromEvent(e);
    if (!caretRange) return;

    const node = caretRange.startContainer;
    const offset = caretRange.startOffset;

    if (!pickerStart) {
      // 点击第 1 下：锁定高亮【起点】
      const rect = caretRange.getBoundingClientRect();
      const nodeText = node.textContent || '';
      const snippet = nodeText.substring(Math.max(0, offset - 4), Math.min(nodeText.length, offset + 12));

      setPickerStart({
        node,
        offset,
        rect: { top: rect.top, left: rect.left },
        snippet: snippet.trim() || '起点文本'
      });
    } else {
      // 点击第 2 下：锁定高亮【终点】，秒级全选起点与终点之间的元素
      const startNode = pickerStart.node;
      const startOffset = pickerStart.offset;
      const endNode = node;
      const endOffset = offset;

      const finalRange = document.createRange();
      try {
        if (isNodeBefore(startNode, startOffset, endNode, endOffset)) {
          finalRange.setStart(startNode, startOffset);
          finalRange.setEnd(endNode, endOffset);
        } else {
          finalRange.setStart(endNode, endOffset);
          finalRange.setEnd(startNode, startOffset);
        }

        const sel = window.getSelection();
        sel.removeAllRanges();
        sel.addRange(finalRange);

        const rect = finalRange.getBoundingClientRect();
        const text = extractSelectionText(finalRange);
        const images = extractImagesFromRange(finalRange);

        let location_start = getTextOffset(articleContainer, finalRange.startContainer, finalRange.startOffset);
        let location_end = getTextOffset(articleContainer, finalRange.endContainer, finalRange.endOffset);
        if (location_start < 0) location_start = null;
        if (location_end < 0) location_end = null;

        if (text || images.length > 0) {
          setSelection({
            text: text || (images.length > 0 ? images.map(i => `[图片: ${i.alt}]`).join('\n') : ''),
            location_start,
            location_end,
            images,
            rect: { top: rect.top, bottom: rect.bottom, left: rect.left, width: rect.width }
          });
        }
      } catch (err) {
        console.warn('点选高亮 Range 构建异常:', err);
      } finally {
        setPickerStart(null);
      }
    }
  };

  // 监听 ESC 快捷键退出点选模式
  useEffect(() => {
    const handleKeyDown = (e) => {
      if (e.key === 'Escape' && isPickerMode) {
        if (pickerStart) {
          setPickerStart(null);
        } else {
          setIsPickerMode(false);
        }
      }
    };
    window.addEventListener('keydown', handleKeyDown);
    return () => window.removeEventListener('keydown', handleKeyDown);
  }, [isPickerMode, pickerStart]);

  useEffect(() => {
    const handleSelectionChange = () => {
      if (isPickerMode) return;
      const sel = window.getSelection();
      if (sel && sel.isCollapsed) setSelection(null);
    };
    document.addEventListener('selectionchange', handleSelectionChange);
    return () => document.removeEventListener('selectionchange', handleSelectionChange);
  }, [isPickerMode]);

  const handleCreateHighlight = async (color) => {
    if (!selection || !selectedDoc) return;
    
    const selectionImages = selection.images || [];
    const selectionRect = selection.rect;
    
    const isBlogMode = isDocVideo ? videoTabMode === 'blog' : readingTabMode === 'blog';
    const initialTags = isBlogMode
      ? { readerq: { name: 'readerq' }, blog: { name: 'blog' } }
      : { readerq: { name: 'readerq' } };

    const newHl = {
      id: crypto.randomUUID(),
      document_id: selectedDoc.id,
      text: selection.text,
      title: selectedDoc.title,
      source_url: selectedDoc.url || selectedDoc.source_url,
      color,
      location_start: selection.location_start,
      location_end: selection.location_end,
      note: '',
      tags: initialTags
    };

    setSelection(null);
    window.getSelection().removeAllRanges();

    try {
      const res = await fetch('/api/highlights', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ highlight: newHl, syncToReadwise: selectionImages.length === 0 })
      });
      const data = await res.json();
      if (data.success) {
        const createdHighlight = data.highlight;
        setHighlights(prev => [...prev, createdHighlight]);
        // Update document's last_highlighted_at locally to sync visual ordering instantly
        updateDocumentLocally(selectedDoc.id, { last_highlighted_at: new Date().toISOString() });
        // Show edit UI immediately after creation
        setEditingHighlight({ ...createdHighlight, rect: selectionRect });

        // 根据同步结果自动设置验证状态
        if (data.synced_to_readwise) {
          setVerifyStatus(prev => ({ ...prev, [createdHighlight.id]: { synced: true } }));
        } else if (data.sync_error) {
          setVerifyStatus(prev => ({ ...prev, [createdHighlight.id]: { synced: false, message: data.sync_error } }));
        }

        // 如果选区包含图片，异步上传到 OSS
        if (selectionImages.length > 0) {
          uploadImagesToOss(createdHighlight.id, createdHighlight.text, selectionImages);
        }
      }
    } catch (e) {
      console.error('保存高亮失败', e);
    }
  };

  // 异步上传选区中的图片到 OSS 并更新高亮文本
  const uploadImagesToOss = async (highlightId, originalText, images) => {
    if (!images || images.length === 0) return;

    setImageUploadStatus(prev => ({
      ...prev,
      [highlightId]: { status: 'uploading', images: images.map(i => ({ ...i, ossUrl: null, error: null })) }
    }));

    let updatedText = originalText;
    const uploadResults = [];

    for (let i = 0; i < images.length; i++) {
      const img = images[i];
      try {
        const res = await fetch('/api/oss/upload', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            imageUrl: img.src,
            documentId: selectedDoc.id,
            sourceUrl: selectedDoc?.source_url || selectedDoc?.url,
          }),
        });
        const data = await res.json();
        if (data.success && data.ossUrl) {
          // 替换占位文本为 Markdown 图片格式
          const placeholder = `[图片: ${img.alt}]`;
          const markdownImg = `![${img.alt}](${data.ossUrl})`;
          updatedText = updatedText.replace(placeholder, markdownImg);
          uploadResults.push({ ...img, ossUrl: data.ossUrl, error: null });
        } else {
          uploadResults.push({ ...img, ossUrl: null, error: data.error || '上传失败' });
        }
      } catch (err) {
        uploadResults.push({ ...img, ossUrl: null, error: err.message });
      }
    }

    // 更新上传状态
    const allSuccess = uploadResults.every(r => r.ossUrl);
    setImageUploadStatus(prev => ({
      ...prev,
      [highlightId]: {
        status: allSuccess ? 'success' : 'error',
        images: uploadResults,
      }
    }));

    // 如果有任何图片上传成功，更新高亮文本
    if (uploadResults.some(r => r.ossUrl) && updatedText !== originalText) {
      handleUpdateHighlight(highlightId, { text: updatedText });
    }
  };

  const handleUpdateHighlight = async (id, updates) => {
    try {
      const res = await fetch(`/api/highlights/${id}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(updates)
      });
      const data = await res.json();
      if (data.success) {
        setHighlights(prev => prev.map(h => h.id === id ? data.highlight : h));
        setEditingHighlight(prev => prev ? { ...prev, ...data.highlight } : null);
        
        if (updates.tags) {
          const newHlTags = Object.keys(updates.tags);
          if (newHlTags.length > 0) {
            const currentDocTags = new Set(docTags);
            let hasNew = false;
            for (const t of newHlTags) {
              if (!currentDocTags.has(t)) {
                currentDocTags.add(t);
                hasNew = true;
              }
            }
            if (hasNew) {
              handleTagsChange(Array.from(currentDocTags));
            }
          }
        }
      }
    } catch (e) {
      console.error(e);
    }
  };

  const handleDeleteHighlight = async (id) => {
    // 立即关闭当前编辑器并从高亮列表中移除，提供即时视觉反馈
    setEditingHighlight(prev => (prev?.id === id ? null : prev));
    setHighlights(prev => prev.filter(h => h.id !== id));
    
    // Update document's last_highlighted_at locally to sync visual ordering instantly
    if (selectedDoc) {
      updateDocumentLocally(selectedDoc.id, { last_highlighted_at: new Date().toISOString() });
    }
    
    try {
      await fetch(`/api/highlights/${id}`, { method: 'DELETE' });
    } catch (e) {
      console.error('删除高亮 API 调用失败:', e);
    }
  };

  const handleTagsChange = async (newTags) => {
    if (!selectedDoc) return;
    setDocTags(newTags);
    try {
      await fetch(`/api/documents/${selectedDoc.id}`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ tags: newTags })
      });
      
      const tagsObj = {};
      newTags.forEach(t => tagsObj[t] = 1);
      updateDocumentLocally(selectedDoc.id, { tags: tagsObj });
    } catch (e) {
      console.error(e);
    }
  };

  // 🎯 选中文本高亮工具栏智能定位计算 (智能翻转 + 避开客户端 Titlebar/Header Drag 区域)
  const selectionToolbarStyle = useMemo(() => {
    if (!selection?.rect || typeof window === 'undefined') {
      return { top: '120px', left: '300px', transform: 'translate(-50%, -100%)' };
    }
    
    const width = window.innerWidth;
    const height = window.innerHeight;
    const rect = selection.rect;
    
    let left = Math.max(120, Math.min(width - 120, (rect.left || 0) + (rect.width || 0) / 2));
    
    // 选区 Safe Top 最少需要 96px（Header 52px + Titlebar 38px + 6px padding）
    // 带有 transform: translate(-50%, -100%) 时，目标 top 至少为 96 + 48 = 144px
    const minSafeTopForTopMode = 144;
    let top = (rect.top || 0) - 10;
    let isFlipped = false;
    
    // 如果选区顶部靠上或大段落划选起点滚出屏幕上方 (top < minSafeTopForTopMode)
    if (top < minSafeTopForTopMode) {
      // 优先翻转显示在选区底部下方
      if (rect.bottom && rect.bottom + 50 < height - 60) {
        top = rect.bottom + 10;
        isFlipped = true;
      } else {
        // 大段落选区贯穿整个视口时，锁定在 Safe Top 96px 之下
        top = minSafeTopForTopMode;
      }
    }
    
    return {
      top: `${top}px`,
      left: `${left}px`,
      transform: isFlipped ? 'translate(-50%, 0)' : 'translate(-50%, -100%)'
    };
  }, [selection?.rect]);

  const isRssActive = currentView === 'feed' || currentCategory === 'rss' || currentCategory === 'feed';

  if (!selectedDoc) {
    if (isRssActive) {
      return <RssAiRecommendView />;
    }

    return (
      <div className="reading-panel">
        <div className="reading-paper-card empty-paper-card">
          <div className="empty-state">
            <div className="empty-state-icon"><BookOpen size={48} strokeWidth={1} /></div>
            <div className="empty-state-title">选择一篇文章开始阅读</div>
            <div className="empty-state-description">
              从左侧列表中选择一篇文章，或使用 Cmd+K 打开命令面板
            </div>
          </div>
        </div>
      </div>
    );
  }

  const articleFont = (() => {
    const cFont = (chineseFont && chineseFont !== 'default') ? `"${chineseFont}"` : '';
    const eFont = (englishFont && englishFont !== 'default') ? `"${englishFont}"` : '';
    const baseDefault = fontFamily === 'serif' ? 'var(--font-reading)' : 'var(--font-ui)';
    return [eFont, cFont, baseDefault, 'sans-serif'].filter(Boolean).join(', ');
  })();

  return (
    <div className="reading-panel" onMouseUp={handleMouseUp}>
      {/* 动态注入微动画 */}
      <style>{`
        .highlight-toolbar {
          gap: var(--space-2);
          padding: var(--space-2);
          border-radius: var(--radius-md);
          transform: translate(-50%, 0);
          margin-top: 8px;
        }
        .selection-toolbar {
          margin-top: 0px !important;
        }
        .highlight-color-btn {
          width: 24px;
          height: 24px;
          border-radius: 50%;
          border: 1px solid rgba(0,0,0,0.1);
          cursor: pointer;
        }
        .highlight-color-btn:hover {
          transform: scale(1.1);
        }
        mark.highlight-color.yellow { background-color: var(--highlight-yellow, #fef08a); color: var(--highlight-text-color); }
        mark.highlight-color.green { background-color: var(--highlight-green, #bbf7d0); color: var(--highlight-text-color); }
        mark.highlight-color.blue { background-color: var(--highlight-blue, #bfdbfe); color: var(--highlight-text-color); }
        mark.highlight-color.purple { background-color: var(--highlight-purple, #ddd6fe); color: var(--highlight-text-color); }
        mark.highlight-color.red { background-color: var(--highlight-red, #fecaca); color: var(--highlight-text-color); }
        
        .tag-input-container {
          display: flex;
          gap: var(--space-2);
          margin-top: var(--space-2);
        }
        @keyframes pulse-loading {
          0%, 100% { opacity: 0.5; background-color: var(--color-bg-tertiary); }
          50% { opacity: 0.9; background-color: var(--color-bg-hover); }
        }
        @keyframes spin-loading {
          0% { transform: rotate(0deg); }
          100% { transform: rotate(360deg); }
        }
        @keyframes pulse-banner {
          0%, 100% { opacity: 0.9; }
          50% { opacity: 1; }
        }
      `}</style>
      {/* 选中文本高亮工具栏 */}
      {selection && (
        <div 
          className="highlight-toolbar selection-toolbar" 
          style={selectionToolbarStyle}
          onMouseUp={(e) => e.stopPropagation()}
        >
          <button 
            className={`highlight-color-btn ${isPickerMode ? 'active' : ''}`}
            style={{
              backgroundColor: isPickerMode ? 'var(--color-accent)' : 'rgba(0, 122, 255, 0.1)',
              color: isPickerMode ? '#fff' : 'var(--color-accent)',
              display: 'flex',
              alignItems: 'center',
              justify: 'center',
              width: '26px',
              height: '26px',
              borderRadius: '50%',
              marginRight: '4px',
              border: '1.5px solid var(--color-accent)'
            }}
            onClick={() => {
              setIsPickerMode(!isPickerMode);
              setPickerStart(null);
            }}
            title="开启两点高亮选区模式"
          >
            <Target size={14} />
          </button>
          <div style={{ width: '1px', height: '16px', backgroundColor: 'var(--color-border)', margin: '0 4px' }} />
          <button className="highlight-color-btn" style={{backgroundColor: 'var(--highlight-yellow-accent, #fef08a)'}} onClick={() => handleCreateHighlight('yellow')} />
          <button className="highlight-color-btn" style={{backgroundColor: 'var(--highlight-green-accent, #bbf7d0)'}} onClick={() => handleCreateHighlight('green')} />
          <button className="highlight-color-btn" style={{backgroundColor: 'var(--highlight-blue-accent, #bfdbfe)'}} onClick={() => handleCreateHighlight('blue')} />
          <button className="highlight-color-btn" style={{backgroundColor: 'var(--highlight-purple-accent, #ddd6fe)'}} onClick={() => handleCreateHighlight('purple')} />
          <button className="highlight-color-btn" style={{backgroundColor: 'var(--highlight-red-accent, #fecaca)'}} onClick={() => handleCreateHighlight('red')} />
        </div>
      )}



      {/* 编辑已有高亮工具栏 */}
      {editingHighlight && (
        <HighlightEditor 
          key={editingHighlight.id}
          highlight={editingHighlight} 
          onUpdate={handleUpdateHighlight}
          onDelete={handleDeleteHighlight}
          onClose={() => setEditingHighlight(null)}
          allTags={allTags}
        />
      )}

      {/* 🎯 点选模式 HUD 操作指示横幅 Banner (Fixed 视口绝对悬浮，避免挤压 Flex 文章布局) */}
      {isPickerMode && (
        <div className="picker-hud-banner" style={{
          position: 'fixed',
          top: '64px',
          left: '50%',
          transform: 'translateX(-50%)',
          zIndex: 9999,
          backgroundColor: 'var(--color-bg-card)',
          border: '1.5px solid var(--color-accent)',
          boxShadow: '0 10px 30px rgba(0, 122, 255, 0.25)',
          borderRadius: '16px',
          padding: '8px 18px',
          display: 'flex',
          alignItems: 'center',
          gap: '16px',
          animation: 'slide-down 0.25s ease'
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '8px', fontSize: '13px', color: 'var(--color-text-primary)' }}>
            <div style={{ width: '26px', height: '26px', borderRadius: '50%', backgroundColor: 'rgba(0, 122, 255, 0.15)', color: 'var(--color-accent)', display: 'flex', alignItems: 'center', justifyContent: 'center', flexShrink: 0 }}>
              <Target size={15} />
            </div>
            <div>
              {!pickerStart ? (
                <span><strong>🎯 点选模式已开启</strong>：请点击文章选区的【起点】</span>
              ) : (
                <span>📍 <strong>起点已锁定</strong> (“{pickerStart.snippet}”)：请点击【终点】</span>
              )}
            </div>
          </div>
          <div style={{ display: 'flex', gap: '6px', alignItems: 'center' }}>
            {pickerStart && (
              <button 
                className="btn btn-ghost btn-sm"
                onClick={(e) => {
                  e.stopPropagation();
                  setPickerStart(null);
                }}
                style={{ fontSize: '11px', padding: '2px 8px' }}
              >
                重置
              </button>
            )}
            <button 
              className="btn btn-secondary btn-sm"
              onClick={(e) => {
                e.stopPropagation();
                setIsPickerMode(false);
                setPickerStart(null);
              }}
              style={{ fontSize: '11px', padding: '3px 8px', borderRadius: '6px' }}
            >
              ✕ 退出
            </button>
          </div>
        </div>
      )}

      {/* 锁定起点的 HUD 动态浮动标识 (Fixed 定位) */}
      {pickerStart && (
        <div 
          className="picker-start-marker"
          style={{
            position: 'fixed',
            top: `${Math.max(10, pickerStart.rect.top - 28)}px`,
            left: `${Math.max(10, pickerStart.rect.left - 10)}px`,
            zIndex: 9998,
            pointerEvents: 'none',
            backgroundColor: 'var(--color-accent)',
            color: '#fff',
            padding: '2px 8px',
            borderRadius: '12px',
            fontSize: '11px',
            fontWeight: '700',
            boxShadow: '0 4px 12px rgba(0, 122, 255, 0.4)'
          }}
        >
          📍 起点
        </div>
      )}

      <div 
        className="reading-pane"
        style={{ 
          display: 'flex', 
          flexDirection: 'row', 
          flex: 1, 
          overflow: 'hidden', 
          minWidth: 0,
          cursor: isResizingRightPanel ? 'col-resize' : undefined,
          userSelect: isResizingRightPanel ? 'none' : undefined
        }}
      >
        {/* 左侧主显示区，包含固定头部和滚动正文 (苹果原生独立悬浮纸张卡片) */}
        <div className="reading-paper-card">
          {/* 固定头部容器 */}
          <div className="article-sticky-header" style={{ display: 'flex', flexDirection: 'column', flexShrink: 0, zIndex: 100 }}>
            {/* 阅读头部 */}
            <div className="reading-header">
        <div className="reading-header-left" style={{ minWidth: 0, overflow: 'hidden', flexWrap: 'nowrap' }}>
          {sidebarCollapsed && (
            <button
              className="btn btn-ghost btn-sm"
              onClick={() => setSidebarCollapsed(false)}
              data-tooltip="展开左侧列表 (快捷键 [ )"
              style={{
                display: 'inline-flex',
                alignItems: 'center',
                justifyContent: 'center',
                width: '28px',
                height: '28px',
                padding: '0',
                borderRadius: '6px',
                marginRight: '6px',
                flexShrink: 0,
                color: 'var(--color-text-secondary)',
              }}
            >
              <PanelLeftOpen size={16} />
            </button>
          )}
          {(isRssActive || selectedDoc.category === 'rss' || selectedDoc.location === 'feed' || selectedDoc.site_name) && (
            <button
              className="btn btn-ghost btn-sm"
              onClick={() => setSelectedDoc(null)}
              style={{
                display: 'inline-flex',
                alignItems: 'center',
                gap: '4px',
                fontSize: 'var(--text-xs)',
                fontWeight: '600',
                color: 'var(--color-accent)',
                background: 'rgba(99, 102, 241, 0.1)',
                borderRadius: '6px',
                padding: '4px 8px',
                whiteSpace: 'nowrap',
                maxWidth: '150px',
                overflow: 'hidden',
                textOverflow: 'ellipsis',
                flexShrink: 0
              }}
              title="返回 AI 推荐探索"
            >
              <ArrowLeft size={14} style={{ flexShrink: 0 }} />
              <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>返回推荐</span>
            </button>
          )}
          {selectedDoc.source_url && (
            <a
              href={selectedDoc.source_url}
              target="_blank"
              rel="noopener noreferrer"
              className="btn btn-ghost btn-sm"
              style={{ fontSize: 'var(--text-xs)', maxWidth: '140px', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', flexShrink: 1 }}
              title={selectedDoc.source_url}
            >
              <Link size={14} style={{ display: 'inline', verticalAlign: 'middle', marginRight: '4px', flexShrink: 0 }} /> 
              {extractDomain(selectedDoc.source_url)}
            </a>
          )}
          {selectedDoc.category && (
            <span className="tag-pill" style={{ flexShrink: 0, whiteSpace: 'nowrap' }}>
              {CATEGORY_LABELS[selectedDoc.category] || selectedDoc.category}
            </span>
          )}
          {Math.round(Math.max(readingProgress || 0, selectedDoc.reading_progress || 0) * 100) > 0 && (
            <span
              style={{
                fontSize: 'var(--text-xs)',
                color: Math.round(Math.max(readingProgress || 0, selectedDoc.reading_progress || 0) * 100) >= 100 ? 'var(--color-success, #34c759)' : 'var(--color-text-tertiary)',
                fontWeight: Math.round(Math.max(readingProgress || 0, selectedDoc.reading_progress || 0) * 100) >= 100 ? 600 : 400,
                transition: 'color 0.2s ease',
                flexShrink: 0,
                whiteSpace: 'nowrap'
              }}
            >
              {Math.round(Math.max(readingProgress || 0, selectedDoc.reading_progress || 0) * 100) >= 100
                ? '✓ 已读完'
                : `已读 ${Math.round(Math.max(readingProgress || 0, selectedDoc.reading_progress || 0) * 100)}%`}
            </span>
          )}
          {!isDocVideo && (
            <div
              style={{
                display: 'inline-flex',
                alignItems: 'center',
                padding: '2px',
                backgroundColor: 'var(--color-bg-tertiary, rgba(0, 0, 0, 0.06))',
                borderRadius: '16px',
                border: '1px solid var(--color-border-subtle, rgba(255, 255, 255, 0.1))',
                marginLeft: '8px',
              }}
            >
              <button
                onClick={() => setReadingTabMode('text')}
                style={{
                  padding: '3px 10px',
                  borderRadius: '14px',
                  border: 'none',
                  fontSize: '12px',
                  fontWeight: 600,
                  cursor: 'pointer',
                  display: 'flex',
                  alignItems: 'center',
                  gap: '4px',
                  backgroundColor: readingTabMode === 'text' ? 'var(--color-bg-primary, #ffffff)' : 'transparent',
                  color: readingTabMode === 'text' ? 'var(--color-text-primary)' : 'var(--color-text-tertiary)',
                  boxShadow: readingTabMode === 'text' ? '0 1px 4px rgba(0, 0, 0, 0.12)' : 'none',
                  transition: 'all 0.15s ease',
                }}
              >
                <FileText size={13} />
                正文
              </button>
              <button
                onClick={() => setReadingTabMode('blog')}
                style={{
                  padding: '3px 10px',
                  borderRadius: '14px',
                  border: 'none',
                  fontSize: '12px',
                  fontWeight: 600,
                  cursor: 'pointer',
                  display: 'flex',
                  alignItems: 'center',
                  gap: '4px',
                  backgroundColor: readingTabMode === 'blog' ? 'var(--color-accent, #007aff)' : 'transparent',
                  color: readingTabMode === 'blog' ? '#ffffff' : 'var(--color-text-tertiary)',
                  boxShadow: readingTabMode === 'blog' ? '0 1px 4px rgba(0, 122, 255, 0.3)' : 'none',
                  transition: 'all 0.15s ease',
                }}
              >
                <Sparkles size={13} />
                博客
              </button>
            </div>
          )}
        </div>
        <div className="reading-header-right" style={{ position: 'relative', flexShrink: 0 }}>
          {/* 🎯 点选高亮模式按钮 (置顶第一优先级，凸显视觉) */}
          <button
            className={`btn-icon ${isPickerMode ? 'active' : ''}`}
            onClick={() => {
              setIsPickerMode(!isPickerMode);
              setPickerStart(null);
            }}
            data-tooltip={isPickerMode ? "退出点选高亮模式" : "点选高亮模式 (点击起点 ➔ 点击终点)"}
            style={{
              color: isPickerMode ? '#fff' : 'var(--color-accent)',
              backgroundColor: isPickerMode ? 'var(--color-accent)' : 'rgba(0, 122, 255, 0.1)',
              borderRadius: 'var(--radius-md)',
              border: isPickerMode ? 'none' : '1px solid rgba(0, 122, 255, 0.25)',
              transition: 'all 0.15s ease',
              flexShrink: 0
            }}
          >
            <Target size={16} />
          </button>

          {/* 📦 快捷归档按钮 */}
          {selectedDoc.location === 'archive' ? (
            <button
              className="btn btn-ghost btn-sm"
              style={{
                display: 'inline-flex',
                alignItems: 'center',
                gap: '4px',
                fontSize: '12px',
                color: 'var(--color-accent)',
                background: 'var(--color-accent-light)',
                padding: '2px 10px',
                borderRadius: '12px',
                border: '1px solid var(--color-accent)',
                cursor: 'pointer',
                flexShrink: 0,
                whiteSpace: 'nowrap'
              }}
              onClick={async () => {
                await batchMoveDocuments([selectedDoc.id], 'new');
              }}
              title="点击取消归档，移回收件箱"
            >
              <Archive size={14} />
              已归档
            </button>
          ) : (
            <button
              className="btn-icon"
              onClick={async () => {
                await batchMoveDocuments([selectedDoc.id], 'archive');
              }}
              data-tooltip="移至归档"
              style={{ flexShrink: 0 }}
            >
              <Archive size={16} />
            </button>
          )}

          {/* 🔊 朗读播放中动态状态胶囊（仅在朗读激活时浮现） */}
          {ttsState.isActive && (
            <button
              onClick={stopTts}
              style={{
                display: 'inline-flex',
                alignItems: 'center',
                gap: '6px',
                fontSize: '12px',
                fontWeight: 500,
                color: '#ffffff',
                backgroundColor: 'var(--color-accent)',
                padding: '2px 10px',
                borderRadius: '14px',
                border: 'none',
                cursor: 'pointer',
                animation: 'pulse-banner 2s infinite',
                boxShadow: '0 2px 6px rgba(99, 102, 241, 0.3)',
                flexShrink: 0
              }}
              title="点击停止朗读"
            >
              <Volume2 size={14} />
              <span>朗读中</span>
              <X size={12} style={{ opacity: 0.8 }} />
            </button>
          )}

          {/* ⋯ 更多操作菜单按钮与浮层 */}
          <div ref={moreMenuRef} style={{ position: 'relative', display: 'inline-flex' }}>
            <button
              className={`btn-icon ${isMoreMenuOpen ? 'active' : ''}`}
              onClick={() => setIsMoreMenuOpen(!isMoreMenuOpen)}
              data-tooltip="更多操作"
              style={{
                backgroundColor: isMoreMenuOpen ? 'var(--color-bg-tertiary)' : 'transparent',
                color: isMoreMenuOpen ? 'var(--color-accent)' : 'inherit',
                borderRadius: 'var(--radius-md)',
                flexShrink: 0
              }}
            >
              <MoreHorizontal size={16} />
            </button>

            {/* 下拉菜单浮层 */}
            {isMoreMenuOpen && (
              <div
                className="more-menu-dropdown animate-fade-in"
                style={{
                  position: 'absolute',
                  top: 'calc(100% + 8px)',
                  right: 0,
                  width: '200px',
                  backgroundColor: 'var(--color-bg-primary)',
                  borderRadius: 'var(--radius-lg, 12px)',
                  border: '1px solid var(--color-border)',
                  boxShadow: '0 12px 32px rgba(0, 0, 0, 0.18), 0 2px 6px rgba(0, 0, 0, 0.08)',
                  backdropFilter: 'blur(20px)',
                  WebkitBackdropFilter: 'blur(20px)',
                  padding: '5px',
                  zIndex: 1000,
                  display: 'flex',
                  flexDirection: 'column',
                  gap: '1px'
                }}
              >
                {/* 分组一：侧边面板 (独立分组) */}
                <div style={{ fontSize: '10px', fontWeight: 600, color: 'var(--color-text-tertiary)', padding: '4px 8px 2px', letterSpacing: '0.04em' }}>
                  侧边面板
                </div>
                <button
                  className={`more-menu-item ${rightPanelTab === 'info' ? 'active' : ''}`}
                  onClick={() => {
                    setIsMoreMenuOpen(false);
                    setRightPanelTab(rightPanelTab === 'info' ? null : 'info');
                  }}
                >
                  <Info size={14} />
                  <span style={{ flex: 1 }}>文档信息</span>
                  {rightPanelTab === 'info' && (
                    <span style={{ fontSize: '10px', color: 'var(--color-accent)', fontWeight: 600, padding: '1px 5px', borderRadius: '4px', backgroundColor: 'rgba(99, 102, 241, 0.12)' }}>已开启</span>
                  )}
                </button>
                <button
                  className={`more-menu-item ${rightPanelTab === 'notebook' ? 'active' : ''}`}
                  onClick={() => {
                    setIsMoreMenuOpen(false);
                    setRightPanelTab(rightPanelTab === 'notebook' ? null : 'notebook');
                  }}
                >
                  <Edit3 size={14} />
                  <span style={{ flex: 1 }}>{highlights.length > 0 ? `文章笔记 (${highlights.length})` : '文章笔记'}</span>
                  {rightPanelTab === 'notebook' && (
                    <span style={{ fontSize: '10px', color: 'var(--color-accent)', fontWeight: 600, padding: '1px 5px', borderRadius: '4px', backgroundColor: 'rgba(99, 102, 241, 0.12)' }}>已开启</span>
                  )}
                </button>
                <button
                  className={`more-menu-item ${rightPanelTab === 'chat' ? 'active' : ''}`}
                  onClick={() => {
                    setIsMoreMenuOpen(false);
                    setRightPanelTab(rightPanelTab === 'chat' ? null : 'chat');
                  }}
                >
                  <Bot size={14} />
                  <span style={{ flex: 1 }}>AI 助手</span>
                  {rightPanelTab === 'chat' && (
                    <span style={{ fontSize: '10px', color: 'var(--color-accent)', fontWeight: 600, padding: '1px 5px', borderRadius: '4px', backgroundColor: 'rgba(99, 102, 241, 0.12)' }}>已开启</span>
                  )}
                </button>

                {/* 分割线 */}
                <div style={{ height: '1px', backgroundColor: 'var(--color-border-light)', margin: '4px 0' }} />

                {/* 分组二：位置管理 */}
                <div style={{ fontSize: '10px', fontWeight: 600, color: 'var(--color-text-tertiary)', padding: '4px 8px 2px', letterSpacing: '0.04em' }}>
                  位置管理
                </div>

                {selectedDoc.location === 'trash' ? (
                  <button
                    className="more-menu-item"
                    onClick={async () => {
                      setIsMoreMenuOpen(false);
                      await batchMoveDocuments([selectedDoc.id], 'new');
                    }}
                  >
                    <RotateCcw size={14} />
                    <span>恢复到收件箱</span>
                  </button>
                ) : (
                  <>
                    {selectedDoc.location !== 'later' && (
                      <button
                        className="more-menu-item"
                        onClick={async () => {
                          setIsMoreMenuOpen(false);
                          await batchMoveDocuments([selectedDoc.id], 'later');
                        }}
                      >
                        <Clock size={14} />
                        <span>移至稍后阅读</span>
                      </button>
                    )}
                    {selectedDoc.location !== 'new' && (
                      <button
                        className="more-menu-item"
                        onClick={async () => {
                          setIsMoreMenuOpen(false);
                          await batchMoveDocuments([selectedDoc.id], 'new');
                        }}
                      >
                        <Inbox size={14} />
                        <span>移至收件箱</span>
                      </button>
                    )}
                  </>
                )}

                {/* 分割线 */}
                <div style={{ height: '1px', backgroundColor: 'var(--color-border-light)', margin: '4px 0' }} />

                {/* 分组三：工具与分享 */}
                <div style={{ fontSize: '10px', fontWeight: 600, color: 'var(--color-text-tertiary)', padding: '4px 8px 2px', letterSpacing: '0.04em' }}>
                  工具与分享
                </div>

                <button
                  className="more-menu-item"
                  onClick={() => {
                    setIsMoreMenuOpen(false);
                    if (ttsState.isActive) {
                      stopTts();
                    } else if (articleRef.current) {
                      startTtsFromDom(articleRef.current);
                    }
                  }}
                >
                  <Volume2 size={14} />
                  <span>{ttsState.isActive ? '停止朗读文章' : '朗读文章 (TTS)'}</span>
                </button>

                <button
                  className="more-menu-item"
                  onClick={() => {
                    setIsMoreMenuOpen(false);
                    const shareUrl = selectedDoc?.source_url || selectedDoc?.url;
                    if (shareUrl) {
                      navigator.clipboard.writeText(shareUrl).then(() => {
                        setShareCopied(true);
                        setTimeout(() => setShareCopied(false), 2000);
                      }).catch(() => {
                        const textarea = document.createElement('textarea');
                        textarea.value = shareUrl;
                        textarea.style.position = 'fixed';
                        textarea.style.opacity = '0';
                        document.body.appendChild(textarea);
                        textarea.select();
                        document.execCommand('copy');
                        document.body.removeChild(textarea);
                        setShareCopied(true);
                        setTimeout(() => setShareCopied(false), 2000);
                      });
                    }
                  }}
                >
                  {shareCopied ? <Check size={14} style={{ color: 'var(--color-success)' }} /> : <Share2 size={14} />}
                  <span>{shareCopied ? '链接已复制！' : '复制文章链接'}</span>
                </button>

                {selectedDoc?.source_url && (
                  <button
                    className="more-menu-item"
                    onClick={() => {
                      setIsMoreMenuOpen(false);
                      window.open(selectedDoc.source_url, '_blank', 'noopener,noreferrer');
                    }}
                  >
                    <ExternalLink size={14} />
                    <span>在浏览器中打开</span>
                  </button>
                )}

                {/* 分割线 */}
                <div style={{ height: '1px', backgroundColor: 'var(--color-border-light)', margin: '4px 0' }} />

                {/* 分组四：危险操作 */}
                {selectedDoc.location === 'trash' ? (
                  <button
                    className="more-menu-item danger"
                    onClick={async () => {
                      setIsMoreMenuOpen(false);
                      if (confirm('确定要彻底删除该文档吗？此操作无法撤销。')) {
                        await batchDeleteDocuments([selectedDoc.id]);
                      }
                    }}
                  >
                    <Trash2 size={14} />
                    <span>彻底删除</span>
                  </button>
                ) : (
                  <button
                    className="more-menu-item danger"
                    onClick={async () => {
                      setIsMoreMenuOpen(false);
                      await batchMoveDocuments([selectedDoc.id], 'trash');
                    }}
                  >
                    <Trash2 size={14} />
                    <span>移入垃圾箱</span>
                  </button>
                )}
              </div>
            )}
          </div>
        </div>
      </div>
      
      {/* 极细贴合阅读进度条 (紧贴功能区底线，高度 2.5px，释放正文垂直空间) */}
      {!isContentLoading && !isLoadingHighlights && selectedDoc?.html_content && (
        <div className="reading-slim-progress-bar">
          <div
            className={`reading-progress-fill${Math.round(Math.max(readingProgress || 0, selectedDoc?.reading_progress || 0) * 100) >= 100 ? ' completed' : ''}`}
            style={{ width: `${Math.round(Math.max(readingProgress || 0, selectedDoc?.reading_progress || 0) * 100)}%` }}
            data-progress={Math.round(Math.max(readingProgress || 0, selectedDoc?.reading_progress || 0) * 100)}
          />
        </div>
      )}
      </div> {/* Close article-sticky-header */}

      {/* 可滚动的正文区域 */}
      <div style={{ flex: 1, overflowY: isDocVideo ? 'hidden' : 'auto', position: 'relative', minWidth: 0 }} className="article-scroll-container" id="article-scroll-container">

      {/* 视频类型：直接渲染视频面板，不包裹 reading-content/article 避免滚动问题 */}
      {isDocVideo && !(isContentLoading || isLoadingHighlights) ? (
        <div style={{ display: 'flex', flexDirection: 'column', height: '100%', overflow: 'hidden' }}>
          <VideoReadingPane 
            selectedDoc={selectedDoc} 
            articleRef={articleRef} 
            updateDocumentLocally={updateDocumentLocally}
            videoTabMode={videoTabMode}
            onVideoTabChange={setVideoTabMode}
            onBlogRendered={restoreBlogHighlightsToContainer}
          />
        </div>
      ) : (
        <div className={`reading-content ${isPickerMode ? 'picker-mode-active' : ''}`} onClick={handleArticleClickForPicker} onTouchEnd={handleArticleClickForPicker}>
        <article
          className="reading-article"
          style={{
            maxWidth: `${contentWidth}px`,
            fontSize: `${fontSize}px`,
            lineHeight: lineHeight,
            fontFamily: articleFont,
            '--reading-font-family': articleFont,
            '--reading-padding-x': paddingX !== undefined ? `${paddingX}px` : undefined,
            '--reading-paragraph-spacing': paragraphSpacing !== undefined ? `${paragraphSpacing}em` : undefined,
          }}
        >
          {(isContentLoading || isLoadingHighlights) ? (
            <div className="reading-article-body">
              <div style={{ display: 'flex', flexDirection: 'column', gap: 'var(--space-4)', margin: 'var(--space-6) 0' }}>
                <div style={{
                  padding: 'var(--space-4)',
                  background: 'var(--color-accent-light)',
                  borderLeft: '4px solid var(--color-accent)',
                  borderRadius: 'var(--radius-md)',
                  color: 'var(--color-text-secondary)',
                  fontSize: 'var(--text-sm)',
                  display: 'flex',
                  alignItems: 'center',
                  gap: 'var(--space-2)',
                  animation: 'pulse-banner 2s infinite ease-in-out'
                }}>
                  <Loader2 size={18} style={{ animation: 'spin-loading 2s linear infinite' }} />
                  <span>正在同步并排版文章与高亮...</span>
                </div>
                <div style={{ height: '2.5em', width: '60%', borderRadius: '4px', animation: 'pulse-loading 1.5s infinite ease-in-out', backgroundColor: 'var(--color-border)', marginBottom: 'var(--space-6)' }} />
                <div style={{ height: '1.2em', width: '90%', borderRadius: '4px', animation: 'pulse-loading 1.5s infinite ease-in-out', backgroundColor: 'var(--color-border)' }} />
                <div style={{ height: '1.2em', width: '100%', borderRadius: '4px', animation: 'pulse-loading 1.5s infinite ease-in-out 0.2s', backgroundColor: 'var(--color-border)' }} />
                <div style={{ height: '1.2em', width: '85%', borderRadius: '4px', animation: 'pulse-loading 1.5s infinite ease-in-out 0.4s', backgroundColor: 'var(--color-border)' }} />
                <div style={{ height: '1.2em', width: '95%', borderRadius: '4px', animation: 'pulse-loading 1.5s infinite ease-in-out 0.6s', backgroundColor: 'var(--color-border)' }} />
                <div style={{ height: '1.2em', width: '70%', borderRadius: '4px', animation: 'pulse-loading 1.5s infinite ease-in-out 0.8s', backgroundColor: 'var(--color-border)' }} />
              </div>
            </div>
          ) : (
            <>
              <h1 className="reading-article-title">{selectedDoc.title || '无标题'}</h1>

              <div className="reading-article-meta">
                {selectedDoc.author && (
                  <span className="reading-article-author">{selectedDoc.author}</span>
                )}
                {selectedDoc.published_date && (
                  <span>{formatDate(selectedDoc.published_date)}</span>
                )}
                {selectedDoc.word_count && (
                  <span>{selectedDoc.word_count} 字</span>
                )}
                {selectedDoc.reading_time && (
                  <span>{selectedDoc.reading_time}</span>
                )}
              </div>

              {/* 摘要（视频类型与博客模式下均不显示原生摘要，直接由 AI 博客导读提供中文概述） */}
              {selectedDoc.category !== 'video' && readingTabMode !== 'blog' && selectedDoc.summary && (
                <div style={{
                  padding: 'var(--space-4)',
                  background: 'var(--color-bg-secondary)',
                  borderRadius: 'var(--radius-lg)',
                  marginBottom: 'var(--space-6)',
                  fontSize: 'var(--text-sm)',
                  color: 'var(--color-text-secondary)',
                  lineHeight: '1.7',
                  borderLeft: '3px solid var(--color-accent)',
                }}>
                  <div style={{ fontWeight: '600', marginBottom: 'var(--space-2)', fontSize: 'var(--text-xs)', color: 'var(--color-text-tertiary)' }}>
                    <span style={{ display: 'flex', alignItems: 'center', gap: '8px' }}><ClipboardList size={16} /> 摘要</span>
                  </div>
                  {selectedDoc.summary}
                </div>
              )}

              {/* 文章正文 / 博客模式切换 */}
              <div style={{ display: readingTabMode === 'blog' ? 'block' : 'none' }}>
                <GeneralBlogArticleRenderer
                  blogContent={generalBlogContent}
                  onQuoteClick={handleBlogQuoteClick}
                  isGenerating={isBlogGenerating}
                  streamProgress={blogStreamProgress}
                  onRegenerate={handleRegenerateBlog}
                  onRendered={restoreBlogHighlightsToContainer}
                />
              </div>

              <div style={{ display: readingTabMode === 'text' ? 'block' : 'none' }}>
                {contentError ? (
                  <div className="reading-article-body" style={{ margin: 'var(--space-6) 0' }}>
                    <div style={{
                      padding: 'var(--space-4)',
                      background: 'rgba(239, 68, 68, 0.08)',
                      borderLeft: '4px solid var(--color-danger)',
                      borderRadius: 'var(--radius-md)',
                      color: 'var(--color-text-secondary)',
                      fontSize: 'var(--text-sm)',
                      marginBottom: 'var(--space-4)'
                    }}>
                      <div style={{ fontWeight: '600', color: 'var(--color-danger)', marginBottom: 'var(--space-2)', display: 'flex', alignItems: 'center', gap: '6px' }}><AlertTriangle size={16} /> 获取正文内容失败</div>
                      <p style={{ margin: 0, fontSize: 'var(--text-xs)' }}>{contentError}</p>
                    </div>
                    <button
                      className="btn btn-primary"
                      onClick={() => fetchDocumentDetails(selectedDoc.id)}
                      style={{ fontSize: 'var(--text-xs)', padding: 'var(--space-2) var(--space-4)' }}
                    >
                      <span style={{ display: 'flex', alignItems: 'center', gap: '6px', justifyContent: 'center' }}><RefreshCw size={14} /> 重新同步正文</span>
                    </button>
                  </div>
                ) : selectedDoc.html_content ? (
                  <div
                    ref={articleRef}
                    className="reading-article-body tex2jax_process"
                  />
                ) : (
                  <div className="reading-article-body" style={{ margin: 'var(--space-6) 0' }}>
                    <div style={{
                      padding: '24px', borderRadius: '16px',
                      background: 'rgba(59, 130, 246, 0.06)',
                      border: '1px solid rgba(59, 130, 246, 0.2)',
                      textAlign: 'center', marginBottom: '24px'
                    }}>
                      <p style={{ color: 'var(--color-text-secondary)', fontSize: '14px', marginBottom: '16px', lineHeight: '1.6' }}>
                        {isContentLoading ? '⚡ 正在为您全网动态解析与抓取网页正文...' : '此 RSS/网页文章尚未装载正文。我们已自动为您发起抓取，您也可手动刷新：'}
                      </p>
                      <button
                        className="btn btn-primary"
                        onClick={() => fetchDocumentDetails(selectedDoc.id)}
                        style={{ padding: '10px 24px', fontSize: '13px', borderRadius: '20px', fontWeight: '600' }}
                      >
                        <span style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
                          <RefreshCw size={16} className={isContentLoading ? 'animate-spin' : ''} />
                          {isContentLoading ? '⚡ 正在为您全网动态解析与抓取网页正文...' : '🌐 重新动态抓取并解析网页正文'}
                        </span>
                      </button>
                    </div>
                    {selectedDoc.notes && (
                      <div style={{ marginTop: 'var(--space-6)' }}>
                        <h3 style={{ display: 'flex', alignItems: 'center', gap: '8px' }}><Edit3 size={18} /> 笔记</h3>
                        <p>{selectedDoc.notes}</p>
                      </div>
                    )}
                  </div>
                )}
              </div>
            </>
          )}
        </article>
        </div>
      )}
      </div> {/* Close article-scroll-container */}
      </div> {/* Close left main flex area */}

      <ParagraphPreviewDrawer
        isOpen={previewDrawerOpen}
        onClose={() => setPreviewDrawerOpen(false)}
        quoteText={previewQuoteText}
        paragraphText={previewParagraphText}
        onJumpToOriginal={handleJumpToOriginalFromDrawer}
      />

      {/* 右侧边栏 (Tabs: Info, Notebook, Chat) */}
      {rightPanelTab && (
        <>
          {/* 右侧面板拖拽条 */}
          <div 
            className={`resizer-bar ${isResizingRightPanel ? 'dragging' : ''}`} 
            onMouseDown={handleRightPanelResizeStart} 
          />
          <div 
            className="right-sidebar" 
            style={{ 
              width: `${rightPanelWidth}px`, 
              minWidth: `${rightPanelWidth}px`, 
              display: 'flex', 
              flexDirection: 'column', 
              overflowY: 'hidden' 
            }}
          >
        
        {/* Tab Header */}
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', borderBottom: '1px solid var(--color-border)', padding: '0 var(--space-2) 0 var(--space-4)' }}>
          <div style={{ display: 'flex', flex: 1 }}>
            {['info', 'notebook', 'chat'].map(tab => (
              <button
                key={tab}
                onClick={() => setRightPanelTab(tab)}
                style={{
                  flex: 1,
                  padding: 'var(--space-3) 0',
                  background: 'none',
                  border: 'none',
                  borderBottom: rightPanelTab === tab ? '2px solid var(--color-accent)' : '2px solid transparent',
                  color: rightPanelTab === tab ? 'var(--color-accent)' : 'var(--color-text-secondary)',
                  fontWeight: rightPanelTab === tab ? '600' : '400',
                  fontSize: '13px',
                  cursor: 'pointer',
                  textTransform: 'capitalize'
                }}
              >
                {tab === 'info' ? '信息' : tab === 'notebook' ? `笔记 (${highlights.length})` : 'AI助手'}
              </button>
            ))}
          </div>
          <button
            className="btn-icon"
            onClick={() => setRightPanelTab(null)}
            title="关闭侧边面板"
            style={{ width: '28px', height: '28px', flexShrink: 0, marginLeft: '6px' }}
          >
            <X size={15} />
          </button>
        </div>

        {/* Tab Content Container */}
        <div style={{ flex: 1, overflowY: 'auto', display: 'flex', flexDirection: 'column' }}>
          
          {/* Info Tab */}
          {rightPanelTab === 'info' && (
            <div style={{ padding: 'var(--space-4)', paddingBottom: 'var(--space-8)' }}>
              {/* Metadata */}
              <div style={{ marginBottom: 'var(--space-6)' }}>
                <h3 style={{ fontSize: '11px', fontWeight: '600', color: 'var(--color-text-tertiary)', textTransform: 'uppercase', letterSpacing: '0.05em', marginBottom: 'var(--space-3)' }}>文章信息</h3>
                <div style={{ fontSize: '12px', display: 'grid', gridTemplateColumns: '72px 1fr', gap: 'var(--space-2)', color: 'var(--color-text-secondary)', alignItems: 'baseline' }}>
                  <div>标题</div>
                  <div style={{ color: 'var(--color-text-primary)', fontWeight: 600, wordBreak: 'break-word', lineHeight: 1.4 }}>
                    {selectedDoc.title || '无标题'}
                  </div>
                  <div>作者</div>
                  <div style={{ color: 'var(--color-text-primary)', wordBreak: 'break-word' }}>
                    {selectedDoc.author || '-'}
                  </div>
                  <div>类型</div>
                  <div style={{ color: 'var(--color-text-primary)' }}>
                    {CATEGORY_LABELS[selectedDoc.category] || selectedDoc.category || '文章'}
                  </div>
                  <div>来源网站</div>
                  <div style={{ color: 'var(--color-text-primary)', wordBreak: 'break-all' }}>
                    {extractDomain(selectedDoc.url) || extractDomain(selectedDoc.source_url) || '-'}
                  </div>
                  <div>原始地址</div>
                  <div style={{ color: 'var(--color-text-primary)', minWidth: 0 }}>
                    {(selectedDoc.source_url || selectedDoc.url) ? (
                      <div style={{ display: 'flex', alignItems: 'center', gap: '6px', minWidth: 0 }}>
                        <a
                          href={selectedDoc.source_url || selectedDoc.url}
                          target="_blank"
                          rel="noopener noreferrer"
                          style={{
                            color: 'var(--color-text-link, #0071e3)',
                            textDecoration: 'none',
                            overflow: 'hidden',
                            textOverflow: 'ellipsis',
                            whiteSpace: 'nowrap',
                            maxWidth: '145px',
                            fontSize: '12px'
                          }}
                          title={`在新标签页打开: ${selectedDoc.source_url || selectedDoc.url}`}
                        >
                          {selectedDoc.source_url || selectedDoc.url}
                        </a>
                        <button
                          type="button"
                          onClick={() => {
                            const rawUrl = selectedDoc.source_url || selectedDoc.url;
                            navigator.clipboard.writeText(rawUrl).then(() => {
                              setUrlCopied(true);
                              setTimeout(() => setUrlCopied(false), 2000);
                            }).catch(err => console.error('复制失败:', err));
                          }}
                          style={{
                            display: 'inline-flex',
                            alignItems: 'center',
                            gap: '3px',
                            padding: '2px 7px',
                            borderRadius: '4px',
                            border: '1px solid var(--color-border)',
                            backgroundColor: urlCopied ? 'rgba(52, 199, 89, 0.12)' : 'var(--color-bg-secondary)',
                            color: urlCopied ? 'var(--color-success, #34c759)' : 'var(--color-text-secondary)',
                            fontSize: '11px',
                            cursor: 'pointer',
                            flexShrink: 0,
                            transition: 'all 0.15s ease'
                          }}
                          title="点击复制原始链接"
                        >
                          {urlCopied ? (
                            <>
                              <Check size={12} style={{ color: 'var(--color-success, #34c759)' }} />
                              <span style={{ fontWeight: 500 }}>已复制</span>
                            </>
                          ) : (
                            <>
                              <Copy size={12} />
                              <span>复制</span>
                            </>
                          )}
                        </button>
                      </div>
                    ) : (
                      <span style={{ color: 'var(--color-text-tertiary)' }}>-</span>
                    )}
                  </div>
                  <div>发布时间</div>
                  <div style={{ color: 'var(--color-text-primary)' }}>
                    {selectedDoc.published_date ? new Date(selectedDoc.published_date).toLocaleDateString() : '-'}
                  </div>
                  <div>字数</div>
                  <div style={{ color: 'var(--color-text-primary)' }}>
                    {selectedDoc.word_count ? `${selectedDoc.word_count} 字` : '-'}
                  </div>
                  <div>阅读进度</div>
                  <div style={{ color: 'var(--color-text-primary)' }}>
                    {Math.round(Math.max(readingProgress || 0, selectedDoc.reading_progress || 0) * 100)}%
                  </div>
                  <div>语言</div>
                  <div style={{ color: 'var(--color-text-primary)' }}>
                    {formatLanguage(selectedDoc.language)}
                  </div>
                </div>
              </div>
              
              {/* Document Tags */}
              <div style={{ marginTop: 'var(--space-6)' }}>
                <h3 style={{ fontSize: '11px', fontWeight: '600', color: 'var(--color-text-tertiary)', textTransform: 'uppercase', letterSpacing: '0.05em', marginBottom: 'var(--space-3)' }}>文档标签</h3>
                <TagInput 
                  value={docTags}
                  onChange={handleTagsChange}
                  allTags={allTags.map(t => t.name)}
                  placeholder="添加文档标签..."
                />
              </div>
            </div>
          )}

          {/* Notebook Tab */}
          {rightPanelTab === 'notebook' && (
            <div style={{ padding: 'var(--space-4)', paddingBottom: '220px', display: 'flex', flexDirection: 'column', gap: 'var(--space-6)', flex: 1, overflowY: 'auto' }}>
              {/* Document Metadata Form */}
              <div style={{ backgroundColor: 'var(--color-bg-primary)', padding: 'var(--space-3)', borderRadius: 'var(--radius-md)', border: '1px solid var(--color-border)', display: 'flex', flexDirection: 'column', gap: 'var(--space-3)' }}>
                <div>
                  <h3 style={{ fontSize: '11px', fontWeight: '600', color: 'var(--color-text-tertiary)', textTransform: 'uppercase', letterSpacing: '0.05em', marginBottom: 'var(--space-2)' }}>Document Note</h3>
                  <textarea
                    placeholder="Add a document note..."
                    style={{ width: '100%', minHeight: '60px', padding: 'var(--space-2)', fontSize: '13px', borderRadius: 'var(--radius-sm)', border: '1px solid var(--color-border)', backgroundColor: 'var(--color-bg-secondary)', resize: 'vertical', color: 'var(--color-text-primary)' }}
                    value={docNote}
                    onChange={(e) => setDocNote(e.target.value)}
                  />
                </div>
                
                <div style={{ display: 'flex', justifyContent: 'flex-end', marginTop: 'var(--space-2)' }}>
                  <button 
                    className="btn btn-primary btn-sm"
                    disabled={isSavingDocMetadata}
                    onClick={async () => {
                      setIsSavingDocMetadata(true);
                      try {
                        let finalTags = [...docTags];
                        if (!finalTags.includes('readerq')) {
                          finalTags.push('readerq');
                          setDocTags(finalTags);
                        }
                        
                        await fetch(`/api/documents/${selectedDoc.id}`, {
                          method: 'PATCH',
                          headers: { 'Content-Type': 'application/json' },
                          body: JSON.stringify({ notes: docNote, tags: finalTags })
                        });
                        
                        // Update locally immediately to avoid Readwise API eventual consistency race condition
                        const tagsObj = {};
                        finalTags.forEach(t => tagsObj[t] = { name: t });
                        updateDocumentLocally(selectedDoc.id, { notes: docNote, tags: tagsObj });
                      } catch (err) {
                        console.error('Save doc metadata failed:', err);
                      } finally {
                        setIsSavingDocMetadata(false);
                      }
                    }}
                  >
                    {isSavingDocMetadata ? '保存中...' : '保存文档信息'}
                  </button>
                </div>
              </div>

              {/* Highlights List */}
              <div style={{ display: 'flex', flexDirection: 'column', flex: 1 }}>
                <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: 'var(--space-2)' }}>
                  <h3 style={{ fontSize: '11px', fontWeight: '600', color: 'var(--color-text-tertiary)', textTransform: 'uppercase', letterSpacing: '0.05em', margin: 0 }}>Highlights ({highlights.length})</h3>
                  {highlights.length > 0 && (
                    <div style={{ position: 'relative' }}>
                      <button
                        style={{
                          display: 'flex', alignItems: 'center', gap: '4px',
                          fontSize: '11px', color: 'var(--color-text-tertiary)',
                          background: 'none', border: '1px solid var(--color-border)',
                          borderRadius: 'var(--radius-sm)', padding: '2px 8px',
                          cursor: 'pointer', whiteSpace: 'nowrap'
                        }}
                        onClick={() => {
                          const modes = ['position_asc', 'position_desc', 'time_asc', 'time_desc'];
                          const idx = modes.indexOf(highlightSortMode);
                          setHighlightSortMode(modes[(idx + 1) % modes.length]);
                        }}
                        title="切换排序方式"
                      >
                        <ArrowUpDown size={12} />
                        {highlightSortMode === 'position_asc' ? '位置 ↑' :
                         highlightSortMode === 'position_desc' ? '位置 ↓' :
                         highlightSortMode === 'time_asc' ? '时间 ↑' : '时间 ↓'}
                      </button>
                    </div>
                  )}
                </div>

                {/* 高亮来源分段筛选器 */}
                {highlights.length > 0 && (() => {
                  const officialCount = highlights.filter(isOfficialHighlight).length;
                  const localCount = highlights.length - officialCount;
                  return (
                    <div style={{ 
                      display: 'flex', 
                      alignItems: 'center', 
                      background: 'var(--color-bg-secondary)', 
                      padding: '2px', 
                      borderRadius: 'var(--radius-md)', 
                      marginBottom: 'var(--space-3)',
                      border: '1px solid var(--color-border-light)'
                    }}>
                      {[
                        { key: 'all', label: `全部 (${highlights.length})` },
                        { key: 'readerq', label: `ReaderQ (${localCount})` },
                        { key: 'readwise', label: `Readwise (${officialCount})` }
                      ].map(tab => {
                        const isActive = highlightSourceFilter === tab.key;
                        return (
                          <button
                            key={tab.key}
                            style={{
                              flex: 1,
                              padding: '3px 0',
                              fontSize: '11px',
                              fontWeight: isActive ? '600' : '400',
                              color: isActive ? 'var(--color-text-primary)' : 'var(--color-text-tertiary)',
                              background: isActive ? 'var(--color-bg-primary)' : 'transparent',
                              border: 'none',
                              borderRadius: 'var(--radius-sm)',
                              boxShadow: isActive ? '0 1px 2px rgba(0,0,0,0.05)' : 'none',
                              cursor: 'pointer',
                              transition: 'all 0.15s ease'
                            }}
                            onClick={() => setHighlightSourceFilter(tab.key)}
                          >
                            {tab.label}
                          </button>
                        );
                      })}
                    </div>
                  );
                })()}
                
                <div style={{ display: 'flex', flexDirection: 'column', gap: 'var(--space-4)', paddingBottom: '220px' }}>
                  {(() => {
                    const posMap = highlightPositionsRef.current;
                    const getPos = (hl) => posMap[hl.id] ?? hl.location_start ?? Infinity;
                    const filtered = highlights.filter(hl => {
                      if (highlightSourceFilter === 'readerq') return !isOfficialHighlight(hl);
                      if (highlightSourceFilter === 'readwise') return isOfficialHighlight(hl);
                      return true;
                    });
                    const sortedHighlights = [...filtered].sort((a, b) => {
                      switch (highlightSortMode) {
                        case 'position_desc':
                          return getPos(b) - getPos(a);
                        case 'time_asc':
                          return new Date(a.created_at || 0) - new Date(b.created_at || 0);
                        case 'time_desc':
                          return new Date(b.created_at || 0) - new Date(a.created_at || 0);
                        case 'position_asc':
                        default:
                          return getPos(a) - getPos(b);
                      }
                    });
                    return sortedHighlights;
                  })().map(hl => {
                    const uploadStatus = imageUploadStatus[hl.id];
                    const isEditing = sidebarEditingId === hl.id;
                    const isOfficial = isOfficialHighlight(hl);

                    return (
                      <div 
                        key={hl.id} 
                        id={`sidebar-hl-${hl.id}`}
                        className="highlight-card"
                        style={{ 
                          padding: 'var(--space-3)', 
                          backgroundColor: isOfficial 
                            ? 'rgba(99, 102, 241, 0.05)' 
                            : 'var(--color-bg-primary)', 
                          borderRadius: 'var(--radius-md)', 
                          border: isEditing 
                            ? '1px solid var(--color-accent)' 
                            : isOfficial 
                              ? '1px solid rgba(99, 102, 241, 0.25)' 
                              : '1px solid var(--color-border)',
                          boxShadow: isEditing 
                            ? '0 0 0 1px var(--color-accent)' 
                            : isOfficial 
                              ? '0 1px 3px rgba(99, 102, 241, 0.08)' 
                              : 'var(--shadow-sm)',
                          cursor: isEditing ? 'default' : 'pointer',
                          transition: 'border-color 0.15s, box-shadow 0.15s, background-color 0.15s'
                        }}
                        onClick={() => {
                          if (isOfficial) {
                            // 官方高亮：无需在屏幕上进行 DOM 定位，直接激活卡片编辑/详情
                            if (isEditing) return;
                            setSidebarEditingId(hl.id);
                            setSidebarEditNote(hl.note || '');
                            setSidebarEditTags(extractTagNames(hl?.tags));
                            return;
                          }

                          const isCurrentlyBlog = isDocVideo ? videoTabMode === 'blog' : readingTabMode === 'blog';
                          const currentContainer = (isDocVideo || isCurrentlyBlog)
                            ? document.querySelector('.blog-article')
                            : articleRef.current;
                          const otherContainer = isCurrentlyBlog
                            ? articleRef.current
                            : document.querySelector('.blog-article');

                          // 1. 优先尝试在当前 Tab 激活的容器中查找对应的 <mark>
                          let targetMark = currentContainer?.querySelector(`mark[data-highlight-id="${hl.id}"]`);
                          let shouldSwitchTab = false;

                          // 2. 如果当前容器未查找到该高亮，但在另一容器中存在该高亮，触发自动切态
                          if (!targetMark && otherContainer) {
                            const otherMark = otherContainer.querySelector(`mark[data-highlight-id="${hl.id}"]`);
                            if (otherMark) {
                              shouldSwitchTab = true;
                            }
                          }

                          const doScrollToMark = (container) => {
                            const mark = container?.querySelector(`mark[data-highlight-id="${hl.id}"]`);
                            const scrollContainer = isDocVideo
                              ? (document.querySelector('.subtitle-content') || document.getElementById('article-scroll-container'))
                              : document.getElementById('article-scroll-container');
                            if (mark && scrollContainer) {
                              scrollToElement(scrollContainer, mark);
                              mark.style.transition = 'background-color 0.4s ease';
                              const originalBg = mark.style.backgroundColor;
                              mark.style.backgroundColor = 'rgba(255, 215, 0, 0.6)';
                              setTimeout(() => {
                                mark.style.backgroundColor = originalBg;
                              }, 1800);
                            }
                          };

                          if (shouldSwitchTab) {
                            const nextMode = isCurrentlyBlog ? (isDocVideo ? 'subtitle' : 'text') : 'blog';
                            if (isDocVideo) setVideoTabMode(nextMode);
                            else setReadingTabMode(nextMode);
                            setTimeout(() => {
                              const newActiveContainer = nextMode === 'blog' ? document.querySelector('.blog-article') : articleRef.current;
                              doScrollToMark(newActiveContainer);
                            }, 150);
                          } else {
                            doScrollToMark(currentContainer);
                          }

                          if (isEditing) return;

                          setSidebarEditingId(hl.id);
                          setSidebarEditNote(hl.note || '');
                          setSidebarEditTags(extractTagNames(hl?.tags));
                        }}
                      >
                        {/* 官方高亮来源 Badge */}
                        {isOfficial && (
                          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: 'var(--space-2)' }}>
                            <span style={{ 
                              display: 'inline-flex', 
                              alignItems: 'center', 
                              gap: '4px', 
                              fontSize: '10px', 
                              fontWeight: '600', 
                              color: 'rgb(79, 70, 229)', 
                              backgroundColor: 'rgba(99, 102, 241, 0.12)', 
                              padding: '2px 7px', 
                              borderRadius: '10px',
                              letterSpacing: '0.02em'
                            }}>
                              <Bookmark size={10} style={{ fill: 'currentColor' }} />
                              Readwise Reader
                            </span>
                            <span style={{ fontSize: '10px', color: 'var(--color-text-tertiary)', display: 'flex', alignItems: 'center', gap: '3px' }}>
                              <CheckCircle2 size={11} style={{ color: 'var(--color-success)' }} />
                              官方标注
                            </span>
                          </div>
                        )}

                        {/* 按正文实际出现位置穿插渲染文字段落与图片 */}
                        {(() => {
                          const contentBlocks = parseHighlightContentBlocks(hl.text);
                          return (
                            <div style={{ display: 'flex', flexDirection: 'column', gap: 'var(--space-2)' }}>
                              {contentBlocks.map((block, bIdx) => {
                                if (block.type === 'text') {
                                  return (
                                    <div 
                                      key={bIdx}
                                      style={{ 
                                        borderLeft: `4px solid var(--highlight-${hl.color || 'yellow'}-accent, var(--highlight-${hl.color || 'yellow'}))`, 
                                        paddingLeft: 'var(--space-2)',
                                        fontSize: '13px',
                                        lineHeight: '1.5',
                                        color: 'var(--color-text-primary)',
                                        whiteSpace: 'pre-line'
                                      }}
                                    >
                                      {block.content}
                                    </div>
                                  );
                                } else if (block.type === 'image') {
                                  return (
                                    <div 
                                      key={bIdx}
                                      style={{ 
                                        borderRadius: 'var(--radius-sm)', 
                                        overflow: 'hidden',
                                        border: '1px solid var(--color-border-light)',
                                        background: 'var(--color-bg-tertiary)',
                                        margin: '2px 0'
                                      }}
                                    >
                                      <img 
                                        src={block.url} 
                                        alt={block.alt}
                                        style={{ 
                                          width: '100%', 
                                          maxHeight: '180px', 
                                          objectFit: 'cover',
                                          display: 'block',
                                          cursor: 'pointer'
                                        }}
                                        onClick={(e) => {
                                          e.stopPropagation();
                                          window.open(block.url, '_blank');
                                        }}
                                        onError={(e) => {
                                          e.target.style.display = 'none';
                                          e.target.nextSibling && (e.target.nextSibling.style.display = 'flex');
                                        }}
                                      />
                                      <div style={{ 
                                        display: 'none', 
                                        padding: 'var(--space-2)',
                                        color: 'var(--color-danger)',
                                        fontSize: '11px',
                                        alignItems: 'center',
                                        gap: '4px'
                                      }}>
                                        <XCircle size={12} /> 图片加载失败
                                      </div>
                                      <div style={{ 
                                        padding: '4px 8px', 
                                        fontSize: '10px', 
                                        color: 'var(--color-text-tertiary)',
                                        wordBreak: 'break-all',
                                        borderTop: '1px solid var(--color-border-light)'
                                      }}>
                                        {block.alt || '图片'}
                                      </div>
                                    </div>
                                  );
                                }
                                return null;
                              })}
                            </div>
                          );
                        })()}

                      {/* 图片上传状态指示 */}
                      {uploadStatus && (
                        <div style={{ 
                          marginTop: 'var(--space-2)', 
                          padding: 'var(--space-2)',
                          background: uploadStatus.status === 'uploading' ? 'var(--color-accent-light)' 
                            : uploadStatus.status === 'success' ? 'rgba(34, 197, 94, 0.06)' 
                            : 'rgba(239, 68, 68, 0.06)',
                          borderRadius: 'var(--radius-sm)',
                          fontSize: '11px',
                          display: 'flex',
                          alignItems: 'center',
                          gap: '4px'
                        }}>
                          {uploadStatus.status === 'uploading' && (
                            <>
                              <Upload size={12} style={{ animation: 'pulse-banner 1.5s infinite' }} />
                              <span style={{ color: 'var(--color-accent)' }}>正在上传图片到图床...</span>
                            </>
                          )}
                          {uploadStatus.status === 'success' && (
                            <>
                              <CheckCircle2 size={12} style={{ color: 'var(--color-success)' }} />
                              <span style={{ color: 'var(--color-success)' }}>
                                {uploadStatus.images.length} 张图片已上传到图床
                              </span>
                            </>
                          )}
                          {uploadStatus.status === 'error' && (
                            <>
                              <XCircle size={12} style={{ color: 'var(--color-danger)' }} />
                              <span style={{ color: 'var(--color-danger)' }}>
                                部分图片上传失败: {uploadStatus.images.filter(i => i.error).map(i => i.error).join('; ')}
                              </span>
                            </>
                          )}
                        </div>
                      )}

                      {/* ===== 侧边栏内联编辑区域 ===== */}
                      {isEditing ? (
                        <div style={{ marginTop: 'var(--space-3)', borderTop: '1px solid var(--color-border-light)', paddingTop: 'var(--space-3)' }} onClick={(e) => e.stopPropagation()}>
                          {/* 颜色选择 */}
                          <div style={{ display: 'flex', gap: '6px', marginBottom: 'var(--space-2)' }}>
                            {['yellow', 'green', 'blue', 'purple', 'red'].map(c => (
                              <button 
                                key={c}
                                style={{
                                  width: '20px', height: '20px', borderRadius: '50%',
                                  backgroundColor: `var(--highlight-${c}-accent, var(--highlight-${c}))`,
                                  border: hl.color === c ? '2px solid var(--color-text-primary)' : '1px solid rgba(0,0,0,0.1)',
                                  cursor: 'pointer', padding: 0
                                }}
                                onClick={() => handleUpdateHighlight(hl.id, { color: c })}
                              />
                            ))}
                          </div>

                          {/* 笔记编辑 */}
                          <textarea
                            placeholder="添加笔记..."
                            value={sidebarEditNote}
                            onChange={(e) => setSidebarEditNote(e.target.value)}
                            style={{
                              width: '100%', minHeight: '50px', padding: 'var(--space-2)',
                              fontSize: '12px', borderRadius: 'var(--radius-sm)',
                              border: '1px solid var(--color-border)',
                              backgroundColor: 'var(--color-bg-secondary)',
                              resize: 'vertical', color: 'var(--color-text-primary)'
                            }}
                          />

                          {/* 标签编辑 */}
                          <div style={{ marginTop: 'var(--space-2)' }}>
                            <TagInput
                              value={sidebarEditTags}
                              onChange={setSidebarEditTags}
                              allTags={Array.from(new Set((allTags || []).map(t => t.name || t.key || t).filter(Boolean)))}
                              placeholder="添加标签..."
                            />
                          </div>

                          {/* 操作按钮 */}
                          <div style={{ display: 'flex', gap: '6px', marginTop: 'var(--space-2)', justifyContent: 'space-between' }}>
                            <button
                              className="btn btn-ghost btn-sm"
                              style={{ color: 'var(--color-danger)', fontSize: '12px', padding: '4px 8px' }}
                              onClick={() => {
                                if (confirm('确定要删除这条高亮吗？')) {
                                  handleDeleteHighlight(hl.id);
                                  setSidebarEditingId(null);
                                }
                              }}
                            >
                              🗑️ 删除
                            </button>
                            <div style={{ display: 'flex', gap: '6px' }}>
                              <button
                                className="btn btn-ghost btn-sm"
                                style={{ fontSize: '12px', padding: '4px 8px' }}
                                onClick={() => setSidebarEditingId(null)}
                              >
                                取消
                              </button>
                              <button
                                className="btn btn-primary btn-sm"
                                style={{ fontSize: '12px', padding: '4px 8px' }}
                                onClick={() => {
                                  const isBlogHl = hasBlogTag(hl);
                                  const tagsObj = {};
                                  sidebarEditTags.forEach(t => tagsObj[t] = 1);
                                  if (!tagsObj['readerq']) tagsObj['readerq'] = 1;
                                  if (isBlogHl && !tagsObj['blog']) tagsObj['blog'] = 1;
                                  handleUpdateHighlight(hl.id, { note: sidebarEditNote, tags: tagsObj });
                                  setSidebarEditingId(null);
                                }}
                              >
                                保存
                              </button>
                            </div>
                          </div>
                        </div>
                      ) : (
                        /* ===== 非编辑态：显示笔记、标签和同步状态 ===== */
                        <>
                          {/* 高亮创建时间 */}
                          {hl.created_at && (
                            <div style={{ marginTop: 'var(--space-2)', fontSize: '11px', color: 'var(--color-text-tertiary)', display: 'flex', alignItems: 'center', gap: '4px' }}>
                              <Clock size={11} />
                              {new Date(hl.created_at).toLocaleString('zh-CN', { year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' })}
                            </div>
                          )}

                          {/* Verify Sync Status */}
                          <div style={{ marginTop: 'var(--space-2)', display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                            {verifyStatus[hl.id] ? (
                              <span style={{ fontSize: '11px', color: verifyStatus[hl.id].synced ? 'var(--color-success)' : 'var(--color-danger)' }}>
                                {verifyStatus[hl.id].synced ? <span style={{display:'flex', alignItems:'center', gap:'4px'}}><CheckCircle2 size={12}/>已同步至 Readwise</span> : <span style={{display:'flex', alignItems:'center', gap:'4px'}}><XCircle size={12}/>{verifyStatus[hl.id].message}</span>}
                              </span>
                            ) : isOfficial ? (
                              <span style={{ fontSize: '11px', color: 'var(--color-success)', display: 'flex', alignItems: 'center', gap: '4px' }}>
                                <CheckCircle2 size={12}/>官方标注已同步
                              </span>
                            ) : (
                              <span style={{ fontSize: '11px', color: 'var(--color-text-tertiary)' }}>未验证同步</span>
                            )}
                            
                            <div style={{ display: 'flex', gap: '4px' }}>
                              {/* 重新同步按钮（仅在验证失败时显示） */}
                              {verifyStatus[hl.id] && !verifyStatus[hl.id].synced && (
                                <button 
                                  className="btn btn-ghost btn-sm" 
                                  style={{ fontSize: '11px', padding: '2px 6px', height: 'auto', minHeight: 'auto', color: 'var(--color-accent)' }}
                                  disabled={verifyingHlId === hl.id}
                                  onClick={async (e) => {
                                    e.stopPropagation();
                                    setVerifyingHlId(hl.id);
                                    try {
                                      const res = await fetch('/api/highlights/resync', {
                                        method: 'POST',
                                        headers: { 'Content-Type': 'application/json' },
                                        body: JSON.stringify({ highlightId: hl.id }),
                                      });
                                      const data = await res.json();
                                      if (data.synced_to_readwise) {
                                        setVerifyStatus(prev => ({ ...prev, [hl.id]: { synced: true } }));
                                      } else {
                                        setVerifyStatus(prev => ({ ...prev, [hl.id]: { synced: false, message: data.error || '重新同步失败' } }));
                                      }
                                    } catch (err) {
                                      setVerifyStatus(prev => ({ ...prev, [hl.id]: { synced: false, message: '重新同步请求失败' } }));
                                    } finally {
                                      setVerifyingHlId(null);
                                    }
                                  }}
                                >
                                  {verifyingHlId === hl.id ? '同步中...' : '重新同步'}
                                </button>
                              )}
                              <button 
                                className="btn btn-ghost btn-sm" 
                                style={{ fontSize: '11px', padding: '2px 6px', height: 'auto', minHeight: 'auto' }}
                                disabled={verifyingHlId === hl.id}
                                onClick={async (e) => {
                                  e.stopPropagation();
                                  setVerifyingHlId(hl.id);
                                  try {
                                    const res = await fetch(`/api/highlights/${hl.id}/verify`);
                                    const data = await res.json();
                                    setVerifyStatus(prev => ({
                                      ...prev,
                                      [hl.id]: data.synced ? { synced: true } : { synced: false, message: data.message || '未找到' }
                                    }));
                                  } catch (err) {
                                    setVerifyStatus(prev => ({
                                      ...prev,
                                      [hl.id]: { synced: false, message: '验证请求失败' }
                                    }));
                                  } finally {
                                    setVerifyingHlId(null);
                                  }
                                }}
                              >
                                {verifyingHlId === hl.id ? '正在验证...' : '验证同步状态'}
                              </button>
                            </div>
                          </div>

                          {hl.note && (
                            <div style={{ marginTop: 'var(--space-2)', fontSize: '12px', color: 'var(--color-text-secondary)', fontStyle: 'italic' }}>
                              <span style={{ display: 'flex', alignItems: 'center', gap: '4px' }}><Edit3 size={12} /> {hl.note}</span>
                            </div>
                          )}
                          {extractTagNames(hl.tags).length > 0 && (
                            <div style={{ marginTop: 'var(--space-2)', display: 'flex', gap: '4px', flexWrap: 'wrap' }}>
                              {extractTagNames(hl.tags).map(t => (
                                <span key={t} style={{ fontSize: '11px', color: 'var(--color-text-tertiary)', background: 'var(--color-bg-tertiary)', padding: '2px 6px', borderRadius: '4px' }}>
                                  #{t}
                                </span>
                              ))}
                            </div>
                          )}
                        </>
                      )}
                    </div>
                  );})}
                  {isLoadingHighlights ? (
                    <div style={{ textAlign: 'center', color: 'var(--color-text-tertiary)', fontSize: '13px', marginTop: 'var(--space-4)' }}>
                      <div className="loading-spinner" style={{ width: '16px', height: '16px', margin: '0 auto var(--space-2)' }}></div>
                      加载中...
                    </div>
                  ) : highlightsError ? (
                    <div style={{ textAlign: 'center', color: 'var(--color-danger)', fontSize: '13px', marginTop: 'var(--space-4)', display: 'flex', flexDirection: 'column', gap: 'var(--space-3)', alignItems: 'center' }}>
                      <div>获取高亮失败</div>
                      <div style={{ fontSize: '12px', opacity: 0.8 }}>{highlightsError}</div>
                      <button 
                        className="btn btn-secondary btn-sm"
                        onClick={() => fetchHighlights(selectedDoc.id, { current: true })}
                        style={{ fontSize: '12px' }}
                      >
                        <span style={{ display: 'flex', alignItems: 'center', gap: '6px', justifyContent: 'center' }}><RefreshCw size={12} /> 重新加载</span>
                      </button>
                    </div>
                  ) : highlights.length === 0 ? (
                    <div style={{ textAlign: 'center', color: 'var(--color-text-tertiary)', fontSize: '13px', marginTop: 'var(--space-4)', display: 'flex', flexDirection: 'column', gap: 'var(--space-3)', alignItems: 'center' }}>
                      <div>暂无高亮。在左侧正文中划词即可添加。</div>
                      <div style={{ fontSize: '12px', color: 'var(--color-text-tertiary)' }}>
                        如有 Readwise 高亮，请先点击左侧栏的 <RefreshCw size={12} style={{ display: 'inline', verticalAlign: 'middle' }} /> 同步按钮同步数据。
                      </div>
                    </div>
                  ) : null}
                </div>
              </div>
            </div>
          )}

          {/* Chat Tab */}
          {rightPanelTab === 'chat' && (
            <GhostReader />
          )}

        </div>
      </div>
      </>
      )}
      </div>

      {/* --- TTS 播放控制条 --- */}
      {ttsState.isActive && (
        <div className="tts-control-bar" style={{
          borderTop: '1px solid var(--color-border)',
          backgroundColor: 'var(--color-bg-secondary)',
          animation: 'tts-slide-up 0.2s ease-out',
        }}>
          {/* 进度条 */}
          <div style={{
            width: '100%',
            height: '3px',
            backgroundColor: 'var(--color-border)',
            position: 'relative',
            overflow: 'hidden',
          }}>
            <div style={{
              position: 'absolute',
              top: 0,
              left: 0,
              height: '100%',
              width: `${(ttsState.progress * 100).toFixed(1)}%`,
              backgroundColor: 'var(--color-accent)',
              transition: 'width 0.3s ease',
            }} />
          </div>

          {/* 错误信息 */}
          {ttsState.error && (
            <div style={{
              fontSize: '11px',
              color: 'var(--color-danger)',
              padding: '4px 12px',
              lineHeight: 1.4,
            }}>
              {ttsState.error}
            </div>
          )}

          <div style={{
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            padding: '4px 12px',
          }}>
            {/* 朗读信息 */}
            <div style={{ display: 'flex', alignItems: 'center', gap: '6px', flex: 1, minWidth: 0 }}>
              <Volume2 size={14} style={{ color: 'var(--color-accent)', flexShrink: 0 }} />
              <span style={{ fontSize: '13px', color: 'var(--color-text-secondary)' }}>
                {ttsState.isPlaying ? '正在朗读...' : '已暂停'}
              </span>
              {ttsState.totalChunks > 0 && (
                <span style={{ fontSize: '11px', color: 'var(--color-text-tertiary)' }}>
                  {ttsState.currentChunk + 1}/{ttsState.totalChunks}
                </span>
              )}
            </div>

            {/* 控制按钮组 */}
            <div style={{ display: 'flex', alignItems: 'center', gap: '0' }}>
              {/* 上一段 */}
              <button
                className="btn-icon"
                onClick={previousChunk}
                disabled={ttsState.currentChunk <= 0}
                data-tooltip="上一段"
                style={{
                  opacity: ttsState.currentChunk > 0 ? 1 : 0.3,
                  cursor: ttsState.currentChunk > 0 ? 'pointer' : 'default',
                }}
              >
                <SkipBack size={16} />
              </button>
              {/* 播放/暂停 */}
              <button
                className="btn-icon"
                onClick={toggleTts}
                data-tooltip={ttsState.isPlaying ? '暂停' : '播放'}
                style={{ color: 'var(--color-accent)' }}
              >
                {ttsState.isPlaying ? <Pause size={18} /> : <Play size={18} />}
              </button>
              {/* 下一段 */}
              <button
                className="btn-icon"
                onClick={nextChunk}
                disabled={ttsState.currentChunk >= ttsState.totalChunks - 1}
                data-tooltip="下一段"
                style={{
                  opacity: ttsState.currentChunk < ttsState.totalChunks - 1 ? 1 : 0.3,
                  cursor: ttsState.currentChunk < ttsState.totalChunks - 1 ? 'pointer' : 'default',
                }}
              >
                <SkipForward size={16} />
              </button>
              {/* 关闭 */}
              <button
                className="btn-icon"
                onClick={stopTts}
                data-tooltip="关闭朗读"
                style={{ marginLeft: '4px' }}
              >
                <X size={14} style={{ opacity: 0.5 }} />
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
