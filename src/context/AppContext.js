'use client';

import { createContext, useContext, useState, useCallback, useEffect, useRef } from 'react';

const AppContext = createContext(null);

export function AppProvider({ children }) {
  const [documents, setDocuments] = useState([]);
  const [selectedDoc, _setSelectedDoc] = useState(null);
  const [currentView, setCurrentView] = useState('home'); // location or home view
  const [currentCategory, setCurrentCategory] = useState(null);
  const [currentTag, setCurrentTag] = useState(null);
  const [tags, setTags] = useState([]);
  const [stats, setStats] = useState({ total: 0, byLocation: {}, byCategory: {} });
  const [searchQuery, setSearchQuery] = useState('');
  const [debouncedSearchQuery, setDebouncedSearchQuery] = useState('');
  const [isLoading, setIsLoading] = useState(false);
  const [isSyncing, setIsSyncing] = useState(false);
  const [syncStatus, setSyncStatus] = useState('idle');
  const [syncProgress, setSyncProgress] = useState(null);
  const [syncCounts, setSyncCounts] = useState({ local: 0, remote: 0, lastSync: null });
  const [syncError, setSyncError] = useState(null);
  const [rightPanelTab, setRightPanelTab] = useState(null); // 'info', 'notebook', 'chat', null
  const lastNavSyncTimeRef = useRef(0);
  const fetchDocsAbortRef = useRef(null);

  // 搜索词 250ms 防抖（清空时立即生效）
  useEffect(() => {
    if (!searchQuery) {
      setDebouncedSearchQuery('');
      return;
    }
    const timer = setTimeout(() => {
      setDebouncedSearchQuery(searchQuery);
    }, 250);
    return () => clearTimeout(timer);
  }, [searchQuery]);
  
  // 兼容现有的 showAiPanel 逻辑（支持布尔值与函数式 updater）
  const showAiPanel = rightPanelTab === 'chat';
  const setShowAiPanel = useCallback((showOrFn) => {
    setRightPanelTab(prev => {
      const isCurrentlyChat = prev === 'chat';
      const nextShow = typeof showOrFn === 'function' ? showOrFn(isCurrentlyChat) : showOrFn;
      return nextShow ? 'chat' : null;
    });
  }, []);

  // 轮询右侧面板状态：'info' (信息) -> 'notebook' (笔记) -> 'chat' (AI 助手) -> null (收拢)
  const cycleRightPanelTab = useCallback(() => {
    setRightPanelTab(prev => {
      if (prev === 'info') return 'notebook';
      if (prev === 'notebook') return 'chat';
      if (prev === 'chat') return null;
      return 'info';
    });
  }, []);
  const [showCommandPalette, setShowCommandPalette] = useState(false);
  const [showSettings, setShowSettings] = useState(false);
  const [showAddUrl, setShowAddUrl] = useState(false);
  const [showTagsManager, setShowTagsManager] = useState(false);
  const [showOnboardingWizard, setShowOnboardingWizard] = useState(false);
  const [isReopeningOnboarding, setIsReopeningOnboarding] = useState(false);

  const launchOnboardingWizard = useCallback(() => {
    setIsReopeningOnboarding(true);
    setShowOnboardingWizard(true);
  }, []);
  const [sidebarCollapsed, setSidebarCollapsed] = useState(false);
  const [docListMode, setDocListMode] = useState('full'); // 'full' (380px卡片) | 'slim' (200px单行) | 'micro' (68px图标轨)
  const [isContentLoading, setIsContentLoading] = useState(false);
  const [contentError, setContentError] = useState(null);
  const [toast, setToast] = useState(null); // { message, type: 'info' | 'success' | 'warning' | 'error', id }

  const showToast = useCallback((message, type = 'info', duration = 3000) => {
    const id = Date.now();
    setToast({ message, type, id });
    if (duration > 0) {
      setTimeout(() => {
        setToast(prev => (prev && prev.id === id ? null : prev));
      }, duration);
    }
  }, []);

  const notifyArticlesUpdated = useCallback(() => {
    if (typeof window !== 'undefined') {
      window.dispatchEvent(new CustomEvent('readerq:articles-updated'));
    }
  }, []);

  // 单篇文档正文按需同步
  const fetchDocumentDetails = useCallback(async (id) => {
    if (!id) return;
    setIsContentLoading(true);
    setContentError(null);
    try {
      const res = await fetch(`/api/readwise/documents?id=${id}`);
      const fullDoc = await res.json();
      if (res.ok && fullDoc && !fullDoc.error) {
        _setSelectedDoc(prev => (prev && prev.id === id ? fullDoc : prev));
        // 更新列表中的正文与博客缓存，以便下次直接秒开
        setDocuments(prevDocs =>
          prevDocs.map(doc => (doc.id === id ? {
            ...doc,
            html_content: fullDoc.html_content,
            blog_content: fullDoc.blog_content,
            has_blog: fullDoc.blog_content ? 1 : 0,
          } : doc))
        );
      } else {
        console.warn('按需同步文档正文提示:', fullDoc?.error || '文档尚在生成中');
      }
    } catch (err) {
      console.warn('按需同步文档正文捕获异常:', err);
    } finally {
      setIsContentLoading(false);
    }
  }, []);

  const setSelectedDoc = useCallback((doc) => {
    _setSelectedDoc(doc);
    if (doc && (!doc.html_content || doc.html_content.trim() === '')) {
      fetchDocumentDetails(doc.id);
    } else {
      setIsContentLoading(false);
      setContentError(null);
    }
  }, [fetchDocumentDetails]);

  const [page, setPage] = useState(1);
  const [hasMore, setHasMore] = useState(true);
  const [isFetchingMore, setIsFetchingMore] = useState(false);

  // 获取文档（内置 AbortController 防过期响应覆盖）
  const fetchDocuments = useCallback(async (options = {}) => {
    const currentPage = options.page || 1;
    let controller = null;
    
    if (currentPage === 1) {
      if (fetchDocsAbortRef.current) {
        fetchDocsAbortRef.current.abort();
      }
      controller = new AbortController();
      fetchDocsAbortRef.current = controller;
      setIsLoading(true);
    } else {
      setIsFetchingMore(true);
    }
    
    try {
      const params = new URLSearchParams();
      const location = options.location !== undefined ? options.location : currentView;
      if (location && location !== 'all') params.set('location', location);
      const effectiveCategory = options.category !== undefined ? options.category : currentCategory;
      if (effectiveCategory) params.set('category', effectiveCategory);
      const effectiveTag = options.tag !== undefined ? options.tag : currentTag;
      if (effectiveTag) params.set('tag', effectiveTag);
      const effectiveSearch = options.search !== undefined ? options.search : debouncedSearchQuery;
      if (effectiveSearch) params.set('search', effectiveSearch);
      if (options.sync) params.set('sync', 'true');
      params.set('page', currentPage);
      params.set('limit', 50);

      const res = await fetch(`/api/readwise/documents?${params.toString()}`, {
        ...(controller ? { signal: controller.signal } : {})
      });
      const data = await res.json();

      if (controller && controller.signal.aborted) return;
      if (data.error) throw new Error(data.error);

      if (currentPage === 1) {
        setDocuments(data.documents || []);
      } else {
        setDocuments(prev => {
          // 去重合并
          const existingIds = new Set(prev.map(d => d.id));
          const newDocs = (data.documents || []).filter(d => !existingIds.has(d.id));
          return [...prev, ...newDocs];
        });
      }
      
      setHasMore((data.documents || []).length === 50);
      setPage(currentPage);
      
      if (data.stats && currentPage === 1) setStats(data.stats);
    } catch (err) {
      if (err?.name === 'AbortError') return;
      console.error('获取文档失败:', err);
    } finally {
      if (currentPage === 1) {
        if (!controller || !controller.signal.aborted) {
          setIsLoading(false);
        }
      } else {
        setIsFetchingMore(false);
      }
    }
  }, [currentView, currentCategory, currentTag, debouncedSearchQuery]);

  // 检查同步状态
  const checkSyncStatus = useCallback(async () => {
    try {
      const res = await fetch('/api/readwise/sync/status');
      const data = await res.json();
      
      setSyncStatus(data.status);
      setSyncProgress(data.progress);
      setSyncError(data.error);
      setSyncCounts({
        local: data.localCount,
        remote: data.remoteCount,
        lastSync: data.lastSyncTime
      });

      if (data.status === 'syncing' || data.status === 'canceling') {
        setIsSyncing(true);
      } else {
        if (isSyncing) {
          // 如果刚从 syncing 变为 idle/canceled/error，触发文档刷新与广播通知
          fetchDocuments();
          fetchTags();
          notifyArticlesUpdated();
        }
        setIsSyncing(false);
      }
    } catch (e) {
      console.error('获取同步状态失败:', e);
    }
  }, [isSyncing, fetchDocuments, notifyArticlesUpdated]);

  // 定期轮询同步状态
  useEffect(() => {
    // 首次加载检查一次状态
    checkSyncStatus();

    // 如果正在同步，每秒轮询一次；如果空闲，为了防止其他端发起同步，每 10 秒轮询一次
    const interval = setInterval(checkSyncStatus, isSyncing ? 1000 : 10000);
    return () => clearInterval(interval);
  }, [isSyncing, checkSyncStatus]);

  // 同步数据 (修改为后台执行模式)
  const syncData = useCallback(async (options = {}) => {
    const full = typeof options === 'boolean' ? options : !!options.full;
    const location = typeof options === 'object' ? options.location : null;
    if (isSyncing) return;
    setIsSyncing(true);
    setSyncStatus('syncing');
    setSyncError(null);

    try {
      const res = await fetch('/api/readwise/sync', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ full, location }),
      });
      const data = await res.json();
      
      if (!data.success) {
        throw new Error(data.error || '同步启动失败');
      }
      
      // 触发一次立即状态检查
      checkSyncStatus();
    } catch (error) {
      console.error('同步错误:', error);
      setSyncError(error.message);
      setIsSyncing(false);
      setSyncStatus('error');
    }
  }, [isSyncing, checkSyncStatus]);

  // 取消同步
  const cancelSync = useCallback(async () => {
    if (!isSyncing || syncStatus === 'canceling') return;
    setSyncStatus('canceling');
    try {
      await fetch('/api/readwise/sync/cancel', { method: 'POST' });
    } catch (e) {
      console.error('取消同步发送失败:', e);
    }
  }, [isSyncing, syncStatus]);

  // 保存新文档
  const saveDocument = useCallback(async (url) => {
    try {
      const res = await fetch('/api/readwise/save', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ url }),
      });
      const data = await res.json();
      if (data.error) throw new Error(data.error);
      await fetchDocuments();
      notifyArticlesUpdated();
      showToast('文章保存成功', 'success');
      return data;
    } catch (err) {
      console.error('保存文档失败:', err);
      showToast(err.message || '保存文档失败', 'error');
      throw err;
    }
  }, [fetchDocuments, notifyArticlesUpdated, showToast]);

  // 批量移动文档 (支持单 string id 或 string[] 数组)
  const batchMoveDocuments = useCallback(async (ids, location) => {
    try {
      const idArray = Array.isArray(ids) ? ids : [ids];
      if (idArray.length === 0) return true;

      // 乐观更新 selectedDoc 的 location
      _setSelectedDoc(prev => (prev && idArray.includes(prev.id) ? { ...prev, location } : prev));

      // 乐观更新列表
      setDocuments(prev => prev.filter(doc => {
        if (idArray.includes(doc.id)) {
          if (currentView === 'all') return true;
          if (currentView === location) return true;
          if (['new', 'later', 'archive', 'trash', 'feed'].includes(currentView)) return false;
        }
        return true;
      }).map(doc => idArray.includes(doc.id) ? { ...doc, location } : doc));

      const res = await fetch('/api/readwise/documents/batch-move', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ ids: idArray, location })
      });
      const data = await res.json();
      if (data.error) throw new Error(data.error);
      
      // Toast 提醒
      let msg = '操作成功';
      if (location === 'archive') msg = '已将文章移至归档';
      else if (location === 'later') msg = '已移至稍后阅读';
      else if (location === 'new') msg = '已移至收件箱';
      else if (location === 'trash') msg = '已移入垃圾箱';
      showToast(msg, 'success');

      notifyArticlesUpdated();
      await fetchDocuments();
      return true;
    } catch (err) {
      console.error('批量移动文档失败:', err);
    }
  }, [currentView, fetchDocuments]);

  // 批量彻底物理删除文档 (支持单 string id 或 string[] 数组)
  const batchDeleteDocuments = useCallback(async (ids) => {
    try {
      const idArray = Array.isArray(ids) ? ids : [ids];
      if (idArray.length === 0) return true;

      // 乐观更新：过滤掉要彻底删除的文档
      setDocuments(prev => prev.filter(doc => !idArray.includes(doc.id)));
      
      const res = await fetch('/api/readwise/documents/batch-delete', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ ids: idArray })
      });
      const data = await res.json();
      if (data.error) throw new Error(data.error);

      // 如果当前选中的文档被物理删除了，重置 selectedDoc 为 null
      _setSelectedDoc(prev => (prev && idArray.includes(prev.id) ? null : prev));
      
      return true;
    } catch (err) {
      console.error('批量物理删除文档失败:', err);
      fetchDocuments({ page: 1 });
      throw err;
    }
  }, [fetchDocuments]);

  // 清空垃圾箱：删除本地 SQLite 与 Readwise 云端中所有的垃圾箱文章（不受前端 50 条分页限制）
  const emptyTrash = useCallback(async () => {
    try {
      setDocuments(prev => prev.filter(doc => doc.location !== 'trash'));
      _setSelectedDoc(prev => (prev && prev.location === 'trash' ? null : prev));

      const res = await fetch('/api/readwise/documents/batch-delete', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ emptyTrash: true })
      });
      const data = await res.json();
      if (data.error) throw new Error(data.error);

      if (Array.isArray(data.deletedIds) && data.deletedIds.length > 0) {
        const deletedSet = new Set(data.deletedIds);
        _setSelectedDoc(prev => (prev && deletedSet.has(prev.id) ? null : prev));
      }

      notifyArticlesUpdated();
      await fetchDocuments({ page: 1 });
      showToast('垃圾箱已清空', 'success');
      return true;
    } catch (err) {
      console.error('清空垃圾箱失败:', err);
      fetchDocuments({ page: 1 });
      showToast('清空垃圾箱失败', 'error');
    }
  }, [fetchDocuments, notifyArticlesUpdated, showToast]);

  // 切换视图
  const switchView = useCallback((view) => {
    setCurrentView(view);
    setCurrentCategory(null);
    setCurrentTag(null);
    setSelectedDoc(null);

    // 当点击“首页”(home)、“全部”(all)、“收件箱”(new) 时，带 15s 防抖在后台静默发起增量同步刷新
    if (['home', 'all', 'new'].includes(view)) {
      const now = Date.now();
      if (now - lastNavSyncTimeRef.current > 15000) {
        lastNavSyncTimeRef.current = now;
        syncData({ full: false });
      }
    }
  }, [syncData]);

  // 切换类别
  const switchCategory = useCallback((category) => {
    setCurrentCategory(category);
    setCurrentView('all');
    setCurrentTag(null);
    setSelectedDoc(null);
  }, []);

  // 切换标签
  const switchTag = useCallback((tag) => {
    setCurrentTag(tag);
    setCurrentView('all');
    setCurrentCategory(null);
    setSelectedDoc(null);
  }, []);

  // 局部更新文档信息（避免全量拉取）
  const updateDocumentLocally = useCallback((id, updates) => {
    setDocuments(prevDocs => 
      prevDocs.map(doc => doc.id === id ? { ...doc, ...updates } : doc)
    );
    _setSelectedDoc(prev => (prev && prev.id === id ? { ...prev, ...updates } : prev));
  }, []);

  // 获取所有标签 (包含最后使用时间，并按最新使用时间降序排列)
  const fetchTags = useCallback(async () => {
    try {
      const res = await fetch('/api/tags?detailed=true');
      const data = await res.json();
      if (data.tags && Array.isArray(data.tags)) {
        const sorted = [...data.tags].sort((a, b) => {
          const timeA = a.last_used_at ? new Date(a.last_used_at).getTime() : 0;
          const timeB = b.last_used_at ? new Date(b.last_used_at).getTime() : 0;
          if (timeA !== timeB) return timeB - timeA;
          return (b.total_count || 0) - (a.total_count || 0);
        });
        setTags(sorted);
      }
    } catch (err) {
      console.error('获取标签列表失败:', err);
    }
  }, []);

  const [isSidebarInit, setIsSidebarInit] = useState(false);

  // 初始化加载 Sidebar 收起状态
  useEffect(() => {
    if (typeof window !== 'undefined') {
      const saved = localStorage.getItem('readerq_sidebar_collapsed');
      if (saved !== null) {
        setSidebarCollapsed(saved === 'true');
      }
      const savedMode = localStorage.getItem('readerq_doclist_mode');
      if (savedMode && ['full', 'slim'].includes(savedMode)) {
        setDocListMode(savedMode);
      } else {
        setDocListMode('full');
      }
    }
    fetch('/api/settings')
      .then(res => res.json())
      .then(data => {
        if (data) {
          if (data.ui_sidebar_collapsed !== undefined && data.ui_sidebar_collapsed !== '') {
            setSidebarCollapsed(data.ui_sidebar_collapsed === 'true');
          }
          if (data.ui_doclist_mode && ['full', 'slim'].includes(data.ui_doclist_mode)) {
            setDocListMode(data.ui_doclist_mode);
          }
          // 自动检测是否为首次启动：如果未完成向导且缺少关键凭证，则触发配置向导
          const isCompleted = data.onboarding_completed === 'true';
          const hasReadwise = data.readwise_token_set || !!data.env_readwise_token;
          const hasAi = data.openai_api_key_set || !!data.env_openai_api_key;
          if (!isCompleted && (!hasReadwise || !hasAi)) {
            setIsReopeningOnboarding(false);
            setShowOnboardingWizard(true);
          }
        }
      })
      .catch(() => {})
      .finally(() => setIsSidebarInit(true));
  }, []);

  // 当 sidebarCollapsed 或 docListMode 发生变更时持久化保存
  useEffect(() => {
    if (!isSidebarInit) return;
    localStorage.setItem('readerq_sidebar_collapsed', sidebarCollapsed.toString());
    localStorage.setItem('readerq_doclist_mode', docListMode);
    fetch('/api/settings', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        ui_sidebar_collapsed: sidebarCollapsed.toString(),
        ui_doclist_mode: docListMode,
      }),
    }).catch(() => {});
  }, [sidebarCollapsed, docListMode, isSidebarInit]);

  // 初始化加载标签
  useEffect(() => {
    fetchTags();
  }, [fetchTags]);

  // 初始加载及视图/分类/标签/防抖搜索变化时统一拉取文档列表（消除重复请求）
  useEffect(() => {
    fetchDocuments({ page: 1 });
    return () => {
      if (fetchDocsAbortRef.current) {
        fetchDocsAbortRef.current.abort();
      }
    };
  }, [fetchDocuments]);

  const value = {
    documents,
    selectedDoc,
    setSelectedDoc,
    updateDocumentLocally,
    currentView,
    currentCategory,
    currentTag,
    tags,
    stats,
    searchQuery,
    setSearchQuery,
    isLoading,
    isSyncing,
    syncStatus,
    syncProgress,
    syncCounts,
    syncError,
    page,
    hasMore,
    isFetchingMore,
    showAiPanel,
    setShowAiPanel,
    showCommandPalette,
    setShowCommandPalette,
    rightPanelTab,
    setRightPanelTab,
    cycleRightPanelTab,
    showSettings,
    setShowSettings,
    showAddUrl,
    setShowAddUrl,
    showTagsManager,
    setShowTagsManager,
    showOnboardingWizard,
    setShowOnboardingWizard,
    isReopeningOnboarding,
    launchOnboardingWizard,
    sidebarCollapsed,
    setSidebarCollapsed,
    docListMode,
    setDocListMode,
    isContentLoading,
    contentError,
    toast,
    showToast,
    notifyArticlesUpdated,
    fetchDocuments,
    fetchDocumentDetails,
    syncData,
    cancelSync,
    saveDocument,
    batchMoveDocuments,
    batchDeleteDocuments,
    emptyTrash,
    switchView,
    switchCategory,
    switchTag,
  };

  return <AppContext.Provider value={value}>{children}</AppContext.Provider>;
}

export function useApp() {
  const context = useContext(AppContext);
  if (!context) {
    throw new Error('useApp 必须在 AppProvider 中使用');
  }
  return context;
}
