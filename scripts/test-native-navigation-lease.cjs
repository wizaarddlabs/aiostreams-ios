// Dependency-free exercise of the injected script with a deterministic DOM and clock.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync('AIOStreams/Sources/NativeNavigation.swift', 'utf8');
const script = source.split('static let script = """')[1].split('    """')[0];
let now = 0, next = 0, jobs = new Map(), frames = [], messages = [], fail = false, scans = 0;
function timeout(fn, delay, repeat = false) { const id = ++next; jobs.set(id, {fn, at: now + delay, delay, repeat}); return id; }
function advance(ms) {
  const end = now + ms;
  while (true) {
    const due = [...jobs].filter(([, job]) => job.at <= end).sort((a, b) => a[1].at - b[1].at)[0];
    if (!due) break;
    const [id, job] = due; now = job.at;
    if (job.repeat) job.at += job.delay; else jobs.delete(id);
    job.fn(); flush();
  }
  now = end; flush();
}
function flush() { while (frames.length) frames.shift()(); }
function events(object) {
  const listeners = {};
  object.addEventListener = (name, fn) => (listeners[name] ||= []).push(fn);
  object.dispatch = name => (listeners[name] || []).forEach(fn => fn());
  return object;
}
function attributes(object = {}) {
  const attrs = new Set();
  return Object.assign(object, {
    setAttribute: name => attrs.add(name), removeAttribute: name => attrs.delete(name),
    hasAttribute: name => attrs.has(name), toggleAttribute: (name, on) => on ? attrs.add(name) : attrs.delete(name),
  });
}
let clicks = 0, away = false;
const item = attributes({dataset: {name:'home'}, textContent:'Home', isConnected:true,
  closest: () => null, getClientRects: () => [1], getAttribute: () => null, click: () => clicks++});
const surface = {getBoundingClientRect: () => ({x:1,y:2,width:300,height:60})};
const nav = attributes({dataset:{names:'shown'}, closest:() => null, getClientRects:() => [1],
  querySelector: () => surface, querySelectorAll: () => { scans++; return [item]; },
  contains: el => el === item});
nav.hasAttribute = name => name === 'data-away' && away;
let overlay = false;
const doc = events({hidden:false, documentElement:attributes(), head:{appendChild(){}},
  createElement: () => ({}), querySelector: selector => selector === "[data-ui='mobile-nav']" ? nav : overlay ? {} : null,
  querySelectorAll: () => [nav]});
const win = events({document:doc, __iosLiquidGlass:{enabled:true}, aiostreamsApp:{send(message) {
  if (fail) throw Error('bridge'); messages.push(message);
}}});
win.top = win;
const context = {window:win, document:doc, getComputedStyle:() => ({display:'block',visibility:'visible'}),
  requestAnimationFrame: fn => frames.push(fn), setTimeout: (fn, delay) => timeout(fn, delay),
  clearTimeout: id => jobs.delete(id), setInterval: (fn, delay) => timeout(fn, delay, true),
  MutationObserver: class { constructor(fn) { this.fn = fn; context.observer = this; } observe() {} }};
vm.runInNewContext(script, context); flush();
function ack() { win.__iosNativeNavAck(messages.at(-1).revision, true); }
assert.equal(messages.at(-1).items.length, 1); ack();
assert(doc.documentElement.hasAttribute('data-ios-native-nav'));
assert.equal(win.__iosNativeNavSelect(0), true); assert.equal(clicks, 1);
const first = messages.length; advance(2000);
assert.equal(messages.length - first, 1, 'unacknowledged renewal must not be sent repeatedly');
advance(500);
assert(!doc.documentElement.hasAttribute('data-ios-native-nav'), 'missing ack restores web navigation');
advance(500); ack(); assert(doc.documentElement.hasAttribute('data-ios-native-nav'));
const before = messages.length; advance(1000); assert.equal(messages.length, before + 1); ack();
win.__iosLiquidGlass.enabled = false; win.dispatch('ios-liquid-glass-change'); flush();
advance(1500); // Allow the one-shot acknowledgement timeout for the hide message.
const disabledScans = scans, disabledMessages = messages.length; advance(5000);
assert.equal(scans, disabledScans); assert.equal(messages.length, disabledMessages);
win.__iosLiquidGlass.enabled = true; win.dispatch('ios-liquid-glass-change'); flush(); ack();
assert(doc.documentElement.hasAttribute('data-ios-native-nav'));
away = true; context.observer.fn(); flush();
const hiddenScans = scans; advance(5000); assert.equal(scans, hiddenScans);
away = false; context.observer.fn(); flush(); ack();
doc.hidden = true; doc.dispatch('visibilitychange'); flush();
assert(!doc.documentElement.hasAttribute('data-ios-native-nav'));
const backgroundScans = scans; advance(5000); assert.equal(scans, backgroundScans);
doc.hidden = false; doc.dispatch('visibilitychange'); flush(); ack();
assert(doc.documentElement.hasAttribute('data-ios-native-nav'));
fail = true; advance(1000); assert(!doc.documentElement.hasAttribute('data-ios-native-nav'));
fail = false; advance(1000); ack(); assert(doc.documentElement.hasAttribute('data-ios-native-nav'));
overlay = true; assert.equal(win.__iosNativeNavSelect(0), false); context.observer.fn(); flush();
assert(!doc.documentElement.hasAttribute('data-ios-native-nav'));
// Structural checks only: UIKit cannot run on this Node/Linux test runner.
assert.match(source, /if renderedItems != visualItems \|\| renderedNamed != named \|\| renderedVertical != vertical \{[\s\S]*?stack\.arrangedSubviews\.forEach/);
assert.match(source, /renderedItems = visualItems[\s\S]*?isHidden = false[\s\S]*?Timer\(timeInterval: 3/);
assert.match(source, /accessibilityLabel = label[\s\S]*?accessibilityTraits = selected/);
console.log('Native navigation lease: deterministic bridge/visibility/recovery checks passed; UIKit cache checked structurally only.');
