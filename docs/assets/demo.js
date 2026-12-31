(() => {
  const gallery = document.querySelector('[data-dh-demo]');
  if (!gallery) return;

  // Without JavaScript the links jump to four ordinary, full-size screenshot links.
  const strip = gallery.querySelector('.shot-tabs');
  const tabs = [...strip.querySelectorAll('a')];
  const panels = tabs.map(tab => document.getElementById(tab.hash.slice(1)));
  const viewer = gallery.querySelector('dialog');
  const viewport = viewer.querySelector('.viewer-scroll');
  const picture = viewport.querySelector('img');
  const size = viewer.querySelector('[data-size]');
  const actualSize = size.textContent;

  function select(index, moveFocus = false) {
    tabs.forEach((tab, i) => {
      tab.setAttribute('aria-selected', String(i === index));
      tab.tabIndex = i === index ? 0 : -1;
      panels[i].hidden = i !== index;
    });
    if (moveFocus) tabs[index].focus({ preventScroll: true });
  }

  strip.setAttribute('role', 'tablist');
  tabs.forEach((tab, i) => {
    const panel = panels[i];
    tab.setAttribute('role', 'tab');
    tab.setAttribute('aria-controls', panel.id);
    panel.setAttribute('role', 'tabpanel');
    panel.setAttribute('aria-labelledby', tab.id);
    tab.addEventListener('click', event => {
      event.preventDefault();
      select(i, true);
    });
    tab.addEventListener('keydown', event => {
      if (event.altKey || event.metaKey || event.ctrlKey) return;
      const next = {
        ArrowLeft: (i + tabs.length - 1) % tabs.length,
        ArrowRight: (i + 1) % tabs.length,
        Home: 0, End: tabs.length - 1, ' ': i
      }[event.key];
      if (next === undefined) return;
      event.preventDefault();
      select(next, true);
    });
    panel.querySelector('.shot-link').addEventListener('click', event => {
      if (!viewer.showModal || event.metaKey || event.ctrlKey || event.shiftKey) return;
      event.preventDefault();
      const source = panel.querySelector('img');
      picture.src = source.src;
      picture.alt = source.alt;
      viewer.querySelector('strong').textContent = tab.textContent;
      zoom(false);
      viewer.showModal();
    });
  });

  function zoom(actual) {
    viewport.classList.toggle('actual', actual);
    size.textContent = actual ? size.dataset.fit : actualSize;
    viewport.scrollTo(0, 0);
  }

  size.addEventListener('click', () => zoom(!viewport.classList.contains('actual')));
  picture.addEventListener('click', () => size.click());
  viewer.querySelector('[data-close]').addEventListener('click', () => viewer.close());
  viewer.addEventListener('click', event => {
    if (event.target === viewer || event.target === viewport) viewer.close();
  });
  // Modal dialogs handle Escape, focus trapping and focus return natively.
  select(Math.max(0, panels.findIndex(panel => '#' + panel.id === location.hash)));
})();
