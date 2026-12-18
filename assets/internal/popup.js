(() => {
  const animations = new WeakMap();
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  window.perchPopupOpen = panel => !panel.hidden && !panel.inert;
  window.perchFadePopup = (panel, open, {immediate = false, onClose, duration} = {}) => {
    if (open === window.perchPopupOpen(panel) && !immediate) return;
    const previous = animations.get(panel);
    const opacity = previous ? Number(getComputedStyle(panel).opacity) : open ? 0 : 1;
    previous?.cancel();
    animations.delete(panel);
    panel.inert = !open;
    const finish = () => {
      panel.hidden = !open;
      if (!open) onClose?.();
    };
    if (immediate || reducedMotion.matches || !panel.isConnected || opacity === Number(open)) {
      finish();
      return;
    }
    panel.hidden = false;
    const animation = panel.animate([{opacity}, {opacity: Number(open)}],
      {duration: (duration ?? (open ? 160 : 140)) * Math.abs(Number(open) - opacity),
       easing: open ? 'ease-out' : 'ease-in', fill: 'both'});
    animations.set(panel, animation);
    animation.finished.then(() => {
      if (animations.get(panel) !== animation) return;
      animations.delete(panel);
      finish();
      animation.cancel();
    }).catch(() => {});
  };
})();
