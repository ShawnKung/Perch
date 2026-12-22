(() => {
  if (location.protocol !== 'perch:' || location.hostname !== 'downloads') return;
  const send = (action, id) => window.webkit.messageHandlers.perchInternal.postMessage({action, id});
  const icons = {
    file: '<path d="M5 2h8l6 6v14H5z"/><path d="M13 2v6h6"/>',
    copy: '<path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/>',
    reveal: '<path d="M2 6h8l2 2h10v12H2z"/>',
    remove: '<path d="m6 6 12 12M18 6 6 18"/>',
    pause: '<path d="M9 5v14m6-14v14"/>',
    resume: '<path d="m8 5 11 7-11 7z"/>',
    cancel: '<circle cx="12" cy="12" r="9"/><path d="m9 9 6 6m0-6-6 6"/>'
  };
  function svg(name) {
    const element = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    element.setAttribute('viewBox', '0 0 24 24');
    element.setAttribute('aria-hidden', 'true');
    element.innerHTML = icons[name]; // Static application artwork, never record content.
    return element;
  }
  const rows = new Map();
  const search = document.getElementById('search'), empty = document.getElementById('empty');
  let filter = 'all';
  function filterRows() {
    const query = search.value.trim().toLowerCase();
    let any = false;
    for (const {row, name, record} of rows.values()) {
      const matches = filter === 'all' || (filter === 'active' ? record.downloading || record.paused : record.completed && record.available);
      row.hidden = !matches || !name.textContent.toLowerCase().includes(query);
      any ||= !row.hidden;
    }
    empty.hidden = any;
    empty.textContent = rows.size ? '没有匹配的下载记录' : '暂无下载记录';
  }
  function makeRow(record) {
    const row = document.createElement('div'); row.className = 'row'; row.dataset.id = record.id;
    const file = document.createElement('button'); file.className = 'file'; file.dataset.action = 'open';
    const image = document.createElement('img'); image.className = 'icon'; image.alt = '';
    const fallback = document.createElement('span'); fallback.className = 'fallback'; fallback.append(svg('file'));
    const info = document.createElement('span'); info.className = 'info';
    const name = document.createElement('span'); name.className = 'name';
    const detail = document.createElement('span'); detail.className = 'detail';
    const progress = document.createElement('span'); progress.className = 'progress';
    progress.setAttribute('role', 'progressbar'); progress.setAttribute('aria-label', '下载进度');
    const fill = document.createElement('span'); fill.className = 'progress-fill';
    progress.append(fill);
    info.append(name, detail); file.append(image, fallback, info);
    const actions = document.createElement('div'); actions.className = 'actions';
    const buttons = {};
    for (const [action, label] of [['copy','复制下载链接'],['reveal','在文件夹中显示'],['remove','删除下载记录'],
                                 ['pause','暂停下载'],['resume','继续下载'],['cancel','取消下载']]) {
      const button = document.createElement('button');
      button.dataset.action = action; button.title = label; button.setAttribute('aria-label',label);
      button.append(svg(action)); actions.append(button); buttons[action] = button;
    }
    row.append(file, actions, progress);
    return {row,file,image,fallback,name,detail,progress,fill,buttons};
  }
  window.perchUpdate = state => {
    const ids = new Set(state.records.map(record => record.id));
    for (const [id, entry] of rows) if (!ids.has(id)) { entry.row.remove(); rows.delete(id); }
    const container = document.getElementById('records');
    state.records.forEach((record, index) => {
      const entry = rows.get(record.id) || makeRow(record); rows.set(record.id, entry);
      entry.record = record;
      entry.name.textContent = record.name; entry.detail.textContent = record.detail;
      entry.row.classList.toggle('downloading', record.downloading);
      const canStop = record.downloading || record.paused;
      entry.row.classList.toggle('paused', !!record.paused);
      entry.row.classList.toggle('unavailable', !record.available && !canStop);
      entry.progress.hidden = !canStop;
      const percent = record.fraction == null ? null : Math.round(record.fraction * 100);
      entry.progress.classList.toggle('indeterminate', record.downloading && percent == null);
      if (percent == null) entry.progress.removeAttribute('aria-valuenow');
      else entry.progress.setAttribute('aria-valuenow', percent);
      entry.fill.style.width = percent == null ? (record.paused ? '33.333%' : '') : `${percent}%`;
      entry.file.disabled = !record.available; entry.buttons.reveal.disabled = !record.available;
      entry.buttons.pause.hidden = !record.downloading;
      entry.buttons.resume.hidden = !record.paused;
      entry.buttons.cancel.hidden = !canStop;
      entry.buttons.reveal.hidden = canStop;
      entry.buttons.remove.hidden = canStop;
      for (const action of ['pause','resume','cancel']) entry.buttons[action].disabled = !!record.busy;
      entry.file.setAttribute('aria-label',record.name);
      if (entry.image.getAttribute('src') !== record.icon) entry.image.setAttribute('src',record.icon);
      entry.image.hidden = !record.icon; entry.fallback.hidden = !!record.icon;
      if (container.children[index] !== entry.row) container.insertBefore(entry.row,container.children[index] || null);
    });
    document.getElementById('clear').disabled = !state.records.some(record => !record.downloading && !record.paused);
    filterRows();
    const error = document.getElementById('error');
    error.textContent = state.error || ''; error.hidden = !state.error;
  };
  const confirm = document.getElementById('confirm');
  search.addEventListener('input', filterRows);
  document.addEventListener('click', event => {
    const button = event.target.closest('button');
    if (!button || button.disabled) return;
    if (button.dataset.filter) {
      filter = button.dataset.filter;
      document.querySelectorAll('[data-filter]').forEach(item => item.setAttribute('aria-pressed',String(item === button)));
      filterRows();
    } else if (button.id === 'clear') confirm.showModal();
    else if (button.id === 'cancel-clear') confirm.close();
    else if (button.id === 'confirm-clear') { confirm.close(); send('clear'); }
    else if (button.dataset.action) send(button.dataset.action,button.closest('.row').dataset.id);
  });
  send('ready');
})();
