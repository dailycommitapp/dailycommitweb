(() => {
  'use strict';

  const endpoint = 'https://dev.dailycommit.co.za/api/waitlist';
  const form = document.querySelector('#waitlist-form');
  const email = document.querySelector('#email');
  const button = document.querySelector('#join-button');
  const label = document.querySelector('#button-label');
  const status = document.querySelector('#form-status');
  if (!form || !email || !button || !label || !status) return;

  let pending = false;
  button.disabled = false;

  function show(state, message) {
    form.dataset.state = state;
    status.textContent = message;
  }

  email.addEventListener('input', () => {
    email.removeAttribute('aria-invalid');
    if (!pending) show('idle', '');
  });

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (pending) return;

    const address = email.value.trim();
    email.value = address;
    if (!email.validity.valid || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(address)) {
      email.setAttribute('aria-invalid', 'true');
      show('error', 'Please enter a valid email address, like you@example.com.');
      email.focus();
      return;
    }

    pending = true;
    button.disabled = true;
    email.disabled = true;
    email.removeAttribute('aria-invalid');
    form.setAttribute('aria-busy', 'true');
    label.textContent = 'Joining…';
    show('loading', 'Adding you to the waitlist…');
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 20000);

    try {
      const response = await fetch(endpoint, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email: address }),
        credentials: 'omit',
        mode: 'cors',
        redirect: 'error',
        referrerPolicy: 'no-referrer',
        signal: controller.signal,
      });
      // No undocumented JSON response shape is assumed. A 409 represents a
      // conflict/duplicate; confirm this status with the backend owner.
      if (response.ok) {
        show('success', 'You’re on the list! We’ll email you when DailyCommit is ready.');
        form.reset();
      } else if (response.status === 409) {
        show('duplicate', 'You’re already on the waitlist. You’re all set!');
      } else if ([400, 422].includes(response.status)) {
        email.setAttribute('aria-invalid', 'true');
        show('error', 'We couldn’t accept that email address. Please check it and try again.');
      } else if (response.status === 429) {
        show('error', 'Too many attempts. Please wait a little before trying again.');
      } else {
        show('error', 'The waitlist is temporarily unavailable. Please try again later.');
      }
    } catch (error) {
      show('error', error.name === 'AbortError'
        ? 'The request took too long. We couldn’t confirm your registration. Please try again.'
        : 'We couldn’t reach the waitlist. Please check your connection and try again later.');
    } finally {
      clearTimeout(timeout);
      pending = false;
      button.disabled = false;
      email.disabled = false;
      form.removeAttribute('aria-busy');
      label.textContent = 'Join waitlist';
    }
  });
})();
