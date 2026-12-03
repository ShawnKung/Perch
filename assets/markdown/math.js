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
    formulas = [];
    key = Array.from(crypto.getRandomValues(new Uint32Array(4)),n=>n.toString(16)).join('-');
    const html = marked.parse(text,options), captured = formulas;
    formulas = null;
    root.innerHTML = DOMPurify.sanitize(html,sanitizeOptions);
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
      } catch (_) { /* Invalid or unfinished TeX remains the original, selectable source. */ }
    }
  };
  const style = document.createElement('style');
  style.textContent = `
.perch-math{white-space:normal;overflow-wrap:normal}
.perch-math math{font-size:1.1em}
.perch-math-display{display:block;overflow-x:auto;max-width:100%;margin:.7em 0;padding:2px 0}
.perch-math-display math{min-width:max-content}
`;
  document.head.append(style);
})();
