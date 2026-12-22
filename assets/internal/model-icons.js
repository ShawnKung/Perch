(() => {
  const families = [
    ['codex', /^(?:gpt|chatgpt|o[134])(?=$|[-_.\d])/, ['openai']],
    ['dsh', /^deepseek(?=$|[-_.\d]|[vr]\d)/, ['deepseek','deepseek-ai']],
    ['model-kimi', /^(?:kimi|moonshot)(?=$|[-_.\d]|[vk]\d)/, ['kimi','moonshot','moonshotai']],
    ['model-qwen', /^(?:qwen|qwq|qvq)(?=$|[-_.\d])/, ['qwen','qwenlm','tongyi','alibaba']],
    ['model-zhipu', /^(?:glm|chatglm)(?=$|[-_.\d])/, ['zhipu','zhipuai','z-ai','bigmodel']],
    ['claude', /^claude(?=$|[-_.\d])/, ['anthropic']],
    ['model-gemini', /^(?:gemini|gemma)(?=$|[-_.\d])/, ['gemini']],
    ['model-meta', /^(?:meta[-_])?llama(?=$|[-_.\d])/, ['meta-llama']],
    ['model-mistral', /^(?:mistral|mixtral|codestral|ministral|pixtral|devstral|magistral)(?=$|[-_.\d])/, ['mistralai','mistral']],
    ['model-grok', /^grok(?=$|[-_.\d])/, ['xai','x-ai']],
    ['model-minimax', /^minimax(?=$|[-_.\d])/, ['minimax']],
  ];
  function brand(name) {
    const parts = name.trim().toLowerCase().split('/').filter(Boolean);
    const model = (parts.pop() || '').split(':')[0];
    if (model === 'auto') return 'model-auto';
    const family = families.find(([,pattern]) => pattern.test(model));
    if (family) return family[0];
    for (const part of parts.reverse()) {
      const namespace = families.find(([, ,aliases]) => aliases.includes(part));
      if (namespace) return namespace[0];
    }
  }
  window.perchModelIcon = (name, id = '') => {
    const icon = document.createElement('span');
    icon.className = 'perch-agent-icon perch-model-icon';
    icon.dataset.brand = brand(name) || (id && id !== name && brand(id)) || 'model-custom';
    icon.setAttribute('aria-hidden', 'true');
    return icon;
  };
})();
