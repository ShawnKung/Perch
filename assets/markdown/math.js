(() => {
  // Tokenize before CommonMark consumes TeX escapes and underscores.
  const delimiters = [
    {left:'$$',right:'$$',display:true},
    {left:'\\[',right:'\\]',display:true},
    {left:'\\(',right:'\\)',display:false},
    {left:'$',right:'$',display:false}
  ];
  const escape = value => value.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
  let formulas, key;
  function formula(src, block = false) {
    const indent = block ? /^ {0,3}/.exec(src)[0].length : 0;
    const value = src.slice(indent);
    const delimiter = delimiters.find(d => (!block || d.display) && value.startsWith(d.left));
    if (!delimiter || (delimiter.left === '$' && /^[\s$]/.test(value.slice(1)))) return;
    let depth = 0;
    for (let i = delimiter.left.length; i < value.length; i++) {
      if (delimiter.left === '$' && value[i] === '\n') return;
      if (delimiter.left === '$' && !depth && value[i] === '`') return;
      if (!depth && value.startsWith(delimiter.right,i)) {
        if (delimiter.left === '$' && (/\s/.test(value[i-1]) || /\d/.test(value[i+1] || ''))) return;
        const end = i + delimiter.right.length;
        if (block && !/^[ \t]*(?:\n|$)/.test(value.slice(end))) return;
        const text = value.slice(delimiter.left.length,i).trim();
        if (!text) return;
        const raw = src.slice(0,indent+end);
        return {type:block ? 'mathBlock' : 'mathInline',raw,text,display:delimiter.display};
      }
      if (value[i] === '\\') {i++;continue;}
      if (value[i] === '{') depth++;
      if (value[i] === '}') depth = Math.max(0,depth-1);
    }
    if (delimiter.left !== '$' || !/^\d/.test(value.slice(1)))
      return {type:block ? 'mathBlock' : 'mathInline',raw:src,incomplete:true};
  }
  function placeholder(token) {
    if (!formulas) return escape(token.raw);
    // Nonces keep model-authored HTML from impersonating parser-generated slots.
    const id = key + ':' + formulas.length;
    formulas.push({...token,id});
    return '<span data-perch-math="'+id+'">'+escape(token.raw)+'</span>' + (token.type === 'mathBlock' ? '\n' : '');
  }
  marked.use({hooks:{emStrongMask(src) {
    // Outer emphasis must not pair with underscores or asterisks inside TeX.
    const starts = /\$|\\[([]/g;
    let match, result = '', end = 0;
    while ((match = starts.exec(src))) {
      const token = formula(src.slice(match.index));
      if (!token || token.incomplete) continue;
      result += src.slice(end,match.index) + '[' + 'a'.repeat(token.raw.length-2) + ']';
      end = match.index + token.raw.length;
      starts.lastIndex = end;
    }
    return result + src.slice(end);
  }},extensions:[
    {name:'mathBlock',level:'block',
      start(src) {return /(?:^|\n) {0,3}(?:\$\$|\\\[)/.exec(src)?.index;},
      tokenizer(src) {return formula(src,true);},renderer:placeholder},
    {name:'mathInline',level:'inline',
      start(src) {return /\$|\\[([]/.exec(src)?.index;},
      tokenizer(src) {return formula(src);},renderer:placeholder}
  ]});
  window.perchRenderMarkdown = (root,text,options,sanitizeOptions) => {
    window.preserveTableSizes?.(root);
    formulas = [];
    key = Array.from(crypto.getRandomValues(new Uint32Array(4)),n=>n.toString(16)).join('-');
    const html = marked.parse(text,options), captured = formulas;
    formulas = null;
    root.innerHTML = DOMPurify.sanitize(html,{
      ...sanitizeOptions, FORBID_ATTR:[...(sanitizeOptions?.FORBID_ATTR || []),'data-perch-tex']
    });
    const slots = new Map(Array.from(root.querySelectorAll('[data-perch-math]'),el=>[el.dataset.perchMath,el]));
    // Macro definitions belong to this message render, never to another conversation.
    const macros = {};
    for (const token of captured) {
      const element = slots.get(token.id);
      if (!element) continue;
      element.removeAttribute('data-perch-math');
      if (token.incomplete || !window.katex) continue;
      try {
        const rendered = katex.renderToString(token.text,{
          output:'mathml',displayMode:token.display,trust:false,macros,maxSize:10,maxExpand:1000
        });
        element.innerHTML = rendered;
        // Native MathML lays out the fraction/matrix; annotation is metadata, not answer text.
        element.querySelectorAll('annotation').forEach(node=>node.remove());
        element.className = token.display ? 'perch-math perch-math-display' : 'perch-math';
        element.dataset.perchTex = token.raw;
      } catch (_) { /* Invalid or unfinished TeX remains the original, selectable source. */ }
    }
  };
  document.addEventListener('copy',event => {
    const selection = getSelection();
    if (!event.clipboardData || !selection?.rangeCount || selection.isCollapsed) return;
    const range = selection.getRangeAt(0).cloneRange();
    const math = '[data-perch-tex]';
    const element = node => node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
    const first = element(range.startContainer)?.closest(math);
    const last = element(range.endContainer)?.closest(math);
    if (!first && !last &&
        !Array.from(element(range.commonAncestorContainer)?.querySelectorAll(math) || [])
          .some(formula => range.intersectsNode(formula))) return;
    // A fraction or matrix is one TeX expression even when selection ends inside its layout.
    if (first) range.setStartBefore(first);
    if (last) range.setEndAfter(last);
    const copy = document.createElement('div');
    copy.append(range.cloneContents());
    copy.querySelectorAll('[hidden],.code-tools,.table-tools,.diagram-toolbar,.diagram-source,#quote-selection')
      .forEach(node => node.remove());
    copy.querySelectorAll('details:not([open])')
      .forEach(node => node.replaceWith(...node.querySelectorAll(':scope > summary')));
    copy.innerHTML = DOMPurify.sanitize(copy.innerHTML,{
      ALLOWED_TAGS:['a','b','blockquote','br','code','dd','div','dl','dt','em','h1','h2','h3','h4','h5','h6','hr',
        'i','li','ol','p','pre','s','span','strong','sub','sup','table','tbody','td','th','thead','tr','u','ul'],
      ALLOWED_ATTR:['class','href','colspan','rowspan','start','data-perch-tex'], ALLOW_DATA_ATTR:false
    });
    copy.querySelectorAll(math).forEach(formula => {
      const source = document.createElement(formula.classList.contains('perch-math-display') ? 'div' : 'span');
      source.style.whiteSpace = 'pre-wrap';
      source.textContent = formula.dataset.perchTex;
      formula.replaceWith(source);
    });
    copy.querySelectorAll('[class]').forEach(node => node.removeAttribute('class'));
    // innerText keeps rendered paragraph, table and code breaks; detached nodes return textContent.
    copy.style.cssText = 'position:fixed;left:-100000px;top:0;width:100vw';
    document.body.append(copy);
    try {
      event.clipboardData.setData('text/plain',copy.innerText);
      event.clipboardData.setData('text/html',copy.innerHTML);
      event.preventDefault();
    } finally { copy.remove(); }
  });
  const style = document.createElement('style');
  style.textContent = `
/* WebKit may map both sides of a display formula to the same MathML caret.
   Select the wrapper as one expression, matching the TeX clipboard format. */
.perch-math{white-space:normal;overflow-wrap:normal;-webkit-user-select:all;user-select:all}
.perch-math math{font-size:1.1em}
.perch-math-display{display:block;overflow-x:auto;max-width:100%;margin:.7em 0;padding:2px 0}
.perch-math-display math{min-width:max-content}
`;
  document.head.append(style);
})();
