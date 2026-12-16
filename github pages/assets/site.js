'use strict';
const root = document.documentElement;
const byId = id => document.getElementById(id);
const en = root.lang === 'en';
const tr = (zh, english) => en ? english : zh;
const archive = document.body.classList.contains('archive');
const storage = {
  write(key, value) {
    try {
      if (value == null) localStorage.removeItem(key);
      else localStorage.setItem(key, value);
      return true;
    } catch { return false; }
  }
};

if (en) {
  document.querySelectorAll('[data-en]').forEach(el => el.textContent = el.dataset.en);
  document.title = archive ? 'Release notes · InkPaper' : 'InkPaper · Your notes. Yours to keep.';
  byId('lang').lang = 'zh-CN';
  byId('toggle').ariaLabel = 'Menu';
  if (!archive) {
    document.querySelector('.home').alt = 'InkPaper home screen';
    document.querySelector('figure img').alt = 'Scan to open downloads';
    byId('choices').ariaLabel = 'Feature demos';
  }
}
byId('lang').onclick = () => {
  const choice = en ? 'zh-CN' : 'en';
  storage.write('inkpaper-lang', choice);
  const url = new URL(location.href);
  url.searchParams.set('lang', choice);
  location.assign(url);
};
if (location.search.includes('lang=')) {
  document.querySelectorAll('a[href^="index.html"], a[href^="changelog.html"]').forEach(a => {
    const url = new URL(a.href);
    url.searchParams.set('lang', root.lang);
    a.href = url;
  });
}
const system = matchMedia('(prefers-color-scheme: dark)');
const theme = byId('theme');
function showTheme() {
  const mode = root.dataset.theme || (system.matches ? 'dark' : 'light');
  root.dataset.mode = mode;
  theme.innerHTML = mode === 'dark'
    ? '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M19 5l-1.5 1.5m-11 11L5 19"/></svg>'
    : '<svg viewBox="0 0 24 24"><path d="M21 13A9 9 0 0 1 11 3a9 9 0 1 0 10 10Z"/></svg>';
  theme.title = theme.ariaLabel = root.dataset.theme && system.matches !== (mode === 'dark') ? tr('跟随系统主题','Use system theme')
    : mode === 'dark' ? tr('切换浅色','Use light theme') : tr('切换深色','Use dark theme');
}
theme.onclick = () => {
  const next = root.dataset.mode === 'dark' ? 'light' : 'dark';
  if (next === (system.matches ? 'dark' : 'light')) delete root.dataset.theme;
  else root.dataset.theme = next;
  storage.write('inkpaper-theme', root.dataset.theme);
  showTheme();
};
system.addEventListener('change', showTheme);
showTheme();

const toggle = byId('toggle');
function menu(open) {
  toggle.setAttribute('aria-expanded', String(open));
  byId('menu').classList.toggle('open', open);
}
toggle.onclick = () => menu(toggle.getAttribute('aria-expanded') !== 'true');
document.addEventListener('click', e => { if (!toggle.contains(e.target)) menu(false); });
document.addEventListener('keydown', e => {
  if (e.key === 'Escape' && byId('menu').classList.contains('open')) {
    menu(false);
    toggle.focus();
  }
});

const project = window.INKPAPER_PROJECT;
const data = window.INKPAPER_RELEASES;
if (!archive) {
  if (Number.isInteger(project?.stars)) byId('stars').textContent = '★ ' + project.stars;
  if (project?.apk && project.version === document.querySelector('[data-version]').textContent) {
    document.querySelectorAll('[data-apk]').forEach(a => a.href = project.apk);
    byId('size').textContent = ' · ' + (project.size / 1048576).toFixed(1) + ' MiB';
  } else {
    document.querySelectorAll('[data-apk] span').forEach(s => s.textContent = tr('前往 GitHub 下载','Get it on GitHub'));
  }
}
function element(tag, value, style) {
  const el = document.createElement(tag);
  if (value != null) el.textContent = value;
  if (style) el.className = style;
  return el;
}
if (data?.releases?.length) {
  const list = byId('releases');
  list.replaceChildren();
  let shown = 0;
  function loadReleases() {
    for (const r of data.releases.slice(shown, shown + (archive ? 10 : 1))) {
      const entry = element('article', null, 'release');
      const heading = element(archive ? 'h2' : 'h3', 'v' + r.version);
      heading.append(element('time', r.date));
      entry.append(heading);
      const notes = element('div');
      const translation = en && data.english?.[r.version];
      if (en && !translation) notes.append(element('small', 'Available in Chinese only'));
      for (const cat of translation || r.categories) {
        const row = element('div', null, 'category');
        row.append(element('b', cat.name));
        const items = element('div');
        for (const item of cat.items) {
          const p = element('p');
          if (item.title) p.append(element('strong', item.title + ' '));
          p.append(item.text);
          items.append(p);
        }
        row.append(items);
        notes.append(row);
      }
      entry.append(notes);
      list.append(entry);
      shown++;
    }
    if (archive) byId('more').hidden = shown >= data.releases.length;
  }
  if (archive) {
    byId('more').onclick = loadReleases;
    if (en) byId('full-log').href = byId('full-log').href.replace('CHANGELOG.md', 'CHANGELOG.en.md');
  }
  loadReleases();
}
