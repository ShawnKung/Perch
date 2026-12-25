(() => {
  const page = `${location.protocol}//${location.hostname}`;
  if (page !== 'perch://settings' && page !== 'perch-chat://conversation') return;
  let owner, list, fadingList, index, query = '', typedAt = 0;
  const gap = 5, inset = 8;
  const field = target => target instanceof HTMLSelectElement && !target.multiple &&
    target.size <= 1 && !target.matches(':disabled') ? target : null;
  const changes = new MutationObserver(records => {
    if (owner && (!owner.isConnected || !field(owner) || !owner.getClientRects().length ||
        records.some(record => owner.contains(record.target) &&
          (record.target !== owner || record.type === 'childList')))) close();
  });

  function close(immediate = false) {
    if (!owner) return;
    owner.setAttribute('aria-expanded', 'false');
    owner.removeAttribute('aria-controls');
    owner.removeAttribute('aria-activedescendant');
    changes.disconnect();
    const panel = list;
    owner = list = null;
    query = '';
    panel.removeAttribute('role');
    panel.removeAttribute('id');
    for (const item of panel.children) item.removeAttribute('id');
    fadingList = panel;
    const withoutFade = immediate || !panel.isConnected;
    window.perchFadePopup(panel, false, {immediate: withoutFade, onClose: () => {
      panel.remove();
      if (fadingList === panel) fadingList = null;
    }});
  }

  function highlight(next) {
    if (next < 0 || list.children[next]?.getAttribute('aria-disabled') !== 'false') return;
    list.children[index]?.classList.remove('active');
    index = next;
    const item = list.children[index];
    item.classList.add('active');
    owner.setAttribute('aria-activedescendant', item.id);
    if (item.offsetTop < list.scrollTop) list.scrollTop = item.offsetTop;
    else if (item.offsetTop + item.offsetHeight > list.scrollTop + list.clientHeight) {
      list.scrollTop = item.offsetTop + item.offsetHeight - list.clientHeight;
    }
  }

  function commit(next) {
    const select = owner;
    const option = select.options[next];
    const allowed = option && !option.matches(':disabled') && select === field(select) && select.isConnected;
    close();
    if (allowed && (select.selectedIndex !== next || option.hasAttribute('data-reselect'))) {
      select.selectedIndex = next;
      select.dispatchEvent(new Event('input', {bubbles: true}));
      select.dispatchEvent(new Event('change', {bubbles: true}));
    }
  }

  function position() {
    const box = owner.getBoundingClientRect();
    if (!box.width || !box.height || box.bottom <= 0 || box.top >= innerHeight) { close(true); return false; }
    const below = Math.max(0, innerHeight - box.bottom - gap - inset);
    const above = Math.max(0, box.top - gap - inset);
    const desired = Math.min(list.scrollHeight + 2, 284);
    const visibleRows = Array.from(list.children).slice(0, 3).reduce((height, item) => height + item.offsetHeight, 12);
    const down = below >= Math.min(desired, visibleRows) || below >= above;
    list.style.maxHeight = `${Math.min(desired, down ? below : above)}px`;
    const {width, height} = list.getBoundingClientRect();
    list.style.left = `${Math.max(inset, Math.min(box.left, innerWidth - width - inset))}px`;
    list.style.top = `${down ? box.bottom + gap : box.top - gap - height}px`;
    return true;
  }

  function toggle(select) {
    const wasOpen = owner === select;
    close(!wasOpen && !!owner);
    if (wasOpen || !select.options.length) return;
    discardFade();
    owner = select;
    select.focus({preventScroll: true});
    list = document.createElement('div');
    list.className = 'perch-select-options';
    if (select.classList.contains('agent-type-picker')) list.classList.add('agent-type-options');
    list.id = 'perch-select-options';
    list.setAttribute('role', 'listbox');
    list.setAttribute('aria-label', select.getAttribute('aria-label') || select.labels?.[0]?.textContent.trim() || '选项');
    list.style.minWidth = `${Math.min(select.getBoundingClientRect().width, innerWidth - 2 * inset)}px`;
    list.style.fontSize = getComputedStyle(select).fontSize;
    Array.from(select.options).forEach((option, i) => {
      const item = document.createElement('div');
      item.id = `${list.id}-${i}`;
      item.dataset.option = i;
      item.setAttribute('role', 'option');
      item.setAttribute('aria-selected', String(option.selected));
      item.setAttribute('aria-disabled', String(option.matches(':disabled')));
      if (option.hasAttribute('aria-label')) item.setAttribute('aria-label', option.getAttribute('aria-label'));
      const label = document.createElement('span');
      label.textContent = option.label;
      item.append(label);
      if (option.dataset.detail) {
        const detail = document.createElement('span');
        detail.className = 'option-detail';
        detail.textContent = option.dataset.detail;
        item.append(detail);
      }
      list.append(item);
    });
    list.addEventListener('mousedown', event => {
      if (event.target.closest('[data-option]')) event.preventDefault();
    });
    list.addEventListener('click', event => {
      if (event.currentTarget !== list) return;
      const item = event.target.closest('[data-option]');
      if (item?.getAttribute('aria-disabled') === 'false') commit(Number(item.dataset.option));
    });
    document.body.append(list);
    if (!position()) return;
    select.setAttribute('aria-expanded', 'true');
    select.setAttribute('aria-controls', list.id);
    index = -1;
    highlight(select.selectedIndex);
    if (index < 0) highlight(Array.from(list.children).findIndex(item => item.getAttribute('aria-disabled') === 'false'));
    changes.observe(document.body, {childList: true, subtree: true, attributes: true, attributeFilter: ['hidden', 'disabled']});
    list.inert = true;
    window.perchFadePopup(list, true);
  }

  function discardFade() {
    if (!fadingList) return;
    const panel = fadingList;
    fadingList = null;
    window.perchFadePopup(panel, false, {immediate: true, onClose: () => panel.remove()});
  }

  document.addEventListener('mousedown', event => {
    if (event.button !== 0) return;
    const select = field(event.target);
    if (select) {
      // WebKit's macOS popup starts on mouse-down, before a click can reposition it.
      event.preventDefault();
      toggle(select);
    } else if (!list?.contains(event.target)) close();
  }, true);
  document.addEventListener('click', event => {
    const select = field(event.target);
    if (!select) return;
    event.preventDefault();
    if (event.detail === 0) toggle(select);
  }, true);
  document.addEventListener('keydown', event => {
    const select = field(event.target);
    if (!select || event.metaKey || event.ctrlKey || event.altKey) return;
    const key = event.key, open = owner === select;
    if (!open && ![' ', 'Enter', 'ArrowDown', 'ArrowUp'].includes(key)) return;
    if (open && key === 'Tab') { close(); return; }
    if (![' ', 'Enter', 'ArrowDown', 'ArrowUp', 'Escape', 'Home', 'End'].includes(key) && key.length !== 1) return;
    event.preventDefault();
    event.stopPropagation();
    if (!open) { toggle(select); return; }
    if (key === 'Escape') { close(); return; }
    if (key === ' ' || key === 'Enter') { if (index >= 0) commit(index); return; }
    if (key.length === 1) {
      const now = performance.now(), letter = key.toLocaleLowerCase();
      query = now - typedAt > 650 || query === letter ? letter : query + letter;
      typedAt = now;
      const options = Array.from(list.children);
      const ordered = options.slice(index + 1).concat(options.slice(0, index + 1));
      const match = ordered.find(item => item.getAttribute('aria-disabled') === 'false' &&
        item.firstElementChild.textContent.trim().toLocaleLowerCase().startsWith(query));
      if (match) highlight(Number(match.dataset.option));
      return;
    }
    const step = key === 'ArrowUp' || key === 'End' ? -1 : 1;
    let next = key === 'Home' ? 0 : key === 'End' ? list.children.length - 1 : index + step;
    for (; next >= 0 && next < list.children.length; next += step) {
      if (list.children[next].getAttribute('aria-disabled') === 'false') { highlight(next); break; }
    }
  }, true);
  document.addEventListener('focusout', event => { if (event.target === owner) close(); });
  document.addEventListener('scroll', event => { if (event.target !== list) close(); }, true);
  for (const event of ['blur', 'resize']) window.addEventListener(event, () => close());
  window.addEventListener('pagehide', () => { close(true); discardFade(); });
})();
