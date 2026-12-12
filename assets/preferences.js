// Apply the visitor's choice before the first paint. Otherwise follow the system.
try {
  const preference = localStorage.getItem('inkpaper-theme');
  if (['light', 'dark'].includes(preference)) document.documentElement.dataset.theme = preference;
  if (localStorage.getItem('inkpaper-lang') === 'en') document.documentElement.lang = 'en';
} catch { /* Private browsing may disable storage. */ }
const requestedLanguage = new URLSearchParams(location.search).get('lang');
if (['zh-CN', 'en'].includes(requestedLanguage)) document.documentElement.lang = requestedLanguage;
document.documentElement.dataset.mode = document.documentElement.dataset.theme ||
  (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light');
