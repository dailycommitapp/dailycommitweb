// Local verification using the repository's already-installed Bun executable.
// No packages, Node dependencies or test code are shipped with the static site.
import { test, expect } from 'bun:test';

const source = await Bun.file(new URL('../../waitlist/script.js', import.meta.url)).text();

function fixture(fetchResponse) {
  const elements = new Map();
  const element = () => ({
    disabled: false, value: '', textContent: '', dataset: {}, validity: { valid: true },
    events: {}, attributes: {},
    addEventListener(name, fn) { this.events[name] = fn; },
    setAttribute(name, value) { this.attributes[name] = value; },
    removeAttribute(name) { delete this.attributes[name]; },
    focus() { this.focused = true; },
    reset() { elements.get('#email').value = ''; },
  });
  for (const id of ['#waitlist-form', '#email', '#join-button', '#button-label', '#form-status']) elements.set(id, element());
  const requests = [];
  let onTimeout;
  const fetchMock = async (url, options) => { requests.push({ url, options }); return fetchResponse(options); };
  new Function('document', 'fetch', 'AbortController', 'setTimeout', 'clearTimeout', source)(
    { querySelector: (selector) => elements.get(selector) }, fetchMock, AbortController,
    (fn) => { onTimeout = fn; return 1; }, () => {},
  );
  const email = elements.get('#email');
  email.value = ' learner@example.com ';
  const form = elements.get('#waitlist-form');
  return { elements, requests, email, form, submit: () => form.events.submit({ preventDefault() {} }), timeout: () => onTimeout() };
}

test('validates before sending and never renders response HTML', async () => {
  const f = fixture(() => ({ ok: true, status: 201 }));
  f.email.value = 'not-an-email';
  await f.submit();
  expect(f.requests.length).toBe(0);
  expect(f.email.attributes['aria-invalid']).toBe('true');
  expect(f.email.focused).toBe(true);
  expect(source.includes('innerHTML')).toBe(false);
});

test('sends exact unauthenticated JSON, blocks concurrent submits and restores controls', async () => {
  let finish;
  const f = fixture(() => new Promise(resolve => { finish = resolve; }));
  const pending = f.submit();
  await f.submit();
  expect(f.requests.length).toBe(1);
  expect(f.elements.get('#join-button').disabled).toBe(true);
  expect(f.form.attributes['aria-busy']).toBe('true');
  expect(f.requests[0].url).toBe('https://dev.dailycommit.co.za/api/waitlist');
  expect(f.requests[0].options.method).toBe('POST');
  expect(f.requests[0].options.headers).toEqual({ 'Content-Type': 'application/json' });
  expect(f.requests[0].options.body).toBe('{"email":"learner@example.com"}');
  expect(f.requests[0].options.credentials).toBe('omit');
  finish({ ok: true, status: 204 });
  await pending;
  expect(f.form.dataset.state).toBe('success');
  expect(f.email.value).toBe('');
  expect(f.elements.get('#join-button').disabled).toBe(false);
  expect(f.form.attributes['aria-busy']).toBeUndefined();
});

test('handles duplicates without requiring a response body', async () => {
  const f = fixture(() => ({ ok: false, status: 409 }));
  await f.submit();
  expect(f.form.dataset.state).toBe('duplicate');
  expect(f.elements.get('#form-status').textContent).toContain('already');
});

for (const status of [400, 422, 429, 500, 502, 503]) {
  test(`handles HTTP ${status} and permits retry`, async () => {
    const f = fixture(() => ({ ok: false, status }));
    await f.submit();
    expect(f.form.dataset.state).toBe('error');
    expect(f.email.disabled).toBe(false);
    expect(f.email.value).toBe('learner@example.com');
    expect(f.elements.get('#join-button').disabled).toBe(false);
  });
}

test('handles network failure', async () => {
  const f = fixture(() => { throw new TypeError('Failed to fetch'); });
  await f.submit();
  expect(f.form.dataset.state).toBe('error');
  expect(f.elements.get('#form-status').textContent).toContain('connection');
});

test('timeout acknowledges uncertain outcome and releases controls', async () => {
  const f = fixture(({ signal }) => new Promise((resolve, reject) => {
    signal.addEventListener('abort', () => reject(Object.assign(new Error('Timeout'), { name: 'AbortError' })));
  }));
  const pending = f.submit();
  f.timeout();
  await pending;
  expect(f.form.dataset.state).toBe('error');
  expect(f.elements.get('#form-status').textContent).toContain('couldn’t confirm');
  expect(f.elements.get('#join-button').disabled).toBe(false);
});
