(() => {
  const builtin = {id:'', name:'Chat', brand:'chat'};
  function element(tag, attributes = {}, text = '') {
    const el = document.createElement(tag);
    for (const [name, value] of Object.entries(attributes)) el.setAttribute(name, value);
    el.textContent = text;
    return el;
  }
  const brand = entry => element('span', {class:'perch-agent-icon', 'data-brand':entry.brand || 'custom', 'aria-hidden':'true'});
  const label = entry => element('span', {class:'truncate'}, entry.name);

  window.perchAgentPicker = (icon, choose) => {
    const trigger = element('button', {id:'chat-executor', type:'button', hidden:'', 'aria-expanded':'false',
      'aria-haspopup':'listbox', 'aria-controls':'executor-list'});
    const menu = element('div', {id:'executor-menu', hidden:'', inert:''});
    const search = element('input', {id:'executor-search', type:'search', role:'combobox',
      placeholder:'搜索 Agent…', 'aria-label':'搜索 Agent', 'aria-autocomplete':'list',
      'aria-controls':'executor-list', 'aria-expanded':'false', autocomplete:'off'});
    const list = element('div', {id:'executor-list', role:'listbox', 'aria-label':'会话类型'});
    const empty = element('div', {class:'executor-empty', role:'status', hidden:''}, '没有匹配的 Agent');
    menu.append(search,list,empty);
    document.body.append(menu);

    let entries = [], selected = '', previous, rows = [], active = -1;
    const isOpen = () => window.perchPopupOpen(menu);
    function close(restore = false) {
      if (!isOpen()) return;
      trigger.setAttribute('aria-expanded','false');
      search.setAttribute('aria-expanded','false');
      if (restore) trigger.focus({preventScroll:true});
      window.perchFadePopup(menu,false);
    }
    function position() {
      if (!isOpen()) return;
      const r = trigger.getBoundingClientRect(), clip = trigger.closest('#scroll').getBoundingClientRect();
      if (r.bottom <= clip.top || r.top >= clip.bottom) { close(); return; }
      const below = innerHeight-r.bottom-14, above = r.top-14;
      const flip = below < 180 && above > below;
      menu.style.setProperty('--executor-space',`${Math.max(0,flip ? above : below)}px`);
      menu.style.left = `${Math.max(8,Math.min(r.left+(r.width-menu.offsetWidth)/2,innerWidth-menu.offsetWidth-8))}px`;
      menu.style.top = flip ? 'auto' : `${r.bottom+7}px`;
      menu.style.bottom = flip ? `${innerHeight-r.top+7}px` : 'auto';
    }
    function select(entry) {
      if (!isOpen() || trigger.disabled || entry.disabled) return;
      close(true);
      if (entry.id !== selected) choose(entry.id);
    }
    function render() {
      const query = search.value.trim().toLocaleLowerCase();
      active = -1;
      rows = [];
      search.removeAttribute('aria-activedescendant');
      list.replaceChildren();
      for (const [kind, candidates] of [['内置',[builtin]],['外部 Agent',entries]]) {
        const filtered = candidates.filter(entry => entry.name.toLocaleLowerCase().includes(query));
        if (!filtered.length) continue;
        const group = element('div', {role:'group', 'aria-label':kind, class:'executor-group'});
        group.append(element('div', {'aria-hidden':'true'}, kind));
        for (const entry of filtered) {
          const row = element('button', {id:`executor-option-${entry.id || 'chat'}`, type:'button',
            class:'executor-option', tabindex:'-1', role:'option', 'aria-selected':String(entry.id===selected)});
          row.disabled = !!entry.disabled;
          row.append(brand(entry),label(entry));
          if (entry.id===selected) row.append(icon('check'));
          row.onpointerdown = event => event.preventDefault();
          row.onclick = () => select(entry);
          if (!row.disabled) rows.push({row,entry});
          group.append(row);
        }
        list.append(group);
      }
      empty.hidden = !!list.children.length;
      list.scrollTop = 0;
    }
    function open() {
      if (trigger.hidden || trigger.disabled) return;
      search.value = '';
      render();
      trigger.setAttribute('aria-expanded','true');
      search.setAttribute('aria-expanded','true');
      window.perchFadePopup(menu,true);
      position();
      if (isOpen()) search.focus({preventScroll:true});
    }
    trigger.onclick = () => isOpen() ? close(true) : open();
    trigger.onkeydown = event => {
      if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return;
      event.preventDefault();
      open();
    };
    search.oninput = render;
    search.onkeydown = event => {
      if (event.isComposing) return;
      if (event.key === 'Tab') { close(true); return; }
      if (!['Escape','Enter','ArrowDown','ArrowUp'].includes(event.key)) return;
      event.preventDefault();
      event.stopPropagation();
      if (event.key === 'Escape') { close(true); return; }
      if (!rows.length) return;
      if (event.key === 'Enter') { select(rows[Math.max(active,0)].entry); return; }
      rows[active]?.row.classList.remove('active');
      const down = event.key === 'ArrowDown';
      active = (active < 0 ? down ? 0 : rows.length-1 : active+rows.length+(down ? 1 : -1)) % rows.length;
      const {row} = rows[active];
      row.classList.add('active');
      search.setAttribute('aria-activedescendant',row.id);
      row.scrollIntoView({block:'nearest'});
    };
    document.addEventListener('pointerdown',event => {
      if (!trigger.contains(event.target) && !menu.contains(event.target)) close();
    });
    document.addEventListener('focusin',event => {
      if (!trigger.contains(event.target) && !menu.contains(event.target)) close();
    });
    document.getElementById('scroll').addEventListener('scroll',position);
    window.addEventListener('resize',position);

    return {trigger, close, update(next, id, hidden, disabled) {
      trigger.hidden = hidden || !next.length;
      trigger.disabled = disabled;
      if (trigger.hidden || disabled) close();
      const key = JSON.stringify([id,next.map(e => [e.id,e.name,e.brand,e.disabled])]);
      if (previous !== key) {
        previous = key;
        entries = next;
        selected = id;
        const entry = next.find(item => item.id === id) || builtin;
        trigger.replaceChildren(brand(entry),label(entry),icon('chevronDown'));
        trigger.setAttribute('aria-label',`会话类型：${entry.name}`);
        if (isOpen()) render();
      }
      position();
    }};
  };
})();
