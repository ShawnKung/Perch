(() => {
  if (location.protocol !== 'perch:' || location.hostname !== 'settings') return;
  const $ = id => document.getElementById(id);
  const make = (tag, text, cls) => {
    const node = document.createElement(tag);
    if (text) node.textContent = text;
    if (cls) node.className = cls;
    return node;
  };
  const send = (action, data = {}) => window.webkit.messageHandlers.perchSettings.postMessage({action, ...data});
  const motion = ms => matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : ms;
  const categories = [
    ['general','常规'],
    ['appearance','外观'],
    ['ai','AI'],
    ['bookmarks','书签与分组'],
    ['passwords','密码'],
    ['importer','导入导出'],
    ['about','关于 Perch']
  ];
  const currentRoute = () => location.pathname.slice(1) || 'general';
  const main = document.querySelector('main'), pages = new Map();
  let route = currentRoute(), state, building;
  for (const [id, name] of categories) {
    const link = make('a');
    link.href = 'perch://settings' + (id === 'general' ? '' : '/' + id);
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    const shape = document.createElementNS(svg.namespaceURI, 'path');
    shape.setAttribute('d', perchNavigationIcons[id] ?? ''); svg.setAttribute('viewBox', '0 0 20 20');
    svg.setAttribute('aria-hidden', 'true'); svg.append(shape);
    link.append(svg, document.createTextNode(name)); $('navigation').append(link);
    const content = route === id ? $('content') : make('div');
    content.id = 'content';
    pages.set(id, {link, name, content, bindings: [], conditions: []});
    link.addEventListener('click', event => {
      if (event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      if (navigate(id)) event.preventDefault();
    });
  }
  const bind = update => building.bindings.push(update);
  function section(title, container = building.content) {
    const node = make('section'), card = make('div', '', 'card');
    node.append(make('h2', title), card); container.append(node);
    return (label, control, description, when = () => true) => {
      const row = make('div', '', 'row'), text = make('div', label);
      if (typeof description === 'function') {
        const detail = make('small', '', 'desc');
        const update = () => { detail.textContent = typeof description === 'function' ? description(state) : description; };
        bind(update); text.append(detail);
      }
      row.append(text);
      if (control) { control.setAttribute('aria-label', label); row.append(control); }
      card.append(row); building.conditions.push([row, when]);
      return row;
    };
  }
  function input(key, type, options) {
    const node = make(type === 'select' ? 'select' : 'input');
    if (type === 'select') for (const [value, name] of options) {
      const option = make('option', name); option.value = value; node.append(option);
    } else node.type = type;
    node.id = key;
    node.addEventListener('change', () => {
      const value = type === 'checkbox' ? node.checked : type === 'number' ? node.valueAsNumber :
        key === 'aiSendWithCommand' ? node.value === 'true' : node.value;
      if (typeof value !== 'number' || Number.isFinite(value)) send('change', {key, value});
    });
    bind(() => {
      if (type === 'checkbox') node.checked = state.values[key];
      else if (node !== document.activeElement || type === 'select' || !node.value) node.value = state.values[key];
    });
    return node;
  }
  function numeric(key, min, max) {
    const control = input(key, 'number'); control.min = min; control.step = key === 'chatFontSize' ? 1 : 0.1;
    if (max !== undefined) control.max = max;
    return control;
  }
  function slider(key, label, max, unit) {
    const control = make('input'), value = make('output'), wrapper = group(control,value);
    wrapper.classList.add('settings-slider');
    Object.assign(control,{type:'range',id:key,min:0,max});
    control.setAttribute('aria-label',label);
    value.setAttribute('for',key);
    const readout = () => {
      value.textContent = `${control.value} ${unit}`;
      control.setAttribute('aria-valuetext',value.textContent);
    };
    control.addEventListener('input',readout);
    control.addEventListener('change',()=>send('change',{key,value:control.valueAsNumber}));
    bind(() => {
      if (control.valueAsNumber !== state.values[key]) control.value = state.values[key];
      readout();
    });
    return wrapper;
  }
  function button(title, action, kind) {
    return act(title, () => send(action), kind);
  }
  const select = (key, options) => input(key, 'select', options);
  const option = (value, title) => {
    const node = make('option', title); node.value = value; return node;
  };
  function picker(options, value) {
    const node = make('select');
    node.append(...options.map(([key, name]) => option(key, name)));
    if (value != null) node.value = value;
    return node;
  }
  function field(type, value = '') {
    const node = make('input'); node.type = type;
    if (type === 'checkbox') node.checked = Boolean(value);
    else node.value = value;
    if (type === 'password') node.autocomplete = 'off';
    return node;
  }
  function group(...children) {
    const node = make('div', '', 'controls'); node.append(...children); return node;
  }
  function act(title, action, kind) {
    const node = make('button', title, kind ? `action action-${kind}` : 'action'); node.type = 'button'; node.addEventListener('click', action);
    return node;
  }
  function backButton(title,action) {
    const button=act(title,action), icon=document.createElementNS('http://www.w3.org/2000/svg','svg'),
      path=document.createElementNS(icon.namespaceURI,'path');
    icon.setAttribute('viewBox','0 0 10 16');icon.setAttribute('aria-hidden','true');
    path.setAttribute('d','M8 2 2 8l6 6');icon.append(path);
    button.classList.add('settings-back');button.prepend(icon);return button;
  }
  let openMenu, openHint;
  function hintPopup({label, click = false}, ...content) {
    const wrap=make('span','','hint'), trigger=make('button','','hint-trigger'), popup=make('span','','hint-popup'),
      svg=document.createElementNS('http://www.w3.org/2000/svg','svg'),
      ring=document.createElementNS(svg.namespaceURI,'circle'),
      stem=document.createElementNS(svg.namespaceURI,'path'),
      dot=document.createElementNS(svg.namespaceURI,'circle');
    trigger.type='button';
    trigger.setAttribute('aria-label',label);
    trigger.setAttribute('aria-expanded','false');
    svg.setAttribute('viewBox','0 0 16 16');svg.setAttribute('aria-hidden','true');
    ring.setAttribute('cx','8');ring.setAttribute('cy','8');ring.setAttribute('r','6.25');
    stem.setAttribute('d','M8 4.6v4');
    dot.setAttribute('cx','8');dot.setAttribute('cy','11.05');dot.setAttribute('r','.7');
    dot.setAttribute('fill','currentColor');dot.setAttribute('stroke','none');
    svg.append(ring,stem,dot);trigger.append(svg);
    popup.setAttribute('role','tooltip');popup.hidden=true;popup.append(...content);
    wrap.append(trigger,popup);
    let hideTimer;
    const hint={wrap,trigger,popup,setOpen};
    function place() {
      const anchor=trigger.getBoundingClientRect(), margin=8;
      popup.style.left='0px';popup.style.top='0px';
      const size=popup.getBoundingClientRect();
      const left=Math.max(margin,Math.min(anchor.left-6,innerWidth-size.width-margin));
      let top=anchor.bottom+8;
      if(top+size.height>innerHeight-margin)top=anchor.top-size.height-8;
      popup.style.left=`${left}px`;popup.style.top=`${Math.max(margin,top)}px`;
    }
    function setOpen(open, immediate=false) {
      clearTimeout(hideTimer);
      if(open) {
        if(openHint&&openHint!==hint)openHint.setOpen(false,true);
        openHint=hint;
        if(!popup.hidden&&!popup.inert)return;
        popup.hidden=false;popup.inert=true;
        trigger.setAttribute('aria-expanded','true');
        place();
      } else {
        if(openHint===hint)openHint=null;
        if(popup.hidden||popup.inert)return;
        trigger.setAttribute('aria-expanded','false');
      }
      window.perchFadePopup(popup,open,{immediate,duration:open?160:200});
    }
    const schedule=()=>{clearTimeout(hideTimer);hideTimer=setTimeout(()=>setOpen(false),320);};
    if(click) trigger.addEventListener('click',()=>setOpen(openHint!==hint));
    else {
      wrap.addEventListener('pointerenter',()=>setOpen(true));
      wrap.addEventListener('pointerleave',schedule);
      wrap.addEventListener('focusin',()=>setOpen(true));
      wrap.addEventListener('focusout',event=>{if(!wrap.contains(event.relatedTarget))schedule();});
    }
    return hint;
  }
  function dropdown(node, trigger, panel, position) {
    const popup={node, trigger, panel, setOpen};
    panel.hidden=true;
    trigger.setAttribute('aria-expanded','false');
    trigger.addEventListener('click',()=>setOpen(openMenu!==popup));
    node.append(trigger,panel);
    function setOpen(open, immediate=false) {
      if(open) {
        if(openMenu!==popup)openMenu?.setOpen(false);
        openMenu=popup;
      } else if(openMenu===popup)openMenu=null;
      trigger.setAttribute('aria-expanded',String(open));
      window.perchFadePopup(panel,open,{immediate});
      if(open)position?.();
    }
    return popup;
  }
  function menu(title, label, ...items) {
    const node=make('div','','settings-menu'), trigger=make('button',title), actions=make('div','','settings-menu-items');
    trigger.type='button';
    trigger.setAttribute('aria-label',label);
    actions.append(...items);
    return dropdown(node,trigger,actions,()=>{
      const anchor=trigger.getBoundingClientRect(), size=actions.getBoundingClientRect();
      actions.style.right=`${Math.max(8,innerWidth-anchor.right)}px`;
      const top=anchor.bottom+size.height+8<=innerHeight?anchor.bottom:anchor.top-size.height;
      actions.style.top=`${Math.max(8,top)}px`;
    });
  }
  document.addEventListener('click',event=>{
    if(openHint&&!openHint.wrap.contains(event.target))openHint.setOpen(false);
    if(!openMenu||event.target.closest('.perch-select-options'))return;
    if(!openMenu.node.contains(event.target))openMenu.setOpen(false);
    else if(openMenu.panel.contains(event.target)&&event.target.closest('button')) {
      if(openMenu.panel.contains(document.activeElement))openMenu.trigger.focus({preventScroll:true});
      openMenu.setOpen(false);
    }
  });
  document.addEventListener('keydown',event=>{
    if(event.key!=='Escape')return;
    if(openHint) {
      event.preventDefault();
      const trigger=openHint.trigger, focused=openHint.wrap.contains(document.activeElement);
      openHint.setOpen(false,true);
      if(focused)trigger.focus({preventScroll:true});
      return;
    }
    if(!openMenu)return;
    event.preventDefault();
    const {trigger,setOpen}=openMenu;
    setOpen(false);trigger.focus({preventScroll:true});
  });
  document.addEventListener('scroll',event=>{
    if(openHint&&!openHint.popup.contains(event.target))openHint.setOpen(false,true);
    if(openMenu&&!openMenu.panel.contains(event.target))openMenu.setOpen(false);
  },true);
  window.addEventListener('resize',()=>{if(openHint)openHint.setOpen(false,true);});
  // WebKit does not preserve the order of keys in dictionaries from Swift.
  const snapshotKey = value => JSON.stringify(value, (_, item) =>
    item && typeof item === 'object' && !Array.isArray(item)
      ? Object.fromEntries(Object.keys(item).sort().map(key => [key,item[key]])) : item);
  function replaceIfChanged(container, get, render) {
    let previous;
    bind(() => {
      const data = get(), key = snapshotKey(data);
      if (previous === key) return;
      previous = key; container.replaceChildren(...render(data));
    });
  }
  function releaseNotes(html, fallback = '') {
    const template = make('template');
    template.innerHTML = html || '';
    // Rebuild formatted text without carrying over remote attributes, links or resources.
    const tags = new Set('h1 h2 h3 h4 h5 h6 p br ul ol li strong b em i del blockquote pre code hr a div span table thead tbody tr th td'.split(' '));
    function copy(parent, source) {
      for (const child of source.childNodes) {
        if (child.nodeType === Node.TEXT_NODE) parent.append(document.createTextNode(child.data));
        else if (tags.has(child.localName)) {
          const tag = child.localName;
          const node = tag === 'a' ? parent : make(tag);
          copy(node, child);
          if (node !== parent) parent.append(node);
        }
      }
    }
    const body = make('div', '', 'release-notes');
    copy(body, template.content);
    if (!body.textContent.trim() && fallback) body.append(make('p', fallback, 'release-notes-empty'));
    return body;
  }
  function credentialField(hasKey) {
    const key = field('password');
    key.placeholder = hasKey ? '已保存，留空保持不变' : '输入 API 密钥';
    return key;
  }
  window.perchClearSettingsSecrets = () => {
    document.querySelectorAll('input[type=password]').forEach(input => {
      if(input.value){input.value='';input.dispatchEvent(new Event('input',{bubbles:true}));}
    });
  };
  window.addEventListener('blur', window.perchClearSettingsSecrets);
  window.addEventListener('pagehide', window.perchClearSettingsSecrets);
  window.addEventListener('pageshow', event => { if (event.persisted) send('ready'); });
  function labeled(title, control) {
    const label = make('label', title, 'entry-field');
    label.append(control); return label;
  }
  function advancedSection(id, title, content) {
    const advanced=make('div','','ai-advanced'), body=make('div','','ai-advanced-body'),
      clip=make('div');
    body.id=id;body.inert=true;
    const toggle=act(title,()=>{
      const open=toggle.getAttribute('aria-expanded')!=='true';
      toggle.setAttribute('aria-expanded',String(open));
      body.toggleAttribute('data-expanded',open);body.inert=!open;
    });
    toggle.classList.add('ai-advanced-toggle');
    toggle.setAttribute('aria-expanded','false');toggle.setAttribute('aria-controls',id);
    const chevron=document.createElementNS('http://www.w3.org/2000/svg','svg'),
      path=document.createElementNS(chevron.namespaceURI,'path');
    chevron.setAttribute('viewBox','0 0 10 16');chevron.setAttribute('aria-hidden','true');
    path.setAttribute('d','m2 2 6 6-6 6');chevron.append(path);toggle.prepend(chevron);
    clip.append(content);body.append(clip);advanced.append(toggle,body);
    return advanced;
  }
  function buildAI() {
    const overview=make('div','','ai-overview'), editor=make('div','','ai-editor');
    editor.hidden=true; $('content').append(overview,editor);
    let request=0, pending, refreshEditor, refreshTemplate;
    function command(action,data,done) {
      if(pending)return;
      pending={id:++request,done};
      send(action,{...data,request});
    }
    function block(title) {
      const section=make('section'); section.append(make('h2',title)); overview.append(section); return section;
    }
    function panel(name, description, ...actions) {
      const text=make('div','','ai-meta'), node=make('div','','ai-panel');
      text.append(make('strong',name),make('small',description,'desc'));
      node.append(text,group(...actions)); return node;
    }
    function agentIcon(brand) {
      const icon=make('span','','perch-agent-icon');
      icon.dataset.brand=brand||'custom';
      icon.setAttribute('aria-hidden','true');
      return icon;
    }
    function currentSearchIcon() {
      const icon=document.createElementNS('http://www.w3.org/2000/svg','svg'),
        circle=document.createElementNS(icon.namespaceURI,'circle'),
        path=document.createElementNS(icon.namespaceURI,'path'),
        title=document.createElementNS(icon.namespaceURI,'title');
      icon.setAttribute('viewBox','0 0 16 16');icon.setAttribute('role','img');
      icon.setAttribute('aria-label','当前使用');icon.classList.add('ai-current');
      circle.setAttribute('cx','8');circle.setAttribute('cy','8');circle.setAttribute('r','8');
      path.setAttribute('d','m4 8 2.5 2.5L12 5');title.textContent='当前使用';
      icon.append(title,circle,path);return icon;
    }
    function editorHeading(title,back) {
      const heading=make('div','','ai-editor-heading ai-page-heading');
      heading.append(backButton('返回 AI',back),make('h2',title));return heading;
    }
    const providers=block('模型供应商'), cards=make('div','','ai-providers'), add=make('div','','ai-add');
    const addTrigger=make('button','＋ 添加模型供应商','ai-add-trigger');
    addTrigger.type='button';
    const addMenu=dropdown(add,addTrigger,group(...state.ai.types.map(kind=>act(kind,()=>{
      command('addProvider',{kind},()=>{
        const p=state.ai.draftProvider;
        if(p)openEditor(p);
      });
    }))));
    providers.append(cards,add);
    const reset=act('重置 AI 配置',()=>{if(confirm('重置无法读取的 AI 配置？'))send('reset');},'danger');
    providers.append(reset);
    bind(()=>{
      reset.hidden=!state.ai.needsReset;add.hidden=state.ai.needsReset;
      if(add.hidden&&openMenu===addMenu)addMenu.setOpen(false,true);
    });
    replaceIfChanged(cards,()=>state.ai.providers.filter(p=>!p.agent),items=>items.map(p=>{
      const card=panel(p.name,`${p.automaticProtocol?'自动适配':p.protocol} · ${p.models.length} 个模型`,
        act('编辑',()=>openEditor(p)),act('删除',()=>{if(confirm('删除此模型供应商？'))send('deleteProvider',{id:p.id});},'danger'));
      card.dataset.provider=p.id;
      return card;
    }));
    const agents=block('外部 Agent'), agentCards=make('div','','ai-providers'), agentAdd=make('div','','ai-add');
    const agentTrigger=make('button','＋ 添加 Agent','ai-add-trigger');
    agentTrigger.type='button';
    const agentChoices=(state.ai.agentTemplates||[]).map(p=>act(p.name,()=>{
      command('selectAgentTemplate',{preset:p.id},()=>{
        if(state.ai.agentTemplate===p.id)openAgentTemplate(p);
      });
    }));
    const customAgent=act('自定义',()=>{
      command('addAgent',{},()=>{const p=state.ai.draftProvider;if(p)openAgentEditor(p);});
    });
    customAgent.classList.add('agent-template');
    customAgent.prepend(agentIcon('custom'));
    agentChoices.forEach((item,i)=>{
      item.classList.add('agent-template');
      item.replaceChildren(agentIcon(state.ai.agentTemplates[i].id),make('span'));
    });
    const agentMenu=dropdown(agentAdd,agentTrigger,group(...agentChoices,customAgent));
    const agentSetup=make('div','','ai-agent-setup');
    agentSetup.hidden=true;
    agents.dataset.section='agents';
    agents.append(agentCards,agentSetup,agentAdd);
    bind(()=>{
      agentAdd.hidden=state.ai.needsReset;
      customAgent.disabled=state.ai.preparingAgent;
      if(agentAdd.hidden&&openMenu===agentMenu)agentMenu.setOpen(false,true);
      (state.ai.agentTemplates||[]).forEach((p,i)=>{
        agentChoices[i].disabled=state.ai.preparingAgent;
        agentChoices[i].lastElementChild.textContent=p.name;
      });
    });
    replaceIfChanged(agentCards,()=>state.ai.providers.filter(p=>p.agent),items=>items.map(p=>{
      const a=p.agent, retry=()=>send('retryAgentSetup',{id:p.id});
      const description=!a.enabled?'已停用':a.needsLogin?'需要登录':a.connection==='failed'?a.connectionError:
        a.connection==='connecting'?'正在连接…':a.connection==='ready'?'已连接':a.automatic?'已添加':(a.executable||'尚未配置程序');
      const card=panel(p.name,description,
        ...(a.enabled&&a.canLogin?[act('登录',()=>send('loginAgent',{id:p.id}))]:[]),
        ...(a.enabled?(a.connection==='failed'?[act('重试',retry)]:[Object.assign(act('刷新',retry),{disabled:a.connection==='connecting'})]):[]),
        act('编辑',()=>openAgentEditor(p)),act('移除',()=>{if(confirm('移除这个 Agent？已有对话仍可查看。'))send('deleteProvider',{id:p.id});},'danger'));
      const meta=make('div','','ai-agent-meta'), text=card.firstElementChild;
      text.replaceWith(meta);meta.append(agentIcon(a.brand),text);
      return card;
    }));
    const searchBlock=block('联网搜索供应商'), searchCards=make('div','','ai-providers');
    const addSearch=act('＋ 添加联网搜索供应商',()=>{
      command('addSearch',{},()=>{const p=state.ai.draftSearch;if(p)openEditor(p,true);});
    });
    addSearch.dataset.action='add-search';
    addSearch.classList.add('ai-add-agent','ai-add-trigger');
    searchBlock.append(searchCards,addSearch);
    replaceIfChanged(searchCards,()=>state.ai.searchProviders,items=>items.map(p=>{
      const card=panel(p.name,p.baseURL,
        ...(p.current?[currentSearchIcon()]:[]),
        ...(!p.current?[act('使用',()=>send('selectSearch',{id:p.id}))]:[]),
        act('编辑',()=>openEditor(p,true)),
        act('删除',()=>{if(confirm('删除此搜索供应商？'))send('deleteSearch',{id:p.id});},'danger'));
      card.dataset.searchProvider=p.id;return card;
    }));
    if(state.ai.directory) section('对话存储',overview)('存储位置',button('在 Finder 中打开','directory'),s=>s.ai.directory);
    const sender=select('aiSendWithCommand',[['false','⏎'],['true','⌘⏎']]);
    for(const option of sender.options)option.setAttribute('aria-label',option.value==='true'?'Command + 回车':'回车');
    sender.setAttribute('aria-label','发送消息按键');
    const senderLabel=make('span'),senderPicker=make('div','','shortcut-key shortcut-picker');
    senderLabel.setAttribute('aria-hidden','true');senderPicker.append(senderLabel,sender);
    bind(()=>{senderLabel.textContent=state.values.aiSendWithCommand?'⌘⏎':'⏎';});
    section('常规',overview)('发送消息按键',senderPicker);
    const historyPageSize=select('aiHistoryPageSize',[['10','10 个'],['20','20 个'],['all','全部']]);
    historyPageSize.setAttribute('aria-label','每次加载的会话数量');
    section('历史对话',overview)('每次加载的会话数量',historyPageSize);
    const expandTaskProcess=input('aiExpandTaskProcess','checkbox');
    expandTaskProcess.setAttribute('aria-label','任务过程默认展开');
    section('聊天过程',overview)('任务过程默认展开',expandTaskProcess,()=>'关闭后任务运行时默认折叠过程大框；正文开始后始终自动收起为耗时行。');
    const exportSubagents=input('aiExportSubagents','checkbox');
    const exportLabel='导出会话时包括子 Agent';
    exportSubagents.setAttribute('aria-label',exportLabel);
    section('导出会话',overview)(exportLabel,exportSubagents);
    const animation=section('流式动画',overview);
    animation('动画时长',slider('aiRevealDuration','动画时长',1000,'ms'),()=>'设为 0 时立即显示新内容。');
    animation('柔边宽度',slider('aiRevealWidth','柔边宽度',1000,'px'),()=>'设为 0 时保留平滑出字，不显示柔边。');

    function hintCode(text, block=false) {
      const node=make('code',text); if(block)node.className='cmd'; return node;
    }
    function hintLine(...parts) {
      const node=make('span');
      node.append(...parts.map(part=>typeof part==='string'?document.createTextNode(part):part));
      return node;
    }
    function agentHint(template, p) {
      const id=template.id;
      if(id!=='codex'&&id!=='claude')return null;
      const info=p.install||{}, spec=`${info.package}@${info.version}`;
      if(p.canPrepare&&p.needsNode)return id==='claude'?[
        make('strong','缺少 Node.js'),
        hintLine('检测到的是 JavaScript 版 ',hintCode('claude-agent-acp'),'，需要 Node.js 才能运行。'),
        hintLine('可自行运行 ',hintCode('brew install node'),' 或安装 Node.js LTS，装好后重新检测。')
      ]:[
        make('strong','缺少 Node.js'),
        hintLine('需要安装 Node.js LTS（自带 npm），没有它无法安装或运行 Codex 适配器。'),
        hintLine('可自行运行 ',hintCode('brew install node'),' 或下载 Node.js 安装包，装好后重新检测。')
      ];
      if(p.canPrepare&&p.needsNPM)return [
        make('strong','缺少 npm'),
        hintLine('需要安装 npm，用于安装 Codex 适配器；npm 通常随 Node.js 一起安装。'),
        hintLine('可自行重新安装 Node.js，或运行 ',hintCode('brew install node'),'，装好后重新检测。')
      ];
      if(p.canPrepare&&!p.detected)return id==='claude'?[
        make('strong','缺少 Claude Code'),
        hintLine('需要安装 ',hintCode('claude-agent-acp'),'（预编译包，自带匹配的 Claude CLI），不需要 Node.js 和 npm。'),
        hintLine('按下「安装并添加」会下载 ',hintCode(info.asset),' 并校验 SHA-256，解压到 Perch 应用支持目录；也可自行下载同版本压缩包，把 ',hintCode('claude-agent-acp'),' 和 ',hintCode('claude'),' 放进 PATH。')
      ]:[
        make('strong','缺少 Codex'),
        hintLine('需要安装 ',hintCode(spec),'（自带匹配的 Codex CLI）。'),
        hintLine('按下「安装并添加」会执行：'),
        hintCode(`npm install --ignore-scripts --save-exact ${spec}`,true),
        hintLine('装到 Perch 应用支持目录；也可自行运行 ',hintCode(`npm install -g ${spec}`),'。')
      ];
      if(p.needsAdapter)return id==='claude'?[
        make('strong','缺少 ACP 适配器'),
        hintLine('需要安装 ',hintCode('claude-agent-acp'),'（已检测到 Claude CLI）。'),
        hintLine('按下「安装并添加」会下载 ',hintCode(info.asset),' 并校验 SHA-256，解压到 Perch 应用支持目录；也可自行下载同版本压缩包，把 ',hintCode('claude-agent-acp'),' 和 ',hintCode('claude'),' 放进 PATH。')
      ]:[
        make('strong','缺少 ACP 适配器'),
        hintLine('需要安装 ',hintCode(spec),'（已检测到 Codex CLI）。'),
        hintLine('按下「安装并添加」会执行：'),
        hintCode(`npm install --ignore-scripts --save-exact ${spec}`,true),
        hintLine('装到 Perch 应用支持目录；也可自行运行 ',hintCode(`npm install -g ${spec}`),'。')
      ];
      return null;
    }
    function openAgentTemplate(template) {
      let rendered, openingDraft=false;
      const cancel=act('取消',()=>{
        if(state.ai.preparingAgent)return;
        send('cancelAgentTemplate');
        agentTrigger.focus({preventScroll:true});
      });
      agentSetup.hidden=false;
      agentSetup.setAttribute('aria-label',`添加 ${template.name}`);
      replaceTemplate();
      agentSetup.scrollIntoView({block:'nearest'});
      refreshTemplate=replaceTemplate;
      function replaceTemplate() {
        if(state.ai.agentTemplate!==template.id){
          refreshTemplate=null;
          if(openHint&&agentSetup.contains(openHint.wrap))openHint.setOpen(false,true);
          agentSetup.hidden=true;agentSetup.replaceChildren();
          if(openingDraft&&state.ai.draftProvider?.agent?.brand===template.id)openAgentEditor(state.ai.draftProvider);
          return;
        }
        const p=state.ai.agentCandidate, busy=state.ai.preparingAgent;
        const key=JSON.stringify([p,busy]);
        if(key===rendered)return;
        rendered=key;
        cancel.disabled=busy;
        const description=busy?'正在准备…':!p?'正在检测…':p.canPrepare&&p.needsNode?'需要 Node.js':
          p.canPrepare&&p.needsNPM?'需要 npm':!p.detected?(p.canPrepare?'可安装到 Perch':'未检测到，请先安装 CLI。'):
          p.needsAdapter?'首次使用时安装 ACP 适配器':'已检测到';
        const use=act(p?.needsAdapter?'安装并配置':'配置',()=>{
          openingDraft=true;send('useDetectedAgent',{preset:template.id});
        },'primary');
        use.disabled=busy;
        const actions=p?.canPrepare&&!p.needsNode&&!p.needsNPM?[cancel,use]:[cancel];
        const hint=busy||!p?null:agentHint(template,p);
        const meta=make('div','','ai-meta'), desc=make('small',description,'desc');
        desc.setAttribute('role','status');
        meta.append(make('strong',template.name));
        if(hint) {
          const row=make('div','','desc-row');
          row.append(hintPopup({label:'查看缺少的依赖与安装方式'},...hint).wrap,desc);
          meta.append(row);
        } else meta.append(desc);
        const card=make('div','','ai-panel');
        card.append(meta,group(...actions));
        if(openHint&&agentSetup.contains(openHint.wrap))openHint.setOpen(false,true);
        agentSetup.replaceChildren(card);
      }
    }

    function openAgentEditor(p, suggestDeepSeekKey=false) {
      if(pending)return;
      const isNew=!state.ai.providers.some(v=>v.id===p.id);
      const name=field('text',p.name), executable=field('text',p.agent.executable),
        directory=field('text',p.agent.directory), args=field('text',JSON.stringify(p.agent.arguments)),
        enabled=field('checkbox',p.agent.enabled), note=make('small','','desc'),
        type=picker([...state.ai.agentTemplates.map(item=>[item.id,item.name]),['custom','自定义']],p.agent.brand||'custom');
      executable.placeholder='/absolute/path/to/acp-agent';directory.placeholder='/absolute/path/to/workspace';
      args.placeholder='["--flag","value"]';
      const grid=make('div','','ai-grid');
      const launch=make('div','','ai-grid'), variables=make('div','','agent-env-list');
      type.classList.add('agent-type-picker');
      for(const input of [executable,args,directory]) {
        input.classList.add('agent-code');input.spellcheck=false;
      }
      const rows=[];
      let updateExample=()=>{};
      const addRow=(entry={},focus=false)=>{
        const row=make('div','','agent-env-row'), key=field('text',entry.name), value=field('text',entry.value),
          secret=field('checkbox',entry.secret || !entry.name);
        key.classList.add('agent-code');value.classList.add('agent-code');
        key.placeholder='变量名';key.setAttribute('aria-label','环境变量名');key.spellcheck=false;
        value.setAttribute('aria-label','环境变量值');value.spellcheck=false;
        const sync=()=>{
          value.type=secret.checked?'password':'text';value.autocomplete='off';
          value.placeholder=secret.checked&&entry.secret&&key.value.trim()===entry.name?'已保存，留空保留':'变量值';
        };
        key.addEventListener('input',()=>{
          if(/(?:^|_)(?:KEY|TOKEN|PASSWORD|SECRET|CREDENTIALS?)(?:_|$)/i.test(key.value))secret.checked=true;
          sync();updateExample();
        });
        value.addEventListener('input',()=>{if(value.value && !secret.checked){secret.checked=true;sync();}});
        const record={key,value,secret};
        const remove=act('移除',()=>{
          const index=rows.indexOf(record);
          rows.splice(index,1);row.remove();addVariable.disabled=false;updateExample();
          (rows[index]?.key??rows[index-1]?.key??addVariable).focus();
        });
        row.append(key,value,remove);variables.append(row);rows.push(record);
        addVariable.disabled=rows.length>=32;updateExample();
        sync();if(focus)key.focus();
      };
      const addVariable=act('＋ 添加变量',()=>addRow({},true));
      (p.agent.environment??[]).forEach(entry=>addRow(entry));
      const envGroup=make('div','','entry-field agent-env-group');
      const envTitle=make('span','','agent-env-title');envTitle.id=`agent-env-${p.id}`;
      envTitle.append(make('span','环境变量'));
      envGroup.setAttribute('role','group');envGroup.setAttribute('aria-labelledby',envTitle.id);
      const envFields=make('div','','agent-env-fields');
      const envDescription=make('span'), envNote=make('span','从 Finder 启动时，Agent 可能无法读取终端中的环境变量。密钥项保存在钥匙串。');
      const envHelp=hintPopup({label:'环境变量说明',click:true},make('strong','环境变量'),envDescription,envNote);
      envTitle.append(envHelp.wrap);
      const addExample=act('＋ DEEPSEEK_API_KEY',()=>{
        if(rows.length>=32 || rows.some(row=>row.key.value.trim()==='DEEPSEEK_API_KEY'))return;
        addRow();const row=rows[rows.length-1];row.key.value='DEEPSEEK_API_KEY';
        row.key.dispatchEvent(new Event('input',{bubbles:true}));row.value.focus();
      });
      addExample.classList.add('agent-env-example');
      updateExample=()=>{addExample.hidden=!suggestDeepSeekKey || type.value!=='dsh' || rows.length>=32 ||
        rows.some(row=>row.key.value.trim()==='DEEPSEEK_API_KEY');};
      const showEnvGuide=()=>{
        const guides={
          dsh:['使用 DeepSeek 官方 API 时，可在 DSH 凭据服务中配置，或添加 DEEPSEEK_API_KEY。其他供应商可能不同。'],
          codex:['通常先在终端运行 codex login 完成登录；也可使用 Codex 支持的 API Key 登录方式。'],
          claude:['通常先运行 claude 完成登录。使用 Anthropic API Key 时，可按官方说明配置 ANTHROPIC_API_KEY。'],
          traex:['请先完成 Traex 的登录或组织配置；如需环境变量，请参照当前版本的说明或联系管理员。'],
          custom:['请查阅 Agent 的配置文档或联系管理员，确认变量名和是否属于密钥。并非所有 Agent 都需要环境变量。']
        };
        const [description]=guides[type.value]??guides.custom;
        envDescription.textContent=description;updateExample();
      };
      type.addEventListener('change',showEnvGuide);showEnvGuide();
      envFields.append(variables,group(addVariable,addExample));envGroup.append(envTitle,envFields);
      const example=(title,value)=>{
        const item=make('span','','agent-args-example');
        item.append(make('span',title),make('code',value,'agent-code'));return item;
      };
      const help=hintPopup({label:'参数填写说明',click:true},make('strong','参数怎么填'),
        make('span','使用 JSON 字符串数组。按启动顺序填写，每个参数单独用双引号括起来；选项和值通常分成两项。'),
        example('带选项和值','["--profile", "acp"]'),
        example('带空格的路径是一项','["/opt/My Tools/agent.js"]'),
        example('没有参数','[]'));
      help.wrap.classList.add('agent-args-help');
      help.popup.id='agent-args-help';
      help.trigger.setAttribute('aria-controls',help.popup.id);
      const argsRow=make('div','','entry-field'), argsLabel=make('span','','agent-args-label'),
        label=make('label','参数');
      args.id='agent-args';label.htmlFor=args.id;
      argsLabel.append(label,help.wrap);argsRow.append(argsLabel,args);
      launch.append(labeled('程序绝对路径',executable),argsRow,
        labeled('默认工作目录',directory),envGroup);
      const main=$('content').parentElement, top=main.scrollTop;
      const close=()=>{
        if(pending)return;
        help.setOpen(false,true);
        envHelp.setOpen(false,true);
        send('cancelEdit',{id:p.id});
        refreshEditor=null;editor.replaceChildren();editor.hidden=true;overview.hidden=false;
        $('title').hidden=false;$('search').disabled=false;filter();main.scrollTop=top;
      };
      const save=done=>command('saveAgent',{id:p.id,name:name.value,executable:executable.value,
        directory:directory.value,arguments:args.value,enabled:enabled.checked,type:type.value,
        environment:rows.filter(r=>r.key.value.trim()||r.value.value||r.secret.checked)
          .map(r=>({name:r.key.value,value:r.value.value,secret:r.secret.checked}))},()=>{note.textContent='已保存';done?.();});
      const heading=editorHeading(isNew?'添加外部 Agent':'编辑外部 Agent',close);
      grid.append(labeled('显示名称',name),labeled('Agent 类型',type),labeled('启用',enabled));
      const confirm=act('确定',()=>save(close),'primary');confirm.dataset.action='confirm-settings';
      const footer=group(confirm,
        ...(!isNew?[act('打开聊天',()=>{if(pending)return;close();send('chat');})]:[]),note);
      footer.classList.add('ai-save-actions');note.setAttribute('role','status');
      const launchGroup=make('section','','agent-launch-group'), title=make('h3','启动设置');
      title.id='agent-launch-title';launchGroup.setAttribute('aria-labelledby',title.id);
      launchGroup.append(title,launch);
      const form=make('div','','agent-editor-fields');
      form.append(grid,launchGroup,footer);
      editor.replaceChildren(heading,form);
      overview.hidden=true;editor.hidden=false;$('title').hidden=true;$('search').disabled=true;
      filter();main.scrollTop=0;name.focus();
    }
    function openEditor(p,searching=false) {
      if(pending)return;
      const ai=state.ai;
      const isNew=!(searching?ai.searchProviders:ai.providers).some(v=>v.id===p.id);
      let removeKey=false;
      const name=field('text',p.name), url=field('text',p.baseURL),
        key=credentialField(p.hasKey), grid=make('div','','ai-grid');
      const providerID=field('text',p?.providerID),
        api=picker([['automatic','自动检测'],...ai.protocols.map(v=>[v,v])],p.automaticProtocol?'automatic':p.protocol),
        search=picker([]);
      const models=new Set(p?.models??[]), manual=field('text'), catalog=make('div','','model-catalog'),
        note=make('small','','desc');
      name.placeholder=searching?'搜索供应商名称':'模型供应商名称';
      providerID.placeholder='my-provider'; url.placeholder=searching?'https://api.deepseek.com/v1':'https://example.com/v1';
      manual.placeholder='手动输入模型名称'; manual.setAttribute('aria-label','手动输入模型名称');
      const payload=()=>searching?{id:p.id,name:name.value,baseURL:url.value,key:key.value,removeKey}:{
        id:p.id,name:name.value,providerID:providerID.value,baseURL:url.value,
        protocol:api.value==='automatic'?p.protocol:api.value,automaticProtocol:api.value==='automatic',
        automaticSearch:search.value==='automatic',search:search.value==='automatic'?'none':search.value,
        key:key.value,models:[...models],removeKey
      };
      const main=$('content').parentElement, overviewScroll=main.scrollTop;
      const close=()=>{
        if(pending)return;
        send('cancelEdit',{id:p.id});
        refreshEditor=null; editor.replaceChildren(); editor.hidden=true; overview.hidden=false;
        overview.animate([{opacity:.75},{opacity:1}],{duration:motion(160)});
        $('title').hidden=false; $('search').disabled=false; filter(); main.scrollTop=overviewScroll;
        const target=searching?searchCards.querySelector(`[data-search-provider="${p.id}"] button`):
          cards.querySelector(`[data-provider="${p.id}"] button`);
        (target??(searching?addSearch:add.firstChild))?.focus({preventScroll:true});
      };
      const save=done=>{
        const data=payload();
        command(searching?'saveSearch':'saveProvider',data,()=>{
          const saved=(searching?state.ai.searchProviders:state.ai.providers).find(v=>v.id===p.id)?.hasKey;
          if(key.value===data.key)key.value='';
          key.placeholder=credentialField(saved).placeholder;
          removeKey=false;note.textContent='已保存';done?.();
        });
      };
      const heading=editorHeading(`${isNew?'添加':'编辑'}${searching?'联网搜索供应商':'模型供应商'}`,close);
      if(searching) grid.append(labeled('搜索服务',make('span','DeepSeek Search')));
      if(searching)grid.append(labeled('显示名称',name));
      grid.append(labeled('API 地址',url));
      grid.append(labeled('API 密钥',key));
      const remove=act('移除密钥',()=>{
        removeKey=true;key.value='';key.placeholder='点确定后移除已保存密钥';
        note.textContent='密钥将在确定后移除';remove.hidden=true;
        invalidateCapability();
      },'danger');
      editor.replaceChildren(heading,grid);
      let lastDiscovery, discoverySource, discovered=[];
      const discoveredSelections=new Set();
      let requestID='', checking=false, results={...(p.capabilities??{})}, completedRequest='';
      const probeModel=picker([]), probeNote=make('small','','desc');
      probeNote.setAttribute('role','status');
      const detect=act('检测连接与联网',()=>{
        if(pending)return;
        if(checking){send('cancelCapability');requestID='';checking=false;updateProbe();return;}
        if(!probeModel.value)return;
        requestID=`${Date.now()}-${Math.random()}`;checking=true;
        probeNote.textContent='正在检测连接与联网…';
        command('detectCapability',{...payload(),model:probeModel.value,probeRequest:requestID},()=>{});
        updateProbe();
      });
      const endpoint=()=>JSON.stringify([api.value,url.value,key.value,removeKey]);
      function updateProbe() {
        const selected=probeModel.value;
        probeModel.replaceChildren(...[...models].map(n=>option(n,n)));
        if(models.has(selected))probeModel.value=selected;
        probeModel.disabled=checking||!models.size;
        detect.disabled=!models.size&&!checking;
        detect.textContent=checking?'取消检测':'检测连接与联网';
        if(!checking)probeNote.textContent=results[probeModel.value]??'联网未验证';
      }
      function invalidateCapability() {
        if(searching)return;
        send('cancelCapability');requestID='';checking=false;results={};updateProbe();
      }
      probeModel.addEventListener('change',updateProbe);
      function selectModel(name, selected) {
        if(selected) {
          if(!models.has(name)&&discovered.includes(name))discoveredSelections.add(name);
          models.add(name);
        } else {
          models.delete(name);discoveredSelections.delete(name);
        }
      }
      function renderModels() {
        const names=[...new Set([...discovered,...models])].sort();
        catalog.hidden=!names.length;
        const choices=make('div','','model-choices');
        for(const n of names) {
          const box=field('checkbox',models.has(n)), label=make('label','','model-choice');
          label.title=n; label.append(box,window.perchModelIcon(n),make('span',n));
          box.addEventListener('change',()=>{
            selectModel(n,box.checked);
            updateProbe();
          });
          choices.append(label);
        }
        const toolbar=make('div','','ai-editor-heading');
        toolbar.append(make('strong','模型目录'),group(act('全选',()=>{names.forEach(n=>selectModel(n,true));renderModels();}),
          act('清空',()=>{models.clear();discoveredSelections.clear();renderModels();})));
        catalog.replaceChildren(toolbar,choices);updateProbe();
      }
      const addModel=()=>{
        const n=manual.value.trim();
        if(n.length&&n.length<=512){models.add(n);discoveredSelections.delete(n);manual.value='';addModelButton.disabled=true;renderModels();}
      };
      const addModelButton=act('添加',addModel), load=act('获取模型列表',()=>{
        discoverySource=endpoint(); send('models',payload());
      });
      if(!searching) {
        addModelButton.disabled=true;
        manual.addEventListener('input',()=>{addModelButton.disabled=!manual.value.trim()||manual.value.trim().length>512;});
        manual.addEventListener('keydown',e=>{if(e.key==='Enter'){e.preventDefault();addModel();}});
        grid.append(labeled('模型',group(load)));
        const advancedGrid=make('div','','ai-grid'),
          advanced=advancedSection(`ai-advanced-${p.id}`,'高级设置',advancedGrid);
        const syncSearch=(preferred=search.value)=>{
          const choices=ai.searchCompatibility[api.value==='automatic'?p.protocol:api.value]??[];
          search.replaceChildren(option('automatic','自动检测'),option('none','关闭'),
            ...ai.searchModes.filter(v=>choices.includes(v.id)).map(v=>option(v.id,v.title)));
          search.value=['automatic','none',...choices].includes(preferred)?preferred:'automatic';
        };
        syncSearch(p.automaticSearch?'automatic':p.search);
        advancedGrid.append(labeled('显示名称',name),labeled('Provider ID',providerID),
          labeled('聊天协议',api),labeled('联网方式',search),labeled('手动添加模型',group(manual,addModelButton)));
        api.addEventListener('change',()=>{syncSearch();discovered=[];invalidateCapability();renderModels();});
        url.addEventListener('input',()=>{
          if(isNew&&name.value===p.name){try{name.value=new URL(url.value).hostname||p.name;}catch{}}
          discovered=[];invalidateCapability();renderModels();
        });
        key.addEventListener('input',()=>{discovered=[];invalidateCapability();renderModels();});
        search.addEventListener('change',()=>{if(checking)invalidateCapability();});
        const probe=make('div','','ai-search-options ai-probe');
        probe.append(group(probeModel,detect),probeNote,make('small','仅检测所选模型，发送公开短问题，可能产生少量调用费用。','desc'));
        probeModel.setAttribute('aria-label','选择要检测的模型');
        editor.append(catalog,probe,advanced); renderModels();
      }
      const footer=make('div','','ai-editor-heading');
      const confirm=act('确定',()=>save(close),'primary');confirm.dataset.action='confirm-settings';
      footer.append(note,group(remove,confirm,
        ...(!searching&&!isNew?[act('打开聊天',()=>{if(pending)return;close();send('chat');})]:[])));
      editor.append(footer);
      refreshEditor=()=>{
        remove.hidden=removeKey||!(searching?state.ai.searchProviders:state.ai.providers).find(v=>v.id===p.id)?.hasKey;
        if(!removeKey)key.placeholder=credentialField(!remove.hidden).placeholder;
        if(searching)return;
        if(checking&&pending&&state.receipt===pending.id&&state.error) {
          checking=false;requestID='';updateProbe();probeNote.textContent=state.error;
        }
        if(requestID&&state.ai.capabilityRequest===requestID) {
          checking=state.ai.checkingCapability;
          if(!checking&&state.ai.capabilityNote) {
            results[state.ai.capabilityModel]=state.ai.capabilityNote;
            if(completedRequest!==requestID&&state.ai.capabilityVerified) {
              search.value='automatic';completedRequest=requestID;
            }
          }
          updateProbe();
          if(checking)probeNote.textContent='正在检测连接与联网…';
        }
        const {discoveryID,models:names,discovering}=state.ai;
        const stamp=JSON.stringify([discoveryID,names,discovering]);
        if(stamp===lastDiscovery)return;
        const first=lastDiscovery===undefined;lastDiscovery=stamp;
        load.disabled=p.id===discoveryID&&discovering;
        load.textContent=load.disabled?'获取中…':'获取模型列表';
        if(first||discoveryID!==p.id||discovering||discoverySource!==endpoint())return;
        if(!state.error) {
          discovered=names;
          const available=new Set(names);
          for(const n of discoveredSelections)if(!available.has(n))selectModel(n,false);
        }
        renderModels();
        if(names.length)note.textContent=`探测到 ${names.length} 个模型，请勾选需要的模型`;
      };
      refreshEditor();
      overview.hidden=true; editor.hidden=false; $('title').hidden=true; $('search').disabled=true;
      editor.animate([{opacity:.75},{opacity:1}],{duration:motion(160)});
      filter(); main.scrollTop=0; heading.firstChild.focus({preventScroll:true});
    }
    bind(()=>{
      const target=state.agentEditorRequest;
      if(target && editor.hidden && !pending){
        const provider=state.ai.providers.find(item=>item.id===target.id && item.agent);
        if(provider)openAgentEditor(provider,Boolean(target.suggestDeepSeekKey));
        send('agentEditorOpened',{id:target.id});
      }
      refreshTemplate?.();
      refreshEditor?.();
      if(pending&&state.receipt===pending.id){
        const {done}=pending; pending=null; if(!state.error)done?.();
      }
    });
  }
  function buildPasswords() {
    const settings=section('密码管理');
    settings('询问是否保存网站密码', input('savePasswords','checkbox'));
    const list=make('div','','entries'), editor=make('div','','entries'), query=field('search');
    list.id='password-list';
    query.placeholder='按网站或用户名搜索';
    function edit(item) {
      const origin=field('text',item?.origin), user=field('text',item?.username), secret=field('password');
      secret.autocomplete='new-password';
      origin.disabled=user.disabled=Boolean(item);
      editor.replaceChildren(labeled('网站',origin),labeled('用户名',user),labeled('密码',secret),
        group(act('确定',()=>{
          if (!secret.value) return;
          send('save',{id:item?.id??'',origin:origin.value,username:user.value,secret:secret.value});
          secret.value='';
        },'primary'),act('取消',()=>editor.replaceChildren())));
      filter(); (item?secret:origin).focus();
    }
    settings('访问密码库',group(button('授权读取','unlock'),act('启用新密码库',()=>{
      if(confirm('启用新密码库？原密码库将保留。'))send('initialize');
    })));
    settings('已保存的密码',group(query,act('添加密码',()=>edit())));
    settings('密码编辑',editor,'',()=>editor.childElementCount !== 0);
    editor.parentElement.classList.add('password-editor-row');
    new MutationObserver(filter).observe(editor,{childList:true});
    settings('账号列表',list);list.parentElement.classList.add('password-list-row');
    function render() {
      const q=query.value.toLowerCase(), items=state.passwords.filter(p=>`${p.origin} ${p.username}`.toLowerCase().includes(q));
      list.replaceChildren(...items.map(p=>{
        const row=make('div','','password-account'), label=`${p.origin} · ${p.username || '无用户名'}`;
        const name=make('span',label);name.title=label;
        row.append(name,menu('⋯',`${label}的操作`,act('查看',()=>send('reveal',{id:p.id})),
          act('复制',()=>send('copy',{id:p.id})), act('修改',()=>edit(p)),
          act('删除',()=>{if(confirm('删除这个保存的密码？'))send('delete',{id:p.id});},'danger')).node);
        return row;
      }));
      if (!items.length) list.append(make('p','没有匹配的账号'));
    }
    query.addEventListener('input',render);
    let previous;
    bind(()=>{const stamp=JSON.stringify(state.passwords); if(previous!==stamp){previous=stamp;render();}});
  }
  function buildImports() {
    const source=picker(state.imports.sources.map(s=>[s,s]),state.imports.source),
      profiles=picker([]), scopes=make('div','','controls'), checks={};
    const backup=section('Perch 备份'), browser=section('从其他浏览器导入');
    const flags=group(...['cookies','bookmarks','history','passwords'].map((key,i)=>{
      checks[key]=field('checkbox',true); return labeled(['Cookie / 登录态','书签','历史记录','密码'][i],checks[key]);
    }));
    source.addEventListener('change',()=>send('source',{source:source.value}));
    profiles.addEventListener('change',()=>send('profile',{index:Number(profiles.value)}));
    const scopeChecks=state.imports.scopes.map(s=>{
      const b=field('checkbox',true); scopes.append(labeled(s.title,b));return [s.id,b];
    });
    const keys=field('checkbox'), exportButton=act('导出 ZIP…',()=>{
      const selected=scopeChecks.filter(([,b])=>b.checked).map(([id])=>id);
      if (selected.length) send('export',{scopes:selected,keys:keys.checked});
    });
    const importButton=button('导入 ZIP…','import');
    backup('备份范围',scopes);
    backup('包含 AI 密钥（明文）',keys,'仅在需要迁移密钥时开启，并妥善保管 ZIP。');
    backup('备份文件',group(exportButton,importButton),s=>s.imports.backupStatus);
    browser('来源浏览器',source);
    browser('资料配置',profiles,'',s=>s.imports.profiles.length>0);
    browser('资料目录',button('选择目录…','directory'),s=>s.imports.directory);
    browser('导入内容',flags);
    browser('密码 CSV',group(button('选择文件…','passwordFile'),button('清除','clearPasswords')),s=>s.imports.passwordFile,()=>checks.passwords.checked);
    browser('Cookie 文件',group(button('选择文件…','cookieFile'),button('使用浏览器数据','clearCookies')),s=>s.imports.cookieFile,()=>checks.cookies.checked);
    browser('读取权限',group(button('完全磁盘访问权限…','diskAccess'),button('在 Finder 显示 Perch','finder')),
      '若系统拒绝读取，请重新选择资料目录，或按需在系统设置中授权。',s=>s.imports.needsAccess);
    const start=act('开始导入',()=>send('start',Object.fromEntries(Object.entries(checks).map(([key,b])=>[key,b.checked]))),'primary');
    browser('导入操作',start,s=>s.imports.status);
    function updateControls() {
      const selected=scopeChecks.some(([,b])=>b.checked);
      keys.disabled=state.importing||!scopeChecks.some(([id,b])=>id==='ai'&&b.checked);
      start.disabled=state.importing||!Object.values(checks).some(b=>b.checked);
      exportButton.disabled=state.importing||!selected;
      importButton.disabled=state.importing;
      filter();
    }
    for(const control of [...Object.values(checks),...scopeChecks.map(([,b])=>b)])control.addEventListener('change',updateControls);
    bind(()=>{
      source.value=state.imports.source;
      profiles.replaceChildren(...state.imports.profiles.map((name,i)=>option(i,name)));
      const idx=state.imports.profiles.indexOf(state.imports.directory.split('/').pop());
      if(idx>=0)profiles.value=idx;
      start.textContent=state.importing?'处理中…':'开始导入';
      updateControls();
    });
  }
  function buildBookmarks() {
    const library=make('div','','bookmark-manager'), scope=make('div','','bookmark-sidebar'), search=field('search'),
      list=make('div','','bookmark-list'), editor=make('div','','bookmark-editor'), selected=new Set(),
      panes=make('div','','bookmark-panes'), right=make('div','','bookmark-results'),
      heading=make('div','','bookmark-heading'), footer=make('div','','bookmark-footer');
    list.id='bookmark-list'; scope.id='bookmark-scope'; search.id='bookmark-search';
    let scopeID=state.library.scope, confirmedScope=scopeID, previous, request=0, pendingScope, savedEditor, rootScope='root';
    const scrollByScope=new Map();
    search.placeholder='搜索名称或网址'; search.setAttribute('aria-label',search.placeholder);
    $('content').append(library);
    right.append(heading,list);panes.append(scope,right);
    function folders(exclude) {
      return [['','个人书签'],...state.library.folders.filter(f=>f.id!==exclude).map(f=>[f.id,f.path])];
    }
    function edit(item, folderMode=false, groupMode=false) {
      const title=field('text',item?.title ?? item?.name), address=field('text',item?.address),
        parent=picker(folders(item?.id),item?.folder ?? item?.parent ?? currentFolder()),
        home=field('checkbox',item?.home!=='false'),
        color=picker(state.library.colors.map(c=>[c.id,c.name]),item?.color);
      const controls=group(act('确定',()=>{
        const data={id:item?.id??'',title:title.value,folder:parent.value,address:address.value,home:home.checked,color:color.value};
        savedEditor={title,request:++request};
        send(groupMode?'editGroup':folderMode?'folder':'save',{...data,request});
      },'primary'),act('取消',()=>editor.replaceChildren()));
      editor.replaceChildren(make('strong',groupMode?'编辑分组':folderMode?(item?'重命名目录':'新建目录'):(item?'编辑书签':'添加书签')),
        labeled('名称',title),
        ...(groupMode?[labeled('颜色',color)]:[labeled('目录',parent)]),
        ...(folderMode||groupMode?[]:[labeled('网址',address),labeled('显示在首页',home)]),controls);
      title.focus();
    }
    const currentFolder=()=>scopeID.startsWith('folder:')?scopeID.slice(7):'';
    const qMatch=(...values)=>values.join(' ').toLowerCase().includes(search.value.trim().toLowerCase());
    const isPersonal=()=>['all','root'].includes(scopeID)||scopeID.startsWith('folder:');
    const moveTo=picker([]);
    moveTo.setAttribute('aria-label','移动到目录');
    const moveButton=act('移动',()=>send('move',{ids:editableIDs(),folder:moveTo.value}));
    const currentIDs=()=>[...selected];
    const editableIDs=()=>currentIDs().filter(id=>personalIDs.has(id));
    let personalIDs=new Set(), currentRows=[], selectionAnchor;
    const open=act('打开所选',()=>send('open',{ids:currentIDs()})),
      remove=act('删除所选…',()=>deleteItems(editableIDs()),'danger'),
      copy=act('复制',()=>send('copy',{ids:currentIDs()})),
      cut=act('剪切',()=>send('cut',{ids:editableIDs()})),
      paste=act('粘贴',()=>send('paste',{folder:currentFolder()}));
    function deleteItems(ids){
      if(ids.length&&confirm(`删除 ${ids.length} 个所选项目？所选目录内的书签也会删除。`))send('delete',{ids});
    }
    const back=backButton('返回上一级',()=>{
      const parent=state.library.folders.find(f=>f.id===currentFolder())?.parent;
      changeScope(parent?'folder:'+parent:rootScope);
    });
    const add=act('添加书签',()=>edit()), addFolder=act('新建目录',()=>edit(null,true)),
      toolbar=group(search,add,addFolder), count=make('small','','desc'),
      selectAll=act('全选',()=>{currentRows.forEach(id=>selected.add(id));syncSelection();}),
      clear=act('取消选择',()=>{selected.clear();syncSelection();}),
      selectionBar=group(selectAll,clear,count), moveMenu=menu('移动到…','移动到目录',moveTo,moveButton),
      clipboard=menu('剪贴板','剪贴板',copy,cut,paste);
    toolbar.classList.add('bookmark-toolbar');selectionBar.classList.add('bookmark-selection');
    library.append(toolbar,editor,selectionBar,panes,footer);
    function changeScope(next, persist=true){
      if(next===scopeID)return;
      if(!search.value)scrollByScope.set(scopeID,list.scrollTop);
      if(next.startsWith('folder:')&&['root','all'].includes(scopeID))rootScope=scopeID;
      scopeID=next;selected.clear();selectionAnchor=null; editor.replaceChildren(); search.value='';
      render();list.scrollTop=scrollByScope.get(next)??0;
      list.getAnimations().forEach(animation=>animation.cancel());
      list.animate([{opacity:.65},{opacity:1}],{duration:motion(160),easing:'ease-out'});
      if(persist){pendingScope=++request;send('scope',{scope:next,request});}
    }
    search.addEventListener('input',()=>{selected.clear();selectionAnchor=null;render();list.scrollTop=0;});
    function syncSelection() {
      for(const row of list.querySelectorAll('button[data-item]'))row.setAttribute('aria-pressed',String(selected.has(row.dataset.item)));
      selectAll.disabled=!currentRows.length; clear.disabled=!selected.size;
      selectAll.textContent=search.value?'全选搜索结果':'全选'; count.textContent=`已选 ${selected.size} 项`;
      copy.disabled=open.disabled=!selected.size;
      cut.disabled=remove.disabled=moveTo.disabled=moveButton.disabled=!editableIDs().length;
      paste.disabled=!isPersonal();
    }
    const folderIcon='M2 5h6l2 2h8v10H2Z', bookmarkIcon=categories[3][2], tabIcon='M2 4h16v12H2Zm0 4h16',
      stackIcon='M5 3h12v12M3 6h11v11H3Z', globeIcon='M18 10a8 8 0 1 1-16 0 8 8 0 0 1 16 0ZM2 10h16M10 2c5 4 5 12 0 16-5-4-5-12 0-16Z',
      openIcon='M11 3h6v6m0-6-8 8m7 0v6H3V4h6', pencilIcon='m3 13 10-10 4 4L7 17H3Zm8-8 4 4',
      houseIcon='M2 9l8-6 8 6m-2-1v9H4V8';
    function icon(path,color){
      const svg=document.createElementNS('http://www.w3.org/2000/svg','svg'), shape=document.createElementNS(svg.namespaceURI,'path');
      svg.setAttribute('viewBox','0 0 20 20');svg.setAttribute('aria-hidden','true');
      if(color)svg.style.color=color;
      shape.setAttribute('d',path); svg.append(shape);return svg;
    }
    function iconAction(title,path,activate) {
      const b=act('',activate);
      b.className='bookmark-icon-action';b.setAttribute('aria-label',title);b.title=title;b.append(icon(path));return b;
    }
    function groupActions(g) {
      const hide=act('隐藏分组',()=>send('hideGroup',{id:g.id}));hide.disabled=g.hidden;
      return [act('打开分组',()=>send('openGroup',{id:g.id})),hide,
        act('解散分组',()=>{if(confirm('解散分组并保留标签？'))send('dissolveGroup',{id:g.id});}),
        act('删除分组',()=>{if(confirm('删除此标签分组？'))send('deleteGroup',{id:g.id});},'danger'),
        act('编辑分组',()=>edit(g,false,true))];
    }
    let sidebarStamp;
    function renderSidebar(lib){
      const stamp=snapshotKey([lib.groups.map(g=>[g.id,g.name,g.color]),Object.keys(lib.imported).sort()]);
      if(stamp!==sidebarStamp){
        sidebarStamp=stamp;
        const active=scope.querySelector(':focus')?.dataset.scope;
        function item(name,target,path,color) {
          const b=act('',()=>changeScope(target)); b.className='bookmark-scope-button'; b.dataset.scope=target;
          b.append(icon(path,color),make('span',name)); b.title=name;
          return b;
        }
        const personal=item('个人书签','root',bookmarkIcon);
        dropOn(personal,'',ids=>send('move',{ids,folder:''}));
        scope.replaceChildren(item('全部书签','all',stackIcon),personal,make('h2','标签组'));
        for(const g of lib.groups)scope.append(item(g.name||'未命名分组','group:'+g.id,folderIcon,lib.colors.find(c=>c.id===g.color)?.color));
        const sources=Object.keys(lib.imported).sort();
        if(sources.length)scope.append(make('h2','浏览器导入'),...sources.map(s=>item(s,'imported:'+s,folderIcon)));
        if(active)[...scope.querySelectorAll('button')].find(b=>b.dataset.scope===active)?.focus({preventScroll:true});
      }
      for(const b of scope.querySelectorAll('button[data-scope]')){
        const active=scopeID===b.dataset.scope||(b.dataset.scope==='root'&&currentFolder());
        if(active&&!b.hasAttribute('aria-current')){
          b.setAttribute('aria-current','true');
          if(scope.scrollWidth>scope.clientWidth){
            const bar=scope.getBoundingClientRect(), item=b.getBoundingClientRect();
            if(item.left<bar.left)scope.scrollLeft+=item.left-bar.left-6;
            else if(item.right>bar.right)scope.scrollLeft+=item.right-bar.right+6;
          }
        } else if(!active)b.removeAttribute('aria-current');
      }
    }
    const expanded=new Set();
    function render(){
      const lib=state.library, folder=currentFolder(), all=scopeID==='all', query=search.value.trim();
      const source=scopeID.startsWith('imported:')?scopeID.slice(9):null;
      const g=lib.groups.find(g=>scopeID==='group:'+g.id);
      const title=g?(g.name||'未命名分组'):source!==null?`${source}/ · 只读`:
        folder?lib.folders.find(f=>f.id===folder)?.path:all?'全部书签':'个人书签';
      renderSidebar(lib);
      add.disabled=addFolder.disabled=source!==null||Boolean(g);
      add.style.visibility=addFolder.style.visibility=selectionBar.style.visibility=g?'hidden':'';
      back.hidden=!folder;heading.classList.toggle('bookmark-subheading',Boolean(folder));
      heading.replaceChildren(back,make('strong',title),group(
        ...(g?[menu('⋯',`${title}的操作`,...groupActions(g)).node]:[])));
      currentRows=[];
      const order=lib.sites.map(s=>s.id), sitesByFolder=new Map(), foldersByParent=new Map();
      for(const [items, key, map] of [[lib.sites,'folder',sitesByFolder],[lib.folders,'parent',foldersByParent]]){
        for(const item of items){
          if(!map.has(item[key]))map.set(item[key],[]);
          map.get(item[key]).push(item);
        }
      }
      function row(item,path,activate,actions=[],inline=[]){
        const node=make('div','','bookmark-item'), label=act('',event=>{
          if(!item.id||g){activate();return;}
          if(event.shiftKey&&selectionAnchor){
            const visible=[...list.querySelectorAll('button[data-item]')].filter(b=>!b.closest('[inert]')).map(b=>b.dataset.item);
            const a=visible.indexOf(selectionAnchor), b=visible.indexOf(item.id);
            if(a>=0&&b>=0){visible.slice(Math.min(a,b),Math.max(a,b)+1).forEach(id=>selected.add(id));syncSelection();return;}
          }
          if(event.metaKey){if(selected.has(item.id))selected.delete(item.id);else selected.add(item.id);}
          else {selected.clear();selected.add(item.id);}
          selectionAnchor=item.id;syncSelection();
        });
        label.className='bookmark-item-name'; label.title=item.address??item.title;
        const text=make('span');text.append(make('span',item.title));
        if(item.address)text.append(make('small',item.address,'desc'));
        label.append(icon(path),text);
        if(item.id&&!g){
          label.dataset.item=item.id;currentRows.push(item.id);
          label.addEventListener('dblclick',activate);
          label.addEventListener('keydown',e=>{if(e.key==='Enter'){e.preventDefault();activate();}});
        }
        const openRow=iconAction(`打开 ${item.title}`,openIcon,activate);openRow.classList.add('bookmark-open');
        node.append(label,...inline,openRow);
        if(actions.length){
          const actionsMenu=menu('⋯',`${item.title}的操作`,...actions);
          node.append(actionsMenu.node);
          node.addEventListener('contextmenu',e=>{
            e.preventDefault();
            actionsMenu.setOpen(true);actionsMenu.trigger.focus();
          });
        }
        return node;
      }
      function branch(key,node,children,disclosure=true) {
        if(!children.length&&!disclosure)return node;
        const branch=make('div','','bookmark-branch'), nested=make('div','','bookmark-children'), clip=make('div');
        const toggle=act('',()=>{
          const open=!nested.hasAttribute('data-expanded');
          if(open)expanded.add(key);else expanded.delete(key);
          setExpanded(open);
        });
        toggle.className='bookmark-disclosure';
        const folder=node.querySelector('.bookmark-item-name svg');
        folder.classList.add('folder-glyph');
        folder.setAttribute('viewBox','0 0 16 16');
        folder.setAttribute('stroke-width','1.1');
        function setExpanded(open){
          nested.toggleAttribute('data-expanded',open);nested.inert=!open;
          toggle.setAttribute('aria-expanded',String(open));
          toggle.setAttribute('aria-label',open?'折叠目录':'展开目录');
          folder.querySelector('path').setAttribute('d',lib.folderIcons[open?'open':'closed']);
        }
        toggle.disabled=!children.length;
        setExpanded(Boolean(query)||expanded.has(key));
        node.prepend(toggle);clip.append(...children);nested.append(clip);
        branch.append(node,nested);return branch;
      }
      function site(s,siblings,personal) {
        const actions=[];
        const inline=[];
        if(personal){
          const toggleHome=()=>send('home',{id:s.id}), homeTitle=s.home==='false'?'显示在首页':'从首页移除';
          const home=iconAction(`${homeTitle} ${s.title}`,houseIcon,toggleHome);
          home.classList.toggle('bookmark-on-home',s.home!=='false');
          inline.push(iconAction(`编辑 ${s.title}`,pencilIcon,()=>edit(s)),home);
          actions.push(act('编辑',()=>edit(s)),act(homeTitle,toggleHome),act('删除…',()=>deleteItems([s.id]),'danger'));
          if(!query)for(const [delta,label] of [[-1,'上移'],[1,'下移']]){
            const target=siblings[siblings.indexOf(s)+delta]; if(!target)continue;
            actions.push(act(label,()=>{
              const next=[...order],i=next.indexOf(s.id),j=next.indexOf(target.id);[next[i],next[j]]=[next[j],next[i]];
              send('reorder',{ids:next});
            }));
          }
        }
        actions.push(act('复制书签',()=>send('copy',{ids:[s.id]})),act('复制网址',()=>send('copyAddress',{id:s.id})),
          act('预览',()=>send('preview',{id:s.id})));
        const node=row(s,globeIcon,()=>send('open',{ids:[s.id]}),actions,inline);
        if(personal)drag(node,s.id,ids=>{
          if(query||!ids.every(id=>siblings.some(site=>site.id===id)))return;
          const moving=order.filter(id=>ids.includes(id)), rest=order.filter(id=>!ids.includes(id));
          rest.splice(rest.indexOf(s.id),0,...moving);send('reorder',{ids:rest});
        });
        return node;
      }
      function personalRows(parent,matched=false) {
        const result=[];
        for(const f of foldersByParent.get(parent)??[]){
          const self=matched||qMatch(f.title), children=personalRows(f.id,self);
          if(!self&&!children.length)continue;
          const node=row(f,folderIcon,()=>changeScope('folder:'+f.id),[
            act('新建子目录',()=>{changeScope('folder:'+f.id);edit(null,true);}),
            act('重命名目录',()=>edit(f,true)),act('粘贴到此目录',()=>send('paste',{folder:f.id})),
            act('复制目录',()=>send('copy',{ids:[f.id]})),act('删除目录…',()=>deleteItems([f.id]),'danger')
          ]);
          drag(node,f.id,ids=>send('move',{ids,folder:f.id}));
          result.push(branch(f.id,node,children));
        }
        const siblings=sitesByFolder.get(parent)??[];
        for(const s of siblings)if(matched||qMatch(s.title,s.address))result.push(site(s,siblings,true));
        return result;
      }
      function importedRows(items,matched=false){
        const result=[];
        for(const item of items) {
          const self=matched||qMatch(item.title,item.address??'');
          if(!item.children){if(self)result.push(site(item,[],false));continue;}
          const children=importedRows(item.children,self);
          if(!self&&!children.length)continue;
          const node=row(item,folderIcon,()=>node.querySelector('.bookmark-disclosure').click(),[
            act('复制目录',()=>send('copy',{ids:[item.id]}))
          ]);
          result.push(branch(item.id,node,children));
        }
        return result;
      }
      const entries=isPersonal()?personalRows(folder):[], tabs=g?.tabs.filter(t=>qMatch(t.title,t.address))??[];
      if(source!==null)entries.push(...importedRows(lib.imported[source]??[]));
      if(all)for(const [name,items] of Object.entries(lib.imported).sort(([a],[b])=>a.localeCompare(b))){
        const children=importedRows(items,qMatch(name));
        if(!query||children.length)entries.push(branch('imported:'+name,row({title:`${name}/ · 只读`},folderIcon,()=>changeScope('imported:'+name)),children));
      }
      if(g)for(const tab of tabs)entries.push(row(tab,tabIcon,()=>send('openGroup',{id:g.id,tab:tab.id})));
      list.replaceChildren(...(entries.length?entries:[make('p',g?(query?'没有匹配的标签':'此处没有标签'):(query?'没有匹配的书签':'此处没有书签'),'desc')]));
      const total=items=>items.reduce((n,item)=>n+(item.children?total(item.children):1),0);
      const bookmarkCount=lib.sites.length+Object.values(lib.imported).reduce((n,items)=>n+total(items),0);
      footer.replaceChildren(...(g?[make('span'),make('small',`${g.hidden?'已隐藏':'已打开'} · ${tabs.length} 个标签`,'desc')]:
        [group(open,remove,moveMenu.node,clipboard.node),make('small',`${bookmarkCount} 个书签`,'desc')]));
      syncSelection();
    }
    let dragging=[];
    function drag(row,id,drop) {
      row.draggable=true;
      row.addEventListener('dragstart',event=>{
        dragging=selected.has(id)?editableIDs():[id];
        event.dataTransfer.setData('application/x-perch-bookmarks','');
        event.dataTransfer.effectAllowed='move';
      });
      row.addEventListener('dragend',()=>{dragging=[];});
      dropOn(row,id,drop);
    }
    function dropOn(row,id,drop) {
      row.addEventListener('dragover',event=>{
        if(dragging.length&&!dragging.includes(id)){event.preventDefault();event.dataTransfer.dropEffect='move';}
      });
      row.addEventListener('drop',event=>{
        if(!dragging.length||dragging.includes(id))return;
        event.preventDefault();drop(dragging);dragging=[];
      });
    }
    document.addEventListener('keydown',event=>{
      if(route!=='bookmarks'||!event.metaKey||event.target.closest('input:not([type=checkbox]),textarea,select,[contenteditable]')||scopeID.startsWith('group:'))return;
      const actions={c:'copy',x:'cut',v:'paste'};
      const action=actions[event.key];
      if(!action||(action==='paste'?!isPersonal():action==='cut'?!editableIDs().length:!selected.size))return;
      event.preventDefault();send(action,{ids:action==='cut'?editableIDs():currentIDs(),folder:currentFolder()});
    });
    bind(()=>{
      const {scope:incomingScope,...lib}=state.library, stamp=snapshotKey(lib);
      if(savedEditor&&state.receipt===savedEditor.request){
        if(!state.error&&editor.contains(savedEditor.title))editor.replaceChildren();
        savedEditor=null;
      }
      const updated=stamp!==previous;
      if(updated){
        previous=stamp;
        const destination=moveTo.value;moveTo.replaceChildren(...folders().map(([key,title])=>option(key,title)));
        moveTo.value=[...moveTo.options].some(o=>o.value===destination)?destination:'';
        personalIDs=new Set([...lib.sites,...lib.folders].map(item=>item.id));
        const valid=new Set(personalIDs);
        function visit(items){for(const item of items){valid.add(item.id);if(item.children)visit(item.children);}}
        Object.values(lib.imported).forEach(visit);
        for(const id of selected)if(!valid.has(id))selected.delete(id);
      }
      const acknowledged=pendingScope&&pendingScope===state.receipt;
      if(acknowledged)pendingScope=null;
      let next=scopeID;
      if(!pendingScope&&(acknowledged||incomingScope!==confirmedScope)){
        confirmedScope=incomingScope;next=incomingScope;
      }
      const validScope=next.startsWith('folder:')?lib.folders.some(f=>'folder:'+f.id===next):
        next.startsWith('group:')?lib.groups.some(g=>'group:'+g.id===next):
        next.startsWith('imported:')?Object.hasOwn(lib.imported,next.slice(9)):['all','root'].includes(next);
      if(!validScope)next='root';
      if(next!==scopeID)changeScope(next,false);
      else if(updated)render();
    });
  }
  function build(id) {
    switch (id) {
    case 'general': {
      const launch = section('启动与窗口');
      launch('登录 Mac 时启动 Perch', input('login','checkbox'), s => s.loginNote);
      launch('启动 Perch 时打开主窗口', input('showWindowOnLaunch','checkbox'));
      launch('在 Dock 栏里展示 Perch', input('showInDock','checkbox'), '开启后同时在 Dock 栏和切换器中显示');
      launch('主窗口跟随鼠标显示', input('followMouseOnShow','checkbox'), '在鼠标所在的屏幕附近打开窗口');
      launch('系统登录项', button('打开系统设置','loginItems'));
      const tabs = section('标签页');
      tabs('新建标签页位置', select('newTabPlacement', [['afterCurrent','当前所选下方'],['bottom','底部']]));
      const search = section('搜索引擎');
      search('默认搜索', select('searchEngine', [['google','Google'],['bing','Bing'],['duckduckgo','DuckDuckGo'],['custom','自定义']]));
      search('自定义搜索网址', input('customSearchURL','text'), '用 {query} 代表关键词', s => s.values.searchEngine === 'custom');
      const preview = section('链接临时预览');
      preview('启用链接预览', input('linkPreviewEnabled','checkbox'));
      preview('等待秒数', numeric('linkPreviewDelay',0), '0 表示立即显示', s => s.values.linkPreviewEnabled);
      const agent = section('浏览器标识');
      agent('User-Agent', select('uaMode',[['safari','Safari（推荐）'],['chrome','Chrome 兼容'],['system','系统 WebKit'],['custom','自定义']]), s => s.userAgent);
      agent('自定义 User-Agent', input('customUA','text'), '', s => s.values.uaMode === 'custom');
      const shortcuts=section('快捷键');
      for(const [target,label] of [['open','打开窗口'],['close','收起窗口'],['toggle','隐藏 / 展示窗口'],['preview','链接预览触发键']]){
        const record=act('录制',()=>send('record',{target}));
        record.classList.add('shortcut-key');
        const note=make('span',target==='preview'?'按一个键 · Esc 取消':'最多 3 个按键 · Esc 取消','shortcut-note');
        bind(()=>{
          const recording=state.recording===(target==='preview'?'linkPreview':target);
          record.textContent=recording?'按键…':state.shortcuts[target]||'录制';
          note.hidden=!recording;
          record.title=recording?note.textContent:'点击录制快捷键';
        });
        const place = target==='preview' ? preview : shortcuts;
        place(label,group(note,record,...(target==='preview'?[]:[act('清除',()=>send('clearShortcut',{target}))])));
      }
      break;
    }
    case 'appearance': {
      const colors = make('div','','swatches');
      let preview;
      function previewTheme(theme) {
        clearTimeout(preview);
        preview=setTimeout(()=>{if(route==='appearance')send('previewTheme',{theme});},500);
      }
      for (const t of state.themes) {
        const color = make('button','','swatch');
        color.style.background = t.color; color.title = t.name + '主题';
        color.dataset.theme = t.id;
        color.setAttribute('aria-label',color.title);
        color.addEventListener('pointerenter',()=>previewTheme(t.id));
        color.addEventListener('pointerleave',()=>previewTheme(''));
        color.addEventListener('click', () => {clearTimeout(preview);send('change', {key:'theme',value:t.id});});
        bind(() => color.setAttribute('aria-pressed', String(state.values.theme === t.id)));
        colors.append(color);
      }
      window.addEventListener('blur',()=>clearTimeout(preview));
      window.addEventListener('pagehide',()=>clearTimeout(preview));
      building.leave=()=>clearTimeout(preview);
      section('主题')('主题色', colors);
      const reset=act('恢复默认',()=>send('change',{key:'chatFontSize',value:14}));
      reset.id='reset-chat-font';
      const widthRange=make('input'), widthOutput=make('output'), widthTicks=make('div','','chat-width-ticks'),
        widthWrap=make('div','','chat-width-range'), widthControl=make('div','','chat-width-control');
      widthRange.type='range';widthRange.id='chatContentWidth';widthRange.min=560;widthRange.max=1160;widthRange.step=10;
      widthRange.setAttribute('aria-label','页宽');
      widthOutput.htmlFor='chatContentWidth';
      for(const [width,pos] of [[620,'.1'],[720,'.2667'],[920,'.6'],[1160,'1']]){
        const tick=make('span','','chat-width-tick'+(width===1160?' end':''));
        tick.dataset.mark=width;tick.style.setProperty('--p',pos);widthTicks.append(tick);
      }
      widthWrap.append(widthRange,widthTicks);widthControl.append(widthWrap,widthOutput);
      const updateWidth=()=>{
        const value=Number(widthRange.value), full=value>=1160;
        widthOutput.textContent=full?'铺满':value+' px';
        for(const tick of widthTicks.children) tick.classList.toggle('active',value===Number(tick.dataset.mark));
      };
      let widthPointer=false;
      widthRange.addEventListener('pointerdown',()=>{widthPointer=true;});
      widthRange.addEventListener('pointerup',()=>{widthPointer=false;});
      widthRange.addEventListener('blur',()=>{widthPointer=false;});
      widthRange.addEventListener('input',()=>{
        let value=Number(widthRange.value);
        if(widthPointer){
          const snapped=[620,720,920,1160].find(point=>Math.abs(point-value)<=15);
          if(snapped!=null){value=snapped;widthRange.value=snapped;}
        }
        updateWidth();
      });
      widthRange.addEventListener('change',()=>send('change',{key:'chatContentWidth',value:Number(widthRange.value)}));
      bind(()=>{
        const value=state.values.chatContentWidth??720;
        if(document.activeElement!==widthRange) widthRange.value=value;
        updateWidth();
      });
      const chatPage=section('Chat 页');
      chatPage('字号', group(numeric('chatFontSize',11,22),reset));
      chatPage('页宽', widthControl);
      const icons = section('菜单栏图标');
      const styles = [['silhouette','标签页剪影'],['defaultIcon','默认图标']];
      const mode = picker([...styles,['fixed','从图标库选择…']]);
      mode.id = 'mainBarIconMode';
      const groupMode = select('defaultGroupBarIconMode',styles);
      for (const control of [mode, groupMode]) control.classList.add('bar-icon-mode');
      const libraryOption = mode.options[2];
      libraryOption.dataset.reselect = '';
      const updateMode = () => {
        libraryOption.textContent = state.values.mainBarIconMode === 'fixed' && state.values.mainBarIconSymbol
          ? `图库：${state.values.mainBarIconSymbol}` : '从图标库选择…';
        mode.value = state.values.mainBarIconMode;
      };
      mode.addEventListener('change', () => {
        if (mode.value === 'fixed') {
          updateMode();
          send('chooseMainBarIcon');
        } else {
          send('change', {key:'mainBarIconMode',value:mode.value});
        }
      });
      bind(updateMode);
      icons('主窗口',mode);
      icons('独立分组默认图标',groupMode);
      break;
    }
    case 'ai': buildAI(); break;
    case 'bookmarks': buildBookmarks(); break;
    case 'passwords': buildPasswords(); break;
    case 'importer': buildImports(); break;
    case 'about': {
      const check = button('检查更新','check');
      const release = button('下载更新','release','primary');
      const version = make('span', '', 'about-value'), status = make('span', '', 'about-value');
      const controls = group(status, check, release);
      controls.classList.add('about-controls');
      check.id='check-update'; release.id='view-release';
      const updateFill = make('div', '', 'update-fill');
      const updateTrack = make('div', '', 'update-track');
      updateTrack.setAttribute('role', 'progressbar');
      updateTrack.setAttribute('aria-label', '下载进度');
      updateTrack.setAttribute('aria-valuemin', '0');
      updateTrack.setAttribute('aria-valuemax', '100');
      updateTrack.setAttribute('aria-valuenow', '0');
      updateTrack.append(updateFill);
      const updatePercent = make('span', '', 'update-percent');
      const updateProgress = make('div', '', 'update-progress-line');
      updateProgress.hidden = true;
      updateProgress.append(updateTrack, updatePercent);
      const about = section('关于');
      about('Perch', version);
      about('开源仓库', button('在 GitHub 打开','source'));
      const updateRow = about('软件更新', controls);
      updateRow.classList.add('update-row');
      updateRow.append(updateProgress);
      bind(() => {
        version.textContent = `版本 ${state.version}`;
        const phase = state.updatePhase || 'idle';
        let message = state.update ? `发现新版本 ${state.update}` : state.updateMessage;
        let label = '下载更新', disabled = false;
        if (state.update) {
          if (phase === 'downloading') { message = `正在下载 ${state.update}…`; label = '下载中…'; disabled = true; }
          else if (phase === 'staging') { message = `正在校验 ${state.update}…`; label = '校验中…'; disabled = true; }
          else if (phase === 'ready') { message = `已下载 ${state.update}，可立即更新`; label = '立即更新并重启'; }
          else if (phase === 'installing') { message = `正在更新 ${state.update}…`; label = '正在更新…'; disabled = true; }
          else if (phase === 'failed') { message = state.updateError || '更新失败'; label = '重试下载'; }
        }
        const downloading = Boolean(state.update) && phase === 'downloading';
        const progress = downloading && Number.isFinite(state.updateProgress)
          ? Math.max(0, Math.min(100, Math.round(state.updateProgress))) : null;
        updateRow.classList.toggle('is-downloading', downloading);
        updateProgress.hidden = progress == null;
        if (progress != null) {
          updateFill.style.width = `${progress}%`;
          updatePercent.textContent = `${progress}%`;
          updateTrack.setAttribute('aria-valuenow', String(progress));
        }
        status.textContent = message;
        check.hidden = Boolean(state.update); release.hidden = !state.update;
        release.textContent = label; release.disabled = disabled;
        check.disabled = state.checking; check.textContent = state.checking ? '正在检查…' : '检查更新';
      });
      const recentSection = make('section');
      recentSection.append(make('h2', '近期更新'));
      const releaseList = make('div', '', 'release-list');
      recentSection.append(releaseList);
      building.content.append(recentSection);
      let releasesSignature = '', expandedRelease = null;
      function compareVersions(a, b) {
        const x = String(a).replace(/^v/, '').split('.').map(Number),
              y = String(b).replace(/^v/, '').split('.').map(Number);
        for (let i = 0; i < 3; i++) {
          if (!(x[i] >= 0) || !(y[i] >= 0)) break;
          if (x[i] !== y[i]) return x[i] - y[i];
        }
        return 0;
      }
      function releaseDate(value) {
        if (!value) return '';
        const [y, m, d] = value.split('-').map(Number);
        return y && m && d ? `${y} 年 ${m} 月 ${d} 日` : value;
      }
      function renderReleases(data) {
        const releases = data.releases || [];
        const currentVersion = data.version || '';
        const newest = releases[0]?.version || '';
        if (expandedRelease === null) expandedRelease = newest;
        releaseList.replaceChildren();
        if (!releases.length) {
          recentSection.hidden = true;
          return;
        }
        recentSection.hidden = false;
        releases.forEach((release, index) => {
          const isNew = compareVersions(release.version, currentVersion) > 0;
          const isCurrent = compareVersions(release.version, currentVersion) === 0;
          const open = expandedRelease === release.version;
          const item = make('div', '', 'release-item' + (isNew ? ' is-new' : '') + (open ? ' open' : ''));
          item.dataset.version = release.version;
          const head = make('button', '', 'release-head');
          head.type = 'button';
          head.setAttribute('aria-expanded', String(open));
          head.setAttribute('aria-controls', `release-body-${index}`);
          head.append(make('span', release.version, 'release-ver'));
          if (isNew) head.append(make('span', release.version === newest ? '可更新' : '较新版本', 'release-badge new'));
          if (isCurrent) head.append(make('span', '当前版本', 'release-badge current'));
          const date = releaseDate(release.date);
          if (date) head.append(make('span', date, 'release-date'));
          head.append(make('span', '', 'spacer'));
          const chevron = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
          chevron.setAttribute('viewBox', '0 0 24 24');
          chevron.setAttribute('aria-hidden', 'true');
          chevron.setAttribute('class', 'release-chev');
          const path = document.createElementNS(chevron.namespaceURI, 'path');
          path.setAttribute('d', 'm9 6 6 6-6 6');
          chevron.append(path);
          head.append(chevron);
          head.addEventListener('click', () => {
            expandedRelease = expandedRelease === release.version ? null : release.version;
            releaseList.querySelectorAll('.release-item').forEach(node => {
              const isOpen = node.dataset.version === expandedRelease;
              node.classList.toggle('open', isOpen);
              node.querySelector('.release-head').setAttribute('aria-expanded', String(isOpen));
            });
          });
          const body = make('div', '', 'release-body');
          body.id = `release-body-${index}`;
          const inner = make('div', '', 'release-body-inner');
          const pad = make('div', '', 'release-pad');
          pad.append(releaseNotes(release.notes || '', '该版本未提供更新说明。'));
          inner.append(pad);
          body.append(inner);
          item.append(head, body);
          releaseList.append(item);
        });
        if (data.error) releaseList.append(make('div', data.error, 'release-history-error'));
        const foot = make('div', '', 'release-foot');
        const actions = make('div', '', 'release-foot-actions');
        if (data.hasMore) {
          const more = make('button', data.loading ? '加载中…' : '加载更多', 'release-action');
          more.type = 'button';
          more.id = 'load-more-releases';
          more.disabled = Boolean(data.loading);
          more.addEventListener('click', () => send('moreReleases'));
          actions.append(more);
        } else {
          actions.append(make('span', '没有更多', 'release-foot-end'));
        }
        const source = make('button', '', 'release-action');
        source.type = 'button';
        source.id = 'view-releases';
        source.append(document.createTextNode('在 GitHub 查看全部'));
        const arrow = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
        arrow.setAttribute('viewBox', '0 0 24 24');
        arrow.setAttribute('aria-hidden', 'true');
        const arrowPath = document.createElementNS(arrow.namespaceURI, 'path');
        arrowPath.setAttribute('d', 'M7 17 17 7M9 7h8v8');
        arrow.append(arrowPath);
        source.append(arrow);
        source.addEventListener('click', () => send('source'));
        actions.append(source);
        foot.append(actions);
        releaseList.append(foot);
      }
      bind(() => {
        const data = state || {};
        const payload = {
          version: data.version || '',
          releases: data.releases || [],
          hasMore: Boolean(data.releasesHasMore),
          loading: Boolean(data.loadingMoreReleases),
          error: data.releasesError || ''
        };
        const signature = snapshotKey(payload);
        if (signature === releasesSignature) return;
        const previousTop = releasesSignature ? (JSON.parse(releasesSignature).releases[0]?.version || '') : '';
        const nextTop = payload.releases[0]?.version || '';
        if (previousTop && previousTop !== nextTop) expandedRelease = null;
        releasesSignature = signature;
        renderReleases(payload);
      });
      break;
    }
    }
  }
  function filter() {
    const query = $('search').value.trim().toLowerCase();
    if(route==='bookmarks')return;
    if(route==='ai'){
      const overview=$('content').querySelector('.ai-overview');
      if(!overview)return;
      for(const section of overview.children)section.hidden=Boolean(query&&!section.textContent.toLowerCase().includes(query));
      $('empty').hidden=!query||overview.hidden||Boolean(overview.querySelector('section:not([hidden])'));
      return;
    }
    for (const [row, when] of pages.get(route).conditions) {
      const title = row.closest('section').querySelector('h2').textContent;
      row.hidden = !when(state) || !(title + ' ' + row.textContent).toLowerCase().includes(query);
    }
    for (const section of $('content').children) {
      if (section.querySelector('.release-list')) {
        section.hidden = !section.querySelector('.release-item') ||
          (Boolean(query) && !section.textContent.toLowerCase().includes(query));
        continue;
      }
      section.hidden = !section.querySelector('.row:not([hidden])');
    }
    $('empty').hidden = !query || Boolean($('content').querySelector('section:not([hidden])'));
  }
  function prepare(id) {
    const page = pages.get(id);
    if (page.built) return;
    building = page;
    build(id);
    building = null;
    page.built = true;
  }
  function show(page) {
    page.link.setAttribute('aria-current', 'page');
    main.dataset.route = route;
    $('title').textContent = page.name;
    $('title').hidden = page.titleHidden || false;
    $('search').hidden = route === 'bookmarks';
    $('search').disabled = $('title').hidden;
    $('search').value = page.query || '';
    $('empty').hidden = true;
  }
  function activate() {
    const id = currentRoute();
    if (id !== route) {
      const old = pages.get(route), page = pages.get(id);
      if (!page) return;
      old.scroll = main.scrollTop;
      // WebKit resets the scroll offsets of elements removed from the document.
      old.innerScroll = [...old.content.querySelectorAll('.bookmark-sidebar,.bookmark-list,.model-choices')]
        .map(node => [node, node.scrollLeft, node.scrollTop]);
      old.query = $('search').value;
      old.titleHidden = $('title').hidden;
      old.focus = old.content.contains(document.activeElement) ? document.activeElement : null;
      old.leave?.();
      openMenu?.setOpen(false,true);
      openHint?.setOpen(false,true);
      window.perchClearSettingsSecrets();
      old.link.removeAttribute('aria-current');
      old.content.replaceWith(page.content);
      route = id;
      show(page);
      if (page.state) render(page.state, false);
      else if (page.built && state) render({...state, error: ''});
      else { state = undefined; $('status').hidden = true; }
      main.scrollTop = page.scroll || 0;
      for (const [node, left, top] of page.innerScroll || []) node.scrollTo(left, top);
      if (page.content.contains(page.focus)) page.focus.focus({preventScroll:true});
    }
    send('ready');
  }
  function navigate(id, url = pages.get(id)?.link.href) {
    const page = pages.get(id);
    if (!page) return false;
    if (url === location.href) return true;
    try { history.pushState(null, '', url); }
    catch { return false; }
    activate();
    return true;
  }
  function render(next, refresh = true) {
    const page = pages.get(route);
    state = next;
    if (refresh) {
      prepare(route);
      for (const update of page.bindings) update();
    }
    $('status').textContent = next.error ? '设置未生效：' + next.error : '';
    $('status').hidden = !next.error;
    filter();
  }
  $('search').addEventListener('input', () => { if (state) filter(); });
  window.addEventListener('popstate', activate);
  window.perchNavigateSettings = navigate;
  window.perchUpdate = next => {
    const page = pages.get(next.route);
    if (!page) return;
    if (next.route !== route) {
      if (next.receipt) page.receipt = next.receipt;
      return;
    }
    if (page.receipt && !next.receipt) next.receipt = page.receipt;
    page.receipt = null;
    page.state = next;
    render(next);
    // Build lightweight categories from the shared snapshot without fetching their data.
    for (const id of ['general', 'appearance', 'about']) prepare(id);
  };
  show(pages.get(route));
  send('ready');
})();
