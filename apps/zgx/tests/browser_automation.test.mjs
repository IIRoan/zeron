import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import {runInNewContext} from 'node:vm';

const source = readFileSync(new URL('../src/browser_automation.js', import.meta.url), 'utf8');

test('snapshot and click agree on disabled links and fieldset controls', () => {
  const page = {
    location: {href: 'https://example.test/'},
    performance: {timeOrigin: 1},
    NodeFilter: {SHOW_ELEMENT: 1},
    getComputedStyle: () => ({}),
    document: {
      createTreeWalker() {
        const nodes = [link, button];
        return {nextNode: () => nodes.shift()};
      },
      elementFromPoint: () => link,
      getElementById: () => null,
    },
  };
  const element = tagName => ({
    tagName, isConnected: true, innerText: 'Amsterdam',
    matches: selector => selector === ':disabled' ? false : selector.startsWith('a[href]'),
    getAttribute: () => null,
    getRootNode: () => page.document,
    getBoundingClientRect: () => ({x: 0, y: 0, width: 40, height: 20}),
    closest: () => null,
    scrollIntoView() {},
  });
  const link = element('A'), button = element('BUTTON');
  link.closest = selector => selector === '[aria-disabled]' ? link : null;
  link.getAttribute = key => key === 'aria-disabled' ? 'true' : null;
  button.matches = selector => selector === ':disabled' || selector.startsWith('a[href]');
  const run = command => runInNewContext(source.replace('__ZERON_COMMAND__', JSON.stringify(command)), page);
  const snapshot = run({action: 'snapshot'});
  assert.equal(snapshot.error, undefined);
  assert.equal(snapshot.elements.length, 2);
  for (const target of snapshot.elements) {
    assert.equal(target.disabled, true);
    assert.match(run({action: 'click', ref: target.ref}).error, /browser_not_actionable/);
  }
  link.getAttribute = () => null;
  const [ready] = run({action: 'snapshot'}).elements;
  assert.equal(ready.role, 'link');
  assert.equal(ready.name, 'Amsterdam');
  assert.equal(ready.disabled, undefined);
  assert.equal(run({action: 'click', ref: ready.ref}).point.x, 20);
});
