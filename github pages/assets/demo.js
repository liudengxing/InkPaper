'use strict';
// One shared demo for narrow and wide screens. Answers are paired with sample questions.
const features = [
  [tr('随手记','Quick note'),tr('想到就写。','Catch an idea.'),tr('在下方写一句话，或搜索已经记下的内容。','Add a thought at the bottom, or search your notes.')],
  [tr('随机漫步','Wander'),tr('顺着一句话，找到另一段记忆。','Follow a thread.'),tr('点开相连的笔记，自己选一条漫步路线。','Open a connected note to see what links them. Drag to pan.')],
  [tr('随机回顾','Revisit'),tr('换一批，再读一遍。','A second look.'),tr('从旧笔记里随机翻出几条，也能重温那年今日。','Rediscover a few old notes or look back on this day.')],
  [tr('AI 洞察','Insights'),tr('同一批记录，六个视角。','Six ways to reflect.'),tr('选一个视角，看看同一组散步日记会给你什么启发。','Pick a lens for the same set of walking journals.')],
  [tr('问笔记','Ask Notes'),tr('过去的你，或许写过答案。','Ask your past self.'),tr('点一个问题，看看示例笔记怎样变成一段回答。','Pick a question to see an answer based on sample notes.')],
  [tr('微信读书','WeRead'),tr('让书摘回到笔记里。','Keep your highlights.'),tr('选择示例划线，把它和读书想法一起收进卡片。','Select a highlight to turn it and a reflection into a note.')],
];
const samples = [
  tr('下班从河边绕了一圈。走到桥下，突然想清楚了开篇怎么写。','Took the river path home. By the bridge, I knew how to start the essay.'),
  tr('今天试着把手机调成飞行模式，安静地写了半小时。','Wrote for half an hour with my phone in airplane mode.'),
  tr('想把每天散步时冒出来的念头，攒成一本小册子。','I could turn my notes from daily walks into a little book.'),
  tr('决定每天午后出门走十五分钟。','Decided to take a fifteen-minute walk every afternoon.'),
  tr('读完《飞鸟集》，想抄下几句关于树的诗。','Finished Stray Birds. I want to copy a few lines about trees.'),
  tr('今天换了一条回家的路，遇到一家旧书店。','Took a new route home and found a secondhand bookshop.')
];
const questions = [
  [tr('我最近一个月反复思考的是什么？','What kept coming up this month?'),tr('你反复写到散步和写作。走到桥下想出了开篇，后来又想把路上的念头编成小册子。','Walking and writing keep coming up. You found an opening line by the bridge, then imagined a booklet of thoughts from your walks.')],
  [tr('这半年，我对工作的态度有什么变化？','How has my attitude to work changed?'),tr('这些笔记里，你开始给专注留出时间，比如关掉通知写半小时。关于上半年的工作记录太少，还看不出长期变化。','You started protecting time for focused work, like writing offline for half an hour. There aren’t enough earlier entries to tell how your attitude changed.')],
  [tr('我想做却还没开始的事有哪些？','What ideas have I left on the shelf?'),tr('你提到想把散步时的念头做成小册子，也想抄几首关于树的诗。后面的笔记里还没看到进展。','You mentioned making a booklet from your walks and copying poems about trees. Later notes don’t mention progress on either idea.')]
];
function button(label, action, style) {
  const el = element('button', label, style);
  el.type = 'button';
  el.onclick = action;
  return el;
}
function showAnswer(container, index, animate) {
  const text = questions[index][1];
  clearInterval(container.timer);
  container.textContent = '';
  if (!animate || matchMedia('(prefers-reduced-motion: reduce)').matches) {
    container.textContent = text;
    return;
  }
  let length = 0;
  container.timer = setInterval(() => {
    length += en ? 3 : 1;
    container.textContent = text.slice(0, length);
    if (length >= text.length) clearInterval(container.timer);
  }, 22);
}
function ask(list, answer, onQuestion) {
  const choose = (i, animate) => {
    Array.from(list.children).forEach((item,j) => item.setAttribute('aria-pressed', String(i===j)));
    if (onQuestion) onQuestion(i,animate);
    else showAnswer(answer,i,animate);
  };
  questions.forEach(([q],i) => list.append(button(q, () => choose(i,true), 'question')));
  choose(0,false);
}
ask(byId('questions'), byId('answer'));

const key = 'inkpaper-demo-notes';
let saved = [];
try {
  const stored = JSON.parse(localStorage.getItem(key));
  // Remove only the paired test entries from the previous local preview.
  const localPreview = location.protocol === 'file:' || ['localhost','127.0.0.1','[::1]'].includes(location.hostname);
  if (localPreview && Array.isArray(stored) &&
      stored[0]?.time === '16:31' && stored[0].text === '123123' &&
      stored[1]?.time === '16:31' && stored[1].text === '测试') {
    stored.splice(0,2);
    storage.write(key,JSON.stringify(stored));
  }
  if (Array.isArray(stored)) saved = stored.filter(n => typeof n?.text === 'string').slice(0,20);
} catch { /* Start with samples if local storage is unavailable. */ }
const demo = byId('demo');
const choices = byId('choices');
const screens = demo.querySelector('.phone-screens');
const searchButton = demo.querySelector('.phone-search');
const phoneMenu = byId('phone-menu');
const options = byId('phone-options');
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
if (en) demo.querySelectorAll('[data-label]').forEach(b => b.ariaLabel=b.dataset.label);
const note = (text, label) => {
  const card = element('div', null, 'note');
  const head = element('small',label);
  head.append(element('span','···'));
  card.append(head, element('p',text));
  return card;
};
function compose(panel, openSearch) {
  const chips = byId('shortcuts').content.firstElementChild.cloneNode(true);
  chips.querySelectorAll('button').forEach(b => {
    const target = Number(b.dataset.step);
    b.querySelector('span').textContent = features[target][0];
    b.onclick = () => selectFeature(target);
  });
  const search = element('input');
  search.id = 'demo-search';
  search.hidden = true;
  search.type = 'search';
  search.ariaLabel = search.placeholder = tr('搜索笔记…','Search notes…');
  const notes = element('div',null,'notes');
  const form = element('form',null,'composer');
  const input = element('input');
  input.ariaLabel = input.placeholder = tr('记点什么…','Write a note…');
  input.maxLength = 140;
  const send = element('button','+');
  send.ariaLabel = tr('保存笔记','Save note');
  const initial = samples.map((text,i) => ({text,time:['18:20','12:00','09:15','05-08','04-12','03-19'][i]}));
  function draw(animate=false) {
    notes.classList.toggle('stagger',animate);
    notes.replaceChildren();
    const matching = (saved.length ? saved : initial).filter(n => n.text.toLowerCase().includes(search.value.trim().toLowerCase()));
    for (const n of matching) notes.append(note(n.text,n.time));
    if (!matching.length) notes.append(element('p',tr('没有找到匹配的笔记','No matches')));
    notes.scrollTop = 0;
  }
  form.onsubmit = e => {
    e.preventDefault();
    const text = input.value.trim();
    if (!text) return;
    const time = new Date().toTimeString().slice(0,5);
    saved = [{text,time}, ...(saved.length ? saved : initial)].slice(0,20);
    if (!storage.write(key, JSON.stringify(saved))) byId('hint').textContent = tr('浏览器未允许保存，内容仅在本页保留。','Storage unavailable. Notes will last for this page only.');
    input.value = search.value = '';
    notes.prepend(note(text,time));
    if (!search.hidden) toggleSearch(false);
    else if (notes.children.length > saved.length) notes.lastChild.remove();
    notes.scrollTop = 0;
    notes.firstChild.classList.add('new-note');
  };
  function toggleSearch(open) {
    search.hidden = !open;
    searchButton.setAttribute('aria-expanded',String(open));
    if (open) search.focus();
    else {
      search.value = '';
      draw();
    }
  }
  search.oninput = () => draw();
  search.onkeydown = e => {
    if (e.key === 'Escape') { toggleSearch(false); searchButton.focus(); }
  };
  searchButton.onclick = () => toggleSearch(search.hidden);
  form.append(send,input);
  panel.append(chips,search,notes,form);
  draw(true);
  if (openSearch) toggleSearch(true);
}
function wander(panel) {
  const canvas = element('div',null,'map');
  const nodes = element('div',null,'nodes');
  const why = element('p',null,'why');
  let current = 0;
  const route = [0,2,3,5];
  const excerpts = en ? {
    0:'I found my opening line on a walk by the river.',
    2:'A booklet of ideas from my walks.',
    3:'Walk for fifteen minutes after lunch.',
    5:'A new route led to an old bookshop.'
  } : samples;
  const links = document.createElementNS('http://www.w3.org/2000/svg','svg');
  links.setAttribute('aria-hidden','true');
  // Draw in CSS pixels so the strokes stay continuous at every phone height.
  function connect() {
    const middle = el => el.offsetTop + el.offsetHeight / 2;
    const y = middle(nodes.querySelector('b'));
    const x = links.clientWidth / 2;
    const branches = Array.from(nodes.querySelectorAll('button'), target =>
      `<path pathLength="1" d="M${x} ${y}V${middle(target)}H${2*x}"/>`);
    links.innerHTML = `<path pathLength="1" d="M0 ${y}H${x}"/>${branches.join('')}<circle cx="${x}" cy="${y}" r="3"/>`;
  }
  function draw() {
    const next = route.filter(i=>i!==current);
    const dates = ['05-18','','05-12','05-04','','04-29'];
    const source = element('b',excerpts[current]);
    source.prepend(element('small',dates[current]));
    nodes.replaceChildren(links,source);
    for (const i of next) {
      const item = button(excerpts[i],()=>{ current=i; draw(); });
      item.prepend(element('small',dates[i]));
      item.append(element('span', i===0 || i===2 ? tr('散步 · 写作','Walks · Writing') : tr('日常 · 散步','Daily walks')));
      nodes.append(item);
    }
    connect();
    why.textContent = tr('关联线索 · ','Shared idea · ') + (current===0 || current===2 ? tr('散步与写作','Walking and writing') : tr('日常散步','Everyday walks'));
  }
  let start, x=0, y=0, dragged=false;
  canvas.onpointerdown = e => {
    start=[e.clientX-x,e.clientY-y];
    dragged=false;
  };
  canvas.onpointermove = e => {
    if (!start || !e.buttons) return;
    if (!dragged && Math.hypot(e.clientX-start[0]-x,e.clientY-start[1]-y)<6) return;
    dragged=true;
    const bound = n => Math.max(-32, Math.min(32,n));
    x=bound(e.clientX-start[0]); y=bound(e.clientY-start[1]);
    nodes.style.transform='translate('+x+'px,'+y+'px)';
  };
  canvas.onpointerup = canvas.onpointercancel = canvas.onpointerleave = () => { start=null; };
  canvas.addEventListener('click', e => {
    if (dragged && e.detail) e.stopPropagation();
  }, true);
  canvas.append(nodes);
  panel.append(canvas,why);
  draw();
  const resize = new ResizeObserver(connect);
  resize.observe(nodes);
  return () => resize.disconnect();
}
function review(panel) {
  const list = element('div',null,'notes stagger');
  let start = 0;
  function draw() {
    list.replaceChildren();
    for (let i=0;i<4;i++) list.append(note(samples[(start+i)%samples.length],i===0 ? tr('那年今日','On this day') : ['','05-08','03-19','02-12'][i]));
    start = (start+2+Math.floor(Math.random()*3))%samples.length;
  }
  panel.append(list,button(tr('换一批 ↻','Shuffle ↻'),draw,'action'));
  draw();
}
function insights(panel) {
  const lenses = en ? ['Dig deeper','Values','Inversion','Second order','CBT','MBTI'] :
    ['深度挖掘','价值澄清','逆向思考','二阶思考','CBT 自我观察','MBTI 探索'];
  const ideas = en ? [
    'Walking gives you a pause between gathering ideas and putting them into words.',
    'Your notes place quiet time and creative freedom above the number of words written.',
    'What would make it hard to write? Your entries suggest interruptions and a rigid routine.',
    'Saving one line per walk could give you material for the booklet you imagined.',
    'Notice how a change of setting affects the thought “I have nothing to write.”',
    'You seem to enjoy reflecting alone. Does a conversation ever help as much as a walk?'
  ] : [
    '散步给你留了一段空白。在收集素材和动笔之间，你需要一点让想法成形的时间。',
    '比起写了多少字，你似乎更在意能否拥有一段安静、自由的时间。',
    '什么会让你写不下去？笔记里反复出现的线索是通知打断和一成不变的路线。',
    '每次散步留下一句话，几个月后就可能积累出那本小册子的素材。',
    '当「写不出来」的念头出现时，试着记录换个环境前后的情绪变化。',
    '独处散步似乎有助于你整理思绪。也可以观察和别人聊天时，会不会出现类似的灵感。'
  ];
  const group = element('div',null,'lenses');
  const result = element('div');
  function select(i) {
    Array.from(group.children).forEach((b,j)=>b.setAttribute('aria-pressed', String(i===j)));
    result.replaceChildren(note(ideas[i],lenses[i]));
  }
  lenses.forEach((name,i)=>{
    const lens=button(name,()=>select(i));
    lens.style.setProperty('--order',i);
    group.append(lens);
  });
  panel.append(element('p',tr('散步日记 · 选择洞察视角','Walking journal · Choose a lens')),group,result);
  select(0);
}
function chat(panel) {
  const group = element('div');
  const history = element('div',null,'chat-history');
  const bubble = element('p',null,'bubble');
  const answer = element('div',null,'reply');
  const bar = element('div',null,'ask-bar');
  const draft = element('span');
  const replay = button('↑',()=>play(selected,true));
  replay.ariaLabel = tr('重播当前问答','Replay answer');
  const placeholder = tr('问问你的笔记…','Ask about your notes…');
  bar.append(draft,replay);
  const whale = element('img');
  whale.src='assets/whale.png';
  whale.alt='';
  whale.className='whale';
  const foot = element('div',null,'chat-foot');
  foot.append(whale,bar);
  history.append(element('b',tr('就你的笔记问点什么','Ask about your notes')),group,bubble,answer);
  panel.append(history,foot);
  let selected;
  function play(i,manual) {
    selected=i;
    clearTimeout(panel.typing);
    const [q,a]=questions[i];
    bubble.hidden=answer.hidden=true;
    history.scrollTop=0;
    const finish = () => {
      draft.textContent=placeholder;
      bar.classList.remove('typing');
      bubble.textContent=q;
      answer.replaceChildren(...a.split(/(?<=。)|(?<=\. )/).filter(Boolean).map(s=>element('p',s)));
      answer.append(element('small',tr('依据 6 条示例笔记','Based on 6 sample notes')));
      bubble.hidden=answer.hidden=false;
      if (history.scrollHeight > history.clientHeight) history.scrollTop=history.scrollHeight;
    };
    if (reduced.matches) { finish(); return; }
    bar.classList.add('typing');
    let n=0;
    function type() {
      n+=en ? 2 : 1;
      draft.textContent=q.slice(0,n);
      draft.scrollLeft=draft.scrollWidth;
      panel.typing=setTimeout(n<q.length ? type : finish,n<q.length ? 44 : 250);
    }
    draft.textContent='';
    panel.typing=setTimeout(type,manual ? 0 : 420);
  }
  ask(group,answer,play);
  return () => clearTimeout(panel.typing);
}
function reading(panel) {
  const lines = en ? ['Stray birds of summer come to my window to sing and fly away.', 'The world puts off its mask of vastness to its lover.'] :
    ['夏天的飞鸟，飞到我的窗前唱歌，又飞去了。','世界对着它的爱人，把它浩瀚的面具揭下了。'];
  const notes = en ? ['A visitor can leave a memory in a single line.', 'Small details make a place feel like home.'] :
    ['一首小诗，能让人记起整个夏天。','想记下那些让陌生城市变熟悉的小事。'];
  const book = tr('《飞鸟集》 · 泰戈尔','Stray Birds · Tagore');
  const result = element('div');
  panel.append(element('b',book));
  lines.forEach((line,i)=>panel.append(button(line,()=>{
    result.replaceChildren(note('“'+line+'”\n\n'+notes[i],tr('已生成示例笔记','Sample note created')));
  },'highlight')));
  panel.append(result);
}
const renderers = [compose,wander,review,insights,chat,reading];
let index=0;
let leaveScreen;
function menuVisible(open) {
  options.hidden=!open;
  phoneMenu.setAttribute('aria-expanded',String(open));
}
phoneMenu.onclick=()=>menuVisible(options.hidden);
demo.addEventListener('keydown',event=>{
  if(event.key==='Escape' && !options.hidden) {menuVisible(false); phoneMenu.focus();}
});
document.addEventListener('click',event=>{
  if(!options.hidden && !phoneMenu.contains(event.target)) menuVisible(false);
});
demo.querySelector('.phone-title').onclick=()=>selectFeature(0);
byId('phone-ai').onclick=()=>selectFeature(4);
function selectFeature(next, openSearch=false) {
  const direction=next<index ? -1 : 1;
  index = (next + features.length) % features.length;
  menuVisible(false);
  leaveScreen?.();
  const [name,heading,hint] = features[index];
  Array.from(choices.children).forEach((btn,i)=>btn.setAttribute('aria-pressed',String(i===index)));
  const selected = choices.children[index];
  choices.scrollLeft = selected.offsetLeft - (choices.clientWidth-selected.offsetWidth)/2;
  byId('count').textContent = [index+1,features.length].map(n=>String(n).padStart(2,'0')).join(' / ');
  byId('progress').textContent = name;
  byId('demo-heading').textContent = heading;
  byId('hint').textContent = hint;
  searchButton.setAttribute('aria-expanded','false');
  searchButton.onclick=()=>selectFeature(0,true);
  demo.querySelector('.phone-title span').textContent=index===0 ? 'InkPaper' : name;
  screens.querySelectorAll('[inert]').forEach(el=>el.remove());
  const previous=screens.lastElementChild;
  if (previous && !reduced.matches) {
    const exit=previous.animate([{opacity:1},{opacity:0,transform:'translateY('+(-18*direction)+'px)'}],
      {duration:240,easing:'ease',fill:'forwards'});
    previous.inert=true;
    previous.querySelector('[id]')?.removeAttribute('id');
    exit.onfinish=()=>previous.remove();
  } else screens.replaceChildren();
  const panel = element('div', null, 'screen view-'+index);
  screens.append(panel);
  leaveScreen=renderers[index](panel,openSearch);
  if (previous && !reduced.matches) {
    panel.animate([{opacity:0,transform:'translateY('+(18*direction)+'px)'},{opacity:1,transform:'none'}],
      {duration:420,easing:'ease'});
    document.querySelector('.caption').animate([{opacity:0,transform:'translateY(20px)'},{opacity:1,transform:'none'}],
      {duration:450,easing:'ease'});
  }
}
features.forEach(([name],i)=>{
  options.append(button(name,()=>selectFeature(i)));
  const btn = button(name,()=>selectFeature(i));
  btn.prepend(element('span','0'+(i+1)));
  choices.append(btn);
});
byId('prev').ariaLabel=tr('上一个功能','Previous demo');
byId('next').ariaLabel=tr('下一个功能','Next demo');
byId('prev').onclick=()=>selectFeature(index-1);
byId('next').onclick=()=>selectFeature(index+1);
byId('demo-reset').onclick=()=>{
  saved=[];
  storage.write(key,null);
  selectFeature(0);
};
document.querySelectorAll('[data-demo]').forEach(a=>{
  a.onclick=()=>selectFeature(Number(a.dataset.demo));
});
let touch;
demo.addEventListener('touchstart', e=>{
  touch = e.target.closest('input,.map') || e.touches.length !== 1 ? null : e.touches[0];
},{passive:true});
demo.addEventListener('touchend', e=>{
  if (!touch) return;
  const dx=e.changedTouches[0].clientX-touch.clientX;
  const dy=e.changedTouches[0].clientY-touch.clientY;
  if (Math.abs(dx)>55 && Math.abs(dx)>Math.abs(dy)*1.5) selectFeature(index+(dx<0?1:-1));
  touch=null;
},{passive:true});
selectFeature(0);
if ('IntersectionObserver' in window) {
  const observer=new IntersectionObserver(entries=>{
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      entry.target.classList.add('entered');
      observer.unobserve(entry.target);
    }
  },{threshold:.12});
  document.querySelectorAll('.benefits,.section-intro,.playground,#ai,#transfer,#local,#changelog,#faq,#download').forEach(el=>observer.observe(el));
} else document.querySelector('.playground').classList.add('entered');
