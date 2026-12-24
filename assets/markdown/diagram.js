let diagramRenderID = 0;
window.renderDiagramSVG = async source => {
  // Mermaid 10 会在失败时留下错误 SVG；每次渲染用独立容器统一回收。
  const host = document.createElement('div');
  host.setAttribute('aria-hidden', 'true');
  host.style.cssText = 'position:fixed;top:0;left:0;width:100vw;visibility:hidden;pointer-events:none';
  document.body.append(host);
  try {
    const {svg} = await mermaid.render('perchDiagram' + (++diagramRenderID), source, host);
    return svg;
  } finally {
    host.remove();
  }
};

window.showDiagramError = code => {
  const note = document.createElement('span');
  note.className = 'diagram-render-error';
  note.textContent = 'Mermaid 图无法渲染，已保留源码。';
  code.before(note);
};

window.mapDiagramColors = (svg, replace) => {
  svg.querySelectorAll('style').forEach(style => style.textContent = replace(style.textContent));
  for (const element of [svg, ...svg.querySelectorAll('*')]) {
    for (const attribute of ['style', 'fill', 'stroke', 'stop-color']) {
      if (element.hasAttribute(attribute)) element.setAttribute(attribute, replace(element.getAttribute(attribute)));
    }
  }
};
window.diagramPNG = async svgText => {
  const svg = new DOMParser().parseFromString(svgText, 'image/svg+xml').documentElement;
  mapDiagramColors(svg, value => value.replace(/var\(--perch-(paper|sidebar|hover|mint|line|accent|ink|muted)\)/g,
    (_, name) => getComputedStyle(document.documentElement).getPropertyValue('--perch-' + name).trim()));
  const box = svg.viewBox.baseVal;
  const width = box.width || parseFloat(svg.getAttribute('width')) || 800;
  const height = box.height || parseFloat(svg.getAttribute('height')) || 600;
  if (![width, height].every(n => Number.isFinite(n) && n > 0)) throw new Error('无效图表尺寸');
  svg.setAttribute('width', width); svg.setAttribute('height', height);
  svg.style.maxWidth = 'none';
  const image = new Image();
  image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(new XMLSerializer().serializeToString(svg));
  await image.decode();
  const scale = Math.min(2, 4096 / width, 4096 / height);
  const canvas = document.createElement('canvas');
  canvas.width = Math.max(1, Math.round(width * scale)); canvas.height = Math.max(1, Math.round(height * scale));
  const context = canvas.getContext('2d');
  context.fillStyle = '#ffffff'; context.fillRect(0, 0, canvas.width, canvas.height);
  context.drawImage(image, 0, 0, canvas.width, canvas.height);
  return canvas.toDataURL('image/png');
};

window.makeDiagram = (svgText, source, viewer = false) => {
  const card = document.createElement('section'); card.className = 'mermaid-diagram' + (viewer ? ' diagram-viewer' : '');
  const toolbar = document.createElement('div'); toolbar.className = 'diagram-toolbar';
  const content = document.createElement('div'); content.className = 'diagram-content';
  const image = document.createElement('div'); image.className = 'diagram-image';
  image.innerHTML = DOMPurify.sanitize(svgText, {USE_PROFILES:{svg:true,svgFilters:true}, FORBID_TAGS:['foreignObject']});
  const svg = image.querySelector('svg');
  if (!svg) throw new Error('图表未生成');
  // Theme only SVG colors; preserve labels, geometry and the current viewport.
  mapDiagramColors(svg, value => {
    for (const [name, color] of Object.entries(window.perchDiagramColors || {})) {
      value = value.replace(new RegExp(color, 'gi'), 'var(--perch-' + name + ')');
    }
    return value;
  });
  const cleanSVG = svg.outerHTML;
  const sourcePane = document.createElement('div'); sourcePane.className = 'diagram-source'; sourcePane.hidden = true;
  const sourceToolbar = document.createElement('div'); sourceToolbar.className = 'diagram-source-toolbar';
  const pre = document.createElement('pre');
  const code = document.createElement('code'); code.textContent = source; pre.append(code);
  sourcePane.append(sourceToolbar, pre);
  const send = body => window.webkit.messageHandlers.markdown.postMessage(body);
  const button = (action, label, click, container = toolbar) => {
    const element = document.createElement('button'); element.type = 'button';
    element.dataset.action = action; element.textContent = label; element.onclick = click;
    container.append(element); return element;
  };
  const modeControl = button('mode', '', () => mode(!currentMode));
  modeControl.className = 'diagram-mode';
  modeControl.setAttribute('role', 'switch'); modeControl.setAttribute('aria-label', '显示 Mermaid 代码');
  const modeSegment = (label, drawing) =>
    `<span><svg aria-hidden="true" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round">${drawing}</svg>${label}</span>`;
  modeControl.innerHTML =
    modeSegment('图片', '<rect x="2" y="2.5" width="12" height="11" rx="2"/><circle cx="6" cy="6" r="1"/><path d="m3 12 4-4 2 2 2-2 2 2"/>') +
    modeSegment('代码', '<path d="m5 4.5-3.5 3.5L5 11.5m6-7 3.5 3.5-3.5 3.5M9 3l-2 10"/>');
  const copy = button('copy', '复制源码', () => {send({copy:source}); copy.textContent = '已复制';}, sourceToolbar);
  image.oncontextmenu = event => {
    event.preventDefault();
    send({diagramMenu:cleanSVG, diagramSource:source, canOpen:!viewer, x:event.clientX, y:event.clientY});
  };
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  let currentMode, finishTransition;
  const zoomButtons = [];
  function mode(isSource) {
    if (currentMode === isSource) return;
    finishTransition?.();
    const previous = currentMode === undefined ? null : (currentMode ? sourcePane : image);
    const next = isSource ? sourcePane : image;
    currentMode = isSource;
    image.hidden = isSource; sourcePane.hidden = !isSource;
    modeControl.setAttribute('aria-checked', String(isSource));
    zoomButtons.forEach(b => b.disabled = isSource);
    if (!previous || reducedMotion.matches) return;
    previous.inert = true;
    previous.classList.add('diagram-leaving');
    const timing = {duration:180, easing:'ease-in-out'};
    const leaving = previous.animate([{opacity:1}, {opacity:0}], timing);
    const entering = next.animate([{opacity:0}, {opacity:1}], timing);
    finishTransition = () => {
      previous.classList.remove('diagram-leaving');
      previous.inert = false;
      leaving.cancel(); entering.cancel();
      finishTransition = null;
    };
    leaving.onfinish = finishTransition;
  }
  {
    let scale = 1, x = 0, y = 0, drag = null, dragged = false, baseline = null, fittedWidth = 0, fittedHeight = 0;
    const box = svg.viewBox.baseVal;
    const width = box.width || parseFloat(svg.getAttribute('width')) || 800;
    const height = box.height || parseFloat(svg.getAttribute('height')) || 600;
    svg.style.width = width + 'px'; svg.style.height = height + 'px'; svg.style.maxWidth = 'none';
    let wheelFrame = 0, wheelScale, wheelPoint, wheelTime;
    const stopWheelZoom = () => {
      cancelAnimationFrame(wheelFrame); wheelFrame = 0;
    };
    const limitPan = (offset, viewport, extent) => {
      const space = viewport - extent;
      return space >= 0 ? space / 2 : Math.max(space, Math.min(0, offset));
    };
    const apply = () => {
      x = limitPan(x, image.clientWidth, width * scale);
      y = limitPan(y, image.clientHeight, height * scale);
      svg.style.transform = `translate(${x}px,${y}px) scale(${scale})`; card.dataset.scale = scale;
      const label = `${Math.round(100 * scale / (baseline ?? scale))}%`;
      if (reset.textContent !== label) reset.textContent = label;
    };
    const clampScale = value => Math.max(0.05, Math.min(8, value));
    const zoomTo = (next, px = image.clientWidth / 2, py = image.clientHeight / 2) => {
      x = px - (px - x) * next / scale; y = py - (py - y) * next / scale; scale = next; apply();
    };
    const stepWheelZoom = now => {
      const remaining = wheelScale - scale;
      if (Math.abs(remaining) < scale * 0.001) {
        wheelFrame = 0; zoomTo(wheelScale, ...wheelPoint); return;
      }
      zoomTo(scale + remaining * (1 - Math.exp(-Math.max(0, now - wheelTime) / 45)), ...wheelPoint);
      wheelTime = now;
      wheelFrame = requestAnimationFrame(stepWheelZoom);
    };
    const zoomBy = factor => {
      stopWheelZoom(); zoomTo(clampScale(scale * factor));
    };
    const fit = () => {
      stopWheelZoom();
      if (image.hidden) return;
      if (viewer) {
        scale = Math.max(0.05, Math.min(2, (image.clientWidth - 48) / width, (image.clientHeight - 48) / height));
        y = (image.clientHeight - height * scale) / 2;
      } else {
        scale = Math.min(1, Math.max(1, image.clientWidth - 20) / width);
        image.style.height = (height * scale + 20) + 'px'; y = 10;
      }
      x = (image.clientWidth - width * scale) / 2;
      baseline = scale; fittedWidth = image.clientWidth; fittedHeight = image.clientHeight; apply();
    };
    if (viewer) {
      zoomButtons.push(button('zoom-out', '−', () => zoomBy(1 / 1.25)), button('zoom-in', '＋', () => zoomBy(1.25)));
      zoomButtons[0].setAttribute('aria-label', '缩小图表'); zoomButtons[1].setAttribute('aria-label', '放大图表');
    }
    let dragListeners, suppressReset = false;
    const reset = button('reset', '100%', event => {
      if (!suppressReset || event.detail === 0) fit();
    });
    reset.className = 'diagram-scale';
    reset.setAttribute('aria-description', '向上或向下拖动以缩放；单击以还原');
    reset.onpointerdown = event => {
      if (event.button !== 0 || !event.isPrimary) return;
      const {pointerId, clientY} = event;
      dragListeners?.abort();
      const listeners = dragListeners = new AbortController();
      const options = {capture:true, signal:listeners.signal};
      let previousDistance = 0;
      suppressReset = false;
      // Track the drag without locking WebKit's cursor to the zoom button.
      window.addEventListener('pointermove', move => {
        if (move.pointerId !== pointerId) return;
        if (!(move.buttons & 1) || !reset.isConnected || reset.disabled) {
          listeners.abort(); return;
        }
        const distance = clientY - move.clientY;
        if (!suppressReset && Math.abs(distance) < 3) return;
        suppressReset = true;
        zoomBy(Math.exp((distance - previousDistance) * 0.01));
        previousDistance = distance;
      }, options);
      const end = release => { if (release.pointerId === pointerId) listeners.abort(); };
      window.addEventListener('pointerup', end, options);
      window.addEventListener('pointercancel', end, options);
      window.addEventListener('blur', () => listeners.abort(), {signal:listeners.signal});
    };
    zoomButtons.push(reset);
    if (viewer) {
      button('fullscreen', '全屏', () => send({fullscreen:true}));
    } else {
      const open = button('open', '', () => send({diagram:cleanSVG, source}));
      open.className = 'diagram-open';
      open.title = '在窗口中打开';
      open.setAttribute('aria-label', open.title);
      open.innerHTML = '<svg viewBox="0 0 16 16" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"><rect x="5.5" y="2" width="8.5" height="8.5" rx="1.5"/><path d="M8 5h3m0 0v3m0-3L8 8M2 6.5v6A1.5 1.5 0 0 0 3.5 14h6"/></svg>';
    }
    let gesture, pointer;
    const anchor = event => {
      const rect = image.getBoundingClientRect();
      const px = event.clientX - rect.left, py = event.clientY - rect.top;
      if (px >= 0 && px < rect.width && py >= 0 && py < rect.height) return [px, py];
      return pointer ?? [image.clientWidth / 2, image.clientHeight / 2];
    };
    image.addEventListener('wheel', event => {
      const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? image.clientHeight : 1;
      if (event.ctrlKey) {
        event.preventDefault();
        event.stopPropagation();
        if (gesture || !event.deltaY) return;
        wheelScale = clampScale((wheelFrame ? wheelScale : scale) * Math.exp(-event.deltaY * unit * 0.0025));
        wheelPoint = anchor(event);
        if (reducedMotion.matches) {
          stopWheelZoom(); zoomTo(wheelScale, ...wheelPoint);
        } else if (!wheelFrame && wheelScale !== scale) {
          wheelTime = performance.now(); wheelFrame = requestAnimationFrame(stepWheelZoom);
        }
      } else {
        const nextX = limitPan(x - event.deltaX * unit, image.clientWidth, width * scale);
        const nextY = limitPan(y - event.deltaY * unit, image.clientHeight, height * scale);
        if (nextX === x && nextY === y) return;
        event.preventDefault();
        event.stopPropagation();
        stopWheelZoom();
        x = nextX; y = nextY; apply();
      }
    }, {passive:false});
    // WebKit can deliver native gesture events instead of Ctrl-wheel.
    image.addEventListener('gesturestart', event => {
      event.preventDefault(); stopWheelZoom(); gesture = {scale:1, point:anchor(event)};
    }, {passive:false});
    image.addEventListener('gesturechange', event => {
      if (!gesture || !Number.isFinite(event.scale) || event.scale <= 0) return;
      event.preventDefault();
      zoomTo(clampScale(scale * event.scale / gesture.scale), ...gesture.point);
      gesture.scale = event.scale;
    }, {passive:false});
    image.addEventListener('gestureend', event => {
      event.preventDefault(); gesture = null;
    }, {passive:false});
    image.addEventListener('pointerleave', () => {pointer = null;});
    image.onpointerdown = event => {
      if (event.button !== 0 || event.ctrlKey || event.target.closest('button')) return;
      stopWheelZoom();
      dragged = false;
      drag = {id:event.pointerId, px:event.clientX, py:event.clientY, x, y};
      image.setPointerCapture(event.pointerId); image.classList.add('dragging'); event.preventDefault();
    };
    image.onpointermove = event => {
      pointer = anchor(event);
      if (!drag || event.pointerId !== drag.id) return;
      if (!dragged && Math.hypot(event.clientX - drag.px, event.clientY - drag.py) < 3) return;
      dragged = true;
      x = drag.x + event.clientX - drag.px; y = drag.y + event.clientY - drag.py; apply();
    };
    const release = () => {drag = null; image.classList.remove('dragging');};
    image.onpointerup = release; image.onpointercancel = release; image.onlostpointercapture = release;
    new ResizeObserver(() => {
      if (!baseline || image.clientWidth !== fittedWidth || (viewer && image.clientHeight !== fittedHeight)) fit();
      if (!viewer) window.updateDiagramBounds?.();
    }).observe(image);
  }
  content.append(image, sourcePane);
  card.append(toolbar, content); mode(false); return card;
};
