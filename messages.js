export function initMmMessages({
  authenticatedRpc, activatePage, getOnlineReady, getOnlineUserId,
  getOwnPlayerId, avatarImage, avatarItem, avatarFormat, ownerUserId
}) {
  const $ = id => document.getElementById(id);
  const el = {
    page: $('mmLalatgramPage'), inboxPage: $('mmDmInboxPage'), composePage: $('mmDmComposePage'), composeOpen: $('mmDmComposeOpen'), composeBack: $('mmDmComposeBack'), search: $('mmDmSearchId'), searchButton: $('mmDmSearchButton'),
    profile: $('mmDmProfile'), inbox: $('mmDmInbox'),
    badge: $('mmDmNavBadge'), adminButton: $('mmDmAdminReportsButton'),
    adminReports: $('mmDmAdminReports'), conversation: $('mmDmConversation'),
    conversationTitle: $('mmDmConversationTitle'), conversationMessages: $('mmDmConversationMessages'),
    chatAvatar: $('mmDmChatAvatar'), conversationSubtitle: $('mmDmConversationSubtitle'),
    composer: $('mmDmComposer'), composerText: $('mmDmComposerText'), composerSend: $('mmDmComposerSend'), blockedNotice: $('mmDmBlockedNotice'),
    conversationBack: $('mmDmConversationBack'), block: $('mmDmBlockButton'), menu: $('mmDmConversationMenu'), menuReport: $('mmDmMenuReportPlayer'), menuBlock: $('mmDmMenuBlockPlayer'), menuDelete: $('mmDmMenuDeleteConversation'), reportTitle: $('mmDmReportTitle'),
    reportDialog: $('mmDmReportDialog'), reportReason: $('mmDmReportReason'), reportDetails: $('mmDmReportDetails'), reportSubmit: $('mmDmReportSubmit'),
    reportCancel: $('mmDmReportCancel'), status: $('mmDmStatus')
  };
  if (!el.page || !el.search) return { refresh() {}, openProfile() {} };

  let currentProfile = null;
  let currentConversation = null;
  let currentConversationProfile = null;
  let draftRecipientPlayerId = null;
  let currentMessages = [];
  let conversationViewToken = 0;
  let profileViewToken = 0;
  let busy = false;
  let refreshTimer = null;
  let unreadIndicatorTimer = null;
  let unreadIndicatorBusy = false;
  let blockStateTimer = null;
  let inboxLoaded = false;
  let reportTargetMessageId = null;
  let reportTargetPlayerId = null;
  let conversations = [];

  const rpc = async (name, args = {}) => {
    const result = await authenticatedRpc(name, args);
    if (result?.error) throw result.error;
    return result?.data;
  };
  const errorText = error => {
    const message = String(error?.message || error || '');
    const map = {
      player_not_found: 'بازیکنی با این شناسه پیدا نشد.',
      invalid_player_id: 'شناسه واردشده معتبر نیست.',
      invalid_message_length: 'پیام باید بین ۱ تا ۵۰۰ نویسه باشد.',
      messaging_blocked: 'امکان پیام‌دادن بین این دو بازیکن وجود ندارد.',
      message_rate_limited: 'تعداد پیام‌ها زیاد است؛ کمی بعد دوباره تلاش کن.',
      too_many_pending_requests: 'تعداد درخواست‌های در انتظار تو زیاد است.',
      report_rate_limited: 'تعداد گزارش‌ها زیاد است؛ کمی بعد تلاش کن.',
      message_already_reported: 'این پیام قبلاً گزارش شده است.',
      player_already_reported: 'این بازیکن قبلاً گزارش شده است.',
      cannot_report_self: 'نمی‌توانی خودت را گزارش کنی.'
    };
    for (const [key, value] of Object.entries(map)) if (message.includes(key)) return value;
    return 'عملیات انجام نشد. دوباره تلاش کن.';
  };
  const setStatus = (message, isError = false) => {
    if (!el.status) return;
    el.status.textContent = message || '';
    el.status.classList.toggle('is-error', Boolean(isError));
  };
  const formatDate = value => {
    if (!value) return '';
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? '' : date.toLocaleString('fa-IR', {month:'short',day:'numeric',hour:'2-digit',minute:'2-digit'});
  };
  const makeButton = (label, className, action) => {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = className || 'mm-dm-button';
    button.textContent = label;
    button.addEventListener('click', action);
    return button;
  };
  const avatarNode = (characterId, colour, alt) => {
    try {
      const node = avatarImage(characterId || 'robot', colour || 'blue', alt || 'آواتار بازیکن');
      node.classList.add('mm-dm-avatar');
      if (node instanceof HTMLImageElement) { node.loading = 'eager'; node.decoding = 'async'; }
      return node;
    } catch {
      const fallback = document.createElement('span');
      fallback.className = 'mm-dm-avatar-fallback';
      fallback.textContent = 'MM';
      return fallback;
    }
  };
  let inboxScrollTop = 0;
  const inboxScrollContainer = el.inbox?.closest('.mm-lalatgram-shell');
  const chatViewport = window.visualViewport;
  let chatViewportFrame = 0;
  let chatKeyboardBaselineHeight = 0;
  let chatComposerFocused = false;
  function syncChatVisualViewport() {
    if (!el.conversation || el.conversation.hidden || !document.body.classList.contains('mm-dm-chat-open')) {
      document.body.classList.remove('mm-chat-fullscreen-keyboard');
      return;
    }
    if (!chatViewport) return;
    if (chatViewportFrame) cancelAnimationFrame(chatViewportFrame);
    chatViewportFrame = requestAnimationFrame(() => {
      chatViewportFrame = 0;
      if (el.conversation.hidden || !document.body.classList.contains('mm-dm-chat-open')) return;
      const top = Math.max(0, chatViewport.offsetTop || 0);
      const height = Math.max(160, chatViewport.height || window.innerHeight);
      const keyboardOpen = chatComposerFocused && chatKeyboardBaselineHeight - height > 110;
      const fullscreen = Boolean(document.fullscreenElement || document.webkitFullscreenElement);
      document.body.classList.toggle('mm-chat-fullscreen-keyboard', keyboardOpen && fullscreen);
      el.conversation.style.setProperty('--mm-chat-visual-top', top + 'px');
      el.conversation.style.setProperty('--mm-chat-visual-height', height + 'px');
    });
  }
  if (chatViewport) {
    chatViewport.addEventListener('resize', syncChatVisualViewport);
    chatViewport.addEventListener('scroll', syncChatVisualViewport);
  }
  window.addEventListener('resize', syncChatVisualViewport);
  document.addEventListener('fullscreenchange', syncChatVisualViewport);
  document.addEventListener('webkitfullscreenchange', syncChatVisualViewport);
  el.composerText?.addEventListener('focus', () => {
    chatComposerFocused = true;
    if (!chatKeyboardBaselineHeight) {
      chatKeyboardBaselineHeight = chatViewport?.height || window.innerHeight;
    }
    syncChatVisualViewport();
  });
  el.composerText?.addEventListener('blur', () => {
    chatComposerFocused = false;
    document.body.classList.remove('mm-chat-fullscreen-keyboard');
  });
  const restoreInboxScroll = () => {
    if (!inboxScrollContainer) return;
    requestAnimationFrame(() => { inboxScrollContainer.scrollTop = inboxScrollTop; });
  };
  const hideConversation = () => {
    invalidateProfileView();
    conversationViewToken++;
    document.body.classList.remove('mm-dm-chat-open','mm-chat-fullscreen-keyboard');
    chatComposerFocused = false;
    chatKeyboardBaselineHeight = 0;
    el.conversation.style.removeProperty('--mm-chat-visual-top');
    el.conversation.style.removeProperty('--mm-chat-visual-height');
    el.conversation.style.removeProperty('--mm-chat-keyboard-lift');
    currentConversation = null;
    currentConversationProfile = null;
    if (el.blockedNotice) { el.blockedNotice.hidden = true; el.blockedNotice.replaceChildren(); }
    draftRecipientPlayerId = null;
    currentMessages = [];
    el.conversation.hidden = true;
    el.inbox.hidden = false;
    if (el.inboxPage) el.inboxPage.hidden = false;
    if (el.composePage) el.composePage.hidden = true;
    el.profile.hidden = true;
    el.composerText.value = '';
    restoreInboxScroll();
  };

  const invalidateProfileView = () => {
    profileViewToken++;
    if (el.searchButton) el.searchButton.disabled = false;
  };

  async function lookupProfile(playerId = el.search.value.trim()) {
    if (!getOnlineReady()) { setStatus('ابتدا اتصال بازی کامل شود.', true); return; }
    const id = String(playerId || '').trim();
    if (!id) { setStatus('شناسه بازیکن را وارد کن.', true); return; }
    const viewToken = ++profileViewToken;
    currentProfile = null;
    el.search.value = id;
    el.searchButton.disabled = true;
    if (el.inboxPage) el.inboxPage.hidden = true;
    if (el.composePage) el.composePage.hidden = false;
    el.profile.replaceChildren();
    el.profile.hidden = false;
    el.inbox.hidden = true;
    el.conversation.hidden = true;
    setStatus('در حال دریافت پروفایل…');
    try {
      const profile = await rpc('mm_dm_get_profile', {p_player_id:id});
      if (viewToken !== profileViewToken) return;
      currentProfile = profile;
      renderProfile(profile);
      setStatus('');
    } catch (error) {
      if (viewToken !== profileViewToken) return;
      currentProfile = null;
      const message = document.createElement('p');
      message.className = 'mm-dm-empty';
      message.textContent = errorText(error);
      el.profile.replaceChildren(message);
      setStatus('', true);
    } finally {
      if (viewToken === profileViewToken) el.searchButton.disabled = false;
    }
  }

  function renderProfile(profile) {
    el.profile.replaceChildren();
    const card = document.createElement('article');
    card.className = 'mm-dm-profile-card';
    const head = document.createElement('div');
    head.className = 'mm-dm-profile-head';
    head.append(avatarNode(profile.avatar?.character_id, profile.avatar?.colour));
    const meta = document.createElement('div');
    meta.className = 'mm-dm-profile-meta';
    const id = document.createElement('strong');
    id.textContent = profile.player_id || 'بازیکن';
    const subtitle = document.createElement('span');
    const avatarName = avatarItem(profile.avatar?.character_id || 'robot')?.[1] || 'ربات';
    subtitle.textContent = 'آواتار ' + avatarName;
    meta.append(id, subtitle);
    head.append(meta);
    card.append(head);

    const stats = document.createElement('div');
    stats.className = 'mm-dm-profile-stats';
    const addStat = (label, value) => {
      const item = document.createElement('div');
      item.className = 'mm-dm-stat';
      const strong = document.createElement('strong');
      strong.textContent = value;
      const span = document.createElement('span');
      span.textContent = label;
      item.append(strong, span);
      stats.append(item);
    };
    addStat('رتبه', profile.rank ? '#' + avatarFormat(profile.rank) : '—');
    addStat('ارتقاها', avatarFormat(profile.upgrade_count || 0));
    addStat('عضویت', profile.joined_at ? new Date(profile.joined_at).toLocaleDateString('fa-IR',{year:'numeric',month:'short'}) : '—');
    card.append(stats);

    if (profile.balance_visible && profile.balance !== null && profile.balance !== undefined) {
      const balance = document.createElement('p');
      balance.className = 'mm-dm-balance';
      balance.textContent = 'موجودی: ' + avatarFormat(profile.balance) + ' سکه';
      card.append(balance);
    } else {
      const hiddenBalance = document.createElement('p');
      hiddenBalance.className = 'mm-dm-balance mm-dm-muted';
      hiddenBalance.textContent = 'موجودی این بازیکن عمومی نیست.';
      card.append(hiddenBalance);
    }

    if (profile.is_me) {
      const visibility = document.createElement('label');
      visibility.className = 'mm-dm-visibility';
      const toggle = document.createElement('input');
      toggle.type = 'checkbox';
      toggle.checked = Boolean(profile.balance_public);
      toggle.addEventListener('change', async () => {
        toggle.disabled = true;
        try {
          await rpc('mm_dm_set_balance_visibility', {p_visible:toggle.checked});
          currentProfile = await rpc('mm_dm_get_profile', {p_player_id:profile.player_id});
          renderProfile(currentProfile);
          setStatus('تنظیم نمایش موجودی ذخیره شد.');
        } catch (error) {
          toggle.checked = !toggle.checked;
          setStatus(errorText(error), true);
        }
      });
      const label = document.createElement('span');
      label.textContent = 'نمایش عمومی موجودی سکه';
      visibility.append(toggle, label);
      card.append(visibility);
    } else {
      if (profile.is_blocked_me) {
        const note = document.createElement('p');
        note.className = 'mm-dm-muted';
        note.textContent = 'این بازیکن دریافت پیام از تو را محدود کرده است.';
        card.append(note);
      } else if (!profile.is_blocked_by_me) {
        const existing = conversations.find(item => item.other_player_id === profile.player_id);
        card.append(makeButton(existing ? 'بازکردن گفت‌وگو' : 'پیام دادن', 'mm-dm-button mm-dm-primary mm-dm-open-chat', async () => {
          if (existing) { await openConversation(existing); return; }
          startConversationDraft(profile);
        }));
      }
      card.append(makeButton(profile.is_blocked_by_me ? 'رفع مسدودیت' : 'مسدود کردن بازیکن',
        'mm-dm-button ' + (profile.is_blocked_by_me ? 'mm-dm-secondary mm-dm-unblock-profile' : 'mm-dm-danger mm-dm-block-profile'),
        async () => {
          try {
            await rpc(profile.is_blocked_by_me ? 'mm_dm_unblock_player' : 'mm_dm_block_player', {p_player_id:profile.player_id});
            await lookupProfile(profile.player_id);
            await refreshInbox();
            setStatus(profile.is_blocked_by_me ? 'مسدودیت برداشته شد.' : 'بازیکن مسدود شد.');
          } catch (error) { setStatus(errorText(error), true); }
        }));
    }
    el.profile.append(card);
  }

  function renderInbox(rows) {
    conversations = Array.isArray(rows) ? rows : [];
    const closeMenu = menu => {
      if (!menu) return;
      menu.hidden = true;
      menu.classList.remove('is-portal');
      menu.style.removeProperty('top');
      menu.style.removeProperty('left');
      menu.style.removeProperty('right');
      if (menu._mmHome) menu._mmHome.append(menu);
      menu._mmToggle?.setAttribute('aria-expanded','false');
    };
    if (el.inbox && !el.inbox.dataset.menuOutsideCloseBound) {
      el.inbox.dataset.menuOutsideCloseBound = '1';
      document.addEventListener('click', event => {
        const openMenus = document.querySelectorAll('#mmDmInbox .mm-dm-thread-menu:not([hidden]), .mm-dm-thread-menu.is-portal:not([hidden])');
        if (!openMenus.length || event.target.closest('.mm-dm-thread-menu, .mm-dm-thread-menu-toggle')) return;
        openMenus.forEach(closeOpenMenu => {
          if (closeOpenMenu._mmClose) closeOpenMenu._mmClose();
          else {
            closeOpenMenu.hidden = true;
            closeOpenMenu._mmToggle?.setAttribute('aria-expanded','false');
          }
        });
        event.stopPropagation();
      }, true);
    }
    document.querySelectorAll('.mm-dm-thread-menu.is-portal:not([hidden])').forEach(closeMenu);
    el.inbox.classList.remove('is-loading');
    el.inbox.replaceChildren();
    let unreadTotal = 0;
    for (const item of conversations) {
      unreadTotal += Number(item.unread_count || 0);
      const card = document.createElement('article');
      card.className = 'mm-dm-thread';
      card.setAttribute('role','button');
      card.tabIndex = 0;
      card.setAttribute('aria-label','بازکردن گفت‌وگو با ' + (item.other_player_id || 'بازیکن'));
      const openThread = () => {
        const openMenus = document.querySelectorAll('#mmDmInbox .mm-dm-thread-menu:not([hidden]), .mm-dm-thread-menu.is-portal:not([hidden])');
        if (openMenus.length) {
          openMenus.forEach(openMenu => {
            if (openMenu._mmClose) openMenu._mmClose();
            else closeMenu(openMenu);
          });
          return;
        }
        void openConversation(item);
      };
      card.addEventListener('click', openThread);
      card.addEventListener('keydown', event => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); openThread(); } });
      const head = document.createElement('div');
      head.className = 'mm-dm-thread-head';
      head.append(avatarNode(item.avatar_character_id,item.avatar_colour));
      const info = document.createElement('div');
      info.className = 'mm-dm-thread-info';
      const name = document.createElement('strong');
      name.textContent = item.other_player_id || 'بازیکن';
      const preview = document.createElement('span');
      preview.textContent = item.last_message || 'هنوز پیامی ثبت نشده است.';
      info.append(name,preview);
      head.append(info);
      const date = document.createElement('time');
      date.textContent = formatDate(item.last_message_at);
      head.append(date);
      card.append(head);
      const actions = document.createElement('div');
      actions.className = 'mm-dm-thread-actions';
      const menu = document.createElement('div');
      menu.className = 'mm-dm-thread-menu';
      menu.setAttribute('role','menu');
      menu.hidden = true;
      const menuButton = makeButton('⋮', 'mm-dm-thread-menu-toggle', event => {
        event.stopPropagation();
        document.querySelectorAll('#mmDmInbox .mm-dm-thread-menu:not([hidden]), .mm-dm-thread-menu.is-portal:not([hidden])').forEach(other => {
          if (other !== menu) other._mmClose ? other._mmClose() : closeMenu(other);
        });
        if (!menu.hidden) {
          closeMenu(menu);
          return;
        }
        const cardRect = card.getBoundingClientRect();
        menu._mmHome = actions;
        menu._mmToggle = menuButton;
        menu._mmClose = () => closeMenu(menu);
        menu.hidden = false;
        menu.classList.add('is-portal');
        document.body.append(menu);
        const menuWidth = menu.getBoundingClientRect().width || 154;
        const left = Math.max(8, Math.min(window.innerWidth - menuWidth - 8, cardRect.right - menuWidth));
        menu.style.top = Math.max(8, cardRect.top - 24) + 'px';
        menu.style.left = left + 'px';
        menuButton.setAttribute('aria-expanded','true');
      });
      menuButton.setAttribute('aria-label','گزینه‌های گفتگو');
      menuButton.setAttribute('aria-haspopup','menu');
      menuButton.setAttribute('aria-expanded','false');
      const reportPlayer = makeButton('گزارش بازیکن', 'mm-dm-thread-menu-item', event => {
        event.stopPropagation();
        closeMenu(menu);
        reportTargetMessageId = null;
        reportTargetPlayerId = item.other_player_id;
        if (el.reportTitle) el.reportTitle.textContent = 'گزارش بازیکن';
        el.reportDialog.hidden = false;
      });
      reportPlayer.setAttribute('role','menuitem');
      const blockPlayer = makeButton(item.is_blocked_by_me ? 'رفع محدودیت' : 'مسدود کردن بازیکن', 'mm-dm-thread-menu-item' + (item.is_blocked_by_me ? '' : ' danger'), async event => {
        event.stopPropagation();
        closeMenu(menu);
        try {
          await rpc(item.is_blocked_by_me ? 'mm_dm_unblock_player' : 'mm_dm_block_player',{p_player_id:item.other_player_id});
          await refreshInbox();
          setStatus(item.is_blocked_by_me ? 'مسدودیت برداشته شد.' : 'بازیکن مسدود شد.');
        } catch (error) { setStatus(errorText(error),true); }
      });
      blockPlayer.setAttribute('role','menuitem');
      const deleteConversation = makeButton('حذف گفتگو', 'mm-dm-thread-menu-item danger', async event => {
        event.stopPropagation();
        if (menu._mmClose) menu._mmClose();
        else {
          menu.hidden = true;
          menu.classList.remove('is-portal');
          menu.style.removeProperty('top');
          menu.style.removeProperty('left');
          menu.style.removeProperty('right');
          if (menu._mmHome) menu._mmHome.append(menu);
          menuButton.setAttribute('aria-expanded','false');
        }
        try {
          await rpc('mm_dm_delete_conversation',{p_conversation_id:item.conversation_id});
          await refreshInbox();
          setStatus('گفتگو از فهرست تو حذف شد؛ پیام‌ها برای طرف مقابل محفوظ هستند.');
        } catch (error) { setStatus(errorText(error),true); }
      });
      deleteConversation.setAttribute('role','menuitem');
      menu.append(reportPlayer,blockPlayer,deleteConversation);
      actions.append(menuButton);
      if (Number(item.unread_count || 0) > 0) {
        const unread = document.createElement('span');
        unread.className = 'mm-dm-unread';
        const unreadNumber = document.createElement('span');
        unreadNumber.className = 'mm-dm-unread-number';
        unreadNumber.style.fontSize = '13px';
        unreadNumber.style.transform = 'translateY(-0.8px)';

        unreadNumber.textContent = avatarFormat(item.unread_count);
        unread.append(unreadNumber);
        actions.append(unread);
      }
      actions.append(menu);
      card.append(actions);
      el.inbox.append(card);
    }
    if (!conversations.length) {
      const empty = document.createElement('p');
      empty.className = 'mm-dm-empty mm-dm-inbox-empty';
      empty.textContent = 'هنوز گفتگویی نداری';
      el.inbox.append(empty);
    }
    if (el.badge) {
      el.badge.textContent = unreadTotal > 99 ? '99+' : String(unreadTotal || '');
      el.badge.hidden = unreadTotal === 0;
    }
    const hasUnreadMessages = unreadTotal > 0;
    $('mmOpenMarketplace')?.classList.toggle('mm-has-unread', hasUnreadMessages);
    $('mmMarketLalatgramTab')?.classList.toggle('mm-has-unread', hasUnreadMessages);
  }

  async function refreshUnreadIndicators() {
    if (!getOnlineReady() || document.hidden || unreadIndicatorBusy) return;
    unreadIndicatorBusy = true;
    try {
      const rows = await rpc('mm_dm_list_conversations');
      const unreadTotal = (Array.isArray(rows) ? rows : []).reduce(
        (total, item) => total + Math.max(0, Number(item.unread_count || 0)), 0
      );
      const hasUnreadMessages = unreadTotal > 0;
      $('mmOpenMarketplace')?.classList.toggle('mm-has-unread', hasUnreadMessages);
      $('mmMarketLalatgramTab')?.classList.toggle('mm-has-unread', hasUnreadMessages);
      if (el.badge) {
        el.badge.textContent = unreadTotal > 99 ? '99+' : String(unreadTotal || '');
        el.badge.hidden = unreadTotal === 0;
      }
    } catch (error) {
      // Preserve the last known indicator state on transient background errors.
    } finally {
      unreadIndicatorBusy = false;
    }
  }

  async function refreshInbox() {
    if (!getOnlineReady()) return;
    const showInitialLoader = !inboxLoaded;
    if (showInitialLoader && el.inbox) {
      el.inbox.classList.add('is-loading');
      el.inbox.replaceChildren();
      const spinner = document.createElement('span');
      spinner.className = 'mm-dm-inbox-spinner';
      spinner.setAttribute('role', 'status');
      spinner.setAttribute('aria-label', 'در حال دریافت گفت‌وگوها');
      el.inbox.append(spinner);
    }
    try {
      const rows = await rpc('mm_dm_list_conversations');
      inboxLoaded = true;
      renderInbox(rows);
    } catch (error) {
      inboxLoaded = true;
      if (el.inbox) {
        el.inbox.classList.remove('is-loading');
        el.inbox.replaceChildren();
        const empty = document.createElement('p');
        empty.className = 'mm-dm-empty';
        empty.textContent = errorText(error);
        el.inbox.append(empty);
      }
    }
  }

  function setChatIdentity(profile) {
    if (el.chatAvatar) {
      el.chatAvatar.replaceChildren(avatarNode(profile?.avatar?.character_id, profile?.avatar?.colour, 'آواتار بازیکن'));
    }
    if (el.conversationTitle) {
      const playerId = profile?.player_id || currentConversation?.other_player_id || 'گفت‌وگو';
      el.conversationTitle.replaceChildren(document.createTextNode(playerId));
      if (playerId === 'MMTORFiN3') {
        const verified = document.createElement('img');
        verified.className = 'mm-owner-verified-badge';
        verified.src = 'assets/mm-verified-blue.svg';
        verified.alt = 'مالک تأییدشده';
        verified.title = 'مالک تأییدشده';
        el.conversationTitle.append(verified);
      }
    }
    if (el.conversationSubtitle) el.conversationSubtitle.textContent = 'پیام خصوصی';
  }

  function startConversationDraft(profile, {focusComposer = true} = {}) {
    invalidateProfileView();
    conversationViewToken++;
    chatKeyboardBaselineHeight = chatViewport?.height || window.innerHeight;
    chatComposerFocused = false;
    document.body.classList.remove('mm-chat-fullscreen-keyboard');
    document.body.classList.add('mm-dm-chat-open');
    draftRecipientPlayerId = profile.player_id;
    currentConversation = {other_player_id:profile.player_id,status:'draft'};
    currentConversationProfile = profile;
    currentMessages = [];
    el.profile.hidden = true;
    el.inbox.hidden = true;
    if (el.inboxPage) el.inboxPage.hidden = true;
    if (el.composePage) el.composePage.hidden = true;
    el.conversation.hidden = false;
    syncChatVisualViewport();
    setChatIdentity(profile);
    el.conversationMessages.replaceChildren();
    const hint = document.createElement('p');
    hint.className = 'mm-dm-empty';
    hint.textContent = 'پیامت را بنویس و ارسال کن.';
    el.conversationMessages.append(hint);
    el.composer.hidden = false;
    if (el.blockedNotice) { el.blockedNotice.hidden = true; el.blockedNotice.replaceChildren(); }
    el.composerText.value = '';
    if (focusComposer) el.composerText.focus();
    el.block.hidden = false;
    if (el.menu) el.menu.hidden = true;
    if (el.menuDelete) el.menuDelete.hidden = true;
    setStatus('');
  }

  async function openConversation(item, {allowBusy = false} = {}) {
    if (!item || (busy && !allowBusy)) return;
    invalidateProfileView();
    const viewToken = ++conversationViewToken;
    if (inboxScrollContainer) inboxScrollTop = inboxScrollContainer.scrollTop;
    chatKeyboardBaselineHeight = chatViewport?.height || window.innerHeight;
    chatComposerFocused = false;
    document.body.classList.remove('mm-chat-fullscreen-keyboard');
    document.body.classList.add('mm-dm-chat-open');
    draftRecipientPlayerId = null;
    currentConversation = item;
    el.composer.hidden = true;
    currentConversationProfile = null;
    if (el.blockedNotice) { el.blockedNotice.hidden = true; el.blockedNotice.replaceChildren(); }
    el.profile.hidden = true;
    el.inbox.hidden = true;
    if (el.inboxPage) el.inboxPage.hidden = true;
    if (el.composePage) el.composePage.hidden = true;
    el.conversation.hidden = false;
    syncChatVisualViewport();
    setChatIdentity({player_id:item.other_player_id});
    el.conversationMessages.replaceChildren();
    currentMessages = [];
    el.block.textContent = '⋮';
    if (el.menu) el.menu.hidden = true;
    if (el.menuDelete) el.menuDelete.hidden = false;
    try {
      const profile = await rpc('mm_dm_get_profile', {p_player_id:item.other_player_id});
      if (viewToken !== conversationViewToken || currentConversation?.conversation_id !== item.conversation_id) return;
      currentConversationProfile = profile;
      setChatIdentity(profile);
      renderConversationBlockState(profile);
      if (el.menuBlock) { el.menuBlock.textContent = profile.is_blocked_by_me ? 'رفع محدودیت' : 'مسدود کردن بازیکن'; el.menuBlock.classList.toggle('danger',!profile.is_blocked_by_me); }
    } catch {
      if (viewToken !== conversationViewToken || currentConversation?.conversation_id !== item.conversation_id) return;
      currentConversationProfile = null;
      setChatIdentity({player_id:item.other_player_id});
    }
    await loadMessages(viewToken, item.conversation_id);
  }

  async function loadMessages(viewToken = conversationViewToken, conversationId = currentConversation?.conversation_id) {
    if (!conversationId || !currentConversation || currentConversation.conversation_id !== conversationId) return;
    try {
      const rows = await rpc('mm_dm_list_messages', {p_conversation_id:conversationId,p_limit:80});
      if (viewToken !== conversationViewToken || currentConversation?.conversation_id !== conversationId) return;
      currentMessages = Array.isArray(rows) ? rows : [];
      renderMessages();
      await refreshInbox();
    } catch (error) {
      if (viewToken === conversationViewToken && currentConversation?.conversation_id === conversationId) setStatus(errorText(error),true);
    }
  }

  function renderConversationBlockState(profile = currentConversationProfile) {
    currentConversationProfile = profile || null;
    if (!el.blockedNotice) return;
    el.blockedNotice.replaceChildren();
    const blockedMe = Boolean(profile?.is_blocked_me);
    const blockedByMe = Boolean(profile?.is_blocked_by_me);
    const blocked = blockedMe || blockedByMe;
    el.composer.hidden = blocked || currentConversation?.status !== 'accepted';
    el.blockedNotice.hidden = !blocked;
    if (!blocked) return;
    if (blockedMe) {
      el.blockedNotice.textContent = 'شما مسدود شده‌اید';
      el.blockedNotice.className = 'mm-dm-blocked-notice is-blocked';
    } else {
      el.blockedNotice.className = 'mm-dm-blocked-notice is-unblock';
      el.blockedNotice.append(makeButton('رفع مسدودیت', 'mm-dm-unblock-inline', async () => {
        if (!currentConversation) return;
        try {
          await rpc('mm_dm_unblock_player',{p_player_id:currentConversation.other_player_id});
          const updated = await rpc('mm_dm_get_profile',{p_player_id:currentConversation.other_player_id});
          renderConversationBlockState(updated);
          if (el.menuBlock) { el.menuBlock.textContent = updated.is_blocked_by_me ? 'رفع محدودیت' : 'مسدود کردن بازیکن'; el.menuBlock.classList.toggle('danger',!updated.is_blocked_by_me); }
          await refreshInbox();
          setStatus('مسدودیت برداشته شد.');
        } catch (error) { setStatus(errorText(error),true); }
      }));
    }
  }

  async function refreshOpenConversationBlockState() {
    const conversation = currentConversation;
    if (!conversation || !el.page.classList.contains('page-active')) return;
    const viewToken = conversationViewToken;
    try {
      const profile = await rpc('mm_dm_get_profile', {p_player_id:conversation.other_player_id});
      if (viewToken !== conversationViewToken || currentConversation?.conversation_id !== conversation.conversation_id) return;
      currentConversationProfile = profile;
      renderConversationBlockState(profile);
      if (el.menuBlock) {
        el.menuBlock.textContent = profile.is_blocked_by_me ? 'رفع محدودیت' : 'مسدود کردن بازیکن';
        el.menuBlock.classList.toggle('danger', !profile.is_blocked_by_me);
      }
    } catch {}
  }

  function renderMessages() {
    el.conversationMessages.replaceChildren();
    for (const message of currentMessages) {
      const bubble = document.createElement('article');
      bubble.className = 'mm-dm-message' + (message.is_mine ? ' mine' : '');
      const author = document.createElement('strong');
      author.textContent = message.is_mine ? 'شما' : message.sender_player_id;
      const body = document.createElement('p');
      body.textContent = message.body;
      const time = document.createElement('time');
      time.textContent = formatDate(message.created_at);
      bubble.append(author,body,time);
      if (!message.is_mine) {
        bubble.append(makeButton('گزارش پیام', 'mm-dm-report-link', () => {
          reportTargetMessageId = message.id;
          reportTargetPlayerId = null;
          if (el.reportTitle) el.reportTitle.textContent = 'گزارش پیام';
          el.reportDialog.hidden = false;
        }));
      }
      el.conversationMessages.append(bubble);
    }
    el.conversationMessages.scrollTop = el.conversationMessages.scrollHeight;
    const canReply = currentConversation.status === 'accepted';
    el.composer.hidden = !canReply;
    renderConversationBlockState();
    el.block.hidden = false;
    setStatus('');
  }

  el.composer.addEventListener('submit', async event => {
    event.preventDefault();
    if (!currentConversation || currentConversationProfile?.is_blocked_me || currentConversationProfile?.is_blocked_by_me || (currentConversation.status !== 'accepted' && !draftRecipientPlayerId) || busy) return;
    const body = el.composerText.value.trim();
    if (!body) return;
    busy = true; el.composerSend.disabled = true;
    try {
      if (draftRecipientPlayerId) {
        const recipient = draftRecipientPlayerId;
        await rpc('mm_dm_send', {p_player_id:recipient,p_body:body});
        el.composerText.value = '';
        draftRecipientPlayerId = null;
        await refreshInbox();
        const created = conversations.find(item => item.other_player_id === recipient);
        if (created) await openConversation(created, {allowBusy:true});
        else setStatus('پیام ارسال شد.');
      } else {
        await rpc('mm_dm_send', {p_player_id:currentConversation.other_player_id,p_body:body});
        el.composerText.value = '';
        await loadMessages();
      }
    } catch (error) { setStatus(errorText(error),true); }
    finally { busy = false; el.composerSend.disabled = false; }
  });

  el.conversationBack.addEventListener('click', async () => {
    hideConversation();
    await refreshInbox();
    restoreInboxScroll();
  });
  el.composeOpen?.addEventListener('click', () => {
    invalidateProfileView();
    if (el.inboxPage) el.inboxPage.hidden = true;
    if (el.composePage) el.composePage.hidden = false;
    el.profile.hidden = true;
    setStatus('');
    el.search.value = '';
    requestAnimationFrame(() => el.search.focus());
  });
  el.composeBack?.addEventListener('click', () => {
    invalidateProfileView();
    if (el.composePage) el.composePage.hidden = true;
    if (el.inboxPage) el.inboxPage.hidden = false;
    el.profile.hidden = true;
    setStatus('');
  });
  el.searchButton.addEventListener('click', () => { void lookupProfile(); });
  el.search.addEventListener('keydown', event => { if (event.key === 'Enter') { event.preventDefault(); void lookupProfile(); } });
  el.block.addEventListener('click', () => {
    if (!currentConversation || !el.menu) return;
    el.menu.hidden = !el.menu.hidden;
    el.block.setAttribute('aria-expanded', String(!el.menu.hidden));
  });
  if (!el.page.dataset.conversationMenuOutsideCloseBound) {
    el.page.dataset.conversationMenuOutsideCloseBound = '1';
    document.addEventListener('click', event => {
      if (!el.menu || el.menu.hidden) return;
      if (event.target.closest('#mmDmConversationMenu, #mmDmBlockButton')) return;
      el.menu.hidden = true;
      el.block?.setAttribute('aria-expanded','false');
    });
  }
  if (el.menuReport) el.menuReport.addEventListener('click', () => {
    if (!currentConversation) return;
    reportTargetMessageId = null;
    reportTargetPlayerId = currentConversation.other_player_id;
    if (el.reportTitle) el.reportTitle.textContent = 'گزارش بازیکن';
    if (el.menu) el.menu.hidden = true;
    el.reportDialog.hidden = false;
  });
  if (el.menuBlock) el.menuBlock.addEventListener('click', async () => {
    if (!currentConversation) return;
    const playerId = currentConversation.other_player_id;
    const wasBlocked = Boolean(currentConversationProfile?.is_blocked_by_me);
    if (el.menu) el.menu.hidden = true;
    el.block?.setAttribute('aria-expanded','false');
    try {
      await rpc(wasBlocked ? 'mm_dm_unblock_player' : 'mm_dm_block_player',{p_player_id:playerId});
      const updated = await rpc('mm_dm_get_profile',{p_player_id:playerId});
      renderConversationBlockState(updated);
      if (el.menuBlock) { el.menuBlock.textContent = updated.is_blocked_by_me ? 'رفع محدودیت' : 'مسدود کردن بازیکن'; el.menuBlock.classList.toggle('danger',!updated.is_blocked_by_me); }
      await refreshInbox();
      setStatus(wasBlocked ? 'مسدودیت برداشته شد.' : 'بازیکن مسدود شد.');
    } catch (error) { setStatus(errorText(error),true); }
  });
  if (el.menuDelete) el.menuDelete.addEventListener('click', async () => {
    if (!currentConversation?.conversation_id) return;
    if (el.menu) el.menu.hidden = true;
    try {
      await rpc('mm_dm_delete_conversation',{p_conversation_id:currentConversation.conversation_id});
      hideConversation(); await refreshInbox();
      setStatus('گفتگو از فهرست تو حذف شد؛ پیام‌ها برای طرف مقابل محفوظ هستند.');
    } catch (error) { setStatus(errorText(error),true); }
  });
  el.reportCancel.addEventListener('click', () => {
    el.reportDialog.hidden = true; reportTargetMessageId = null; reportTargetPlayerId = null;
  });
  el.reportSubmit.addEventListener('click', async () => {
    if (!reportTargetMessageId && !reportTargetPlayerId) return;
    el.reportSubmit.disabled = true;
    try {
      if (reportTargetMessageId) {
        await rpc('mm_dm_report_message',{p_message_id:Number(reportTargetMessageId),p_reason:el.reportReason.value,p_details:el.reportDetails.value});
      } else {
        await rpc('mm_dm_report_player',{p_player_id:reportTargetPlayerId,p_reason:el.reportReason.value,p_details:el.reportDetails.value});
      }
      el.reportDialog.hidden = true; reportTargetMessageId = null; reportTargetPlayerId = null; el.reportDetails.value = '';
      setStatus('گزارش ثبت شد. ممنون از اطلاع‌رسانی.');
    } catch (error) { setStatus(errorText(error),true); }
    finally { el.reportSubmit.disabled = false; }
  });

  async function loadAdminReports() {
    try {
      const rows = await rpc('mm_dm_admin_list_reports');
      el.adminReports.replaceChildren();
      el.adminReports.hidden = false;
      for (const report of Array.isArray(rows) ? rows : []) {
        const card = document.createElement('article');
        card.className = 'mm-dm-report-card';
        const text = document.createElement('p');
        text.textContent = report.report_type === 'player'
          ? report.reporter_player_id + ' گزارش بازیکن ' + report.target_player_id + ' را ثبت کرد (' + report.reason + ')' + (report.details ? ' — ' + report.details : '')
          : report.reporter_player_id + ' ← ' + report.sender_player_id + ': ' + (report.message || '') + ' (' + report.reason + ')' + (report.details ? ' — ' + report.details : '');
        const resolve = makeButton('رسیدگی شد', 'mm-dm-button mm-dm-secondary', async () => {
          try { await rpc('mm_dm_admin_resolve_report',{p_report_id:report.id}); card.remove(); }
          catch (error) { setStatus(errorText(error),true); }
        });
        card.append(text,resolve); el.adminReports.append(card);
      }
      if (!rows?.length) {
        const empty = document.createElement('p'); empty.className='mm-dm-empty'; empty.textContent='گزارش باز وجود ندارد.'; el.adminReports.append(empty);
      }
    } catch (error) { setStatus(errorText(error),true); }
  }
  if (el.adminButton) {
    el.adminButton.hidden = getOnlineUserId() !== ownerUserId;
    el.adminButton.addEventListener('click', () => { void loadAdminReports(); });
  }

  function refresh() {
    if (!getOnlineReady()) return;
    if (el.adminButton) el.adminButton.hidden = getOnlineUserId() !== ownerUserId;
    void refreshInbox();
    void refreshUnreadIndicators();
    if (unreadIndicatorTimer) window.clearInterval(unreadIndicatorTimer);
    unreadIndicatorTimer = window.setInterval(() => {
      if (getOnlineReady() && !document.hidden) void refreshUnreadIndicators();
    }, 10000);
    if (refreshTimer) window.clearInterval(refreshTimer);
    if (blockStateTimer) window.clearInterval(blockStateTimer);
    refreshTimer = window.setInterval(() => {
      if (getOnlineReady() && !document.hidden && el.page.classList.contains('page-active')) {
        if (currentConversation) void loadMessages();
        else void refreshInbox();
      }
    }, 25000);
    blockStateTimer = window.setInterval(() => {
      if (getOnlineReady() && !document.hidden && currentConversation) void refreshOpenConversationBlockState();
    }, 5000);
  }
  function deactivate() {
    if (refreshTimer) window.clearInterval(refreshTimer);
    if (blockStateTimer) window.clearInterval(blockStateTimer);
    refreshTimer = null;
    blockStateTimer = null;
  }
  function openProfile(playerId) {
    if (playerId) {
      activatePage('leaderboard');
      void lookupProfile(playerId);
    }
  }
  window.addEventListener('mm-open-player-profile', event => {
    const playerId = event.detail?.playerId;
    if (playerId) openProfile(playerId);
  });
  async function openChatWithPlayer(playerId) {
    invalidateProfileView();
    const id = String(playerId || '').trim();
    if (!id) return;
    if (!getOnlineReady()) { activatePage('lalatgram'); setStatus('ابتدا اتصال بازی کامل شود.', true); return; }
    activatePage('lalatgram');
    if (el.composePage) el.composePage.hidden = true;
    if (el.profile) el.profile.hidden = true;
    if (el.inboxPage) el.inboxPage.hidden = false;
    if (el.inbox) el.inbox.hidden = false;
    await refreshInbox();
    let profile;
    try {
      profile = await rpc('mm_dm_get_profile', {p_player_id:id});
      currentProfile = profile;
    } catch (error) {
      currentProfile = null;
      setStatus(errorText(error), true);
      return;
    }
    if (!profile) return;
    if (profile.is_me) { setStatus('نمی‌توانی به خودت پیام بدهی.', true); return; }
    const existing = conversations.find(item => item.other_player_id === profile.player_id);
    if (existing) { await openConversation(existing); return; }
    if (profile.is_blocked_me || profile.is_blocked_by_me) { setStatus('امکان شروع گفت‌وگوی جدید وجود ندارد.', true); return; }
    startConversationDraft(profile, {focusComposer:false});
  }
  window.addEventListener('mm-open-player-chat', event => {
    void openChatWithPlayer(event.detail?.playerId);
  });
  // Start unread polling when the messaging module is created, not only after opening Lalatgram.
  if (!unreadIndicatorTimer) {
    void refreshUnreadIndicators();
    unreadIndicatorTimer = window.setInterval(() => {
      if (getOnlineReady() && !document.hidden) void refreshUnreadIndicators();
    }, 5000);
  }
  return { refresh, deactivate, openProfile, openChatWithPlayer, refreshInbox };
}
