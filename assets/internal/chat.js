(() => {
  'use strict';
  const $ = id => document.getElementById(id);
  const scroll = $('scroll'), messages = $('messages'), composer = $('composer');
  let state = null, revision = 0, composing = false, mention = null, mentionIndex = 0, focus = '';
  let droppingFiles = false;
  let modelPane = 'root', pendingModelChoice = null, migrationTarget = null, paneAnimation;
  const popupOpen = window.perchPopupOpen, fadePopup = window.perchFadePopup;
  let followsBottom = true, anchor = null, applying = false, lastUser = '', edit = '';
  let restoredLayout = '';
  const layoutSize = () => [scroll.clientWidth,scroll.clientHeight,messages.scrollHeight].join(':');
  const fadeTop = $('scroll-fade-top'), fadeBottom = $('scroll-fade-bottom');
  const syncScrollFade = () => {
    const remaining = Math.max(0, scroll.scrollHeight - scroll.clientHeight - scroll.scrollTop);
    fadeTop.style.opacity = Math.max(0, Math.min(1, scroll.scrollTop / 32)).toFixed(3);
    fadeBottom.style.opacity = Math.max(0, Math.min(1, remaining / 32)).toFixed(3);
  };
  const cards = new Map(), selections = new Map(), fileCards = new Set();
  let toolbarPointer = null, hoveredToolbarChoice = null;
  function updateToolbarHover(target) {
    const choice = target?.closest(':is(#model-list,.agent-control-menu) button:not(:disabled)');
    const next = choice && !choice.closest('[inert],[hidden]') ? choice : null;
    if (next === hoveredToolbarChoice) return;
    hoveredToolbarChoice?.classList.remove('hovered');
    next?.classList.add('hovered');
    hoveredToolbarChoice = next;
  }
  function refreshToolbarHover() {
    updateToolbarHover(toolbarPointer ? document.elementFromPoint(...toolbarPointer) : null);
  }
  window.nativeCitationHover = true;
  window.updateChatHover = (x,y) => {
    toolbarPointer = Number.isFinite(x) && Number.isFinite(y) ? [x,y] : null;
    const target = toolbarPointer ? document.elementFromPoint(x,y) : null;
    for (const card of cards.values()) card.root.classList.toggle('hovered',card.root === target?.closest('.message'));
    for (const element of messages.querySelectorAll('.icon-button,.followup-send,.markdown pre'))
      element.classList.toggle('hovered',!!target && element.contains(target));
    target?.closest('#models,.agent-control-menu')?.toggleAttribute('data-pointer-menu',true);
    updateToolbarHover(target);
    trackTimestamp(target?.closest('.message time[data-full]') || null);
    return !!target?.closest('#toolbar') || (!!target?.closest('#models') && !target.closest('#model-search'));
  };
  const graphemes = new Intl.Segmenter(undefined,{granularity:'grapheme'});
  const characterCount = value => Array.from(graphemes.segment(value)).length;
  const escapeHTML = value => String(value).replace(/[&<>"']/g, ch => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[ch]));
  function formatTimestamp(value) {
    const date = new Date(value), now = new Date();
    if (!value || Number.isNaN(date.getTime())) return {label:value || '',title:value || ''};
    const pad = number => String(number).padStart(2, '0');
    const day = (year, month, dayOfMonth) => new Date(year, month, dayOfMonth).getTime();
    const days = Math.round((day(now.getFullYear(), now.getMonth(), now.getDate())
      - day(date.getFullYear(), date.getMonth(), date.getDate())) / 86400000);
    const time = `${pad(date.getHours())}:${pad(date.getMinutes())}`;
    const monthDay = `${date.getMonth() + 1}月${date.getDate()}日`;
    const relative = days === 0 ? '今天' : days === 1 ? '昨天' : days === 2 ? '前天' : '';
    const prefix = relative || (date.getFullYear() === now.getFullYear() ? monthDay : `${date.getFullYear()}年${monthDay}`);
    return {
      label:`${prefix} ${time}`,
      title:`${date.getFullYear()}年${monthDay} ${time}:${pad(date.getSeconds())}`,
      dateTime:date.toISOString()
    };
  }
  const send = (action, data = {}) => {
    if (state) window.webkit.messageHandlers.perchInternal.postMessage({action, owner:state.owner, conversation:state.conversation, ...data});
  };
  const node = (tag, className = '', text = '') => {
    const element = document.createElement(tag); element.className = className; element.textContent = text; return element;
  };
  const button = (label, run, className = '') => {
    const element = node('button', className, label); element.type = 'button'; element.onclick = run; return element;
  };
  const paths = {
    folder:'M3 6h7l2 2h9v12H3Z',
    shield:'M12 3 5 6v5c0 4 3 7 7 10 4-3 7-6 7-10V6z',
    caret:'m7 10 5 5 5-5',
    plus:'M12 4v16M4 12h16', send:'M12 20V4m-6 6 6-6 6 6', stop:'M7 7h10v10H7z',
    globe:'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM3 12h18M12 3c-5 5-5 13 0 18 5-5 5-13 0-18Z',
    close:'m6 6 12 12M6 18 18 6', copy:'M8 8h12v13H8zM16 8V3H3v13h5',
    edit:'M4 10h10a6 6 0 0 1 0 12M4 10l6-6M4 10l6 6',
    fork:'M12 21v-7c0-4-4-6-8-10M12 14c0-4 4-6 8-10', fill:'M12 4v16M4 12h16',
    quote:'M3 13V9a5 5 0 0 1 5-5v3a2 2 0 0 0-2 2h4v10H3ZM14 13V9a5 5 0 0 1 5-5v3a2 2 0 0 0-2 2h4v10h-7Z',
    photo:'M3 4h18v16H3ZM3 17l6-6 5 5 3-3 4 4M16 8h.01',
    document:'M14 3H5v18h14V8ZM14 3v5h5M8 12h8M8 16h8',
    right:'M4 12h16m-6-6 6 6-6 6',
    chevron:'m9 5 7 7-7 7', chevronDown:'m6 9 6 6 6-6', check:'m5 12 4 4L19 6',
    bubble:'M5 4h14a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2h-7l-5 4v-4H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2ZM7 11h.01M12 11h.01M17 11h.01',
    quoteBubble:'M5 3h14a2 2 0 0 1 2 2v11a2 2 0 0 1-2 2h-7l-5 4v-4H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2ZM7 8h3v4H7v-1m7-3h3v4h-3v-1',
    removeFile:'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z',
    refresh:'M20 12a8 8 0 1 1-2.6-5.9M20 4v5h-5',
    spark:'M10 3c1 4.5 3.5 7 8 8-4.5 1-7 3.5-8 8-1-4.5-3.5-7-8-8 4.5-1 7-3.5 8-8Zm10 0v5m-2.5-2.5h5',
    pencil:'M4 20h4l10.5-10.5a2.1 2.1 0 0 0-3-3L5 17v3ZM14 7l3 3',
    target:'M12 3a9 9 0 1 0 9 9M12 7a5 5 0 1 0 5 5m-5 0 8-8m-4 0h4v4', pause:'M8 5v14M16 5v14', play:'M8 5v14l11-7Z',
    sliders:'M4 7h9M17 7h3M4 17h3M11 17h9M15 4v6M9 14v6',
    more:'M12 5h.01M12 12h.01M12 19h.01', external:'M12 4h8v8m0-8-9 9m7 1v6H4V6h6'
  };
  function icon(name) {
    const svg = document.createElementNS('http://www.w3.org/2000/svg','svg');
    svg.setAttribute('viewBox','0 0 24 24'); svg.setAttribute('class','icon'); svg.setAttribute('aria-hidden','true');
    const path = document.createElementNS(svg.namespaceURI,'path'); path.setAttribute('d',paths[name]); svg.append(path);
    if (name === 'fork') {
      const heads=document.createElementNS(svg.namespaceURI,'path');heads.setAttribute('d','M3 3l1 7 6-6ZM21 3l-1 7-6-6Z');
      heads.setAttribute('fill','currentColor');heads.setAttribute('stroke','none');svg.append(heads);
    }
    if (name === 'removeFile') {
      path.setAttribute('fill','currentColor');path.setAttribute('stroke','none');
      const cross=document.createElementNS(svg.namespaceURI,'path');cross.setAttribute('d','M8 8l8 8M8 16l8-8');
      cross.setAttribute('stroke','var(--perch-mint)');svg.append(cross);
    }
    return svg;
  }
  function chevron() {
    const ns='http://www.w3.org/2000/svg', svg=document.createElementNS(ns,'svg');
    svg.setAttribute('class','chev'); svg.setAttribute('viewBox','0 0 12 12'); svg.setAttribute('aria-hidden','true');
    for (const [className,d] of [['arrow-right','M4.6 2.5 8.1 6l-3.5 3.5'],['arrow-down','M2.5 4.6 6 8.1l3.5-3.5']]) {
      const path=document.createElementNS(ns,'path'); path.setAttribute('class',className); path.setAttribute('d',d);
      path.setAttribute('stroke','url(#perch-chevron-gradient)'); svg.append(path);
    }
    return svg;
  }
  {
    const ns='http://www.w3.org/2000/svg', svg=document.createElementNS(ns,'svg');
    svg.setAttribute('width','0'); svg.setAttribute('height','0'); svg.setAttribute('aria-hidden','true'); svg.style.position='absolute';
    const defs=document.createElementNS(ns,'defs'), gradient=document.createElementNS(ns,'linearGradient');
    gradient.id='perch-chevron-gradient'; gradient.setAttribute('x1','2'); gradient.setAttribute('y1','2');
    gradient.setAttribute('x2','10'); gradient.setAttribute('y2','10'); gradient.setAttribute('gradientUnits','userSpaceOnUse');
    for (const [offset,color] of [['0','#a9bad2'],['1','#6d8bb6']]) {
      const stop=document.createElementNS(ns,'stop'); stop.setAttribute('offset',offset); stop.setAttribute('stop-color',color); gradient.append(stop);
    }
    defs.append(gradient); svg.append(defs); document.body.append(svg);
  }
  function summaryNode(className = '', label = '') {
    const summary=node('summary',className); summary.append(chevron(),node('span','summary-label',label)); return summary;
  }
  const executorPicker = window.perchAgentPicker(icon, id => send('chatExecutor', id ? {id} : {mode:'chat'}));
  function iconButton(name, label, run) {
    const b = button('',run,'icon-button'); b.append(icon(name)); b.title = label; b.setAttribute('aria-label',label); return b;
  }
  let queueEditing = null;
  function syncEditingBanner() {
    if (!state) return;
    const editingQueue = !!queueEditing;
    $('editing').hidden = !state.edit && !editingQueue;
    text($('edit-label'), editingQueue ? '编辑排队消息 · 回车更新并发送'
      : (state.fork ? 'Fork · 发送后创建新对话' : '重新编辑 · 发送后替换后续对话'));
    preserve('editGlyph',$('editing'),editingQueue ? 'queue-edit' : String(state.fork),() => {
      $('editing').querySelector('svg')?.remove();
      $('editing').prepend(icon(editingQueue ? 'pencil' : (state.fork ? 'fork' : 'pencil')));
    });
  }
  function renderQueueList(force = false) {
    if (!state) return;
    const list=$('queue-list');
    if (force) list.signature=undefined;
    preserve('signature',list,signature(state.queue),() => {
      if (queueEditing && !state.queue.some(item => item.id === queueEditing.id)) queueEditing = null;
      list.replaceChildren(...state.queue.map((item,index) => {
        const editing=!!queueEditing && queueEditing.id === item.id;
        const row=node('div','queue-item'+(editing?' editing':''));
        const label=node('span','grow truncate queue-text',editing ? '在输入框中继续编辑…' : (item.question || '附件消息'));
        row.append(node('span','queue-index',String(index+1)),label);
        if (item.files) row.append(node('span','queue-files',`附件 ${item.files}`));
        const actions=node('span','queue-actions');
        if (item.needsPageRemoval) {
          const removePages=node('button','small','移除失效网页引用');
          removePages.onclick=() => send('removeQueuePages',{id:item.id});
          actions.append(removePages);
        }
        actions.append(iconButton('pencil','编辑排队消息',() => startQueueEdit(item)),
          iconButton('close','移除待发送消息',() => removeQueueItem(item)));
        row.append(actions);return row;
      }));
    });
  }
  function restoreComposerDraft(draft) {
    setComposerText(draft || '', {resetUndo:true});
    setComposerSelection(composerPlain().length, composerPlain().length);
    autosizeComposer();
    if (state) publish('draft');
    updateSend();
  }
  function finishQueueEdit({ commit = false, notify = true, restoreDraft = true } = {}) {
    if (!queueEditing) return;
    const editing = queueEditing;
    const value = composerPlain().trim();
    queueEditing = null;
    if (commit && value) {
      const item = state?.queue?.find(entry => entry.id === editing.id);
      if (item) item.question = value;
      restoreComposerDraft(editing.previousDraft);
      send('updateQueue', { id: editing.id, question: value });
    } else {
      restoreComposerDraft(editing.previousDraft);
      if (notify) send('endQueueEdit', { id: editing.id });
    }
    renderQueueList(true);
    syncEditingBanner();
  }
  function cancelQueueEdit({ restoreDraft = true, notify = true } = {}) {
    finishQueueEdit({ commit: false, notify, restoreDraft });
  }
  function submitQueueEdit() {
    const value = composerPlain().trim();
    if (!value) { text($('length-error'),'请输入内容。'); return; }
    if (value.length > 8000) { text($('length-error'),'问题最多 8,000 字。'); return; }
    mention=null; renderMention();
    text($('length-error'),'');
    finishQueueEdit({ commit: true });
    composer.focus();
  }
  function startQueueEdit(item) {
    if (queueEditing) finishQueueEdit({ notify: true });
    queueEditing = { id: item.id, previousDraft: composerPlain() };
    setComposerText(item.question || '', {resetUndo:true});
    setComposerSelection(composerPlain().length, composerPlain().length);
    composer.focus();
    autosizeComposer();
    publish('draft');
    updateSend();
    send('startQueueEdit', { id: item.id });
    renderQueueList(true);
    syncEditingBanner();
  }
  function removeQueueItem(item) {
    if (queueEditing && queueEditing.id === item.id) cancelQueueEdit({ notify: false });
    send('removeQueue', { id: item.id });
  }
  for (const [id,name] of [['attach','plus'],['send','send'],['stop','stop'],['search-enabled','globe']]) $(id).append(icon(name));
  $('agent-directory').prepend(icon('folder'));
  for(const id of ['agent-directory','agent-permission-mode']) {
    const caret=icon('caret');caret.classList.add('toolbar-caret');$(id).append(caret);
  }
  $('agent-permission-mode').prepend(icon('shield'));
  $('migration-dismiss').append(icon('close'));
  function text(element, value) { if (element.textContent !== value) element.textContent = value; }
  const parseTimestamp = value => { const ms = Date.parse(value || ''); return Number.isFinite(ms) ? ms : null; };
  const formatDuration = seconds => {
    if (!Number.isFinite(seconds)) return '';
    const total = Math.max(0, seconds);
    if (total >= 60) return `${Math.floor(total / 60)}m ${Math.floor(total % 60)}s`;
    return `${total.toFixed(1)}s`;
  };
  function applyTaskProcess(card) {
    const open = !!card.processOpen;
    card.process.classList.toggle('open', open);
    card.processHeader.setAttribute('aria-expanded', String(open));
    if ('inert' in card.processBody) card.processBody.inert = !open;
  }
  function updateTaskProcessLabel(card, value, active, answered) {
    const now = Date.now();
    if (active) {
      if (!card.processStart) card.processStart = card.processUserTime && card.processUserTime <= now ? card.processUserTime : now;
      card.processLabel.textContent = answered
        ? `任务耗时 ${formatDuration((now - card.processStart) / 1000)}`
        : `任务进行中 · ${formatDuration((now - card.processStart) / 1000)}`;
      card.processState.textContent = answered ? '' : (value.phase || '处理中');
      card.processDot.hidden = answered;
      return;
    }
    let duration = null;
    if (value.timestamp && card.processUserTime) {
      const end = parseTimestamp(value.timestamp);
      if (end && end > card.processUserTime) duration = (end - card.processUserTime) / 1000;
    }
    if (duration === null && card.processLive && card.processStart) {
      const end = card.processEnd || now;
      duration = (end - card.processStart) / 1000;
    }
    card.processLabel.textContent = duration === null ? '任务过程' : `任务耗时 ${formatDuration(duration)}`;
    card.processState.textContent = '';
    card.processDot.hidden = true;
  }
  function updateTaskProcess(card, value, active, answered, visible) {
    card.process.hidden = !visible;
    if (!visible) { card.processAnswered = false; return; }
    const now = Date.now();
    if (active) {
      card.processLive = true;
      if (!card.processStart) card.processStart = card.processUserTime && card.processUserTime <= now ? card.processUserTime : now;
    }
    const wasAnswered = card.processAnswered;
    card.processAnswered = !!answered;
    if (card.processOpen === null) {
      card.processOpen = active && !answered ? !!state.expandTaskProcess : false;
    } else if (!card.processUserToggled && active && !answered) {
      card.processOpen = !!state.expandTaskProcess;
    }
    if (answered && !wasAnswered) card.processOpen = false;
    if (!active && card.processLive && !card.processEnd) card.processEnd = now;
    applyTaskProcess(card);
    updateTaskProcessLabel(card, value, active, !!answered);
  }
  setInterval(() => {
    if (!state || document.hidden) return;
    for (const card of cards.values()) {
      if (card.processActive && !card.process.hidden) updateTaskProcessLabel(card, card.lastValue || {}, true, card.processAnswered);
    }
  }, 250);
  const timestampTip = node('div','timestamp-tip');
  let timestampTimer = 0, timestampTarget = null;
  document.body.append(timestampTip);
  const placeTimestampTip = target => {
    const rect = target.getBoundingClientRect();
    timestampTip.textContent = target.dataset.full;
    timestampTip.classList.add('visible');
    const width = timestampTip.offsetWidth, height = timestampTip.offsetHeight;
    const left = Math.max(8, Math.min(rect.left + rect.width / 2 - width / 2, innerWidth - width - 8));
    const top = rect.top - height - 8 < 8 ? rect.bottom + 8 : rect.top - height - 8;
    timestampTip.style.left = `${Math.round(left)}px`;
    timestampTip.style.top = `${Math.round(top)}px`;
  };
  function trackTimestamp(target) {
    if (target === timestampTarget) return;
    clearTimeout(timestampTimer);
    timestampTarget = target;
    if (!target) { timestampTip.classList.remove('visible'); return; }
    if (timestampTip.classList.contains('visible')) placeTimestampTip(target);
    else timestampTimer = setTimeout(() => { if (timestampTarget === target) placeTimestampTip(target); }, 1000);
  }
  scroll.addEventListener('scroll', () => {
    clearTimeout(timestampTimer);
    timestampTarget = null;
    timestampTip.classList.remove('visible');
  }, {passive:true});
  // NSDictionary bridge keys have no stable order; DOM identity must depend on values.
  const signature = value => JSON.stringify(value,(_,item) => item && typeof item === 'object' && !Array.isArray(item)
    ? Object.fromEntries(Object.keys(item).sort().map(key => [key,item[key]])) : item);
  function preserve(key, element, signature, render) {
    if (element[key] === signature) return;
    element[key] = signature; render();
  }
  function link(title, url) {
    const a = node('a','',title);
    try {
      const parsed = new URL(url);
      if (['http:','https:'].includes(parsed.protocol) && !parsed.username && !parsed.password) {
        a.href = parsed.href; a.onclick = event => { event.preventDefault(); send('open',{url:parsed.href}); };
      }
    } catch (_) {}
    return a;
  }
  function localFileLink(a,path,messageID) {
    a.title=path;
    a.onclick=event=>{event.preventDefault();send('openFile',{id:messageID,path});};
    a.oncontextmenu=event=>{
      event.preventDefault();send('fileMenu',{id:messageID,path,x:event.clientX,y:event.clientY});
    };
  }
  window.answerRootForSelection = selection => {
    const element = selection?.anchorNode?.nodeType === 1 ? selection.anchorNode : selection?.anchorNode?.parentElement;
    const answer=element?.closest('.markdown');
    return answer?.closest('.message') || answer;
  };
  window.perchMarkdown = payload => {
    if (payload.quote) {
      const root = window.answerRootForSelection(getSelection());
      if (root) send('quote',{id:root.closest('.message').dataset.id,text:payload.quote,range:payload.range});
    } else if (payload.removeQuote) {
      send('removeQuote',{id:payload.messageID,text:payload.text});
    } else send('markdown',{id:payload.messageID,payload});
  };
  window.updateDiagramBounds = () => {};
  const style = node('style'); style.textContent = ''; document.head.append(style);
  window.perchDiagramStyle = css => { style.textContent = css; };
  function capture(allowBottomFollow = true) {
    if (!state || applying || !cards.size || scroll.clientHeight === 0) return;
    // Layout-generated scroll events can arrive before ResizeObserver; preserve the previous anchor first.
    if (layoutSize() !== restoredLayout) { restore(); return; }
    const top = scroll.getBoundingClientRect().top;
    const visible = Array.from(messages.children).filter(card => card.dataset.id && !card.hidden);
    const card = visible.find(card => card.getBoundingClientRect().bottom > top) || visible.at(-1);
    if (!card) return;
    anchor = {messageID:card.dataset.id,offset:top-card.getBoundingClientRect().top};
    followsBottom = allowBottomFollow && scroll.scrollHeight-scroll.clientHeight-scroll.scrollTop < 4;
    send('reading',{id:anchor.messageID,offset:anchor.offset});
  }
  function restore() {
    if (!state || scroll.clientHeight === 0) return;
    restoredLayout = layoutSize();
    if (activeDisclosures > 0) return;
    applying = true;
    if (followsBottom) scroll.scrollTop = scroll.scrollHeight;
    else if (anchor) {
      let card = cards.get(anchor.messageID)?.root;
      if (card?.hidden && card.dataset.goalGroup) {
        anchor = {messageID:card.dataset.goalGroup,offset:0};
        card = cards.get(anchor.messageID)?.root;
      }
      if (card) scroll.scrollTop += card.getBoundingClientRect().top-scroll.getBoundingClientRect().top+anchor.offset;
    }
    applying = false;
    syncScrollFade();
  }
  let activeDisclosures = 0;
  const disclosureStates = new WeakMap(), manualDisclosures = new WeakSet();
  function anchorDisclosure(summary) {
    summary.addEventListener('click', event => {
      if (event.defaultPrevented) return;
      event.preventDefault();
      manualDisclosures.add(summary.parentElement);
      animateDisclosure(summary.parentElement, summary);
    });
  }
  function animateDisclosure(details, summary) {
    const top = summary.getBoundingClientRect().top;
    const pin = () => {
      const delta = summary.getBoundingClientRect().top - top;
      if (Math.abs(delta) > 0.5) scroll.scrollTop += delta;
    };
    const running = disclosureStates.get(details);
    if (running) running.finish();
    const opening = !details.open;
    const reduce = document.hidden || matchMedia('(prefers-reduced-motion: reduce)').matches || typeof details.animate !== 'function';
    if (reduce) {
      details.open = opening;
      pin(); restoredLayout = layoutSize(); capture(false);
      return;
    }
    const start = details.getBoundingClientRect().height;
    if (opening) details.open = true;
    const end = opening ? details.getBoundingClientRect().height : summary.getBoundingClientRect().height;
    if (!(end > 0) || Math.abs(end - start) < 0.5) {
      details.open = opening;
      pin(); restoredLayout = layoutSize(); capture(false);
      return;
    }
    const state = {opening, frame: 0, animation: null, done: false};
    state.finish = () => {
      if (state.done) return;
      state.done = true;
      if (disclosureStates.get(details) === state) disclosureStates.delete(details);
      cancelAnimationFrame(state.frame);
      state.animation?.cancel();
      details.classList.remove('disclosure-closing');
      details.style.height = ''; details.style.overflow = '';
      details.open = state.opening;
      activeDisclosures = Math.max(0, activeDisclosures - 1);
      pin(); restoredLayout = layoutSize(); capture(false);
    };
    if (!opening) details.classList.add('disclosure-closing');
    details.style.overflow = 'hidden';
    const animation = details.animate(
      [{height: `${start}px`}, {height: `${end}px`}],
      {duration: 240, easing: 'cubic-bezier(.2,.7,.2,1)'});
    state.animation = animation;
    activeDisclosures += 1;
    disclosureStates.set(details, state);
    const tick = () => {
      if (state.done) return;
      pin();
      state.frame = requestAnimationFrame(tick);
    };
    state.frame = requestAnimationFrame(tick);
    animation.onfinish = () => state.finish();
  }
  let scrolling = false;
  scroll.addEventListener('scroll',() => {
    syncScrollFade();
    if (applying) return;
    window.updateCitationHover?.(null,null);
    window.perchMarkdown({citation:{action:'clear'}});
    window.quoteViewport = {top:0,bottom:scroll.getBoundingClientRect().bottom};
    window.updateQuoteSelection?.();
    if (!scrolling) { scrolling = true; requestAnimationFrame(() => { scrolling = false; capture(); }); }
  });
  scroll.addEventListener('wheel',() => { followsBottom = false; requestAnimationFrame(() => capture()); },{passive:true});
  scroll.addEventListener('keydown',event => {
    if (['PageUp','PageDown','Home','End','ArrowUp','ArrowDown',' '].includes(event.key)) followsBottom = false;
  });
  document.addEventListener('mousedown',() => {window.updateCitationHover?.(null,null);window.perchMarkdown({citation:{action:'clear'}});});
  document.addEventListener('mousemove',event => {
    if (event.buttons) window.perchMarkdown({citation:{action:'clear'}});
  });
  new ResizeObserver(() => { restore(); syncScrollFade(); window.quoteViewport = {top:0,bottom:scroll.getBoundingClientRect().bottom}; }).observe(messages);
  new ResizeObserver(() => { restore(); syncScrollFade(); }).observe(scroll);
  syncScrollFade();

  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  const reveals = new Map(), glyphClass = 'chat-reveal-glyph';
  const measure = document.createElement('canvas').getContext('2d'), widths = new Map();
  let revealFrame = 0, revealTime = 0, revealFont = '';
  const canReveal = () => state?.revealDuration > 0 && followsBottom && !document.hidden && !reducedMotion.matches;
  const selected = root => {
    const selection = getSelection();
    return selection?.rangeCount && !selection.isCollapsed && selection.getRangeAt(0).intersectsNode(root);
  };
  function showGlyph(glyph, keepNode) {
    glyph.style.opacity = '';
    if (!keepNode && glyph.isConnected) glyph.replaceWith(glyph.firstChild);
  }
  function finishReveal(root) {
    const stream = reveals.get(root);
    if (!stream) return;
    const keep = selected(root);
    for (const item of stream.items) showGlyph(item.glyph,keep);
    reveals.delete(root);
  }
  function finishReveals() {
    for (const root of reveals.keys()) finishReveal(root);
    cancelAnimationFrame(revealFrame); revealFrame = revealTime = 0;
  }
  function animateReveal(time) {
    revealFrame = 0;
    const dt = revealTime ? Math.min(32,time-revealTime) : 0;
    revealTime = time;
    if (!canReveal()) {finishReveals();return;}
    for (const [root,stream] of reveals) {
      if (!root.isConnected || (stream.thinking && !root.parentElement.open) || selected(root)) {
        finishReveal(root);continue;
      }
      const pending = stream.items.reduce((n,item) => n + (item.born === null),0);
      let release = 0;
      if (pending) {
        const target = Math.min(650,Math.max(55,pending/0.13));
        stream.speed += (target-stream.speed)*(1-Math.exp(-dt/60));
        stream.credit += stream.speed*dt/1000;
        release = Math.min(pending,Math.floor(stream.credit));
        stream.credit -= release;
      } else {
        stream.speed *= Math.exp(-dt/60);
        stream.credit = 0;
      }
      for (const item of stream.items) {
        if (item.born !== null) continue;
        if (!release) break;
        release--; item.born = time; stream.head = item.middle;
      }
      const edge = state.revealWidth, duration = state.revealDuration;
      stream.items = stream.items.filter(item => {
        if (item.born === null) return true;
        item.progress = edge ? Math.min(1,Math.max(item.progress,(stream.head-item.middle)/edge,(time-item.born)/duration)) : 1;
        if (item.progress === 1) {showGlyph(item.glyph,false);return false;}
        item.glyph.style.opacity = String(0.03 + 0.97*(1-Math.log1p(5*(1-item.progress))/Math.log(6)));
        return true;
      });
      if (!stream.items.length) reveals.delete(root);
    }
    if (reveals.size) revealFrame = requestAnimationFrame(animateReveal);
    else revealTime = 0;
  }
  function bindReveal(root, previous, thinking = false) {
    let stream = reveals.get(root);
    const full = root.textContent, value = full.trimEnd();
    let common = previous.length;
    if (!value.startsWith(previous)) {
      common = 0;
      while (common < previous.length && previous[common] === value[common]) common++;
    }
    // Rebind the unfinished tail after a Markdown commit. Its time and distance
    // belong to the stream, so the next packet cannot reset an earlier fade.
    const old = new Map(stream?.items.filter(item => item.end <= common).map(item => [item.start,item]));
    const from = Math.max(0,value.length-192,Math.min(common,...old.keys()));
    if (from >= value.length) {finishReveal(root);return;}
    stream ??= {thinking,items:[],speed:0,credit:0,distance:0,head:0};
    const font = getComputedStyle(root);
    const key = `${font.fontWeight} ${font.fontSize} ${font.fontFamily}`;
    if (measure && key !== revealFont) {measure.font = revealFont = key;widths.clear();}
    const walker = document.createTreeWalker(root,NodeFilter.SHOW_TEXT);
    let last = root;
    while (last.lastChild) last = last.lastChild;
    walker.currentNode = last;
    let offset = full.length;
    const groups = [];
    for (let tail = last.nodeType === Node.TEXT_NODE ? last : walker.previousNode(); tail && offset > from; tail = walker.previousNode()) {
      const end = offset;
      offset -= tail.length;
      if (tail.parentElement.closest('math,.perch-math')) continue;
      if (!thinking && tail.parentElement.closest('pre,code,table,blockquote,svg,button,.mermaid-diagram,.quoted-text,a')) continue;
      const start = Math.max(0,from-offset), limit = Math.min(end,value.length)-offset;
      if (start < limit) groups.push({tail,offset,start,limit});
    }
    stream.items = [];
    for (const {tail,offset,start,limit} of groups.reverse()) {
      const fragment = document.createDocumentFragment();
      let cursor = 0;
      // Start at a complete grapheme even when the bounded tail begins inside one.
      const boundary = graphemes.segment(tail.data).containing(start).index;
      for (const {segment,index} of graphemes.segment(tail.data.slice(boundary,limit))) {
        if (!segment.trim()) continue;
        const at = boundary + index, position = offset+at;
        let item = old.get(position);
        if (!item) {
          if (position < common || (common < previous.length && previous.length-common > 2)) continue;
          if (!widths.has(segment)) {
            if (widths.size >= 512) widths.clear();
            widths.set(segment,measure?.measureText(segment).width ?? parseFloat(font.fontSize));
          }
          const width = widths.get(segment);
          item = {start:position,end:position+segment.length,middle:stream.distance+width/2,born:null,progress:0};
          stream.distance += width;
        }
        if (at > cursor) fragment.append(tail.data.slice(cursor,at));
        const glyph = node('span',glyphClass,segment);
        glyph.style.opacity = item.glyph?.style.opacity || '0';
        fragment.append(glyph);
        stream.items.push(Object.assign(item,{glyph}));
        cursor = at+segment.length;
      }
      if (cursor) {
        fragment.append(tail.data.slice(cursor));
        tail.replaceWith(fragment);
      }
    }
    if (!stream.items.length) {reveals.delete(root);return;}
    reveals.set(root,stream);
    if (!revealFrame) revealFrame = requestAnimationFrame(animateReveal);
  }
  document.addEventListener('visibilitychange',() => {if (document.hidden) finishReveals();});

  async function markdown(card, value, active = false) {
    if (!window.marked || !window.DOMPurify) {text(card.body,'Markdown 组件缺失，请重新安装应用。');return;}
    window.restoreTableWidths(card.body, value.tableWidths);
    if (card.markdownText === value.text && card.sourcesKey === signature(value.searchSources || [])) return;
    const selection = window.answerSelection?.();
    if (selection?.rangeCount && !selection.isCollapsed && selection.getRangeAt(0).intersectsNode(card.body)) {
      card.pending = value; card.pendingActive = active; return;
    }
    const animate = active && card.body.isConnected && canReveal();
    const previous = animate ? card.body.textContent.trimEnd() : '';
    if (!animate) finishReveal(card.body);
    card.pending = null; card.markdownText = value.text; card.sourcesKey = signature(value.searchSources || []);
    const revision = ++card.revision, root = card.body;
    const diagramStates = new Map(Array.from(root.querySelectorAll('.mermaid-diagram'), d => [d.dataset.source,d]));
    // Keep local destinations out of navigable URLs; only the native bridge opens files.
    const fileLinks = new Map(), renderer = new marked.Renderer(), renderLink = renderer.link;
    renderer.link = function(token) {
      const raw = token.href;
      if (raw && !raw.startsWith('#') && !raw.startsWith('//') &&
          (!/^[a-z][a-z0-9+.-]*:/i.test(raw) || /^file:/i.test(raw))) {
        const key = '#perch-local-'+fileLinks.size;
        fileLinks.set(key,raw);
        return renderLink.call(this,{...token,href:key});
      }
      return renderLink.call(this,token);
    };
    perchRenderMarkdown(root,value.text,{gfm:true,breaks:true,renderer},{
      USE_PROFILES:{html:true}, FORBID_TAGS:['style','form','iframe','img','button','input','select','textarea'], FORBID_ATTR:['style','id','name']
    });
    root.querySelectorAll('pre').forEach(pre => {
      const code = pre.querySelector('code'), tools = node('div','code-tools');
      const language = Array.from(code?.classList || []).find(c => c.startsWith('language-'))?.slice(9) || '';
      if (language) pre.dataset.language = language;
      const copy = button('复制代码',() => { window.perchMarkdown({copy:code?.textContent || ''}); copy.textContent = '已复制'; });
      tools.append(copy); pre.prepend(tools);
      if (code && !code.classList.contains('language-mermaid')) tools.append(button('另存为',() =>
        window.perchMarkdown({saveCode:code.textContent,language})));
    });
    root.querySelectorAll('table').forEach(enhanceTable);
    root.querySelectorAll('a').forEach(a => {
      const path = fileLinks.get(a.getAttribute('href'));
      if (path) {
        localFileLink(a,path,value.id);
        return;
      }
      try {
        const url = new URL(a.href);
        if (!['http:','https:'].includes(url.protocol) || url.username || url.password) { a.removeAttribute('href'); return; }
        a.onclick = event => {event.preventDefault();send('open',{url:url.href});};
      } catch (_) { a.removeAttribute('href'); }
    });
    enhanceCitations(root,value.searchSources || [],payload => send('markdown',{payload,id:value.id}));
    updateQuotedText();
    if (animate) bindReveal(root,previous);
    for (const code of root.querySelectorAll('pre code.language-mermaid')) {
      if (!window.mermaid) { card.markdownText = null; continue; }
      const source = code.textContent, prior = diagramStates.get(source);
      if (prior) { code.parentElement.replaceWith(prior); continue; }
      try {
        const svg = await renderDiagramSVG(source);
        if (revision !== card.revision || !code.isConnected) return;
        const diagram = makeDiagram(svg,source); diagram.dataset.source = source; code.parentElement.replaceWith(diagram);
      } catch (_) { if (revision === card.revision && code.isConnected) showDiagramError(code); }
    }
    updateQuotedText();restore();
  }
  document.addEventListener('selectionchange',() => {
    for (const card of cards.values()) for (const part of [card,...card.parts.values()]) {
      if (!window.answerSelection?.() && part.pending) markdown(part,part.pending,part.pendingActive);
      if (part.pendingReasoning) reasoning(part,...part.pendingReasoning);
    }
  });
  function reasoning(card,value,active) {
    const selection=getSelection(), root=card.reasoningText;
    if (selection && !selection.isCollapsed && root.contains(selection.anchorNode)) {
      card.pendingReasoning=[value,active];return;
    }
    card.pendingReasoning=null;
    const atBottom=root.scrollHeight-root.clientHeight-root.scrollTop<4;
    value = (value || '').trimStart();
    const previous = root.textContent;
    if (previous !== value) {
      const animate = active && atBottom && card.reasoning.open && root.isConnected && canReveal();
      if (!animate) finishReveal(root);
      root.textContent = value;
      if (animate) bindReveal(root,previous.trimEnd(),true);
    }
    if (active && atBottom) root.scrollTop=root.scrollHeight;
  }
  function makeMessage(value) {
    const root = node('article','message'); root.dataset.id = value.id;
    const isUser = value.role === 'user';
    const meta = node(isUser ? 'footer' : 'header','message-meta');
    const identity = isUser ? null : node('span','message-agent');
    const badge = isUser ? null : node('span','agent-badge');
    const agentIcon = isUser ? null : node('span','perch-agent-icon');
    const author = isUser ? null : node('span','message-author truncate');
    if (identity) { badge.append(agentIcon); identity.append(badge,author); }
    const actions = node('div','message-actions');
    const refs = node('div','chips'), quote = node('blockquote'), evidence = node('details'), sources = node('div','sources');
    const searchTitle = summaryNode(); evidence.append(searchTitle,sources);
    const reasoning = node('details'), reasoningTitle = summaryNode(), reasoningText = node('div','reasoning-text');
    reasoning.append(reasoningTitle,reasoningText);
    reasoning.open = true;
    const research = node('details','research'), researchTitle = summaryNode(), researchRows = node('div','research-rows');
    research.append(researchTitle,researchRows);
    anchorDisclosure(searchTitle);
    anchorDisclosure(reasoningTitle);
    anchorDisclosure(researchTitle);
    const body = node('div',value.role === 'assistant' ? 'markdown' : 'plain-text'), files = node('div'), interactions = node('div'), time = node('time');
    const timeline=node('div','message-timeline'), agent=node('div','agent-activity'), permission=node('div','agent-permission');
    const process=node('section','task-process'), answerSlot=node('div','task-answer');
    process.hidden = true;
    const processHeader=node('button','task-process-header'); processHeader.type='button';
    processHeader.setAttribute('aria-expanded','false');
    const processDot=node('span','process-running-dot'); processDot.hidden=true;
    const processLabel=node('span','process-label'), processState=node('span','process-state');
    processHeader.append(chevron(),processDot,processLabel,processState);
    const processBody=node('div','task-process-body'), processInner=node('div','task-process-inner'), processPanel=node('div','task-process-panel');
    processInner.append(processPanel); processBody.append(processInner); process.append(processHeader,processBody);
    processPanel.append(evidence,timeline,reasoning,research,agent);
    if (identity) meta.append(identity);
    meta.append(time,actions);
    if (!isUser) root.append(meta);
    if (isUser) root.append(quote,body,refs,files,interactions,meta);
    else root.append(refs,quote,process,answerSlot,body,permission,files,interactions);
    const card = {
      root,author,identity,badge,agentIcon,actions,refs,quote,evidence,searchTitle,sources,reasoning,reasoningTitle,reasoningText,
      research,researchTitle,researchRows,body,timeline,parts:new Map(),toolGroups:new Map(),agent,permission,files,interactions,time,revision:0,
      process,processHeader,processDot,processLabel,processState,processBody,processPanel,answerSlot,
      processOpen:null,processAnswered:false,processActive:false,processStart:0,processEnd:0,processUserTime:null,
      processUserToggled:false,processLive:false,lastValue:null
    };
    processHeader.addEventListener('click', () => {
      card.processOpen = !card.processOpen;
      card.processUserToggled = true;
      applyTaskProcess(card);
    });
    cards.set(value.id,card); return card;
  }
  const toolLabels={pending:'等待',in_progress:'执行中',completed:'已完成',failed:'失败',cancelled:'已取消'};
  const researchLabels={running:'执行中',completed:'已完成',failed:'失败',partial:'部分完成',timed_out:'超时',cancelled:'已取消',interrupted:'已中断',requires_action:'等待授权',idle:'空闲',unknown:'状态未知'};
  const closeChildren = (immediate = false) => {
    fadePopup($('chat-children'),false,{immediate});
    $('chat-child').setAttribute('aria-expanded','false');
  };
  function navigatePath(id) {
    if (!state || (state.child || undefined) === id) return;
    saveSelection(); capture(); closeChildren();
    history.pushState({parent:state.parentConversation,child:id},'',id?`#subagent/${id}`:location.pathname || '/');
    send('conversationPath',{parent:state.parentConversation,...(id?{id}:{})});
  }
  window.addEventListener('popstate',event=>{
    if (!state) return;
    saveSelection();capture();closeChildren(true);
    const id=event.state?.parent===state.parentConversation ? event.state.child : undefined;
    send('conversationPath',{parent:state.parentConversation,...(id?{id}:{})});
  });
  $('chat-parent').onclick=()=>navigatePath();
  $('chat-child').append(icon('chevronDown'));
  $('chat-child').onclick=()=>{
    const open=!popupOpen($('chat-children'));
    fadePopup($('chat-children'),open);$('chat-child').setAttribute('aria-expanded',String(open));
    if(open && $('chat-child').matches(':focus-visible')) {
      ($('chat-children').querySelector('[aria-current]') || $('chat-children').firstElementChild)?.focus();
    }
  };
  document.addEventListener('click',event=>{if(!event.target.closest('#chat-child, #chat-children'))closeChildren();});
  document.addEventListener('keydown',event=>{
    if(event.key==='Escape' && popupOpen($('chat-children'))){closeChildren();$('chat-child').focus();}
  });
  function updatePath(changed, animate) {
    const flag=!!state.child;
    const parentTitle=state.parentTitle||(flag?'主会话':'');
    const children=state.children||[];
    $('chat-path').hidden=!parentTitle;
    $('chat-path').toggleAttribute('data-child',flag);
    text($('chat-parent').firstElementChild,parentTitle);
    $('chat-parent').tabIndex=flag?0:-1;
    $('chat-parent').setAttribute('aria-label',flag?`返回 ${parentTitle}`:parentTitle);
    preserve('signature',$('chat-ancestors'),signature(state.childAncestors||[]),()=>{
      $('chat-ancestors').replaceChildren(...(state.childAncestors||[]).flatMap(entry=>{
        const go=button('',()=>navigatePath(entry.id));
        go.append(node('span','truncate',entry.title));go.setAttribute('aria-label',`返回 ${entry.title}`);
        const slash=node('span','muted','/');
        slash.setAttribute('aria-hidden','true');
        return [slash,go];
      }));
    });
    const current=$('chat-path-current');
    current.hidden=!flag;
    text(current,flag ? state.childTitle || '子 Agent' : '');
    $('chat-path-slash').hidden=!flag;
    const status=flag ? (state.childCanStop&&!state.acpChild?'执行中':researchLabels[state.childStatus]||'') : '';
    $('chat-child-status').hidden=!status;
    $('chat-child').hidden=!children.length;
    $('chat-tools-sep').hidden=$('chat-child').hidden&&$('chat-child-status').hidden;
    $('chat-child').setAttribute('aria-label',flag?`切换同批子 Agent：${state.childTitle}`:'选择子 Agent 会话');
    text($('chat-child-status'),status);
    preserve('signature',$('chat-children'),signature([state.child,children]),()=>{
      $('chat-children').replaceChildren(...children.map(item=>{
        const el=button('',()=>item.id===state.child?closeChildren():navigatePath(item.id));
        el.append(node('span','truncate',(item.nested?'↳ ':'')+item.title),node('span','small muted',researchLabels[item.status]||''));
        if(item.id===state.child)el.setAttribute('aria-current','page');
        return el;
      }));
    });
    if(changed||!children.length)closeChildren(true);
    if(animate && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
      for(const el of [messages,flag?current:$('chat-parent')]) {
        el.classList.remove('chat-path-reveal','reverse');void el.offsetWidth;
        el.classList.toggle('reverse',!flag);el.classList.add('chat-path-reveal');
        el.onanimationend=e=>{if(e.target===el)el.classList.remove('chat-path-reveal','reverse');};
      }
    }
  }
  function updateResearch(card,tasks) {
    card.research.hidden=!tasks.length;
    preserve('signature',card.research,signature(tasks),()=>{
      const ended=tasks.filter(task=>task.status!=='running').length;
      const pending=ended<tasks.length;
      const label=`${ended}/${tasks.length} ${pending?'执行中':'全部完成'}`;
      preserve('signature',card.researchTitle,label,()=>{
        card.researchTitle.replaceChildren(chevron(),node('span','summary-label',`并行子任务 · ${label}`));
        if(pending) card.researchTitle.append(node('span','spinner'));
      });
      tasks.forEach((task,index)=>{
        let row=card.researchRows.children[index];
        if(!row) {
          row=node('details','research-row');
          const title=node('summary');
          const open=button('打开会话',event=>{event.preventDefault();event.stopPropagation();navigatePath(open.dataset.child);},'research-open');
          title.append(chevron(),node('span','research-name'),node('span','research-status'),open);
          anchorDisclosure(title);
          row.append(title,node('ol','research-events'),node('p','research-findings'));
          card.researchRows.append(row);
        }
        row.dataset.status=task.status;
        const [title,events,findings]=row.children;
        const name=title.querySelector('.research-name'), status=title.querySelector('.research-status'), open=title.querySelector('.research-open');
        text(name,task.title);
        text(status,researchLabels[task.status]||'状态未知');
        status.dataset.label=status.textContent;
        open.hidden=!task.childID;
        open.dataset.child=task.childID||'';
        const steps=task.events||[];
        preserve('signature',events,signature(steps),()=>{
          events.replaceChildren(...steps.map(step=>{
            const row=node('li'), content=node('div','',step.title), seconds=Math.max(0,step.elapsed);
            const clock=[Math.floor(seconds/60),seconds%60].map(value=>String(value).padStart(2,'0')).join(':');
            row.append(node('span','research-time',clock),content);
            if(step.detail) content.append(node('span','research-detail',step.detail));
            return row;
          }));
        });
        events.hidden=!steps.length;
        text(findings,task.findings||(!steps.length?'没有可用的过程记录。':''));
        findings.hidden=!findings.textContent;
      });
      while(card.researchRows.children.length>tasks.length) card.researchRows.lastElementChild.remove();
    });
  }
  function updateTool(details,tool,messageID) {
    if(!details.firstChild) {
      const summary=node('summary');
      summary.append(chevron(),node('span','tool-status'),node('span','tool-sep','·'),node('span','tool-action'),
        node('span','tool-sep'),node('span','tool-target truncate'));
      const body=node('div','tool-detail'), files=node('div','tool-files small');
      details.append(summary,body,files);
      anchorDisclosure(summary);
    }
    details.dataset.tool=tool.id; details.dataset.status=tool.status;
    const [summary,content,files]=details.children;
    const statusLabel=toolLabels[tool.status]||tool.status;
    text(summary.querySelector('.tool-status'),statusLabel);
    const parts=String(tool.title||'').split(/[：:]/), action=parts.shift(), target=parts.join('：');
    text(summary.querySelector('.tool-action'),action);
    text(summary.querySelector('.tool-target'),target);
    summary.children[4].hidden=!target; summary.children[5].hidden=!target;
    summary.setAttribute('aria-label',`${statusLabel} · ${tool.title}`);
    details.classList.toggle('running',['pending','in_progress'].includes(tool.status));
    const rows=[tool.input&&['输入',tool.input],tool.detail&&['结果',tool.detail]].filter(Boolean);
    content.hidden=!rows.length;
    preserve('signature',content,signature([tool.input,tool.detail]),()=>{
      content.replaceChildren(...rows.flatMap(([label,value],index)=>[
        node('div','tool-detail-label'+(index?' tool-detail-label-next':''),label),
        node('pre','tool-detail-text plain-text',value)
      ]));
    });
    preserve('signature',files,signature([tool.locations,tool.childLinks]),()=>{
      files.replaceChildren(...(tool.locations||[]).map(location=>{
        const a=node('a','',location.path);a.href='#';localFileLink(a,location.path,messageID);
        return a;
      }));
      for(const id of new Set(tool.childLinks||[])) files.append(button('打开子会话',()=>navigatePath(id)));
    });
  }
  const toolParts = tool => {
    const parts=String(tool.title||'').split(/[：:]/), action=parts.shift();
    return {action:action||'',target:parts.join('：')};
  };
  const toolGroupKey = tool => { const {action,target}=toolParts(tool); return action+'|'+target; };
  const toolStatusCategories = [
    ['completed','completed','已完成'],['failed','failed','失败'],
    ['pending','running','执行中'],['in_progress','running','执行中'],['cancelled','cancelled','已取消']
  ];
  function toolGroupCounts(tools) {
    const counts=new Map();
    for(const tool of tools) {
      const category=toolStatusCategories.find(([status])=>status===(tool.status||'pending'));
      if(!category) continue;
      const [,kind,label]=category, entry=counts.get(kind)||{kind,label,count:0};
      entry.count++; counts.set(kind,entry);
    }
    return ['completed','failed','running','cancelled'].map(kind=>counts.get(kind)).filter(Boolean);
  }
  function buildToolGroup(key,tool,open) {
    const root=node('details','agent-tool-group');
    root.dataset.group='group:'+key;
    root.open=open;
    const summary=node('summary'), statuses=node('span','tool-group-status');
    const sep=node('span','tool-sep','·'), actionEl=node('span','tool-action');
    const targetSep=node('span','tool-sep','·'), targetEl=node('span','tool-target truncate');
    const count=node('span','tool-group-count');
    summary.append(chevron(),statuses,sep,actionEl,targetSep,targetEl,count);
    const body=node('div','agent-tool-group-body');
    root.append(summary,body);
    anchorDisclosure(summary);
    return {root,summary,statuses,sep,actionEl,targetSep,targetEl,count,body,statusKey:''};
  }
  function updateToolGroup(group,tools) {
    const first=tools[0], {action,target}=toolParts(first);
    const counts=toolGroupCounts(tools);
    const statusKey=counts.map(entry=>`${entry.kind}:${entry.count}`).join(',');
    if(group.statusKey!==statusKey) {
      group.statusKey=statusKey;
      group.statuses.replaceChildren(...counts.map(entry=>
        node('span',`tool-group-status-item ${entry.kind}`,counts.length>1?`${entry.count} ${entry.label}`:entry.label)));
    }
    text(group.actionEl,action); text(group.targetEl,target);
    group.sep.hidden=!action; group.targetSep.hidden=!target; group.targetEl.hidden=!target;
    text(group.count,`× ${tools.length}`);
    group.summary.setAttribute('aria-label',`${counts.map(entry=>`${entry.count} ${entry.label}`).join('，')} · ${first.title||''}，共 ${tools.length} 次`);
  }
  function appendToolRow(parent,tool,messageID,open) {
    const details=node('details');
    details.dataset.tool=tool.id; details.open=open;
    updateTool(details,tool,messageID);
    parent.append(details);
  }
  function updateTimeline(card,value,active) {
    const retained=new Set();
    const tools=new Map((value.agentTools||[]).map(tool=>[tool.id,tool]));
    const entries=[];
    const blocks=value.agentBlocks||[];
    const lastBlock=blocks[blocks.length-1];
    const answerID=lastBlock && lastBlock.kind==='text' && (!active || value.phase==='正在生成…') ? lastBlock.id : null;
    let answerPart=null;
    for(const [index,block] of blocks.entries()) {
      retained.add(block.id);
      let part=card.parts.get(block.id);
      if(!part) {
        const root=node(block.kind==='thought'||block.kind==='tool'?'details':'div','timeline-block');
        root.dataset.block=block.kind;
        part={root,revision:0};
        if(block.kind==='text') {root.classList.add('markdown');part.body=root;}
        if(block.kind==='tool') root.classList.add('agent-tool');
        if(block.kind==='thought') {
          const title=summaryNode('','思考过程'), content=node('div','reasoning-text');
          root.dataset.answerExclude='true';root.append(title,content);anchorDisclosure(title);
          root.open=true;
          Object.assign(part,{reasoning:root,reasoningText:content});
        }
        if(block.kind==='tool'||block.kind==='plan')root.dataset.answerExclude='true';
        if(block.kind==='session') {root.classList.add('plain-text');root.dataset.answerExclude='true';}
        card.parts.set(block.id,part);
      }
      const running=active && index===blocks.length-1;
      if(block.kind==='text') {
        const start=Math.max(0,block.start), end=Math.min(value.text.length,block.end);
        markdown(part,{...value,text:value.text.slice(start,end)},running||part.active);
      } else if(block.kind==='thought') {
        if(state.child) { const label=part.root.querySelector('.summary-label'); if(label) text(label,running&&value.phase==='正在思考…'?'正在思考…':'思考过程'); }
        reasoning(part,(value.reasoning||'').slice(Math.max(0,block.start),block.end),running);
        if(!manualDisclosures.has(part.root)) part.root.open=true;
      } else if(block.kind==='session') {
        renderSessionMessage(part.root,block.sessionMessage);
      } else if(block.kind==='tool') {
        const tool=tools.get(block.toolID);
        if(tool)updateTool(part.root,tool,value.id);
      } else if(block.kind==='plan') {
        preserve('signature',part.root,signature(value.agentPlan),()=>{
          part.root.replaceChildren(...(value.agentPlan||[]).map(item=>
            node('div','small muted',`${toolLabels[item.status]||item.status} · ${item.content}`)));
        });
      }
      part.active=running;
      if(block.id===answerID) { answerPart=part; continue; }
      const tool=block.kind==='tool'?tools.get(block.toolID):null;
      const key=tool?toolGroupKey(tool):'';
      const previous=entries[entries.length-1];
      if(key && previous?.kind==='group' && previous.key===key) {
        previous.parts.push(part); previous.tools.push(tool);
      } else if(key) {
        entries.push({kind:'group',key,id:block.id,parts:[part],tools:[tool]});
      } else {
        entries.push({kind:'part',part});
      }
    }
    for(const [id,part] of card.parts)if(!retained.has(id)) {
      finishReveal(part.body||part.reasoningText||part.root);part.root.remove();card.parts.delete(id);
    }
    const used=new Set(), order=[];
    for(const entry of entries) {
      if(entry.kind==='group' && entry.parts.length>1) {
        let group=card.toolGroups.get(entry.id);
        if(!group) { group=buildToolGroup(entry.id,entry.tools[0],false); card.toolGroups.set(entry.id,group); }
        updateToolGroup(group,entry.tools);
        for(const part of entry.parts) if(part.root.parentElement!==group.body) group.body.append(part.root);
        used.add(entry.id); order.push(group.root);
      } else {
        for(const part of entry.parts || [entry.part]) order.push(part.root);
      }
    }
    for(const [id,group] of card.toolGroups) if(!used.has(id)) { group.root.remove(); card.toolGroups.delete(id); }
    if(answerPart) {
      card.answerSlot.hidden=false;
      if(card.answerSlot.firstElementChild!==answerPart.root || card.answerSlot.childElementCount!==1) card.answerSlot.replaceChildren(answerPart.root);
    } else {
      card.answerSlot.hidden=true;
      card.answerSlot.replaceChildren();
    }
    card.timeline.hidden=!order.length;
    order.forEach((element,index)=>{
      if(card.timeline.children[index]!==element) card.timeline.insertBefore(element,card.timeline.children[index]||null);
    });
    while(card.timeline.children.length>order.length) card.timeline.lastElementChild.remove();
    return {process:order.length>0,answer:!!answerPart};
  }
  function renderSessionMessage(root,entry) {
    preserve('sessionMessage',root,signature(entry),()=>{
      root.replaceChildren(node('div','small muted',entry?.label||'会话间消息'),node('div','plain-text',entry?.text||''));
      if(entry?.childID)root.append(button('打开子会话',()=>navigatePath(entry.childID)));
    });
  }
  function renderUserBody(body, value) {
    preserve('userBody', body, signature([value.text, (value.attachments || []).map(file => [file.name, file.thumbnail || ''])]), () => {
      body.replaceChildren();
      const thumbs = new Map((value.attachments || []).filter(file => file.image).map(file => [file.name, file.thumbnail || '']));
      const accept = name => thumbs.has(name) || /^[^\s@/\\]{1,80}\.[A-Za-z0-9]{1,10}$/.test(name);
      for (const part of splitMentions(value.text || '', accept)) {
        if (part.mention !== undefined) body.append(mentionToken(part.mention, thumbs.get(part.mention)));
        else body.append(document.createTextNode(part.text));
      }
    });
  }
  function renderCommandBody(body, value) {
    preserve('commandBody', body, signature([value.command, value.text]), () => {
      body.replaceChildren();
      const line = node('span','goal-echo-line');
      line.append(icon('target'));
      const content = value.text || '';
      const name = content.split(/\s/)[0] || ('/' + (value.command || ''));
      line.append(node('span','go', name), node('span','arg', content.slice(name.length).trim()));
      body.append(line);
    });
  }
  function updateMessage(value,index) {
    const card = cards.get(value.id) || makeMessage(value), active = state.busy && index === state.messages.length-1;
    card.root.setAttribute('aria-busy',String(active));
    const editIndex = state.messages.findIndex(m => m.id === state.edit), last = index === state.messages.length-1;
    card.root.classList.add(value.role);
    card.root.classList.toggle('command', value.role === 'user' && (!!value.command || !!value.goalPrompt));
    card.root.classList.toggle('editing',state.edit === value.id);
    card.root.classList.toggle('dimmed',editIndex >= 0 && index > editIndex);
    if (card.author) text(card.author,value.role === 'session' ? '会话间消息' : value.providerName || state.provider);
    if (card.identity) {
      const brand = value.agentBrand || 'chat';
      card.identity.dataset.brand = brand;
      card.badge.dataset.brand = brand;
      card.agentIcon.dataset.brand = brand;
    }
    preserve('signature',card.actions,signature([value.role,state.archived,!!state.removedAgent,!!state.child,!!value.text,!!value.command,!!value.goalPrompt,value.canRewind]),() => {
      card.actions.replaceChildren();
      if (value.goalPrompt) return;
      if (value.role === 'user' && (!value.command || value.command === 'goal') && !state.archived && !state.removedAgent && !state.child) {
        if (value.canRewind ?? !state.agent) card.actions.append(
          iconButton('edit',value.command === 'goal' ? '回退到此目标' : '重新编辑这条消息',() => send('edit',{id:value.id})));
        card.actions.append(iconButton('fork',value.command === 'goal' ? '从此目标 Fork 新对话' : '从这轮 Fork 新对话',() => send('fork',{id:value.id})));
      }
      if (value.text) card.actions.append(iconButton('copy','复制内容',() => send('copy',{id:value.id})));
    });
    preserve('signature',card.refs,signature([value.references,value.source,value.sourceURL,value.attachments]),() => {
      card.refs.replaceChildren();
      const refs = value.references?.length ? value.references : value.source ? [{title:value.source,url:value.sourceURL}] : [];
      for (const ref of refs) {
        const a = link('',ref.url);a.className='chip source-chip';a.title=ref.title;
        const marker = ref.icon ? (()=>{const img=node('img','favicon');img.src=ref.icon;img.alt='';return img;})()
          : icon(value.references?.length ? 'globe' : 'quoteBubble');
        a.append(marker,node('span','truncate',ref.title));card.refs.append(a);
      }
      for (const file of value.attachments || []) {
        if (file.unavailable) {
          card.refs.append(node('span','chip','附件不可用：'+file.name));
          continue;
        }
        const label=file.image ?
          button('',()=>send('previewAttachment',{id:file.id,messageID:value.id}),'message-attachment image') :
          button('',()=>send('openAttachment',{id:file.id,messageID:value.id}),'message-attachment');
        label.title=file.image ? '查看图片' : '打开附件';
        label.oncontextmenu=event=>{event.preventDefault();send('attachmentMenu',{id:file.id,messageID:value.id,x:event.clientX,y:event.clientY});};
        if (file.image) {
          label.setAttribute('aria-label','查看图片：'+file.name);
          if (file.thumbnail) { const image=node('img','attachment-thumb');image.src=file.thumbnail;image.alt='';label.append(image); }
          else label.append(icon('photo'));
        } else label.append(icon('document'));
        label.append(node('span','attachment-name truncate',file.name));card.refs.append(label);
      }
    });
    card.quote.hidden = !value.quote; text(card.quote,value.quote?.text || '');
    card.evidence.hidden = !value.searchVisible;
    text(card.searchTitle.querySelector('.summary-label'),(value.searchStatus || '联网搜索')+((value.searchSources || []).length ? ` · ${value.searchSources.length} 个来源` : ''));
    preserve('signature',card.sources,signature(value.searchSources),() => {
      card.sources.replaceChildren(...(value.searchSources || []).map(source => {
        const a=link('',source.url);a.title=source.title;
        const marker=source.icon ? (()=>{const img=node('img','source-icon');img.src=source.icon;img.alt='';return img;})() : (()=>{
          const globe=icon('globe');globe.classList.add('source-icon');return globe;
        })();
        a.append(marker,node('span','source-title',source.title));
        return a;
      }));
      if (!value.searchSources?.length) card.sources.append(node('span','muted','暂无搜索来源'));
      enhanceCitations(card.sources,value.searchSources || [],payload => send('markdown',{payload,id:value.id}));
    });
    if(value.role === 'assistant') {
      let userTime = null;
      for (let i = index - 1; i >= 0; i--) {
        const previous = state.messages[i];
        if (previous.role === 'user' && !previous.command) { userTime = parseTimestamp(previous.timestamp); break; }
      }
      if (userTime !== null) card.processUserTime = userTime;
      card.lastValue = value;
      card.processActive = active;
    }
    const timeline=Array.isArray(value.agentBlocks);
    card.timeline.hidden=!timeline;
    const timelineInfo = timeline ? updateTimeline(card,value,active) : null;
    const tasks=value.researchTasks||[];
    const delegating=value.phase==='正在处理工具…'&&tasks.some(task=>task.status==='running');
    card.reasoning.hidden = timeline || value.role !== 'assistant' || (!value.reasoning && (!active || delegating));
    card.hasBody = !!value.text; card.phase = value.phase; card.hasReasoning = !!value.reasoning;
    preserve('signature',card.reasoningTitle,signature([value.phase,active,delegating]),() => {
      card.reasoningTitle.replaceChildren(chevron(),node('span','summary-label',(!delegating && value.phase) || '思考过程'));
      if (active && !delegating) card.reasoningTitle.append(node('span','spinner'));
    });
    if(!timeline)reasoning(card,value.reasoning,active);
    updateResearch(card,tasks);
    card.body.hidden=timeline;
    if (!timeline && value.role === 'assistant' && value.text) markdown(card,value,active || card.active);
    else if (value.acpDirected) renderSessionMessage(card.body,value.acpDirected);
    else if (value.goalPrompt) text(card.body,'目标资料');
    else if (value.role === 'user' && value.command) renderCommandBody(card.body,value);
    else if (value.role === 'user') renderUserBody(card.body,value);
    else text(card.body,value.text || (value.role === 'assistant' && !active && !value.reasoning && !value.generatedFiles?.length && !value.clarification ? '已停止' : ''));
    card.active = active;
    preserve('signature',card.agent,signature([timeline,value.agentTools,value.agentPlan,value.agentNotice,value.agentStopReason]),()=>{
      const opened=new Set([...card.agent.querySelectorAll('details[open]')].map(d=>d.dataset.tool||d.dataset.group));
      card.agent.replaceChildren();
      if(value.agentNotice)card.agent.append(node('p','small muted',value.agentNotice));
      for(const item of timeline?[]:value.agentPlan||[])card.agent.append(node('div','small',`${toolLabels[item.status]||item.status} · ${item.content}`));
      const list=timeline?[]:value.agentTools||[];
      for(let index=0;index<list.length;) {
        const key=toolGroupKey(list[index]);
        let end=index+1;
        while(key && end<list.length && toolGroupKey(list[end])===key) end++;
        const run=list.slice(index,end);
        if(key && run.length>1) {
          const group=buildToolGroup(list[index].id,list[index],opened.has('group:'+list[index].id));
          updateToolGroup(group,run);
          for(const tool of run) appendToolRow(group.body,tool,value.id,opened.has(tool.id));
          card.agent.append(group.root);
        } else {
          for(const tool of run) appendToolRow(card.agent,tool,value.id,opened.has(tool.id));
        }
        index=end;
      }
      if(value.agentStopReason==='cancelled')card.agent.append(node('p','small muted','Agent 已取消本轮'));
      if(['max_tokens','max_turn_requests'].includes(value.agentStopReason))
        card.agent.append(node('p','small muted','Agent 已达到本轮生成上限，可继续提问。'));
    });
    renderPermission(card.permission,active&&!state.acpChild?state.permission:null);
    const hasAnswer = timeline ? timelineInfo.answer : (value.role === 'assistant' && (!!value.text || !!value.acpDirected));
    const processVisible = value.role === 'assistant' && (timeline
      ? (timelineInfo.process || !card.evidence.hidden || !card.research.hidden)
      : (!card.evidence.hidden || !card.reasoning.hidden || !card.research.hidden || card.agent.childElementCount > 0));
    if (value.role === 'assistant') updateTaskProcess(card,value,active,hasAnswer,processVisible);
    return updateMessageExtras(card,value,last);
  }
  function renderPermission(root,permission) {
    preserve('signature',root,signature(permission),()=>{
      root.replaceChildren();root.hidden=!permission;
      if(!permission)return;
      const detail=node('details'), heading=node('div','row permission-heading');
      heading.append(icon('shield'),node('strong','',`${state?.provider||'Agent'} 请求授权`));
      const summary=summaryNode('','查看完整操作');
      anchorDisclosure(summary);
      const actions=node('div','permission-actions');
      const priority={reject_once:0,reject_always:1,allow_always:2,allow_once:3};
      const labels={reject_once:'拒绝',reject_always:'始终拒绝',allow_once:'允许一次'};
      const original=node('ul','small muted permission-detail');
      for(const option of [...permission.options].sort((a,b)=>priority[a.kind]-priority[b.kind])){
        const unique=permission.options.filter(item=>item.kind===option.kind).length===1;
        const prefix=option.kind==='allow_always'&&/commands? that starts? with `[^`]+`/i.test(option.name);
        const label=unique?(labels[option.kind]||(prefix?'始终允许此前缀':option.name)):option.name;
        if(label!==option.name)original.append(node('li','',option.name));
        const choice=button(label,()=>{
          for(const b of root.querySelectorAll('button'))b.disabled=true;
          send('permission',{id:permission.id,option:option.optionId});
        },option.kind==='allow_once'?'permission-primary':'');
        choice.title=option.name;
        choice.dataset.permissionOption=option.optionId;
        actions.append(choice);
      }
      detail.append(summary,node('pre','plain-text permission-detail',permission.detail));
      if(original.childElementCount)detail.append(original);
      root.append(heading,node('pre','permission-command',permission.title),detail,actions);
    });
  }
  function updateMessageExtras(card,value,last) {
    preserve('signature',card.files,signature([value.generatedFiles,value.versions]),() => {
      const current = new Map([...fileCards].filter(file=>card.files.contains(file.root)).map(file=>[file.cardID,file]));
      const next = (value.generatedFiles || []).map(file => {
        const versions = value.versions[file.id] || [file];
        const existing = current.get(file.id);
        if (!existing) return makeFile(file,versions,value.id);
        current.delete(file.id);existing.update(file,versions);return existing.root;
      });
      for (const file of current.values()) {
        if (openFileMenu && file.root.contains(openFileMenu.scope)) closeFileMenu();
        fileCards.delete(file);file.root.remove();
      }
      next.forEach((root,index)=>{
        if(card.files.children[index]!==root)card.files.insertBefore(root,card.files.children[index]||null);
      });
    });
    preserve('signature',card.interactions,signature([value.clarification,value.followups,!state.archived && !state.busy && !state.edit && last]),() => {
      const drafts = Array.from(card.interactions.querySelectorAll('input[type=text]'), input => input.value);
      card.interactions.replaceChildren();
      const enabled = !state.archived && !state.busy && !state.edit && last;
      if (value.clarification) card.interactions.append(clarification(value.id,value.clarification,enabled,drafts));
      if (enabled) for (const suggestion of value.followups || []) {
        const row = node('div','followup');
        const primary = button('',() => send('followup',{id:value.id,text:suggestion}),'followup-send');
        const arrow = node('span','icon-button'); arrow.append(icon('right'));
        primary.append(node('span','',suggestion),arrow);primary.title='直接发送';
        primary.setAttribute('aria-label','直接发送：'+suggestion);
        const add=iconButton('bubble','添加到对话：'+suggestion,() => send('fillFollowup',{id:value.id,text:suggestion}));
        add.title='添加到对话';row.append(primary,add);
        card.interactions.append(row);
      }
    });
    const timestamp = formatTimestamp(value.timestamp);
    text(card.time,timestamp.label);
    if (timestamp.title) {
      card.time.dataset.full = timestamp.title;
      card.time.setAttribute('aria-label', timestamp.title);
    } else {
      delete card.time.dataset.full;
      card.time.removeAttribute('aria-label');
    }
    if (timestamp.dateTime) card.time.dateTime = timestamp.dateTime; else card.time.removeAttribute('datetime');
    return card.root;
  }
  function clarification(id,value,enabled,drafts) {
    const submitted = !!value.answers;
    const root = node('section','clarification'+(submitted ? ' is-submitted' : ''));
    const header = node('header','clarification-head');
    header.append(icon('spark'),node('span','clarification-kicker',submitted ? '补充信息' : '需要你确认'));
    header.append(node('span', submitted ? 'clarification-submitted' : 'clarification-count'));
    const badge = header.lastElementChild;
    if (submitted) { badge.append(icon('check'),node('span','','已提交')); }
    else text(badge,`${value.questions.length} 个问题`);
    root.append(header);
    if (submitted) {
      const summary = node('dl','clarification-summary');
      for (const [index,question] of value.questions.entries()) {
        const row = node('div','clarification-summary-row');
        const answer = node('dd'); answer.append(icon('check'),node('span','',value.answers[index] || ''));
        row.append(node('dt','',question.label),answer); summary.append(row);
      }
      root.append(summary,node('div','clarification-note','已作为补充信息发送，可在下方继续追问。'));
      return root;
    }
    const fields = [];
    for (const [index,question] of value.questions.entries()) {
      const field = node('fieldset','clarification-question'); field.disabled = !enabled;
      const legend = node('legend','clarification-label');
      legend.append(node('span','clarification-num',String(index+1)),node('span','',question.label)); field.append(legend);
      const input = node('input'); input.type = 'text'; input.className = 'clarification-input';
      input.placeholder = '或输入自己的回答…'; input.setAttribute('aria-label',question.label); input.value = drafts[index] || ''; fields.push(input);
      if (question.options.length) {
        const options = node('div','clarification-options');
        for (const option of question.options) {
          const label = node('label','clarification-option'), radio = node('input'); radio.type = 'radio'; radio.name = id+'-'+index;
          radio.checked = input.value === option; radio.onchange = () => {input.value = option;validate();};
          label.append(radio,node('span','clarification-option-text',option)); options.append(label);
        }
        field.append(options);
      }
      const custom = node('label','clarification-custom'); custom.append(icon('pencil'),input); field.append(custom);
      input.oninput = () => {field.querySelectorAll('input[type=radio]').forEach(r => r.checked = r.nextElementSibling.textContent === input.value);validate();};
      root.append(field);
    }
    const progress = node('span','clarification-progress'); root.append(progress);
    const submit = button('提交并继续',() => send('clarify',{id,answers:fields.map(f => f.value)}),'clarification-submit'); root.append(submit);
    function validate() {
      const filled = fields.filter(f => f.value.trim() && characterCount(f.value.trim()) <= 1000).length;
      text(progress,`已选 ${filled} / ${fields.length}`);
      for (const field of root.querySelectorAll('.clarification-question')) {
        const input = field.querySelector('input[type=text]'), custom = field.querySelector('.clarification-custom');
        const selected = Array.from(field.querySelectorAll('input[type=radio]')).some(r => r.checked);
        custom.classList.toggle('is-active',!!input.value && !selected);
      }
      submit.disabled = !enabled || fields.some(f => !f.value.trim() || characterCount(f.value.trim()) > 1000);
    }
    validate(); return root;
  }
  let openFileMenu = null;
  function closeFileMenu(restoreFocus = false) {
    if (!openFileMenu) return;
    const {trigger,menu} = openFileMenu;
    openFileMenu = null;
    trigger.setAttribute('aria-expanded','false');
    fadePopup(menu,false);
    if (restoreFocus && trigger.isConnected) trigger.focus();
  }
  document.addEventListener('pointerdown',event => {
    if (openFileMenu && !openFileMenu.scope.contains(event.target)) closeFileMenu();
  });
  document.addEventListener('keydown',event => {
    if (event.key !== 'Escape' || !openFileMenu?.scope.contains(event.target)) return;
    event.preventDefault(); event.stopPropagation(); closeFileMenu(true);
  },true);

  function makeFile(current,versions,message) {
    const root = node('section','file'), header = node('div','row file-header'), label = node('div','grow');
    const title = node('strong','detail truncate',current.name), size = node('div','small muted');
    const controls = node('div','file-controls'), views = node('div','file-views');
    const content = node('div','file-content'), result = node('div','file-result');
    const previewable = /\.(html?|svg)$/i.test(current.name);
    let selected = current, mode = previewable ? 'preview' : 'closed';
    const record = {root,id:current.id,cardID:current.id,result,content}; fileCards.add(record);
    const action = operation => send('file',{id:selected.id,card:current.id,message,operation});
    const scope = node('div','file-actions'), menu = node('div','file-save-menu');
    menu.hidden = true;
    const download = button('下载',() => {closeFileMenu(true);action('download');});
    menu.append(download,button('另存为…',() => {closeFileMenu(true);action('save');}));
    const trigger = iconButton('more','更多文件操作',() => {
      if (openFileMenu?.trigger === trigger) { closeFileMenu(); return; }
      closeFileMenu();
      openFileMenu = {trigger,menu,scope};
      trigger.setAttribute('aria-expanded','true');
      fadePopup(menu,true);
      download.focus({preventScroll:true});
    });
    trigger.setAttribute('aria-expanded','false');
    scope.append(trigger,menu);
    label.append(title,size); header.append(label,scope);
    root.append(header,controls,content,result);
    controls.append(views);
    const select = node('select'); select.setAttribute('aria-label','文件版本');
    select.onchange = () => {selected = versions.find(v => v.id === select.value);result.replaceChildren();render();};
    function updateVersions() {
      if(versions.length<=1){select.remove();diff.remove();return;}
      if(!select.parentNode)controls.insertBefore(select,open);
      if(!diff.parentNode)views.append(diff);
      select.replaceChildren();
      versions.forEach((v,i) => {const option = node('option','',`v${i+1}${v.id === current.id ? ' · 此轮' : ''}`);option.value=v.id;select.append(option);});
      select.value = selected.id;
    }
    const preview = button('预览',() => {if (mode !== 'preview') {mode='preview';render();}});
    const source = button(previewable ? '源码' : '查看源码',() => {
      if (previewable && mode === 'source') return;
      mode=mode === 'source' ? 'closed' : 'source';render();
    });
    const diff = button('变更',() => {if (mode !== 'diff') {mode='diff';render();}});
    if (previewable) views.append(preview);
    views.append(source);
    const open = iconButton('external','在窗口中打开',() => action('openPreview'));
    controls.append(open);
    function render() {
      record.id = selected.id; content.replaceChildren(); diff.disabled = selected.id === versions[0].id;
      if (mode === 'diff' && diff.disabled) mode='source';
      for (const [key, control] of [['preview',preview],['source',source],['diff',diff]]) {
        control.setAttribute('aria-pressed', String(mode===key));
      }
      open.hidden = mode !== 'preview';
      text(size,selected.bytes.toLocaleString()+' 字节');
      const sourceText = fileContents.get(selected.id) ?? '';
      if (mode === 'preview') {
        const frame = node('iframe'); frame.title = selected.name+' 文件预览'; frame.setAttribute('sandbox','allow-scripts'); frame.referrerPolicy='no-referrer';
        frame.srcdoc = `<meta http-equiv="Content-Security-Policy" content="${state.filePreviewPolicy}">`+sourceText;
        content.append(frame,node('div','small muted','本地沙箱 · 不加载外部资源'));
      } else if (mode === 'source') {
        const panel = node('div','file-source'), bar = node('div','file-source-bar');
        const copy = button('复制源码',() => {
          action('copy');
          text(copy,'已复制');
        });
        bar.append(copy);
        panel.append(bar,node('pre','',sourceText));
        content.append(panel);
      } else if (mode === 'diff') action('diff');
    }
    record.showDiff = value => {
      if (mode !== 'diff') return;
      const pre=node('pre','file-diff');
      value.split('\n').forEach((line,index) => pre.append(node('span',index > 0 && line.startsWith('+ ') ? 'added' : line.startsWith('− ') ? 'removed' : '',line+'\n')));
      content.replaceChildren(pre);
    };
    record.complete = value => {
      result.replaceChildren(value.saved ? button('已保存 · 在 Finder 中显示',() => action('reveal')) : node('span','error',value.error || ''));
    };
    record.update = (file, list) => {
      const previous = selected;
      const previousDiff = versions[versions.findIndex(v=>v.id===selected.id)-1]?.revision;
      const versionIDsChanged = versions.length!==list.length || versions.some((v,index)=>v.id!==list[index].id);
      current=file;versions=list;selected=list.find(v=>v.id===previous.id)||file;
      if(versionIDsChanged)updateVersions();
      const nextDiff = versions[versions.findIndex(v=>v.id===selected.id)-1]?.revision;
      if(previous.id!==selected.id||previous.revision!==selected.revision||(mode==='diff'&&previousDiff!==nextDiff))render();
    };
    updateVersions();render(); return root;
  }
  const fileContents = new Map();
  window.perchFileResult = value => {for (const file of fileCards) if (file.id === value.id) file.complete(value);};
  window.perchFileDifference = (id,value) => {for (const file of fileCards) if (file.id === id) file.showDiff(value);};
  /* ---------- rich composer: text + atomic @mention tokens ---------- */
  const undoStack = [], redoStack = [];
  let lastUndoAt = 0, undoCoalesce = false, undoApplying = false;
  let mentionRows = [];

  function mentionNameMap() {
    const map = new Map();
    for (const file of (state?.files || [])) if (file.image) map.set(file.name, file.image);
    for (const image of (state?.recentImages || [])) if (!map.has(image.name)) map.set(image.name, image.thumbnail || '');
    return map;
  }
  function looksLikeMentionName(name, map) {
    return map.has(name) || /^[^\s@/\\]{1,80}\.[A-Za-z0-9]{1,10}$/.test(name);
  }
  function mentionToken(name, thumb = mentionNameMap().get(name)) {
    const token = node('span','mention-token' + (thumb ? '' : ' noimg'));
    token.contentEditable = 'false';
    token.dataset.mention = name;
    token.title = name;
    if (thumb) { const image = node('img','mention-thumb'); image.src = thumb; image.alt = ''; token.append(image); }
    token.append(node('span','mention-at','@'), node('span','mention-name',name));
    return token;
  }
  function goalToken() {
    const token = node('span','command-token');
    token.contentEditable = 'false';
    token.dataset.command = 'goal';
    token.title = '目标';
    token.append(icon('target'), node('span','command-name','/goal'));
    return token;
  }
  function atomicToken(element) {
    return !!element && element.nodeType === Node.ELEMENT_NODE && !!element.dataset &&
      (element.dataset.mention !== undefined || element.dataset.command !== undefined);
  }
  function tokenLength(element) {
    return element.dataset.mention !== undefined ? 1 + element.dataset.mention.length : 1 + String(element.dataset.command || '').length;
  }
  function mentionStartsAt(text, offset) {
    return offset === 0 || /(?:\s|\p{Script=Han})$/u.test(text.slice(Math.max(0,offset-2),offset));
  }
  function splitMentions(text, accept) {
    const parts = [];
    let last = 0, match;
    const re = /@([^\s@]+)/g;
    while ((match = re.exec(text))) {
      const start = match.index;
      if (!mentionStartsAt(text,start)) continue;
      const name = match[1].replace(/[，。,.!?；;:：、)）]+$/, '');
      if (!name || !accept(name)) continue;
      if (start > last) parts.push({text: text.slice(last, start)});
      parts.push({mention: name});
      last = start + 1 + name.length;
      re.lastIndex = last;
    }
    if (last < text.length) parts.push({text: text.slice(last)});
    return parts;
  }
  function composerPlain(maskTokens = false) {
    let out = '';
    const walk = element => {
      for (const child of element.childNodes) {
        if (child.nodeType === Node.TEXT_NODE) out += child.data;
        else if (child.nodeType === Node.ELEMENT_NODE) {
          if (maskTokens && atomicToken(child)) out += ' '.repeat(tokenLength(child));
          else if (child.dataset && child.dataset.mention !== undefined) out += '@' + child.dataset.mention;
          else if (child.dataset && child.dataset.command !== undefined) out += '/' + child.dataset.command;
          else if (child.tagName === 'BR') out += '\n';
          else { walk(child); if (/^(DIV|P)$/.test(child.tagName)) out += '\n'; }
        }
      }
    };
    walk(composer);
    return out.replace(/\u200b/g, '');
  }
  function autosizeComposer() {
    const limit = Math.min(240, Math.max(120, Math.round(innerHeight * 0.38)));
    composer.style.maxHeight = limit + 'px';
    // Measure on an out-of-flow copy so the transcript viewport never changes mid-measurement.
    const computed = getComputedStyle(composer), probe = composer.cloneNode(true);
    probe.removeAttribute('id'); probe.removeAttribute('contenteditable'); probe.setAttribute('aria-hidden', 'true');
    probe.style.cssText = `position:absolute;visibility:hidden;pointer-events:none;left:0;top:0;` +
      `width:${composer.clientWidth}px;height:auto;min-height:0;max-height:none;margin:0;box-sizing:${computed.boxSizing};` +
      `padding:${computed.padding};border:${computed.border};font:${computed.font};line-height:${computed.lineHeight};` +
      `letter-spacing:${computed.letterSpacing};white-space:${computed.whiteSpace};` +
      `overflow-wrap:${computed.overflowWrap};word-break:${computed.wordBreak};`;
    composer.parentElement.append(probe);
    const next = Math.min(Math.max(probe.scrollHeight, 64), limit);
    probe.remove();
    composer.style.height = next + 'px';
  }
  function cleanEmptyTextNodes(parent) {
    for (const child of Array.from(parent.childNodes)) {
      if (child.nodeType === Node.TEXT_NODE) { if (!child.data.length) child.remove(); }
      else if (child.nodeType === Node.ELEMENT_NODE && !atomicToken(child)) cleanEmptyTextNodes(child);
    }
  }
  function normalizeComposer() {
    if (!composer.textContent && !composer.querySelector('.mention-token,.command-token')) composer.replaceChildren();
  }
  function appendMentionParts(fragment, text, map) {
    for (const part of splitMentions(text || '', name => looksLikeMentionName(name, map))) {
      if (part.mention !== undefined) fragment.append(mentionToken(part.mention, map.get(part.mention)));
      else fragment.append(document.createTextNode(part.text));
    }
  }
  function setComposerText(value, { resetUndo = false, localGoal = usesLocalGoalSyntax() } = {}) {
    const text = value || '';
    const map = mentionNameMap();
    const fragment = document.createDocumentFragment();
    const goalMatch = localGoal && text.match(/^\/goal(?:\s+([\s\S]*))?$/);
    if (goalMatch) {
      fragment.append(goalToken());
      if (text.length > 5) fragment.append(' ');
      if (goalMatch[1]) appendMentionParts(fragment, goalMatch[1], map);
    } else appendMentionParts(fragment, text, map);
    undoApplying = true;
    composer.replaceChildren(fragment);
    undoApplying = false;
    autosizeComposer();
    if (resetUndo) resetComposerUndo();
  }
  function caretOffset(container, offset) {
    const range = document.createRange();
    range.selectNodeContents(composer);
    try { range.setEnd(container, offset); } catch { return composerPlain().length; }
    return range.toString().length;
  }
  function composerSelection() {
    const selection = window.getSelection();
    if (!selection || !selection.rangeCount) return null;
    const range = selection.getRangeAt(0);
    if (!composer.contains(range.startContainer) || !composer.contains(range.endContainer)) return null;
    const start = caretOffset(range.startContainer, range.startOffset);
    const end = caretOffset(range.endContainer, range.endOffset);
    return {start: Math.min(start, end), end: Math.max(start, end), collapsed: range.collapsed};
  }
  function locateOffset(target) {
    let remaining = Math.max(0, target), result = null;
    const walk = element => {
      for (const child of Array.from(element.childNodes)) {
        if (result) return;
        if (child.nodeType === Node.TEXT_NODE) {
          const length = child.data.length;
          if (remaining <= length) { result = {node: child, offset: remaining}; return; }
          remaining -= length;
        } else if (child.nodeType === Node.ELEMENT_NODE) {
          const siblings = Array.from(element.childNodes);
          if (atomicToken(child)) {
            const length = tokenLength(child);
            const index = siblings.indexOf(child);
            if (remaining === 0) {
              if (index > 0) { result = {node: element, offset: index}; return; }
              result = {node: element, offset: 0}; return;
            }
            if (remaining < length) { result = {node: element, offset: index}; return; }
            if (remaining === length) {
              const next = siblings[index + 1];
              if (next && next.nodeType === Node.TEXT_NODE) { result = {node: next, offset: 0}; return; }
              if (next && next.nodeType === Node.ELEMENT_NODE && next.tagName !== 'BR') { result = {node: element, offset: index + 1}; return; }
              remaining = 0;
              continue;
            }
            remaining -= length;
          } else if (child.tagName === 'BR') {
            if (remaining === 0) { result = {node: element, offset: siblings.indexOf(child)}; return; }
            remaining -= 1;
          } else {
            walk(child);
            if (!result && /^(DIV|P)$/.test(child.tagName)) {
              if (remaining === 0) { result = {node: element, offset: siblings.indexOf(child) + 1}; return; }
              remaining -= 1;
            }
          }
        }
      }
    };
    walk(composer);
    return result || {node: composer, offset: composer.childNodes.length};
  }
  function applyComposerSelection(start, end = start) {
    const from = Math.min(start, end), to = Math.max(start, end);
    const a = locateOffset(from), b = locateOffset(to);
    const range = document.createRange();
    range.setStart(a.node, a.offset); range.setEnd(b.node, b.offset);
    const selection = window.getSelection();
    selection.removeAllRanges(); selection.addRange(range);
  }
  function setComposerSelection(start, end = start, focus = true) {
    if (focus) composer.focus();
    applyComposerSelection(start, end);
  }
  function composerReplace(start, end, parts) {
    const a = locateOffset(start), b = locateOffset(end);
    const range = document.createRange();
    range.setStart(a.node, a.offset); range.setEnd(b.node, b.offset);
    range.deleteContents();
    const fragment = document.createDocumentFragment();
    let length = 0;
    for (const part of parts) {
      if (typeof part === 'string') { if (part) { fragment.append(document.createTextNode(part)); length += part.length; } }
      else if (part) {
        fragment.append(part);
        length += atomicToken(part) ? tokenLength(part) : (part.textContent || '').length;
      }
    }
    range.insertNode(fragment);
    cleanEmptyTextNodes(composer);
    return start + length;
  }
  function composerSnapshot() {
    const selection = composerSelection() || {start: composerPlain().length, end: composerPlain().length};
    return {html: composer.innerHTML, start: selection.start, end: selection.end};
  }
  function resetComposerUndo() {
    undoStack.length = 0; redoStack.length = 0; undoCoalesce = false;
    undoStack.push(composerSnapshot());
  }
  function recordComposerUndo(typing = false) {
    if (undoApplying) return;
    const snapshot = composerSnapshot();
    const top = undoStack[undoStack.length - 1];
    if (top && top.html === snapshot.html) { top.start = snapshot.start; top.end = snapshot.end; return; }
    const now = Date.now();
    if (typing && undoCoalesce && top && now - lastUndoAt < 700) undoStack[undoStack.length - 1] = snapshot;
    else { undoStack.push(snapshot); if (undoStack.length > 200) undoStack.shift(); }
    lastUndoAt = now; undoCoalesce = typing; redoStack.length = 0;
  }
  function applyComposerSnapshot(snapshot) {
    undoApplying = true;
    composer.innerHTML = snapshot.html;
    undoApplying = false;
    normalizeComposer(); autosizeComposer();
    setComposerSelection(snapshot.start, snapshot.end);
    publish(); updateTrigger(); updateSend();
  }
  function undoComposer() {
    if (undoStack.length < 2) return;
    redoStack.push(undoStack.pop());
    undoCoalesce = false;
    applyComposerSnapshot(undoStack[undoStack.length - 1]);
  }
  function redoComposer() {
    const next = redoStack.pop();
    if (!next) return;
    undoStack.push(next); undoCoalesce = false;
    applyComposerSnapshot(next);
  }
  function publish(action = 'draft') {
    if (composing || !state) return;
    const draft = composerPlain();
    revision++; send(action,{text:draft,revision}); updateSend(draft);
  }
  function sendBlockReason(draft, count = characterCount(draft)) {
    if (state.archived || composing) return '当前无法发送。';
    if (count > 8000) return '问题最多 8,000 字。';
    if (!draft.trim() && !state.files.length) return '请输入内容或添加附件。';
    if (state.loadingFiles || droppingFiles || state.preparingReferences) return '正在准备附件或网页引用，请稍候。';
    if (state.agentConfiguring) return 'Agent 配置正在更新，请稍候。';
    if (!state.ready) return '当前模型或 Agent 未就绪，请检查配置。';
    if (state.child && !state.childCanSend) return '此子会话当前无法发送。';
    return '';
  }
  function submitComposer() {
    if (queueEditing) { submitQueueEdit(); return; }
    const reason = sendBlockReason(composerPlain());
    if (reason) { text($('length-error'),reason); return; }
    mention = null; renderMention();
    if (!submitGoalCommand()) publish('send');
  }
  function updateSend(draft = null) {
    if (!state) return;
    draft ??= composerPlain();
    const count = characterCount(draft);
    const hasContent = !!draft.trim() || !!state.files.length;
    $('send').hidden = state.archived || (state.busy && !hasContent);
    $('send').disabled = !!sendBlockReason(draft,count);
    $('attach').disabled = state.archived || state.loadingFiles || droppingFiles;
    $('agent-directory').disabled = !state.canChangeAgentDirectory || state.loadingFiles || droppingFiles || composing;
    const label = queueEditing ? '更新排队消息' : state.busy && !state.edit && !state.child ? '加入发送队列' : '发送';
    $('send').setAttribute('aria-label',label); $('send').title = label === '发送' ? state.sendWithCommand ? '⌘⏎ 发送' : '⏎ 发送 · ⇧⏎ 换行' : label === '更新排队消息' ? '回车更新并发送排队消息' : label;
    text($('length-error'),count > 8000 ? '问题最多 8,000 字。' : '');
  }
  function localCommandRows() {
    const goal = state.goal;
    const directory = (state.agentDirectory || '').split('/').filter(Boolean).pop() || '选择目录';
    const search = state.searchSource === 'automatic' ? (state.automaticSearchTitle || '自动') : '';
    const rows = [
      {id:'image', group:'添加', name:'image', title:'图片', icon:'photo', desc:'添加图片到本轮，也可直接粘贴'},
      {id:'model', group:'对话', name:'model', title:'模型', icon:'spark', desc: state.agent ? '切换模型与会话配置' : '切换模型与推理等级'},
      {id:'search', group:'对话', name:'search', title:'联网搜索', icon:'globe', desc: state.searchEnabled ? ('已开启' + (search ? ' · ' + search : '')) : '已关闭'},
      {id:'new', group:'对话', name:'new', title:'新对话', icon:'plus', desc:'开始一段新对话'},
      {id:'settings', group:'对话', name:'settings', title:'设置', icon:'sliders', desc:'打开 AI 设置'}
    ];
    if (state.agent) rows.push({id:'dir', group:'对话', name:'dir', title:'工作目录', icon:'folder', desc: directory});
    else if (!composer.querySelector('.command-token[data-command="goal"]'))
      rows.splice(1, 0, {id:'goal', group:'添加', name:'goal', title:'目标', icon:'target', desc:goal ? goalStatus(goal) : '设置长期目标'});
    return rows;
  }
  function triggerGroups(trigger) {
    const query = (mention?.query || '').trim().toLocaleLowerCase();
    const match = (...parts) => !query || parts.join(' ').toLocaleLowerCase().includes(query);
    const groups = [];
    if (trigger.char === '@') {
      const drafts = (state.files || []).filter(file => file.image && match(file.name));
      if (drafts.length) groups.push({title:'本轮图片', rows: drafts.map(file => ({kind:'draftImage', name:file.name, title:file.name, desc:'本轮附件', image:file.image}))});
      const recents = (state.recentImages || []).filter(image => match(image.name));
      if (recents.length) groups.push({title:'最近图片', rows: recents.map(image => ({kind:'recentImage', id:image.id, messageID:image.messageID, name:image.name, title:image.name, desc:'历史图片', image:image.thumbnail || ''}))});
      const pages = state.pages.filter(page => !state.references.includes(page.id) && match(page.title, page.address));
      if (pages.length) groups.push({title:'标签页', rows: pages.map(page => ({kind:'page', id:page.id, title:page.title, desc:page.address, favicon:page.icon || ''}))});
      return groups;
    }
    const commands = localCommandRows().map(row => ({...row, kind:'command', alias:'/' + row.name}));
    for (const {name, description, hint} of state.agentCommands || []) {
      // A command can also advertise an explicit insertion prefix, such as $ for skills.
      const title = /^[/$]/.test(name) ? name : '/' + name;
      commands.push({kind:'agentCommand', group:'Agent 命令', name, title, icon:'spark', desc:description, hint});
    }
    for (const name of ['添加','对话','Agent 命令']) {
      const rows = commands.filter(row => row.group === name && match(row.name, row.title, row.desc, row.hint));
      if (rows.length) groups.push({title:name, rows});
    }
    return groups;
  }
  function highlightParts(target, value, query) {
    const content = String(value || ''), needle = (query || '').trim();
    if (!needle) { target.textContent = content; return; }
    const lower = content.toLocaleLowerCase(), wanted = needle.toLocaleLowerCase();
    let cursor = 0, index;
    while ((index = lower.indexOf(wanted, cursor)) !== -1) {
      if (index > cursor) target.append(document.createTextNode(content.slice(cursor, index)));
      target.append(node('mark','',content.slice(index, index + wanted.length)));
      cursor = index + wanted.length;
    }
    if (cursor < content.length) target.append(document.createTextNode(content.slice(cursor)));
  }
  function selectMentionRow(index, scroll = true) {
    if (!mentionRows.length) { mentionIndex = -1; return; }
    mentionIndex = Math.max(0, Math.min(mentionRows.length - 1, index));
    for (const element of $('mention-list').querySelectorAll('.menu-row')) {
      const active = Number(element.dataset.index) === mentionIndex;
      element.classList.toggle('selected', active);
      element.setAttribute('aria-selected', String(active));
      if (active && scroll) element.scrollIntoView({block:'nearest'});
    }
    updateMentionAction();
  }
  function positionMentions() {
    const menu = $('mentions'), box = $('composer-box');
    if (!menu || !box) return;
    const rect = box.getBoundingClientRect();
    const left = Math.max(8, rect.left);
    menu.style.left = left + 'px';
    menu.style.width = Math.min(rect.width, innerWidth - left - 8) + 'px';
    menu.style.bottom = (innerHeight - rect.top + 8) + 'px';
    menu.style.setProperty('--mention-space', Math.max(140, rect.top - 24) + 'px');
  }
  function renderMention() {
    const open = !!mention && !composing && !!state;
    fadePopup($('mentions'), open);
    mentionRows = [];
    if (!open) return;
    positionMentions();
    const groups = triggerGroups(mention), query = mention.query || '', list = $('mention-list');
    list.replaceChildren();
    for (const group of groups) {
      list.append(node('div','menu-section',group.title));
      for (const row of group.rows) {
        const index = mentionRows.length; mentionRows.push(row);
        const item = node('button','menu-row');
        item.type = 'button'; item.setAttribute('role','option'); item.dataset.index = String(index);
        item.onmousedown = event => event.preventDefault();
        item.onclick = () => chooseMentionRow(row);
        const tile = node('span','row-icon');
        if (row.kind === 'draftImage' || row.kind === 'recentImage') {
          if (row.image) { const image = node('img'); image.src = row.image; image.alt = ''; tile.append(image); }
          else tile.append(icon('photo'));
        } else if (row.kind === 'page') {
          if (row.favicon) { const image = node('img','fav'); image.src = row.favicon; image.alt = ''; tile.append(image); }
          else tile.append(icon('globe'));
        } else tile.append(icon(row.icon));
        const main = node('span','row-main'), title = node('span','row-title');
        highlightParts(title, row.title, query); main.append(title);
        if (row.alias) { const alias = node('span','row-alias'); highlightParts(alias, row.alias, query); main.append(alias); }
        if (row.hint) {
          const hint = node('span','row-alias row-hint');
          highlightParts(hint, row.hint, query); hint.title = row.hint; main.append(hint);
        }
        const detail = node('span','row-desc'); highlightParts(detail, row.desc, query);
        item.append(tile, main, detail);
        list.append(item);
      }
    }
    if (!mentionRows.length) {
      const empty = node('div','menu-empty');
      empty.append(node('strong','',mention.char === '@' ? '没有可引用的内容' : '没有匹配的指令'), node('span','','换个关键词，或按 esc 关闭'));
      list.append(empty); mentionIndex = -1; updateMentionAction();
    } else selectMentionRow(Math.max(0, Math.min(mentionIndex, mentionRows.length - 1)), false);
  }
  function updateMentionAction() {
    text($('mention-action'), mention?.char === '@' ? '引用' : mentionRows[mentionIndex]?.kind === 'agentCommand' ? '补全' : '执行');
  }
  function updateTrigger(force = false) {
    if (composing || !state) return;
    const selection = composerSelection();
    let next = null;
    if (selection?.collapsed && !enclosingComposerToken(window.getSelection().anchorNode) &&
        document.activeElement === composer && composer.contentEditable !== 'false') {
      const pos = selection.start;
      // 两种触发符都只读取胶囊外的可编辑文字，偏移仍对应草稿原文。
      const editable = composerPlain(true).slice(0, pos);
      const lead = editable.match(/^\s*\/([^/\s]*)$/);
      if (lead) {
        next = {char:'/', start:pos - lead[1].length - 1, end:pos, query:lead[1]};
      } else {
        let i = pos; while (i > 0 && !/\s/.test(editable[i-1])) i--;
        const token = editable.slice(i, pos), at = token.lastIndexOf('@');
        if (at !== -1) {
          const start = i + at;
          if (mentionStartsAt(composerPlain(),start)) next = {char:'@', start, end:pos, query:token.slice(at+1)};
        }
      }
    }
    if (!next) { mention = null; renderMention(); return; }
    const key = value => value ? `${value.char}|${value.start}|${value.query}` : '';
    const changed = key(next) !== key(mention);
    mention = next;
    if (changed || force) mentionIndex = 0;
    renderMention();
  }
  function chooseMentionRow(row) {
    if (!mention || !row) return;
    const trig = mention;
    mention = null; renderMention();
    if (trig.char === '@') {
      if (row.kind === 'page') {
        const caret = composerReplace(trig.start, trig.end, []);
        setComposerSelection(caret);
        autosizeComposer(); recordComposerUndo(); publish(); updateSend(); composer.focus();
        send('reference',{id:row.id});
        return;
      }
      const content = composerPlain(), rest = content.slice(trig.end);
      const trailing = /^\s/.test(rest) ? '' : ' ';
      composerReplace(trig.start, trig.end, [mentionToken(row.name), trailing]);
      setComposerSelection(trig.start + 1 + row.name.length + trailing.length);
      if (row.kind === 'recentImage' && !(state.files || []).some(file => file.image && file.name === row.name)) {
        send('attachAttachment',{id:row.id,messageID:row.messageID});
      }
      autosizeComposer(); recordComposerUndo(); publish(); updateSend(); composer.focus();
      return;
    }
    if (row.kind === 'agentCommand') {
      const trailing = /^\s/.test(composerPlain().slice(trig.end)) ? '' : ' ';
      const caret = composerReplace(trig.start, trig.end, [row.title + trailing]);
      setComposerSelection(caret);
      autosizeComposer(); recordComposerUndo(); publish(); updateSend(); composer.focus();
      return;
    }
    if (row.id === 'goal') {
      if (composer.querySelector('.command-token[data-command="goal"]')) return;
      const prefill = state.goal && state.goal.phase !== 'complete' ? 'edit ' + state.goal.text : '';
      const caret = composerReplace(trig.start, trig.end, [goalToken(), ' ' + prefill]);
      setComposerSelection(caret);
      autosizeComposer(); recordComposerUndo(); publish(); updateSend(); composer.focus();
      return;
    }
    const caret = composerReplace(trig.start, trig.end, []);
    setComposerSelection(caret);
    autosizeComposer(); recordComposerUndo(); publish(); updateSend();
    switch (row.id) {
      case 'image': send('attach'); composer.focus(); break;
      case 'model': $('model-button').click(); break;
      case 'search': send('searchEnabled'); composer.focus(); break;
      case 'new': send('newChat'); composer.focus(); break;
      case 'settings': send('settings'); composer.focus(); break;
      case 'dir': send('agentDirectory'); composer.focus(); break;
    }
  }
  function usesLocalGoalSyntax() {
    return !state?.agent || (state.edit && state.messages.some(message => message.id === state.edit && message.command === 'goal'));
  }
  function goalCommandState() {
    if (state.child || state.archived || (!usesLocalGoalSyntax() && !composer.querySelector('.command-token[data-command="goal"]'))) return null;
    const match = composerPlain().match(/^\s*\/goal(?=\s|$)([\s\S]*)$/);
    if (!match) return null;
    const value = match[1].trim();
    if (state.edit) return state.messages.some(message => message.id === state.edit && message.command === 'goal')
      ? {op:'set',objective:value} : null;
    if (['pause','resume','clear'].includes(value)) return {op:value};
    if (/^edit(?:\s|$)/.test(value)) return {op:'edit', objective:value.slice(4).trim()};
    return {op:'set', objective:value};
  }
  function submitGoalCommand() {
    const command = goalCommandState();
    if (!command) return false;
    mention = null; renderMention();
    if (command.op === 'set' || command.op === 'edit') {
      if (!command.objective) return true;
      if (command.objective === '/' || /^\/goal(?:\s|$)/.test(command.objective)) {
        text($('file-error'),'输入框只支持一个 /goal 指令，请在后面填写目标。');
        return true;
      }
      revision++; send('goal',{op:command.op,text:command.objective,revision});
    } else {
      setComposerText('', {resetUndo:true});
      publish();
      send('goal',{op:command.op});
    }
    updateSend();
    return true;
  }
  function insertComposerText(value) {
    const selection = composerSelection() || {start: composerPlain().length, end: composerPlain().length};
    const caret = composerReplace(selection.start, selection.end, [value]);
    setComposerSelection(caret);
    autosizeComposer(); recordComposerUndo(); publish(); updateTrigger(); updateSend();
  }
  function enclosingComposerToken(container) {
    return (container?.nodeType === Node.ELEMENT_NODE ? container : container?.parentElement)
      ?.closest('.mention-token,.command-token');
  }
  function tokenAtCaret(backward) {
    const selection = window.getSelection();
    if (!selection || !selection.rangeCount || !selection.isCollapsed) return null;
    const range = selection.getRangeAt(0);
    if (!composer.contains(range.startContainer)) return null;
    const container = range.startContainer, offset = range.startOffset;
    const enclosing = enclosingComposerToken(container);
    if (enclosing) return {token:enclosing};
    // DOM adjacency fallback: WebKit may sit the caret on a boundary text node or element offset.
    const skipEmpty = (node, step) => {
      while (node && node.nodeType === Node.TEXT_NODE && !node.data.length) node = node[step];
      return node;
    };
    const prev = node => skipEmpty(node.previousSibling, 'previousSibling');
    const next = node => skipEmpty(node.nextSibling, 'nextSibling');
    const backwardTarget = candidate => {
      if (atomicToken(candidate)) return {token:candidate};
      // 只有单独的分隔空格可以随胶囊删除；输入文字后它就不再是分隔节点。
      if (candidate?.nodeType === Node.TEXT_NODE && /^[ \u00a0]$/.test(candidate.data)) {
        const token = prev(candidate);
        if (atomicToken(token)) return {token, separator:candidate};
      }
      return null;
    };
    const forwardTarget = candidate => atomicToken(candidate) ? {token:candidate} : null;
    if (container.nodeType === Node.TEXT_NODE) {
      if (backward) {
        if (offset === 0) return backwardTarget(prev(container));
        if (offset === container.data.length) return backwardTarget(container);
      }
      if (!backward && offset === container.data.length) return forwardTarget(next(container));
      return null;
    }
    if (container.nodeType === Node.ELEMENT_NODE) {
      const children = Array.from(container.childNodes);
      if (backward) {
        return backwardTarget(skipEmpty(children[offset - 1], 'previousSibling') || prev(container));
      }
      return forwardTarget(skipEmpty(children[offset], 'nextSibling') || next(container));
    }
    return null;
  }
  function clipboardParts(event) {
    const html = event.clipboardData?.getData('text/html') || '';
    const plain = event.clipboardData?.getData('text/plain') || '';
    if (html) {
      const parsed = new DOMParser().parseFromString(html, 'text/html');
      const parts = [];
      const walk = parent => {
        for (const child of parent.childNodes) {
          if (child.nodeType === Node.TEXT_NODE) { if (child.data) parts.push({text: child.data}); }
          else if (child.nodeType === Node.ELEMENT_NODE) {
            const mentionValue = child.getAttribute('data-mention');
            const commandValue = child.getAttribute('data-command');
            if (mentionValue !== null) {
              const name = mentionValue.trim();
              if (name && name.length <= 120 && !/[\s@]/.test(name)) parts.push({mention: name});
            } else if (commandValue === 'goal') {
              parts.push({command: 'goal'});
            } else if (child.tagName === 'BR') parts.push({text:'\n'});
            else if (/^(DIV|P|LI|TR)$/.test(child.tagName)) {
              if (parts.length && parts[parts.length - 1].text !== '\n') parts.push({text:'\n'});
              walk(child);
            } else walk(child);
          }
        }
      };
      walk(parsed.body);
      if (parts.some(part => part.mention !== undefined || part.command !== undefined || (part.text && part.text.trim()))) return parts;
    }
    const map = mentionNameMap();
    return splitMentions(plain, name => looksLikeMentionName(name, map))
      .map(part => part.mention !== undefined ? {mention: part.mention} : {text: part.text});
  }
  function pasteComposer(event) {
    const parts = clipboardParts(event);
    if (!parts.length) return;
    const map = mentionNameMap();
    const selection = composerSelection() || {start: composerPlain().length, end: composerPlain().length};
    let hasGoal = !!composer.querySelector('.command-token[data-command="goal"]');
    const nodes = [];
    for (const part of parts) {
      if (part.command !== undefined) {
        if (hasGoal) continue;
        hasGoal = true;
        nodes.push(goalToken());
      } else if (part.mention !== undefined) nodes.push(mentionToken(part.mention, map.get(part.mention)));
      else nodes.push(part.text);
    }
    const caret = composerReplace(selection.start, selection.end, nodes);
    setComposerSelection(caret);
    autosizeComposer(); recordComposerUndo(); publish(); updateTrigger(); updateSend();
  }
  function composerClipboard() {
    const selection = window.getSelection();
    if (!selection || !selection.rangeCount) return null;
    const range = selection.getRangeAt(0);
    if (!composer.contains(range.commonAncestorContainer)) return null;
    const container = document.createElement('div');
    container.append(range.cloneContents());
    let html = '', plain = '';
    const walk = parent => {
      for (const child of parent.childNodes) {
        if (child.nodeType === Node.TEXT_NODE) { html += escapeHTML(child.data); plain += child.data; }
        else if (child.nodeType === Node.ELEMENT_NODE) {
          if (child.dataset && child.dataset.mention !== undefined) {
            const name = escapeHTML(child.dataset.mention);
            html += `<span data-mention="${name}">@${name}</span>`;
            plain += '@' + child.dataset.mention;
          } else if (child.dataset && child.dataset.command !== undefined) {
            const command = escapeHTML(child.dataset.command);
            html += `<span data-command="${command}">/${command}</span>`;
            plain += '/' + child.dataset.command;
          } else if (child.tagName === 'BR') { html += '\n'; plain += '\n'; }
          else walk(child);
        }
      }
    };
    walk(container);
    return {html, plain, range};
  }
  composer.addEventListener('compositionstart', () => {composing=true;renderMention();updateSend();});
  composer.addEventListener('compositionend', () => {
    composing=false; normalizeComposer(); autosizeComposer(); recordComposerUndo(); publish(); updateTrigger();
  });
  composer.addEventListener('input',event => {
    if (event.isComposing || composing) return;
    normalizeComposer(); autosizeComposer(); recordComposerUndo(true); publish(); updateTrigger();
  });
  composer.addEventListener('click',updateTrigger);
  composer.addEventListener('keyup',event => {if (!['Escape','Enter'].includes(event.key)) updateTrigger();});
  composer.addEventListener('copy',event => {
    const data = composerClipboard();
    if (!data) return;
    event.preventDefault();
    event.clipboardData.setData('text/plain',data.plain);
    event.clipboardData.setData('text/html',`<meta charset="utf-8"><span>${data.html}</span>`);
  });
  composer.addEventListener('cut',event => {
    const data = composerClipboard();
    if (!data) return;
    event.preventDefault();
    event.clipboardData.setData('text/plain',data.plain);
    event.clipboardData.setData('text/html',`<meta charset="utf-8"><span>${data.html}</span>`);
    data.range.deleteContents();
    normalizeComposer(); autosizeComposer(); recordComposerUndo(); publish(); updateTrigger(); updateSend();
  });
  composer.addEventListener('keydown',event => {
    if (composing || event.isComposing || event.keyCode === 229) return;
    const meta = event.metaKey || event.ctrlKey;
    const plain = !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey;
    if (meta && !event.altKey && event.key.toLowerCase() === 'z') {
      event.preventDefault();
      if (event.shiftKey) redoComposer(); else undoComposer();
      return;
    }
    if (meta && !event.altKey && !event.shiftKey && event.key.toLowerCase() === 'y') {
      event.preventDefault(); redoComposer(); return;
    }
    if (mention && plain && ['ArrowUp','ArrowDown','Enter','Escape'].includes(event.key)) {
      event.preventDefault();
      if (event.key === 'Escape') { mention=null; renderMention(); }
      else if (event.key === 'Enter') chooseMentionRow(mentionRows[mentionIndex]);
      else selectMentionRow(mentionIndex + (event.key === 'ArrowDown' ? 1 : -1));
      return;
    }
    if (!meta && !event.altKey && (event.key === 'Backspace' || event.key === 'Delete')) {
      const target = tokenAtCaret(event.key === 'Backspace');
      if (target) {
        event.preventDefault();
        const range = document.createRange();
        range.setStartBefore(target.token);
        range.setEndAfter(target.separator || target.token);
        range.deleteContents();
        const selection = window.getSelection();
        selection.removeAllRanges(); selection.addRange(range);
        normalizeComposer(); autosizeComposer(); recordComposerUndo(); publish(); updateTrigger(); updateSend();
        return;
      }
    }
    if (event.key === 'Enter') {
      event.preventDefault();
      const withCommand = event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey;
      const submit = state.sendWithCommand ? withCommand : plain;
      if (submit) {
        submitComposer();
        return;
      }
      insertComposerText('\n');
    }
  });
  composer.addEventListener('paste',event => {
    if (state.archived || composing || composer.contentEditable === 'false') return;
    if (Array.from(event.clipboardData?.items || []).some(item => item.kind === 'file' && item.type.startsWith('image/'))) {
      event.preventDefault();send('pasteImage');return;
    }
    event.preventDefault();
    pasteComposer(event);
  });
  const fileDrop = event => Array.from(event.dataTransfer?.types || []).includes('Files');
  const composerBox = $('composer-box');
  const attachmentDropHint = $('attachment-drop-hint');
  const canDropAttachments = () => state && !state.archived && !state.loadingFiles && !droppingFiles;
  const hideAttachmentDropHint = () => { attachmentDropHint.hidden = true; };
  composerBox.addEventListener('dragover',event => {
    if (!fileDrop(event)) return;
    event.preventDefault();
    const accepted = canDropAttachments();
    event.dataTransfer.dropEffect = accepted ? 'copy' : 'none';
    attachmentDropHint.hidden = !accepted;
  });
  composerBox.addEventListener('dragleave',event => {
    if (!composerBox.contains(event.relatedTarget)) hideAttachmentDropHint();
  });
  window.addEventListener('dragend',hideAttachmentDropHint);
  window.addEventListener('blur',hideAttachmentDropHint);
  composerBox.addEventListener('drop',async event => {
    hideAttachmentDropHint();
    if (!fileDrop(event)) {
      if (composer.contains(event.target)) event.preventDefault();
      return;
    }
    event.preventDefault();
    if (!canDropAttachments()) return;
    const files = Array.from(event.dataTransfer.files), owner = state.owner, conversation = state.conversation;
    droppingFiles = true;updateSend();
    try {
      if (!files.length || files.some(file => file.size > 6*1024*1024))
        throw new Error('请选择不超过 6 MB 的文件。');
      if (files.length + state.files.length > 5)
        throw new Error('最多添加 5 个文件，总大小不能超过 12 MB。');
      const added = [];
      for (const file of files) {
        const data = await new Promise((resolve,reject) => {
          const reader = new FileReader();
          reader.onload = () => resolve(reader.result.slice(reader.result.indexOf(',')+1));
          reader.onerror = reader.onabort = () => reject(new Error('拖入的文件无法读取。'));
          reader.readAsDataURL(file);
        });
        added.push({name:file.name,type:file.type,data});
      }
      send('dropFiles',{owner,conversation,files:added});
    } catch (error) {send('dropFiles',{owner,conversation,error:error.message});}
    finally {droppingFiles=false;updateSend();}
  });
  const goalBar = $('goal-bar');
  goalBar.querySelector('.goal-glyph').append(icon('target'));
  $('goal-pause').append(icon('pause'));
  $('goal-edit').append(icon('pencil'));
  $('goal-clear').append(icon('close'));
  function goalStatus(goal) {
    return ({complete:'已完成', blocked:'待处理', paused:'已暂停'})[goal.phase] || (goal.running ? '进行中' : '待继续');
  }
  function renderGoalRounds() {
    const groups = new Map();
    let group;
    for (const [index, message] of state.messages.entries()) {
      if (message.command === 'goal') {
        group = [];
        groups.set(message.id, group);
      } else if (group && message.role === 'assistant' && state.messages[index - 1]?.goalPrompt) {
        group.push(message.id);
      }
    }
    for (const [id, rounds] of groups) {
      const command = cards.get(id);
      if (!command) continue;
      const earlier = rounds.slice(0, -1);
      if (!command.goalRounds) {
        command.goalRounds = button('', () => {
          command.goalRoundsOpen = !command.goalRoundsOpen;
          renderGoalRounds();
          restore();
        }, 'goal-rounds-toggle');
        command.actions.parentElement.append(command.goalRounds);
      }
      command.goalRounds.hidden = !earlier.length;
      command.goalRounds.setAttribute('aria-expanded', String(!!command.goalRoundsOpen));
      text(command.goalRounds, `${command.goalRoundsOpen ? '收起' : '查看'}前 ${earlier.length} 轮`);
      for (const [index, idInRound] of rounds.entries()) {
        const root = cards.get(idInRound)?.root;
        if (!root) continue;
        root.dataset.goalGroup = id;
        root.hidden = index < earlier.length && !command.goalRoundsOpen;
      }
    }
  }
  function renderGoal() {
    const goal = state?.goal, visible = !!goal && !state.child && !state.acpChild;
    goalBar.hidden = !visible;
    if (!visible) return;
    goalBar.classList.toggle('paused', !goal.running);
    text($('goal-state-text'), goalStatus(goal));
    text($('goal-text'), goal.text);
    $('goal-text').disabled = !goal.messageID || !cards.has(goal.messageID);
    $('goal-text').title = [$('goal-text').disabled ? '' : '定位到目标记录', goal.text, goal.detail].filter(Boolean).join('\n');
    $('goal-state-text').title = goal.detail || goalStatus(goal);
    text($('goal-round'), goal.rounds ? '第 ' + goal.rounds + ' 轮' : '未开始');
    const pause = $('goal-pause');
    pause.hidden = goal.phase === 'complete';
    pause.disabled = state.archived || (state.busy && !goal.running) || !!state.edit || (!goal.running && !!state.queue?.length);
    $('goal-edit').disabled = state.archived || state.busy || !!state.edit || !!state.queue?.length;
    $('goal-clear').disabled = state.archived;
    pause.replaceChildren(icon(goal.running ? 'pause' : 'play'));
    pause.title = goal.running ? '暂停目标' : '继续目标';
    pause.setAttribute('aria-label', pause.title);
  }
  $('goal-text').onclick = () => {
    const messageID = state?.goal?.messageID, card = cards.get(messageID)?.root;
    if (!card) return;
    followsBottom = false;
    card.scrollIntoView({block:'start'});
    capture(false);
  };
  $('goal-pause').onclick = () => {
    if (!state?.goal) return;
    if (!state.goal.running) { followsBottom=true; anchor=null; }
    send('goal',{op:state.goal.running ? 'pause' : 'resume'});
  };
  $('goal-edit').onclick = () => {
    if (!state?.goal) return;
    setComposerText('/goal edit ' + state.goal.text, {localGoal:true});
    setComposerSelection(composerPlain().length);
    recordComposerUndo();
    publish(); updateTrigger(); updateSend();
  };
  $('goal-clear').onclick = () => { if (state?.goal) send('goal',{op:'clear'}); };
  $('send').onclick = () => {submitComposer();composer.focus();};
  for (const [id,action] of [['attach','attach'],['stop','stop'],['settings','settings'],['restore','restore'],['resume-queue','resumeQueue'],['search-enabled','searchEnabled']]) $(id).onclick = () => send(action);
  $('cancel-edit').onclick = () => {
    if (queueEditing) {
      mention=null; renderMention();
      closeModels(); hideReferences();
      cancelQueueEdit();
      return;
    }
    if (!state?.edit) return;
    mention=null; renderMention();
    closeModels(); hideReferences();
    send('cancelEdit');
  };
  document.addEventListener('keydown', event => {
    if (event.key !== 'Escape' || (!state?.edit && !queueEditing) || composing || event.isComposing || event.keyCode === 229 ||
        !event.target.closest?.('#composer-area,#models,#references')) return;
    event.preventDefault(); event.stopPropagation();
    if (!event.repeat) $('cancel-edit').click();
  }, true);
  $('search-source').onchange = event => send('searchSource',{source:event.target.value});
  const agentModel = () => state?.agent ? (state.agentOptions||[]).find(o=>o.category==='model') : null;
  const optionLabel = option => ({thought_level:'推理等级',mode:'模式'})[option.category]||option.name;
  const choiceLabel = (option,choice) => option?.category==='thought_level'&&/^provider default$/i.test(choice?.name||'')?'Default':choice?.name||'';
  const selectedOption = option => choiceLabel(option,option?.options.find(o=>o.value===option.currentValue));
  const currentAgentModel = () => {
    const option=agentModel();
    return option?.options.find(choice=>choice.value===option.currentValue);
  };
  function positionToolbarPopup(menu,trigger,alignRight=false) {
    if(!popupOpen(menu)||trigger.hidden)return;
    const anchor=trigger.getBoundingClientRect(), gap=6, edge=12;
    const aligned=alignRight?anchor.right-menu.offsetWidth:anchor.left;
    const left=Math.max(edge,Math.min(aligned,innerWidth-menu.offsetWidth-edge));
    const above=anchor.top-gap-edge, below=innerHeight-anchor.bottom-gap-edge;
    const openAbove=menu.scrollHeight+2<=above||above>=below;
    menu.style.left=`${left}px`;
    menu.style.top=openAbove?'auto':`${anchor.bottom+gap}px`;
    menu.style.bottom=openAbove?`${innerHeight-anchor.top+gap}px`:'auto';
    menu.style.setProperty('--model-space',`${Math.max(0,openAbove?above:below)}px`);
    refreshToolbarHover();
  }
  const toolbarMenus=[
    {trigger:$('agent-directory'),menu:$('agent-directories')},
    {trigger:$('agent-permission-mode'),menu:$('agent-permissions')}
  ];
  const directoryName=path=>path.split('/').filter(Boolean).pop()||'/';
  const fullAccess=choice=>['agent-full-access','bypassPermissions','bypass_permissions','danger-full-access'].includes(choice?.value);
  const permissionName=choice=>fullAccess(choice)?'完全访问':choice?.name||'';
  for (const menu of [$('model-list'), ...toolbarMenus.map(({menu})=>menu)])
    menu.addEventListener('scroll',refreshToolbarHover,{passive:true});
  function closeToolbarMenus(restoreFocus=false,immediate=false) {
    for(const {trigger,menu} of toolbarMenus) {
      if(restoreFocus&&popupOpen(menu)&&!trigger.hidden)trigger.focus({preventScroll:true});
      trigger.setAttribute('aria-expanded','false');
      fadePopup(menu,false,{immediate});
    }
    if (toolbarMenus.some(({menu})=>menu.contains(hoveredToolbarChoice))) updateToolbarHover(null);
  }
  function renderToolbarMenus() {
    const option=state.agentPermission, permissionTrigger=$('agent-permission-mode');
    permissionTrigger.hidden=!state.agent||!!state.child||!option;
    permissionTrigger.disabled=state.archived||state.busy||state.agentConfiguring||state.agentPermissionNeedsRebind;
    const current=option?.options.find(choice=>choice.value===option.currentValue);
    text($('agent-permission-name'),current?permissionName(current):'权限');
    permissionTrigger.classList.toggle('permission-full-access',fullAccess(current));
    permissionTrigger.setAttribute('aria-label','权限'+(current?'：'+permissionName(current):''));
    for(const {trigger,menu} of toolbarMenus) {
      if(!popupOpen(menu))continue;
      if(trigger.hidden||trigger.disabled) {closeToolbarMenus();break;}
      const directory=menu.id==='agent-directories';
      const title=directory?'工作目录':'权限';
      const entries=directory?(state.agentDirectories||[]).map((path,index)=>({
        value:path,name:directoryName(path),description:index===0?'Agent 默认目录':path
      })):option.options;
      const selected=directory?state.agentDirectory:option.currentValue;
      preserve('signature',menu,signature([entries,selected]),()=>{
        const hadFocus=menu.contains(document.activeElement);
        menu.replaceChildren(node('div','menu-heading small',title));
        for(const entry of entries) {
          const item=button('',()=>{
            closeToolbarMenus(true);
            if(directory) {publish('draft');send('agentDirectory',{directory:entry.value});}
            else send('agentPermission',{option:option.id,value:entry.value});
          });
          item.setAttribute('role','menuitemradio');
          item.setAttribute('aria-checked',String(entry.value===selected));
          item.title=directory?entry.value:entry.description||entry.name;
          item.append(node('span',directory?'truncate':fullAccess(entry)?'permission-full-access':'',directory?entry.name:permissionName(entry)));
          if(entry.value===selected)item.append(icon('check'));
          if(entry.description)item.append(node('small','muted truncate',entry.description));
          menu.append(item);
        }
        if(directory) {
          const item=button('选择其他目录…',()=>{closeToolbarMenus(true);publish('draft');send('agentDirectory');});
          item.dataset.chooseDirectory='true';item.setAttribute('role','menuitem');menu.append(item);
        }
        if(hadFocus)focusToolbarMenu(menu);
      });
      positionToolbarPopup(menu,trigger);
    }
  }
  function focusToolbarMenu(menu) {
    (menu.querySelector('[aria-checked=true]')||menu.querySelector('button'))?.focus({preventScroll:true});
  }
  for(const {trigger,menu} of toolbarMenus) trigger.onclick=event=>{
    if(trigger.disabled)return;
    const wasOpen=popupOpen(menu);
    closeToolbarMenus();closeModels();
    if(wasOpen)return;
    menu.toggleAttribute('data-pointer-menu',event.detail>0);
    trigger.setAttribute('aria-expanded','true');
    fadePopup(menu,true);renderToolbarMenus();focusToolbarMenu(menu);
  };
  function positionModels() {
    positionToolbarPopup($('models'),$('model-button'),true);
    for(const {trigger,menu} of toolbarMenus)positionToolbarPopup(menu,trigger);
  }
  const modelAnchorObserver=new ResizeObserver(positionModels);
  for(const id of ['composer-area','toolbar','model-button'])modelAnchorObserver.observe($(id));
  window.addEventListener('resize',positionModels);
  window.addEventListener('resize',positionMentions);
  $('composer-area').addEventListener('scroll',positionModels,{passive:true});
  $('composer-area').addEventListener('scroll',positionMentions,{passive:true});
  function closeModels(restoreFocus=false, immediate=false) {
    const menu=$('models');
    $('model-button').setAttribute('aria-expanded','false');
    fadePopup(menu,false,{immediate});
    if (menu.contains(hoveredToolbarChoice)) updateToolbarHover(null);
    pendingModelChoice=null;
    migrationTarget=null;
    if(restoreFocus)$('model-button').focus();
  }
  function showModelPane(pane) {
    const previous=modelPane;
    modelPane=pane;$('model-search').value='';renderModels();
    if(!reducedMotion.matches&&previous!==pane) {
      $('model-list').animate([{opacity:.25,transform:`translateX(${pane==='root'?-8:8}px)`},{opacity:1,transform:'none'}],
        {duration:180,easing:'ease-out'}).finished.then(refreshToolbarHover,()=>{});
    }
    const selected=$('model-list').querySelector('[aria-checked=true]:not(:disabled)');
    const target=pane==='model'&&!$('model-search').hidden ? $('model-search') :
      selected||$('model-list').querySelector('button:not(:disabled)')||$('model-back');
    selected?.scrollIntoView({block:'nearest'});target.focus({preventScroll:true});
  }
  $('model-button').onclick = event => {
    if(popupOpen($('models'))){closeModels();return;}
    closeToolbarMenus();
    $('models').toggleAttribute('data-pointer-menu',event.detail>0);
    $('model-button').setAttribute('aria-expanded','true');
    fadePopup($('models'),true);showModelPane('root');send('modelCapabilities');
  };
  function returnToModelSettings() {
    if(!popupOpen($('models')))return;
    if(modelPane==='migration-confirm') {showModelPane('migration');return;}
    const pane=modelPane;showModelPane('root');
    [...$('model-list').querySelectorAll('[data-model-pane]')].find(b=>b.dataset.modelPane===pane)?.focus();
  }
  $('model-back').onclick = returnToModelSettings;
  let lastAgent = null, lastDirect = null, lastDirectModel = '';
  function switchExecutor(provider) {
    if(!provider||!state.newConversation||state.busy||state.agentConfiguring||provider.id===state.providerID)return;
    pendingModelChoice=null;
    const model=provider.id===lastDirect&&provider.models.includes(lastDirectModel)?lastDirectModel:provider.models[0];
    send('model',{id:provider.id,model:provider.agent?'':model});
    showModelPane('root');
  }
  const migrationChoices = () => state.providers.filter(p=>p.migrationTarget && !!p.agent!==!!state.agent);
  function useExecutor(agent) {
    if(!!state.agent===agent) {
      if(modelPane!=='root')showModelPane('root');
      return;
    }
    if(!state.newConversation) {
      if(state.canMigrate)showModelPane('migration');
      return;
    }
    switchExecutor(agent
      ? state.providers.find(p=>p.id===lastAgent&&p.agent&&p.migrationTarget)||state.providers.find(p=>p.agent&&p.migrationTarget)
      : state.providers.find(p=>p.id===lastDirect&&!p.agent&&p.models.length)||state.providers.find(p=>!p.agent&&p.models.length));
  }
  $('model-use-chat').onclick = () => useExecutor(false);
  $('model-use-agent').onclick = () => useExecutor(true);
  $('migration-source').onclick = () => send('migrationSource');
  $('migration-dismiss').onclick = () => {composer.focus({preventScroll:true});send('dismissMigrationNotice');};
  function renderMigration(list) {
    if(modelPane==='migration-confirm') {
      const {provider,model}=migrationTarget;
      const name=provider.agent?provider.name:'Chat';
      const confirm=node('div','migration-confirm');
      const heading=node('div','row');
      const marker=node('span','perch-agent-icon');
      marker.dataset.brand=provider.agent?state.chatAgents.find(a=>a.id===provider.id)?.brand||'custom':'chat';
      marker.setAttribute('aria-hidden','true');
      heading.append(marker,node('strong','',`迁移到 ${name} 继续？`));
      confirm.append(heading);
      if(model)confirm.append(node('div','small muted migration-model',model));
      confirm.append(node('p','small muted','新建对话，保留原对话。可见历史与草稿会带过去，历史按目标的上下文容量和附件能力发送。'));
      const actions=node('div','migration-actions');
      const accept=button('迁移并继续',()=>{
        if(!state.canMigrate)return;
        closeModels();
        send('migrateConversation',{id:provider.id,model});
      });
      accept.className='migration-accept';accept.disabled=!state.canMigrate;
      actions.append(button('取消',()=>closeModels(true)),accept);
      confirm.append(actions);list.append(confirm);
      return;
    }
    list.append(node('div','model-group small muted','一次性迁移：带入可见历史并新建对话，原对话保留。'));
    if(!migrationChoices().length)list.append(node('div','model-group small muted','没有可用的迁移目标。'));
    for(const provider of migrationChoices()) {
      if(!provider.agent)list.append(node('div','model-group small muted',provider.name));
      for(const model of provider.agent?['']:provider.models) {
        const choice=button('',()=>{
          migrationTarget={provider,model};
          showModelPane('migration-confirm');
        },'model-setting migration-choice');
        choice.setAttribute('role','menuitem');
        choice.disabled=!state.canMigrate;
        const brand=state.chatAgents.find(a=>a.id===provider.id)?.brand;
        const marker=provider.agent?node('span','perch-agent-icon'):window.perchModelIcon(model);
        if(provider.agent)marker.dataset.brand=brand||'custom';
        choice.append(marker,node('span','grow truncate',model||provider.name),icon('chevron'));
        list.append(choice);
      }
    }
  }
  function chooseAgentOption(option,value) {
    pendingModelChoice={option,value,provider:state.providerID,owner:state.owner};
    send('agentConfig',{option,value});
  }
  $('model-search').oninput = renderModels;
  function renderModels() {
    if (!state) return;
    positionModels();
    if(pendingModelChoice && !state.agentConfiguring) {
      const choice=pendingModelChoice, option=(state.agentOptions||[]).find(o=>o.id===choice.option);
      if(choice.provider!==state.providerID||choice.owner!==state.owner||state.error)pendingModelChoice=null;
      else if(option?.currentValue===choice.value){pendingModelChoice=null;returnToModelSettings();return;}
    }
    if(!['root','model','reasoning','migration','migration-confirm'].includes(modelPane)&&!(state.agentOptions||[]).some(o=>'option:'+o.id===modelPane))modelPane='root';
    if(modelPane==='migration-confirm'&&!migrationChoices().some(p=>p.id===migrationTarget?.provider.id &&
      (p.agent||p.models.includes(migrationTarget.model))))modelPane='migration';
    if(modelPane==='reasoning'&&(state.agent||!state.reasoningLevels?.length))modelPane='root';
    const menu=$('models'), list=$('model-list'), height=menu.offsetHeight;
    const query = $('model-search').value.trim().toLocaleLowerCase();
    const contentSignature=signature([modelPane,query,state.providers,state.chatAgents,state.canMigrate,migrationTarget,state.providerID,state.model,state.agentOptions,state.agentConfiguring,state.agentConnection,state.agentConnectionError,state.agentRebind,state.busy,state.archived,state.newConversation,state.reasoningLevels,state.reasoningEffort]);
    const changed=menu.dataset.pane!==modelPane||list.signature!==contentSignature;
    if(changed){paneAnimation?.cancel();paneAnimation=null;menu.style.height='';}
    $('models').dataset.pane=modelPane;
    const segmented=modelPane==='root'||modelPane==='migration';
    const migration=modelPane==='migration'||modelPane==='migration-confirm';
    const destination=state.agent?'Chat':'Agent';
    $('model-back').hidden=segmented;
    $('model-title').hidden=!segmented;
    text($('model-title'),migration?destination:state.agent?state.provider:'Chat');
    if(state.agent)lastAgent=state.providerID;else {lastDirect=state.providerID;lastDirectModel=state.model;}
    $('model-agent-switch').hidden=!segmented||!(state.newConversation?state.chatAgents.length:migrationChoices().length);
    for(const [id,agent] of [['model-use-chat',false],['model-use-agent',true]]) {
      $(id).setAttribute('aria-pressed',String((migration?!state.agent:!!state.agent)===agent));
      $(id).disabled=state.newConversation
        ? state.busy||state.agentConfiguring||state.archived||!state.providers.some(p=>agent?p.agent&&p.migrationTarget:!p.agent&&p.models.length)
        : !!state.agent!==agent&&!state.canMigrate;
    }
    $('model-search').hidden=modelPane!=='model';
    $('model-back').replaceChildren(icon('chevron'),node('span','',migration?destination:modelPane==='model'?'模型':modelPane==='reasoning'?'推理等级':optionLabel((state.agentOptions||[]).find(o=>'option:'+o.id===modelPane)||{})));
    const focused=document.activeElement;
    const focusedChoice=$('model-list').contains(focused) ? focused.dataset.configValue : undefined;
    const focusedPane=$('model-list').contains(focused) ? focused.dataset.modelPane : undefined;
    preserve('signature',list,contentSignature,() => {
    $('model-list').replaceChildren();
    list.setAttribute('role',modelPane==='migration-confirm'?'group':'menu');
    if(migration) {renderMigration(list);return;}
    if(state.agent&&(modelPane==='root'||modelPane==='model')) {
      const status=state.agentConnection||'idle';
      const label=status==='connecting'?'正在连接…':status==='ready'?'已连接':status==='failed'?'连接失败 · 重试':'未连接';
      const row=status==='failed'?button(label,()=>send('agentConfig'),'model-provider error'):
        node('div','model-group small muted'+(status==='ready'?' model-status':''),label);
      row.dataset.agentConnection=status;
      if(status==='connecting') {const spinner=node('span','spinner');spinner.setAttribute('aria-hidden','true');row.append(spinner);}
      if(status==='failed') {
        row.dataset.agentConnect='true';row.disabled=state.busy||state.agentConfiguring||state.archived||!state.ready;
        row.title=state.agentConnectionError||'';
      }
      if(status==='ready') {
        const refresh=button('',()=>send('refreshAgent'),'model-refresh');
        refresh.append(icon('refresh'));
        refresh.dataset.agentRefresh='true';
        refresh.disabled=state.busy||state.agentConfiguring||state.archived||!state.ready;
        refresh.title='刷新模型与配置';
        refresh.setAttribute('aria-label','刷新模型与配置');
        row.append(refresh);
      }
      row.setAttribute('role',status==='failed'?'button':'status');
      $('model-list').append(row);
      if(status==='failed'&&state.agentConnectionError)
        $('model-list').append(node('div','model-group small error',state.agentConnectionError));
      if(state.agentRebind)
        $('model-list').append(node('div','model-group small muted','选择模型将以新会话继续，本地历史保留'));
    }
    if(modelPane==='root') {
      const row=(label,value,pane,modelName,modelID)=>{
        const b=button('',()=>showModelPane(pane),'model-setting');
        b.dataset.modelPane=pane;b.setAttribute('role','menuitem');b.setAttribute('aria-haspopup','menu');
        const detail=node('span','model-value truncate',value);
        if(modelName)detail.replaceChildren(window.perchModelIcon(modelName,modelID),node('span','truncate',value));
        b.append(node('span','',label),detail,icon('chevron'));
        $('model-list').append(b);
      };
      const current=currentAgentModel(), modelName=state.agent?current?.name:state.model;
      row('模型',modelName||(state.agent?state.provider:'选择模型'),'model',modelName,current?.value);
      if(!state.agent&&state.reasoningLevels?.length) {
        const selected=state.reasoningLevels.find(o=>o.value===state.reasoningEffort);
        row('推理等级',selected?.name||'','reasoning');
      }
      for(const option of (state.agentOptions||[]).filter(o=>o.category!=='model'&&o.id!==state.agentPermission?.id&&o.options.length))
        row(optionLabel(option),selectedOption(option),'option:'+option.id);
      return;
    }
    const appendChoice=(name,selected,run,modelIcon)=>{
      const b=button('',run);b.setAttribute('role','menuitemradio');
      b.setAttribute('aria-selected',String(selected));b.setAttribute('aria-checked',String(selected));
      if(modelIcon)b.append(modelIcon);
      b.append(node('span','truncate',name));if(selected)b.append(icon('check'));
      $('model-list').append(b);return b;
    };
    if(modelPane==='reasoning') {
      for(const choice of state.reasoningLevels||[]) {
        const b=appendChoice(choice.name,choice.value===state.reasoningEffort,
          ()=>{send('reasoning',{value:choice.value});returnToModelSettings();});
        b.disabled=state.archived;b.dataset.reasoningValue=choice.value;
      }
      return;
    }
    if(state.agent) {
      const options=modelPane==='model' ? [agentModel()].filter(Boolean) :
        (state.agentOptions||[]).filter(o=>'option:'+o.id===modelPane);
      let visibleChoices=0;
      for(const option of options) {
        let group=null;
        for(const choice of option.options) {
          if(query && !(option.name+' '+(choice.group||'')+' '+choice.name).toLocaleLowerCase().includes(query))continue;
          if(choice.group && group!==choice.group) {
            group=choice.group;$('model-list').append(node('div','model-group small muted',group));
          }
          const b=appendChoice(choiceLabel(option,choice),choice.value===option.currentValue,()=>chooseAgentOption(option.id,choice.value),
            modelPane==='model'?window.perchModelIcon(choice.name,choice.value):null);
          visibleChoices++;
          b.disabled=state.busy||state.agentConfiguring||state.archived;
          b.dataset.configOption=option.id;b.dataset.configValue=choice.value;
        }
      }
      if(modelPane==='model'&&state.agentConnection==='ready'&&!visibleChoices)
        $('model-list').append(node('div','model-group small muted',query?'没有匹配的模型':'此 Agent 未提供可切换的模型'));
      if(modelPane==='model'&&state.newConversation) {
        for(const provider of state.providers.filter(p=>p.agent&&p.id!==state.providerID)) {
          const b=button(provider.name,()=>switchExecutor(provider),'model-provider');
          b.dataset.agentProvider=provider.id;b.disabled=state.busy||state.agentConfiguring;
          $('model-list').append(b);
        }
      }
    }
    if(modelPane!=='model')return;
    for (const provider of state.providers.filter(p=>!p.agent&&!state.agent)) {
      const models = provider.models.filter(m => (provider.name+' '+m).toLocaleLowerCase().includes(query));
      if (!models.length) continue;
      $('model-list').append(node('div','model-group small muted',provider.name));
      for (const model of models) {
        appendChoice(model,provider.id===state.providerID&&model===state.model,
          ()=>{send('model',{id:provider.id,model});returnToModelSettings();},window.perchModelIcon(model));
      }
    }
    if (!$('model-list').children.length) $('model-list').append(node('div','detail muted',query ? '没有匹配的模型' : '请先在 AI 设置中添加模型。'));
    });
    if(focusedChoice!==undefined&&!focused.isConnected) {
      const choice=[...$('model-list').querySelectorAll('[data-config-value]')].find(b=>b.dataset.configValue===focusedChoice&&!b.disabled);
      (choice||$('model-back')).focus();
    }
    if(focusedPane!==undefined&&!focused.isConnected) {
      ([...list.querySelectorAll('[data-model-pane]')].find(b=>b.dataset.modelPane===focusedPane)||
        list.querySelector('button:not(:disabled)'))?.focus();
    }
    if(changed&&popupOpen(menu)&&!reducedMotion.matches) {
      const nextHeight=menu.offsetHeight;
      if(Math.abs(height-nextHeight)>.5) {
        const animation=menu.animate([{height:height+'px'},{height:nextHeight+'px'}],
          {duration:200,easing:'cubic-bezier(.2,.8,.2,1)'});
        paneAnimation=animation;
        animation.finished.then(()=>{
          if(paneAnimation!==animation)return;
          animation.cancel();paneAnimation=null;
          refreshToolbarHover();
        }).catch(()=>{});
      }
    }
    positionModels();
  }
  document.addEventListener('mousedown',event => {
    if(toolbarMenus.every(({trigger,menu})=>!trigger.contains(event.target)&&!menu.contains(event.target)))closeToolbarMenus();
    if (!$('models').contains(event.target) && !$('model-button').contains(event.target)) closeModels();
    if (!$('references').contains(event.target) && !event.target.closest('#more-references')) hideReferences();
  });
  document.addEventListener('keydown',event => {
    const popup = event.target.closest?.('#models,.agent-control-menu');
    if (popup) {
      popup.removeAttribute('data-pointer-menu');
      toolbarPointer = null;
      updateToolbarHover(null);
    }
    const toolbar=toolbarMenus.find(({trigger,menu})=>popupOpen(menu)&&(trigger.contains(event.target)||menu.contains(event.target)));
    if(toolbar&&['Escape','ArrowUp','ArrowDown','Home','End'].includes(event.key)) {
      event.preventDefault();
      if(event.key==='Escape'){closeToolbarMenus(true);return;}
      const choices=[...toolbar.menu.querySelectorAll('button')];
      const index=choices.indexOf(document.activeElement), step=event.key==='ArrowUp'?-1:1;
      const choice=event.key==='Home'?choices[0]:event.key==='End'?choices.at(-1):
        choices[index<0?(step===1?0:choices.length-1):(index+step+choices.length)%choices.length];
      choice?.focus();choice?.scrollIntoView({block:'nearest'});return;
    }
    if(popupOpen($('models')) && (event.target===$('model-button')||$('models').contains(event.target))) {
      if(event.key==='Escape'||event.key==='ArrowLeft') {
        event.preventDefault();event.stopImmediatePropagation();
        if(modelPane==='migration')showModelPane('root');else if(modelPane!=='root')$('model-back').click();else closeModels(true);return;
      }
      const items=[...$('model-list').querySelectorAll('button:not(:disabled)')];
      if(event.key==='ArrowDown'||event.key==='ArrowUp'||event.key==='Home'||event.key==='End') {
        if(event.target===$('model-search')&&(event.key==='Home'||event.key==='End'))return;
        event.preventDefault();
        const index=items.indexOf(document.activeElement), forward=event.key==='ArrowDown';
        const target=event.key==='Home'?items[0]:event.key==='End'?items.at(-1):index<0?(forward?items[0]:items.at(-1)):
          items[(index+(forward?1:-1)+items.length)%items.length];
        target?.focus();target?.scrollIntoView({block:'nearest'});return;
      }
      if(event.key==='ArrowRight'&&document.activeElement?.dataset.modelPane){
        event.preventDefault();document.activeElement.click();return;
      }
    }
    if (event.key === 'Escape' && (popupOpen($('models')) || popupOpen($('references')))) {
      closeModels();hideReferences();composer.focus();
    }
  });
  function hideReferences(immediate=false) {
    fadePopup($('references'),false,{immediate});
    $('more-references')?.setAttribute('aria-expanded','false');
  }
  function referenceChip(ref, closed = false) {
    const row=node('div','chip'+(closed ? ' closed-reference' : ''));
    const marker=ref.icon ? (()=>{const img=node('img','favicon');img.src=ref.icon;img.alt='';return img;})() : icon('globe');
    row.append(marker,node('span',closed ? 'grow truncate' : 'truncate',ref.title));
    if (closed && !ref.available) row.append(node('span','muted','原页面不可用'));
    const remove=iconButton('close','移除引用',() => send('removeReference',{id:ref.id}));
    remove.classList.add('reference-close');row.append(remove);return row;
  }
  function draftItems() {
    preserve('signature',$('draft-items'),signature([state.quote,state.files,state.references,state.closedReferences,state.pages]),() => {
      const root=$('draft-items');root.replaceChildren();
      if (state.quote) {
        const row=node('div','row');row.id='draft-quote';row.title=state.quote.text;
        const excerpt=state.quote.messageID ? button('',()=>{
          if (window.highlightQuotedText?.(true)) {followsBottom=false;capture();}
        },'grow quote-source') : node('span','grow quote-text',state.quote.text);
        if (state.quote.messageID) {
          excerpt.append(node('span','quote-text',state.quote.text));
          excerpt.title='定位并高亮引用原文\n'+state.quote.text;
        }
        row.append(icon('quote'),excerpt,iconButton('close','移除引用',() => send('removeQuote')));root.append(row);
      }
      const pages=state.pages.filter(p => state.references.includes(p.id)), popup=$('references');
      popup.replaceChildren();
      const tokens=node('div','draft-tokens');
      if (pages.length) {
        for (const ref of pages.slice(0,2)) tokens.append(referenceChip(ref));
        if (pages.length > 2) {
          const more=button('+'+(pages.length-2),() => {
            const open=!popupOpen(popup);
            fadePopup(popup,open);more.setAttribute('aria-expanded',String(open));
          },'chip more-token');
          more.id='more-references';
          more.setAttribute('aria-label','查看全部引用');more.setAttribute('aria-expanded',String(popupOpen(popup)));
          tokens.append(more);
          for (const ref of pages) popup.append(referenceChip(ref));
        } else hideReferences(true);
      } else hideReferences(true);
      for (const file of state.files) {
        if (file.image) {
          const tile=node('div','image-attachment chip');
          tile.title='查看图片';
          tile.onclick=event=>{if(!event.target.closest('button'))send('previewAttachment',{id:file.id});};
          tile.oncontextmenu=event=>{event.preventDefault();send('attachmentMenu',{id:file.id,x:event.clientX,y:event.clientY});};
          const preview=button('',() => send('previewAttachment',{id:file.id}),'image-preview');
          preview.setAttribute('aria-label','查看图片：'+file.name);
          const image=node('img');image.src=file.image;image.alt=file.name;preview.append(image);
          const remove=iconButton('close','移除图片',() => send('removeFile',{id:file.id}));
          remove.classList.add('image-remove');
          tile.append(preview,node('span','grow truncate',file.name),remove);tokens.append(tile);
          continue;
        }
        const row=node('div','chip attachment');
        if (file.unavailable) {
          row.append(icon('document'),node('span','grow truncate','附件不可用：'+file.name),
            iconButton('close','移除附件',() => send('removeFile',{id:file.id})));
          tokens.append(row);
          continue;
        }
        row.title='打开附件';
        row.setAttribute('role','button'); row.tabIndex=0;
        row.onclick=event=>{if(!event.target.closest('button'))send('openAttachment',{id:file.id});};
        row.onkeydown=event=>{if(event.target.closest('button'))return;if(event.key==='Enter'||event.key===' '){event.preventDefault();send('openAttachment',{id:file.id});}};
        row.oncontextmenu=event=>{event.preventDefault();send('attachmentMenu',{id:file.id,x:event.clientX,y:event.clientY});};
        row.append(icon('document'),node('span','grow truncate',file.name),
          iconButton('close','移除附件',() => send('removeFile',{id:file.id})));tokens.append(row);
      }
      if (tokens.childElementCount) root.append(tokens);
      for (const ref of state.closedReferences) root.append(referenceChip(ref,true));
    });
  }
  const selectionKey = () => `${state.owner}/${state.parentConversation}/${state.conversation}`;
  function saveSelection() {
    if (state && !composing) {
      const selection = composerSelection() || {start:composerPlain().length,end:composerPlain().length};
      const value={start:selection.start,end:selection.end,scroll:composer.scrollTop,focused:document.activeElement === composer};
      selections.set(selectionKey(),value);if(!state.child)send('inputState',value);
    }
  }
  for (const event of ['keyup','mouseup','scroll','focus','blur']) composer.addEventListener(event,saveSelection);
  let selectionFrame = 0;
  document.addEventListener('selectionchange', () => {
    if (!state || composing || document.activeElement !== composer || selectionFrame) return;
    selectionFrame = requestAnimationFrame(() => { selectionFrame = 0; if (document.activeElement === composer) saveSelection(); });
  });
  const updateQuotedText = () => window.updateQuotedText?.(
    Array.from(cards,([id,card])=>({id,root:card.root})),state?.quote);
  const chatDisplayButton = $('chat-display-button'), chatDisplayPopover = $('chat-display-popover'),
    chatFontRange = $('chat-font-range'), chatWidthRange = $('chat-width-range'),
    chatFontOutput = $('chat-font-output'), chatWidthOutput = $('chat-width-output'),
    chatWidthMarks = [...document.querySelectorAll('.chat-display-tick')];
  const CHAT_FULL_WIDTH = 1160, CHAT_SNAP_POINTS = [620, 720, 920, CHAT_FULL_WIDTH];
  let chatDisplayPending = null, chatWidthPointer = false, paintedChatDisplay = '';
  function chatWidthLabel(value) {
    return value === 620 ? '窄' : value === 720 ? '标准' : value === 920 ? '宽' : '自定义';
  }
  function paintChatDisplay(fontSize, contentWidth) {
    const font = Math.max(11, Math.min(22, Math.round(Number(fontSize) || 14)));
    const width = Math.max(560, Math.min(CHAT_FULL_WIDTH, Math.round((Number(contentWidth) || 720) / 10) * 10));
    const full = width >= CHAT_FULL_WIDTH;
    document.documentElement.style.setProperty('--perch-chat-font-size', font + 'px');
    document.documentElement.style.setProperty('--perch-chat-width', full ? '100%' : width + 'px');
    chatFontRange.value = font;
    chatWidthRange.value = width;
    chatFontOutput.textContent = font + ' pt';
    chatWidthOutput.textContent = full ? '铺满' : width + ' px';
    for (const mark of chatWidthMarks) mark.classList.toggle('active', width === Number(mark.dataset.mark));
    chatDisplayButton.setAttribute('aria-label', `Chat 页显示设置：字号 ${font} pt，页宽 ${full ? '铺满窗口' : chatWidthLabel(width) + ' ' + width + 'px'}`);
  }
  function sendChatDisplay(fontSize, contentWidth) {
    chatDisplayPending = {fontSize, contentWidth};
    send('chatDisplay', {fontSize, contentWidth});
  }
  function closeChatDisplay(immediate = false) {
    if (!popupOpen(chatDisplayPopover)) return;
    fadePopup(chatDisplayPopover, false, {immediate});
    chatDisplayButton.setAttribute('aria-expanded', 'false');
  }
  chatDisplayButton.onclick = event => {
    event.stopPropagation();
    const open = !popupOpen(chatDisplayPopover);
    if (open) closeChildren();
    fadePopup(chatDisplayPopover, open);
    chatDisplayButton.setAttribute('aria-expanded', String(open));
  };
  chatFontRange.addEventListener('input', () => {
    const font = Math.round(Number(chatFontRange.value));
    paintChatDisplay(font, Number(chatWidthRange.value));
    sendChatDisplay(font, Number(chatWidthRange.value));
  });
  chatWidthRange.addEventListener('pointerdown', () => {chatWidthPointer = true;});
  chatWidthRange.addEventListener('pointerup', () => {chatWidthPointer = false;});
  chatWidthRange.addEventListener('blur', () => {chatWidthPointer = false;});
  chatWidthRange.addEventListener('input', () => {
    let value = Number(chatWidthRange.value);
    if (chatWidthPointer) {
      const snapped = CHAT_SNAP_POINTS.find(point => Math.abs(point - value) <= 15);
      if (snapped != null) {value = snapped; chatWidthRange.value = snapped;}
    }
    const full = value >= CHAT_FULL_WIDTH;
    document.documentElement.style.setProperty('--perch-chat-width', full ? '100%' : value + 'px');
    chatWidthOutput.textContent = full ? '铺满' : value + ' px';
    for (const mark of chatWidthMarks) mark.classList.toggle('active', value === Number(mark.dataset.mark));
  });
  chatWidthRange.addEventListener('change', () => {
    paintChatDisplay(Number(chatFontRange.value), Number(chatWidthRange.value));
    sendChatDisplay(Number(chatFontRange.value), Number(chatWidthRange.value));
  });
  document.addEventListener('click', event => {
    if (popupOpen(chatDisplayPopover) && !event.target.closest('#chat-display-button, #chat-display-popover')) closeChatDisplay();
  });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && popupOpen(chatDisplayPopover)) closeChatDisplay();
  });
  paintChatDisplay(14, 720);
  window.perchSuspend = () => {closeChatDisplay(true);closeToolbarMenus(false,true);executorPicker.close();finishReveals();saveSelection();capture();window.closeQuotePopover?.();window.clearQuotedTextHighlight?.();window.updateChatHover(null,null);window.updateCitationHover?.(null,null);window.perchMarkdown({citation:{action:'clear'}});};
  window.perchUpdate = next => {
    const changed = !state || state.owner !== next.owner || state.conversation !== next.conversation;
    const pathChanged = !!state && changed && state.parentConversation === next.parentConversation && !!(state.child || next.child);
    if (changed) {
      finishReveals();
      window.closeQuotePopover?.();
      hideReferences(true);
      closeFileMenu(); closeChatDisplay(true); saveSelection(); capture(); cards.clear(); fileCards.clear();fileContents.clear();messages.replaceChildren();
      anchor=next.reading;followsBottom=!anchor&&(!next.child||next.busy);lastUser='';edit='';revision=next.draftRevision;mention=null;focus='';
      closeModels(false,true);closeToolbarMenus(false,true);executorPicker.close();composing=false;
      fadePopup($('mentions'),false,{immediate:true});
    }
    for(const [id,source] of Object.entries(next.fileContents||{})) {
      if(source===null)fileContents.delete(id);else fileContents.set(id,source);
    }
    state=next;revision=Math.max(revision,state.draftRevision);window.quoteEnabled=!state.archived&&!state.child;
    const displayFont = Math.round(Number(state.chatFontSize) || 14), displayWidth = Number(state.chatContentWidth) || 720;
    if (chatDisplayPending && chatDisplayPending.fontSize === displayFont && chatDisplayPending.contentWidth === displayWidth) {
      chatDisplayPending = null;
    }
    const displayStamp = displayFont + ':' + displayWidth;
    if (!chatDisplayPending && displayStamp !== paintedChatDisplay) {
      paintedChatDisplay = displayStamp;
      paintChatDisplay(displayFont, displayWidth);
    }
    document.documentElement.dataset.parentConversation = state.parentConversation;
    if(changed && (history.state?.child!==state.child || history.state?.parent!==state.parentConversation)) {
      history.replaceState({parent:state.parentConversation,child:state.child},'',state.child?`#subagent/${state.child}`:location.pathname || '/');
    }
    updatePath(changed,pathChanged);
    if (!canReveal()) finishReveals();
    if (changed) {
      window.updateCitationHover?.(null,null);
      window.perchMarkdown({citation:{action:'clear'}});
    }
    document.documentElement.dataset.owner=state.owner;
    document.documentElement.dataset.conversation=state.conversation;
    document.body.classList.toggle('sidebar',!state.fullPage);
    const hasHistory = state.messages.some(message => message.visibleInTranscript !== false);
    $('setup').hidden=state.ready;
    $('setup').classList.toggle('with-history',hasHistory);
    messages.hidden=!state.ready && !hasHistory;
    text($('setup').querySelector('p'),state.agent?'在 AI 设置中填写本地 ACP Agent 程序与工作目录，保存并启用后开始聊天。':'为此模型供应商配置模型和密钥后开始聊天。');
    if (window.mermaid && !window.perchMermaidReady) {
      window.perchMermaidReady=true;window.perchDiagramColors=state.colors;
      mermaid.initialize({startOnLoad:false,securityLevel:'strict',maxTextSize:32000,theme:'base',themeVariables:{
        primaryColor:state.colors.mint,secondaryColor:state.colors.sidebar,tertiaryColor:state.colors.mint,
        primaryTextColor:state.colors.ink,primaryBorderColor:state.colors.line,lineColor:state.colors.accent,
        actorBkg:state.colors.mint,actorBorder:state.colors.line,fontFamily:'-apple-system,sans-serif',fontSize:'13px'
      },flowchart:{htmlLabels:false}});
    }
    const user=state.messages.filter(m => m.role === 'user' && !m.goalPrompt).at(-1)?.id || '';
    if (!changed && user !== lastUser && !state.edit) {followsBottom=true;anchor=null;}
    lastUser=user;
    const retained=new Set(state.messages.filter(m => m.visibleInTranscript !== false).map(m => m.id));
    for (const [id,card] of cards) if (!retained.has(id)) {
      for (const file of fileCards) if (card.root.contains(file.root)) {
        if (openFileMenu && file.root.contains(openFileMenu.scope)) closeFileMenu();
        fileCards.delete(file);
      }
      card.root.remove();cards.delete(id);
    }
    let visibleIndex=0;
    state.messages.forEach((value,index) => {
      if (!retained.has(value.id)) return;
      const element=updateMessage(value,index), current=messages.children[visibleIndex++];
      if (current !== element) messages.insertBefore(element,current || null);
    });
    renderGoalRounds();
    let status=$('chat-status');
    if (!status) {
      status=node('div');status.id='chat-status';messages.append(status);
      const detail=node('div');detail.id='chat-status-detail';status.append(executorPicker.trigger,detail);
    }
    const detail=$('chat-status-detail');
    const agents=state.chatAgents||[];
    const choices=state.agent&&!agents.some(p=>p.id===state.providerID)
      ? [...agents,{id:state.providerID,name:state.provider,brand:state.agentBrand,disabled:true}] : agents;
    executorPicker.update(choices, state.agent?state.providerID:'', !state.newConversation||state.archived,
      state.busy||state.agentConfiguring);
    const statusText=state.removedAgent ? `${state.removedAgent} 已移除。原对话仍可查看。` : state.error || '';
    detail.hidden=!statusText&&!state.retryConnection;
    preserve('statusValue',detail,signature([statusText,state.retryConnection,state.archived,state.agentConfiguring,state.agent,
      state.removedAgent,state.canRestoreRemovedAgent,state.removedAgent ? agents : null,state.removedAgent ? state.fileError : '']),()=>{
      detail.replaceChildren(node('span','',statusText));
      detail.className=state.error ? 'error detail' : 'muted detail';
      if (state.removedAgent) {
        detail.className='removed-agent-status detail';
        if (state.fileError) detail.append(node('span','error',state.fileError));
        if (state.archived) return;
        const actions=node('div','removed-agent-actions');
        if (state.canRestoreRemovedAgent) actions.append(button('恢复原配置',()=>send('restoreRemovedAgent')));
        if (agents.length) {
          const select=node('select');
          select.setAttribute('aria-label','选择 Agent 继续');
          select.append(new Option('选择 Agent…',''));
          for (const agent of agents) select.append(new Option(agent.name,agent.id));
          const resume=button('新建对话继续',()=>send('continueRemovedAgent',{id:select.value}));
          resume.disabled=true;select.onchange=()=>{resume.disabled=!select.value;};
          actions.append(select,resume);
        }
        if (actions.childElementCount) detail.append(actions);
        if (agents.length) detail.append(node('small','muted','换用其他 Agent 时，只带入可见历史。'));
      } else {
        if (state.agent && state.error) {
          const settings=button('打开 Agent 设置',()=>send('agentErrorSettings'));
          settings.id='agent-error-settings';detail.append(settings);
        }
        if (state.retryConnection) {
          const retry=button(state.archived?'恢复并重试连接':'重试连接',()=>send('retryConnection'));
          retry.id='retry-connection';retry.disabled=state.agentConfiguring;detail.append(retry);
        }
      }
    });
    if (state.edit && state.edit !== edit) {followsBottom=false;anchor={messageID:state.edit,offset:0};}
    edit=state.edit;
    if (!composing && (changed || state.draftRevision >= revision) && (changed || composerPlain() !== state.draft)) {
      const selection=changed ? selections.get(selectionKey()) || state.selection : composerSelection();
      setComposerText(state.draft || '', {resetUndo:true});
      const total=composerPlain().length;
      const start=Math.min(selection?.start ?? total,total);
      const end=Math.min(selection?.end ?? start,total);
      if (document.activeElement === composer || selection?.focused) applyComposerSelection(start,end);
      composer.scrollTop=selection?.scroll || 0;
    }
    composer.contentEditable=String(!(state.archived||state.removedAgent||!!state.acpChild));
    $('composer-box').hidden=!!state.acpChild||!!state.removedAgent;
    const migrationVisible=!!state.migrated&&!state.child;
    $('migration-notice').dataset.visible=String(migrationVisible);
    $('migration-notice').inert=!migrationVisible;
    $('migration-source').hidden=!state.migrationSource;
    $('acp-child-controls').hidden=!state.acpChild;
    $('acp-child-stop').hidden=!state.childCanStop;
    text($('acp-child-mode'),['子会话 · 仅查看',state.childModelLabel].filter(Boolean).join(' · '));
    renderPermission($('acp-child-permission'),state.acpChild?state.permission:null);
    $('archive').hidden=!state.archived||!!state.acpChild;
    syncEditingBanner();
    $('stop').hidden=!state.busy || !!(state.child && !state.childCanStop);
    $('attach').hidden=!!state.child;
    $('model-button').hidden=!!state.child;
    composer.dataset.placeholder=state.child?`向${state.childTitle}提问`:'输入问题，/ 调用指令，@ 引用标签页或图片';
    $('agent-directory').hidden=!state.agent||!!state.child;
    $('agent-directory').disabled=!state.canChangeAgentDirectory || state.loadingFiles;
    text($('agent-directory-name'),(state.agentDirectory||'').split('/').filter(Boolean).pop()||'/');
    $('agent-directory').title=`${state.agentDirectoryDefault?'默认工作目录':'当前对话工作目录'}：${state.agentDirectory||''}`;
    $('agent-directory').setAttribute('aria-label',$('agent-directory').title+'，点击选择目录');
    renderToolbarMenus();
    $('search-enabled').setAttribute('aria-pressed',String(state.searchEnabled));$('search-enabled').title=state.searchEnabled ? '联网已开启 · 点击关闭' : '联网已关闭 · 点击开启';
    $('search-enabled').hidden=state.agent||!!state.child;$('search-source-control').hidden=state.agent||!!state.child;
    const searchSource=$('search-source');
    preserve('searchChoices',searchSource,signature([state.searchSources,state.automaticSearchTitle]),()=>{
      searchSource.replaceChildren(...state.searchSources.map(({id,title,enabled})=>{
        const option=new Option(title,id);
        option.disabled=!enabled;
        if(id==='automatic') option.dataset.detail=state.automaticSearchTitle;
        return option;
      }));
    });
    searchSource.value=state.searchSource;
    searchSource.title=state.searchSource==='automatic'?`自动 · ${state.automaticSearchTitle}`:
      state.searchSources.find(source=>source.id===state.searchSource)?.title||'选择联网方式';
    const current=currentAgentModel(), modelName=state.agent?current?.name:state.model;
    const label=modelName||(state.agent?state.provider:'选择模型');
    const effort=state.agent?(state.agentOptions||[]).find(o=>o.category==='thought_level'):null;
    const effortLabel=state.agent?selectedOption(effort):
      (state.reasoningLevels||[]).find(o=>o.value===state.reasoningEffort)?.name||'';
    preserve('label',$('model-button'),signature([label,effortLabel,modelName,current?.value]),()=> {
      const chevron=node('span','model-chevron','⌃');chevron.setAttribute('aria-hidden','true');
      $('model-button').replaceChildren(...(modelName?[window.perchModelIcon(modelName,current?.value)]:[]),node('span','model-name truncate',label),
        ...(effortLabel?[node('span','model-effort muted',effortLabel)]:[]),chevron);
    });
    $('model-button').title=state.agent?
      `${state.provider}${current?.group?' · '+current.group:''} · 模型与会话配置`:state.provider+' · 选择模型';
    draftItems();
    $('queue').hidden=state.archived || !state.queue.length;$('queue').classList.toggle('paused',!!state.paused);$('resume-queue').hidden=state.busy || !!state.edit;
    text($('queue-label'),(state.paused ? '发送队列已暂停' : '等待发送')+` · ${state.queue.length} 条`);
    renderQueueList();
    text($('file-error'),state.fileError);text($('storage-error'),state.storageError);updateSend();renderMention();renderGoal();
    if (popupOpen($('models'))) renderModels();
    if (state.focus && state.focus !== focus) {
      focus=state.focus;composer.focus();if (!composing) setComposerSelection(composerPlain().length,composerPlain().length);
    } else if (changed && (selections.get(selectionKey()) || state.selection)?.focused) composer.focus();
    restore();
    window.quoteViewport={top:scroll.getBoundingClientRect().top,bottom:scroll.getBoundingClientRect().bottom};
    updateQuotedText();
    window.updateQuoteSelection?.();
  };
  $('acp-child-stop').onclick=()=>send('stop');
  autosizeComposer();
  resetComposerUndo();
  window.webkit.messageHandlers.perchInternal.postMessage({action:'ready'});
})();
