/** Same-origin answer box for the legacy map (MIP-0092). */
(function () {
  'use strict';

  var i18n = window.marolaI18n;
  var toggle = document.getElementById('chat-toggle');
  var panel = document.getElementById('chat-panel');
  var log = document.getElementById('chat-log');
  var scope = document.getElementById('chat-scope');
  var form = document.getElementById('chat-form');
  var input = document.getElementById('chat-input');
  var ready = false;

  function t(key, args) { return i18n.t('chat.' + key, args); }

  function show(open) {
    panel.hidden = !open;
    toggle.setAttribute('aria-expanded', String(open));
    (open ? input : toggle).focus();
  }

  function reset() {
    log.replaceChildren();
    document.getElementById('chat-hint').textContent = t(scope.value === 'repos' ? 'projects' : 'placeholder');
  }

  function language() {
    toggle.hidden = !ready || !['pt-BR', 'en'].includes(i18n.lang());
    panel.hidden = true;
    toggle.setAttribute('aria-expanded', 'false');
    input.value = '';
    reset();
  }

  function append(parent, tag, text, className) {
    var element = document.createElement(tag);
    element.textContent = text;
    element.className = className || '';
    parent.appendChild(element);
    return element;
  }

  function link(parent, title, url) {
    var a = append(parent, 'a', title);
    a.href = url;
    a.target = '_blank';
    a.rel = 'noopener noreferrer';
  }

  function answer(body) {
    if (!body || typeof body.answer !== 'string' || !Array.isArray(body.sources)) throw Error();
    if (!body.sources.length) {
      append(log, 'p', t('refusal'));
      link(log, 'docs.marola.dev', 'https://docs.marola.dev');
      return;
    }
    if (!body.answer.trim() || !body.sources.every(function (s) {
      return s && typeof s.title === 'string' && s.title.trim() && typeof s.url === 'string' &&
        s.url.startsWith('https://') && new URL(s.url).hostname;
    })) throw Error();
    append(log, 'p', body.answer, 'chat-msg assistant');
    append(log, 'strong', t('sources'));
    var list = append(log, 'ol', '');
    body.sources.forEach(function (s) { link(append(list, 'li', ''), s.title, s.url); });
    append(log, 'p', t('safety'), 'chat-notice');
  }

  toggle.addEventListener('click', function () { show(panel.hidden); });
  document.getElementById('chat-close').addEventListener('click', function () { show(false); });
  panel.addEventListener('keydown', function (event) { if (event.key === 'Escape') show(false); });
  scope.addEventListener('change', reset);
  i18n.onLang(language);
  form.addEventListener('submit', async function (event) {
    event.preventDefault();
    var question = input.value.trim();
    var lang = i18n.lang();
    if (!question || question.length > 500 || input.readOnly || toggle.hidden) return;
    input.readOnly = scope.disabled = form.querySelector('button').disabled = true;
    input.value = '';
    log.replaceChildren();
    append(log, 'p', question, 'chat-msg user');
    var pending = append(log, 'p', t('pending'));
    try {
      var res = await fetch('/api/chat', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ question: question, lang: lang, scope: scope.value }),
        signal: AbortSignal.timeout(25000)
      });
      if (lang !== i18n.lang()) return;
      var seconds = Number(res.headers.get('Retry-After'));
      if (res.status === 429 || (res.status === 503 && seconds > 0)) {
        input.value = question;
        append(log, 'p', t('retry', { minutes: Math.max(1, Math.ceil((seconds || 60) / 60)) }));
      } else {
        if (!res.ok) throw Error();
        var body = await res.json();
        if (lang === i18n.lang()) answer(body);
      }
    } catch (_) {
      if (lang === i18n.lang()) {
        input.value = question;
        append(log, 'p', t('offline'));
      }
    } finally {
      pending.remove();
      input.readOnly = scope.disabled = form.querySelector('button').disabled = false;
    }
  });

  fetch('/api/chat/health', { signal: AbortSignal.timeout(4000) })
    .then(function (res) { return res.status === 200 && res.json(); })
    .then(function (body) { ready = body && body.status === 'ok'; language(); })
    .catch(function () {});
})();
