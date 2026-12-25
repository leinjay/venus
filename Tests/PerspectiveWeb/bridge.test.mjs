import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

const source = readFileSync(new URL('../../VenusTools/Tools/perspective/iOS/Views/PerspectiveWebView.swift', import.meta.url), 'utf8');
const script = source.split('static let script = #"""')[1].split('"""#')[0];

function fixture(hash, { articleID = 'p-a', busy = false, missing, path = '/venus_perspective/' } = {}) {
    const sent = [];
    const location = { pathname: path, hash };
    const article = {
        querySelector(selector) {
            return {
                '[data-article]': { dataset: { article: articleID } },
                'header h1': { innerText: '山居秋暝' },
                'header .meta': { innerText: '王维 · 唐诗' },
                'header .kicker': { innerText: '诗歌' },
                '.reader-commentary': { innerText: '导读' },
                '.reading-text': { innerText: '空山新雨后，\n天气晚来秋。' },
                '.reader-source a': { href: 'https://example.com/article' },
            }[selector];
        }
    };
    const view = {
        getAttribute: key => key === 'aria-busy' ? String(busy) : null,
        querySelector(selector) {
            if (selector === 'article.reading:not([data-private])') return missing ? null : article;
            if (selector === '.reading .empty h2') return { textContent: missing };
        }
    };
    let render, click;
    runInNewContext(script, {
        location,
        window: {
            addEventListener() {},
            webkit: { messageHandlers: { perspective: { postMessage: item => sent.push(item) } } }
        },
        document: {
            getElementById: id => id === 'view' ? view : null,
            querySelector: selector => selector === '.top-actions' ? { prepend() {} } : null,
            createElement: () => ({ setAttribute() {}, addEventListener(event, listener) { if (event === 'click') click = listener; } })
        },
        MutationObserver: class {
            constructor(callback) { render = callback; }
            observe(node, options) { assert.equal(node, view); assert.equal(options.attributeFilter[0], 'aria-busy'); }
        }
    });
    return { sent, click, finish() { busy = false; render(); } };
}

test('web sections become ready without exporting their contents', () => {
    for (const hash of ['', '#/today', '#/today/saved', '#/english', '#/english/words', '#/books', '#/resource/file', '#/feedback']) {
        const f = fixture(hash);
        assert.deepEqual(f.sent, ['ready']);
        f.click();
        assert.deepEqual(f.sent, ['ready', 'offline']);
    }
    const settings = fixture('#/read/p-a', { path: '/venus_perspective/account/' });
    assert.deepEqual(settings.sent, []);
    assert.equal(settings.click, undefined);
});

test('only the rendered article matching the current route enters the offline reader', () => {
    const f = fixture('#/read/p-a?from=%2Ftoday', { busy: true });
    assert.deepEqual(f.sent, []);
    f.finish();
    assert.equal(f.sent[0], 'ready');
    assert.deepEqual({ ...f.sent[1] }, {
        id: 'p-a', title: '山居秋暝', source: '王维 · 唐诗', section: '诗歌',
        body: '导读\n\n空山新雨后，\n天气晚来秋。', link: 'https://example.com/article'
    });
    for (const hash of ['#/read/other', '#/read/p-a/x', '#/read/../p-a']) {
        assert.deepEqual(fixture(hash).sent, ['ready']);
    }
});

test('only an explicit withdrawal removes the offline copy', () => {
    assert.deepEqual(fixture('#/read/p-a', { missing: '本篇暂不可用' }).sent, ['ready', 'withdrawn']);
    assert.deepEqual(fixture('#/read/p-a', { missing: '正文暂时无法加载' }).sent, ['ready']);
});
