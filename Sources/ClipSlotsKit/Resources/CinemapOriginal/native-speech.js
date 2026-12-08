/* Native recognition uses the original CineMap composer and its send handler. */
(() => {
  const bridge = window.webkit?.messageHandlers?.cinemapVoice;
  if (!bridge || !/^\/v\/8cf146fc4a\/app\/procgen\/editor\.html$/.test(location.pathname)) return;
  const english = () => (document.documentElement.lang || new URLSearchParams(location.search).get('lang')) === 'en';
  const text = (en, zh) => english() ? en : zh;
  const orb = () => document.querySelector('#sh-orb');
  const post = (id, action, fields) => bridge.postMessage({id, action, ...fields});
  let capture = null, statusTimer;
  function status(message, persistent = false) {
    const root = orb();
    if (!root) return;
    let output = root.querySelector('.clipflow-speech-status');
    if (!output) {
      output = document.createElement('output');
      output.className = 'clipflow-speech-status';
      output.setAttribute('role', 'status');
      Object.assign(output.style, {
        position: 'absolute', insetInline: '6px', bottom: 'calc(100% + 7px)',
        borderRadius: '12px', padding: '6px 11px', overflowWrap: 'anywhere',
        background: 'var(--cm-sheet)', color: 'var(--cm-ink)', pointerEvents: 'none',
        boxShadow: 'var(--cm-e1)'
      });
      root.append(output);
    }
    clearTimeout(statusTimer);
    output.hidden = !message;
    output.textContent = message;
    if (!persistent && message) statusTimer = setTimeout(() => { output.hidden = true; }, 6000);
  }
  const sessionLabel = () => text('Stop recording', '结束录音');
  function restore(current) {
    if (capture !== current) return false;
    capture = null;
    current.button.setAttribute('aria-label', current.label);
    current.button.removeAttribute('data-clipflow-recording');
    return true;
  }
  function cancel() {
    const current = capture;
    if (!current || !restore(current)) return false;
    status('');
    post(current.id, 'cancel').catch(() => {});
    return true;
  }
  function stop() {
    const current = capture;
    if (!current || current.stopping) return;
    current.stopping = true;
    status(text('Finishing speech recognition…', '正在完成语音识别…'), true);
    post(current.id, 'stop').catch(error => {
      if (restore(current)) status(error.message);
    });
  }
  function start(button, live) {
    const input = orb()?.querySelector('.sh-in');
    if (!input) return;
    const current = {id: crypto.randomUUID(), button, live,
      label: button.getAttribute('aria-label') || text('Dictate', '听写'),
      value: input.value, start: input.selectionStart, end: input.selectionEnd};
    capture = current;
    button.setAttribute('aria-label', sessionLabel());
    button.setAttribute('data-clipflow-recording', '');
    status(text('Waiting for microphone…', '正在开启麦克风…'), true);
    post(current.id, 'start', {live}).catch(error => {
      if (restore(current)) status(error.message);
    });
  }
  window.ClipFlowNativeSpeech = Object.freeze({
    hint: () => text('Local voice · / to type', '本机语音 · / 打字'),
    update(state) {
      const current = capture;
      if (!current || state?.id !== current.id) return;
      if (state.phase === 'cancelled') { restore(current); status(''); return; }
      if (document.hidden) { cancel(); return; }
      if (state.phase === 'partial') {
        if (state.text) status(state.text, true);
        return;
      }
      if (state.phase !== 'final' || !restore(current)) return;
      const spoken = String(state.text || '').trim();
      if (!spoken) { status(state.error || text('No speech was recognized.', '没有识别到语音。')); return; }
      const root = orb(), input = root?.querySelector('.sh-in');
      if (!input) return;
      // Never overwrite typing that happened while the mic was active.
      const changed = input.value !== current.value;
      const startAt = changed ? input.selectionStart : current.start;
      const endAt = changed ? input.selectionEnd : current.end;
      const prefix = input.value.slice(0,startAt);
      const separator = prefix && !/\s$/.test(prefix) ? ' ' : '';
      input.focus({preventScroll:true});
      input.setRangeText(separator + spoken, startAt, endAt, 'end');
      input.dispatchEvent(new Event('input', {bubbles:true}));
      status('');
      // The local Live button submits an utterance to the usual draft
      // handler. Dictation always leaves the recognized text for review.
      if (current.live && !changed && !current.value.trim()) {
        const send = root.querySelector('.vb-go[data-k="send"]');
        if (send && !send.disabled) send.click();
      }
    }
  });
  document.addEventListener('click', event => {
    const button = event.target.closest?.('#sh-orb button');
    if (!event.isTrusted || !button) return;
    const live = button.matches('.vb-go[data-k="live"]');
    if (capture?.button !== button && !live && !button.matches('.sh-a.mic')) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    if (capture) stop();
    else start(button, live);
  }, true);
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && cancel()) {
      event.preventDefault();
      event.stopImmediatePropagation();
    }
  }, true);
  document.addEventListener('visibilitychange', () => { if (document.hidden) cancel(); });
  window.addEventListener('pagehide', cancel);
})();
