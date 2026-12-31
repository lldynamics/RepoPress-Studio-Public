import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

const source = name => readFileSync(new URL(
  '../../Sources/PersonalSitePublisherMac/Resources/workbench-' + name + '.js', import.meta.url
), 'utf8');

function element() {
  const attributes = new Map(), classes = new Set();
  return Object.assign(new EventTarget(), {
    children: [], dataset: {}, classList: {add:key=>classes.add(key), remove:key=>classes.delete(key), contains:key=>classes.has(key)},
    setAttribute(key, value) { attributes.set(key, value); },
    getAttribute(key) { return attributes.get(key); },
    hasAttribute(key) { return attributes.has(key); },
    removeAttribute(key) { attributes.delete(key); },
    append(child) { this.children.push(child); child.parentNode = this; this.firstElementChild ||= child; },
    replaceWith(next) { const list = this.parentNode; list.children[list.children.indexOf(this)] = next; next.parentNode = list; }
  });
}

test('toolbar refreshes on the exact width that fits the next pinned tool', () => {
  const window = new EventTarget(), compact = {matches:false};
  const elements = new Map();
  function $(id) {
    if (!elements.has(id)) elements.set(id, element());
    return elements.get(id);
  }
  const bar = $('format-toolbar');
  const buttons = ['undo','h2','bold','bullet','upload','link','redo'].map(id => {
    const button = $(id);
    Object.assign(button, {id, title:id, style:{}});
    button.classList.toggle = (key, on) => on ? button.classList.add(key) : button.classList.remove(key);
    return button;
  });
  bar.querySelectorAll = selector => selector.startsWith('button') ? buttons : [];
  bar.clientWidth = 409;
  window.matchMedia = () => compact;
  window.RepoPressFlow = {read:(_, fallback) => fallback};
  runInNewContext(source('editor'), {window, MutationObserver:class { observe() {} }});
  window.RepoPressEditor.connect({$, ui:text => text});
  const count = () => buttons.filter(b => b.classList.contains('tool-pinned')).length;
  assert.equal(count(), 5);
  for (const [phone, width, expected] of [[false,410,6],[false,409,5],[true,296,4],[true,297,5]]) {
    compact.matches = phone;
    bar.clientWidth = width;
    window.dispatchEvent(new Event('resize'));
    assert.equal(count(), expected);
  }
});

test('selecting an article leaves unchanged rows attached, including group headers', () => {
  const context = {document:{createElement:element}, window:{}};
  runInNewContext(source('ui'), context);
  const {writingRows} = context.window.RepoPressUI;
  const list = element();
  let replacements = 0, cards = 0;
  list.replaceChildren = (...rows) => {
    replacements++;
    list.children = rows;
    for (const row of rows) row.parentNode = list;
  };
  const items = Array.from({length:800}, (_,i) => ({item:{id:'id'+i,title:'Title '+i,tags:['one','two']}}));
  function update(active, site = 'site') {
    const rows = writingRows(list, site, () => cards++);
    rows.apply([rows.header('Folder'), ...items.map((data,i) => rows.card(data, i === active))]);
  }
  update(0);
  const [header, first, second] = list.children;
  update(1);
  assert.equal(cards, 800);
  assert.equal(replacements, 1);
  assert.equal(list.children[0], header);
  assert.equal(list.children[1], first);
  assert.equal(list.children[2], second);
  assert.equal(first.firstElementChild.hasAttribute('aria-current'), false);
  assert.equal(second.firstElementChild.getAttribute('aria-current'), 'page');

  for (const change of [
    {date:'01/02'}, {summary:'new'}, {siteDraft:true}, {origin:'folder/path'},
    {local:{title:'copy'}}, {local:null}, {hit:{match:'word'}}, {hit:null}
  ]) {
    const old = list.children[1];
    Object.assign(items[0], change);
    update(1);
    assert.notEqual(list.children[1], old);
    assert.equal(list.children[2], second);
  }
  for (const change of [
    {title:'new'}, {tags:['replaced']}, {isPrivate:true}, {localDraft:true},
    {articleState:'ready'}, {publicationStage:'deployed'}
  ]) {
    const old = list.children[1];
    Object.assign(items[0].item, change);
    update(1);
    assert.notEqual(list.children[1], old);
  }
  assert.equal(replacements, 1);
  items.reverse();
  update(0);
  assert.equal(list.children[1].firstElementChild.dataset.id, 'id799');
  const old = list.children[1];
  update(0, 'another site');
  assert.notEqual(list.children[1], old);
});

function splitFixture() {
  const window = new EventTarget(), events = new Map(), saved = new Map(), styles = new Map();
  const writes = [], controls = {};
  const body = element(), areaObservers = [];
  body.dataset.area = 'writing';
  for (const id of ['workspace','librarySplitter','inspectorSplitter','editorSplitter']) controls[id] = element();
  const {workspace} = controls;
  workspace.classList.add('inspector-open');
  const rect = (width, height = 400) => ({getBoundingClientRect:()=>({width,height})});
  const pages = {clientWidth:600, clientHeight:400, querySelector:()=>rect(300,200)};
  workspace.querySelector = selector => selector === '.library'
    ? {getBoundingClientRect:()=>({width:body.dataset.area === 'writing' ? 300 : 0})} : pages;
  controls.inspector = rect(320);
  const style = {
    getPropertyValue: key => styles.get(key) || '',
    setProperty(key, value) { writes.push([key,value]); styles.set(key,value); },
    removeProperty(key) { styles.delete(key); }
  };
  const context = {
    window, document:{body, documentElement:{style}}, innerWidth:1800,
    localStorage:{getItem:k=>saved.get(k),setItem:(k,v)=>saved.set(k,v)},
    requestAnimationFrame:fn=>{events.set(fn,fn);return fn;}, cancelAnimationFrame:fn=>events.delete(fn),
    MutationObserver:class {
      constructor(callback) { this.callback = callback; }
      observe(target, options) {
        if (target === body && options.attributeFilter.includes('data-area')) areaObservers.push(this.callback);
      }
    }, ResizeObserver:class { observe() {} }
  };
  runInNewContext(source('tools'), context);
  const tools = window.RepoPressTools;
  const fire = (target, name, props) => target.dispatchEvent(Object.assign(new Event(name,{cancelable:true}),props));
  return {
    context, controls, saved, styles, writes, tools, window, fire, events,
    area(value) { body.dataset.area = value; for (const callback of areaObservers) callback(); },
    frame() { for (const fn of events.values()) fn(); events.clear(); },
    start() { tools.initSplitters(id=>controls[id]); }
  };
}

test('returning to writing after a hidden resize reports the visible library width', () => {
  const {context, controls, window, fire, area, start} = splitFixture();
  start();
  area('library');
  context.innerWidth = 1440;
  fire(window,'resize');
  area('writing');
  assert.equal(controls.librarySplitter.getAttribute('aria-valuenow'), '300');
});

test('Escape cancels the drag before the page can close a panel and is released afterwards', () => {
  const {controls, window, fire, start, saved} = splitFixture();
  start();
  const escape = () => fire(window,'keydown',{key:'Escape'});
  assert.equal(escape(),true);
  fire(controls.inspectorSplitter,'pointerdown',{button:0,pointerId:1,clientX:1080});
  fire(window,'pointermove',{pointerId:1,clientX:990});
  assert.equal(escape(),false);
  assert.equal(controls.inspectorSplitter.classList.contains('dragging'),false);
  assert.equal(saved.size,0);
  assert.equal(escape(),true);
});

test('desktop pane budgets retain writing space and restore wide preferences without persisting a clamp', () => {
  const {context, saved, styles, controls, tools, window, fire, start} = splitFixture();
  const limits = tools.splitterLimits;
  for (const width of [960,1024,1100,1243,1244,1366,1440,1600,1920]) {
    const dual = width >= 1244;
    const library = limits('librarySplitter',width,dual)[1];
    const inspector = limits('inspectorSplitter',width,true)[1];
    assert.ok(width - 68 - library >= 480);
    assert.ok(width - 68 - inspector >= 480);
    if (dual) assert.ok(width - 74 - library - inspector >= 550);
  }
  for (const span of [432,480,540,720,812,1200]) {
    const [min,max] = limits('editorSplitter',1244,true,span);
    assert.ok(span * min / 100 >= 180);
    assert.ok(span * (100 - max) / 100 >= 210);
  }
  saved.set('repopress.libraryWidth.desktop','460');
  saved.set('repopress.inspectorWidth.desktop','520');
  saved.set('repopress.libraryWidth.tablet','250');
  start();
  for (const [width,library,inspector] of [[1244,300,320],[1024,250,null],[1800,460,520]]) {
    context.innerWidth = width;
    fire(window,'resize');
    assert.equal(styles.get('--library-width'), library+'px');
    assert.equal(controls.librarySplitter.getAttribute('aria-valuenow'), String(library));
    assert.equal(styles.get('--inspector-width'), inspector ? inspector+'px' : undefined);
  }
  assert.equal(saved.get('repopress.libraryWidth.desktop'),'460');
  assert.equal(saved.get('repopress.inspectorWidth.desktop'),'520');
});

test('pointer drags coalesce to a frame, ignore other pointers and discard cancelled moves', () => {
  const {controls, window, fire, frame, events, writes, saved, styles, start} = splitFixture();
  start();
  const down = () => fire(controls.librarySplitter,'pointerdown',{button:0,pointerId:1,clientX:300});
  const move = x => fire(window,'pointermove',{pointerId:1,clientX:x});
  down();
  for (let x=301;x<=375;x++) move(x);
  fire(window,'pointerup',{pointerId:2,clientX:230});
  assert.equal(events.size,1);
  assert.equal(writes.length,0);
  frame();
  assert.deepEqual(writes,[['--library-width','375px']]);
  assert.equal(saved.size,0);
  move(380);
  fire(window,'pointercancel',{pointerId:1,clientX:0});
  frame();
  assert.equal(styles.has('--library-width'),false);
  assert.equal(saved.size,0);
  down();
  move(318);
  fire(window,'pointerup',{pointerId:1,clientX:329});
  frame();
  assert.equal(styles.get('--library-width'),'329px');
  assert.equal(saved.get('repopress.libraryWidth.desktop'),'329');
  down();
  move(352);
  frame();
  fire(window,'keydown',{key:'Escape'});
  assert.equal(styles.get('--library-width'),'329px');
  assert.equal(controls.librarySplitter.classList.contains('dragging'),false);
});

test('inspector keyboard direction is reversed and stacked preview uses the vertical axis', () => {
  const {context, controls, window, saved, fire, start} = splitFixture();
  start();
  fire(controls.inspectorSplitter,'keydown',{key:'ArrowLeft',shiftKey:true});
  assert.equal(saved.get('repopress.inspectorWidth.desktop'),'360');
  context.innerWidth = 800;
  fire(window,'resize');
  fire(controls.editorSplitter,'keydown',{key:'ArrowRight'});
  assert.equal(saved.has('repopress.editorSplit.tablet'),false);
  fire(controls.editorSplitter,'keydown',{key:'ArrowUp'});
  assert.equal(saved.get('repopress.editorSplit.tablet'),'48');
});
