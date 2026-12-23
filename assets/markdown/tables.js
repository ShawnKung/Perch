const tableRows = table => Array.from(table.rows, row => Array.from(row.cells, cell => cell.textContent));
const spreadsheetCell = value => /^[\s]*[=+\-@]/.test(value) ? "'" + value : value;
window.tableCSV = rows => rows.map(row => row.map(value => '"' + spreadsheetCell(value).replace(/"/g, '""') + '"').join(',')).join('\r\n');
const tableSizes = new WeakMap(), savedTableSizes = new WeakMap(), persistedTableSizes = new WeakMap();
let tableCounter = 0;
const validTableWidths = (widths, count) => Array.isArray(widths) && widths.length === count &&
  widths.every(width => Number.isFinite(width) && width > 0 && width <= 100000);
window.restoreTableWidths = (root, widths) => {
  persistedTableSizes.set(root, widths || {});
  root.querySelectorAll('table').forEach(table => {
    const state = tableSizes.get(table), saved = widths?.[state?.key];
    if (state && !state.finish && validTableWidths(saved, state.headers.length)) {
      state.widths = saved.slice(); state.applyWidths();
    }
  });
};
const tableResizeStyle = document.createElement('style');
tableResizeStyle.textContent = `
.table-wrap th{position:relative}
.table-wrap .table-resize{position:absolute;right:0;top:0;bottom:0;width:9px;cursor:col-resize;touch-action:none;user-select:none;outline:none;z-index:1}
.table-resize::after{content:'';position:absolute;right:0;top:0;bottom:0;width:2px;background:transparent}
.table-resize:hover::after,.table-resize:focus-visible::after,.table-resize.dragging::after{background:var(--perch-accent)}
.table-resizing,.table-resizing *{cursor:col-resize!important;user-select:none!important;-webkit-user-select:none!important}
`;
document.head.append(tableResizeStyle);
window.preserveTableSizes = root => {
  savedTableSizes.set(root, Array.from(root.querySelectorAll('table'), table => {
    const state = tableSizes.get(table);
    state?.finish?.();
    return state?.widths ? {headers:state.headers, widths:state.widths.slice(), scroll:state.wrap.scrollLeft} : null;
  }));
};
const tableCopyText = table => tableRows(table).map(row =>
  row.map(value => spreadsheetCell(value).replace(/\t/g,' ').replace(/\r?\n/g,' ')).join('\t')).join('\n');
window.perchTableAction = (id, action) => {
  id = String(id);
  if (!/^\d+$/.test(id)) return;
  const table = document.querySelector('table[data-perch-table="' + id + '"]');
  const state = table && tableSizes.get(table);
  if (!table || !state) return;
  if (action === 'copyTable') {
    window.webkit.messageHandlers.markdown.postMessage({copy: tableCopyText(table)});
  } else if (action === 'csv') {
    window.webkit.messageHandlers.markdown.postMessage({csv: tableCSV(tableRows(table))});
  } else if (action === 'expand') {
    window.webkit.messageHandlers.markdown.postMessage({
      table: tableRows(table), tableKey: state.key, tableWidths: state.widths,
      messageID: table.closest('.message')?.dataset.id,
      parentConversation: document.documentElement.dataset.parentConversation
    });
  }
};
window.enhanceTable = table => {
  const wrap = document.createElement('div'), frame = document.createElement('div');
  wrap.className = 'table-wrap'; frame.className = 'table-frame';
  table.replaceWith(wrap); wrap.append(frame); frame.append(table);
  const syncEdges = () => {
    const max = wrap.scrollWidth - wrap.clientWidth;
    wrap.classList.toggle('can-scroll-left', max > 1 && wrap.scrollLeft > 1);
    wrap.classList.toggle('can-scroll-right', max > 1 && wrap.scrollLeft < max - 1);
  };
  wrap.addEventListener('scroll', syncEdges, {passive:true});
  if (window.ResizeObserver) new ResizeObserver(syncEdges).observe(wrap);
  const headers = Array.from(table.tHead?.rows[0]?.cells || []);
  const state = {headers:headers.map(cell => cell.textContent), wrap, widths:null};
  tableSizes.set(table, state);
  state.tableID = ++tableCounter;
  table.dataset.perchTable = String(state.tableID);
  const root = table.closest('.markdown, #content');
  const ordinal = root ? Array.from(root.querySelectorAll('table')).indexOf(table) : 0;
  state.key = JSON.stringify([ordinal, state.headers]);
  const messageID = table.closest('.message')?.dataset.id;
  const parentConversation = document.documentElement.dataset.parentConversation;
  table.addEventListener('contextmenu', event => {
    const cell = event.target.closest?.('td,th');
    if (!cell) return;
    const selection = getSelection();
    let hasSelection = false;
    if (selection && !selection.isCollapsed && selection.toString()) {
      try { hasSelection = selection.getRangeAt(0).intersectsNode(table); } catch (_) {}
    }
    window.webkit.messageHandlers.markdown.postMessage({tableContext: {
      id: String(state.tableID),
      cell: (cell.textContent || '').trim().slice(0, 524288),
      hasSelection,
      canExpand: !window.tableExpanded
    }});
  });
  const saved = root && savedTableSizes.get(root)?.[ordinal];
  const persisted = root && persistedTableSizes.get(root)?.[state.key];
  const save = () => {
    if (state.widths) window.webkit.messageHandlers.markdown.postMessage({
      tableResize:{key:state.key,widths:state.widths.slice()}, messageID, parentConversation
    });
  };
  let columns;
  const applyWidths = () => {
    if (!columns) {
      const group = document.createElement('colgroup');
      columns = headers.map(() => group.appendChild(document.createElement('col')));
      table.prepend(group);
      table.style.tableLayout = 'fixed'; table.style.minWidth = '0';
    }
    state.widths.forEach((width, index) => {
      columns[index].style.width = width + 'px';
      headers[index].querySelector('.table-resize')?.setAttribute('aria-valuenow', Math.round(width));
    });
    table.style.width = (state.widths.reduce((sum, width) => sum + width, 0) + 1) + 'px';
    syncEdges();
  };
  const freezeWidths = () => {
    if (!state.widths) state.widths = headers.map(cell => cell.getBoundingClientRect().width);
  };
  state.applyWidths = applyWidths;
  let sortedColumn = -1, direction = 0;
  const originalRows = new WeakMap();
  headers.forEach((cell, column) => {
    const label = cell.textContent, button = document.createElement('button');
    button.textContent = label; button.title = '按此列排序'; cell.replaceChildren(button);
    button.onclick = () => {
      if (sortedColumn === column) direction = direction === -1 ? 1 : 0;
      else { sortedColumn = column; direction = -1; }
      if (!direction) sortedColumn = -1;
      Array.from(table.tHead.rows[0].cells).forEach((header, index) => header.setAttribute('aria-sort',
        index === sortedColumn ? direction === -1 ? 'descending' : 'ascending' : 'none'));
      const number = value => /^[-+]?(?:\d+\.?\d*|\.\d+)$/.test(value.trim()) ? Number(value) : NaN;
      for (const body of table.tBodies) {
        if (!originalRows.has(body)) originalRows.set(body, Array.from(body.rows));
        const rows = originalRows.get(body).slice();
        if (direction) rows.sort((a,b) => {
          const left = a.cells[column]?.textContent || '', right = b.cells[column]?.textContent || '';
          const x = number(left), y = number(right);
          return direction * (Number.isFinite(x) && Number.isFinite(y) ? x - y : left.localeCompare(right,undefined,{numeric:true}));
        });
        body.append(...rows);
      }
    };
    const handle = document.createElement('span');
    handle.className = 'table-resize'; handle.tabIndex = 0; handle.title = '拖动调整列宽';
    handle.setAttribute('role', 'separator'); handle.setAttribute('aria-orientation', 'vertical');
    handle.setAttribute('aria-label', label + '列宽'); handle.setAttribute('aria-valuemin', '64');
    handle.setAttribute('aria-valuenow', Math.round(cell.getBoundingClientRect().width));
    handle.onclick = event => {event.preventDefault(); event.stopPropagation();};
    handle.onpointerdown = event => {
      if (event.button !== 0) return;
      event.preventDefault(); event.stopPropagation();
      freezeWidths(); applyWidths();
      const start = event.clientX + wrap.scrollLeft, width = state.widths[column];
      const move = next => {
        if (next.pointerId !== event.pointerId) return;
        state.widths[column] = Math.max(64, Math.min(100000, width + next.clientX + wrap.scrollLeft - start));
        applyWidths();
      };
      const finish = () => {
        handle.removeEventListener('pointermove', move);
        handle.removeEventListener('pointerup', end);
        handle.removeEventListener('pointercancel', end);
        handle.removeEventListener('lostpointercapture', finish);
        handle.classList.remove('dragging'); document.documentElement.classList.remove('table-resizing');
        state.finish = null;
        if (handle.hasPointerCapture(event.pointerId)) handle.releasePointerCapture(event.pointerId);
        save();
      };
      const end = next => {if (next.pointerId === event.pointerId) finish();};
      handle.addEventListener('pointermove', move);
      handle.addEventListener('pointerup', end);
      handle.addEventListener('pointercancel', end);
      handle.addEventListener('lostpointercapture', finish);
      state.finish = finish;
      handle.setPointerCapture(event.pointerId);
      handle.classList.add('dragging'); document.documentElement.classList.add('table-resizing');
    };
    handle.onkeydown = event => {
      if (!['ArrowLeft', 'ArrowRight'].includes(event.key)) return;
      event.preventDefault(); event.stopPropagation(); freezeWidths();
      state.widths[column] = Math.max(64, Math.min(100000, state.widths[column] + (event.key === 'ArrowRight' ? 10 : -10)));
      applyWidths();
    };
    handle.onkeyup = event => {if (['ArrowLeft', 'ArrowRight'].includes(event.key)) save();};
    handle.onblur = save;
    cell.append(handle);
  });
  if (validTableWidths(persisted, headers.length)) {
    state.widths = persisted.slice(); applyWidths();
  } else if (saved && JSON.stringify(saved.headers) === JSON.stringify(state.headers) && saved.widths.length === headers.length) {
    state.widths = saved.widths; applyWidths(); wrap.scrollLeft = saved.scroll;
  }
  syncEdges();
  requestAnimationFrame(syncEdges);
};
window.renderTable = (rows, widths) => {
  window.tableExpanded = true;
  const table = document.createElement('table'), head = table.createTHead().insertRow(), body = table.createTBody();
  rows.forEach((row,index) => {
    const target = index === 0 ? head : body.insertRow();
    row.forEach(value => {const cell=document.createElement(index === 0 ? 'th' : 'td');cell.textContent=value;target.append(cell);});
  });
  const root = document.getElementById('content');
  root.replaceChildren(table); restoreTableWidths(root, {[JSON.stringify([0, rows[0]])]:widths}); enhanceTable(table);
  document.documentElement.style.overflow='auto'; document.body.style.overflow='auto'; document.body.style.padding='12px';
};
{
  const targets = new WeakMap();
  let activeLink = null;
  const activate = (link, event = {}) => {
    if (activeLink === link) return;
    if (activeLink) targets.get(activeLink)?.hide();
    activeLink = link;
    if (link) targets.get(link)?.show(event);
  };
  window.updateCitationHover = (x, y) => {
    const link = Number.isFinite(x) && Number.isFinite(y)
      ? document.elementFromPoint(x, y)?.closest('a.source-citation') : null;
    activate(link && targets.has(link) ? link : null, {clientX:x, clientY:y});
  };
window.enhanceCitations = (root, sources, post = body => window.webkit.messageHandlers.markdown.postMessage(body)) => {
  const canonical = value => {try {return new URL(value).href} catch (_) {return value}};
  const known = new Map(sources.map(source => [canonical(source.url), source]));
  root.querySelectorAll('a').forEach(link => {
    if (!/^https?:/i.test(link.href)) return;
    const source = known.get(link.href) || {url:link.href, title:link.textContent.trim() || link.hostname};
    link.classList.add('source-citation');
    link.setAttribute('aria-label', link.textContent + ' · ' + source.title);
    const show=event=>{
      const rects=Array.from(link.getClientRects());
      const r=rects.find(r=>event.clientX>=r.left && event.clientX<=r.right && event.clientY>=r.top && event.clientY<=r.bottom) || rects[0];
      if (!r) return;
      post({citation:{
        action:'enter',url:source.url,title:source.title,x:r.x,y:r.y,width:r.width,height:r.height
      }});
    };
    const hide=()=>post({citation:{action:'leave',url:source.url}});
    targets.set(link, {show, hide});
    if (!window.nativeCitationHover) {
      link.addEventListener('mouseenter',event=>activate(link,event));
      link.addEventListener('mouseleave',()=>{if (activeLink===link) activate(null)});
    }
    link.addEventListener('focus',event=>activate(link,event));
    link.addEventListener('blur',()=>{if (activeLink===link) activate(null)});
  });
};
}
