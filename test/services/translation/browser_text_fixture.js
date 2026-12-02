
async function checkTextTranslation() {
  const root = document.createElement('main'), result = document.getElementById('result');
  document.body.replaceChildren(result, root);
  document.documentElement.lang = 'en';
  root.innerHTML = `<article>
    <p id="lead">  A short introduction.  </p>
    <p style="height:100vh">Above the fold</p>
    <section style="height:200vh" id="anchor"><a href="#here">Open chapter</a></section>
    <form><textarea>Private draft</textarea><input type="password" value="secret"></form>
    <div contenteditable>Editable secret</div><div style="display:none">Hidden secret</div>
    <div style="opacity:0"><span style="display:contents">Transparent secret</span></div>
    <pre>private code</pre><span translate="no">Not for translation</span>
    <div data-nodelane-overlay="status">Image tool</div>
    <p id="changing">Soon replaced</p>
  </article>`;
  result.setAttribute('translate', 'no');
  const link = root.querySelector('a'), draft = root.querySelector('textarea');
  draft.value = 'Unsaved changes';
  let clicks = 0;
  link.onclick = e => { e.preventDefault(); clicks++; };
  const section = root.querySelector('#anchor');
  window.dispatchEvent(new Event('wheel'));
  scrollTo(0, section.offsetTop);
  const top = section.getBoundingClientRect().top;
  const next = (id = 1, lang = 'zh-Hans') => call('textNext', {session:id, language:lang});
  const apply = (batch, texts, id = 1) => call('textApply', {session:id, batch:batch.batch, texts});
  await call('state', {active:false, reading:true});
  const batch = await next();
  assert(batch.texts.join('|') === 'A short introduction.|Above the fold|Open chapter|Soon replaced',
    'exported other than readable page text: '+batch.texts);
  const changed = root.querySelector('#changing').firstChild;
  changed.data = 'New website text';
  const words = ['很长的介绍。'.repeat(90), '上方', '<b>下一章</b>', '过期'];
  await apply(batch, words);
  assert(root.querySelector('#lead').textContent === '  '+words[0]+'  ' &&
    link.textContent === words[2] && !link.children.length && changed.data === 'New website text',
    'lost whitespace, parsed HTML or overwrote a site update');
  link.click();
  assert(clicks === 1 && link.getAttribute('href') === '#here' && draft.value === 'Unsaved changes',
    'translation replaced a link or form state');
  assert(Math.abs(section.getBoundingClientRect().top - top) < 2, 'translation moved the reading position');
  const update = await next();
  assert(update.texts.join('|') === 'New website text', 'missed a changed node');
  await apply(update, ['新内容']);
  assert(!(await next()).texts.length, 'our own writes queued another translation');
  root.insertAdjacentHTML('beforeend', '<p>Added later</p>');
  await wait(200);
  const pending = await next();
  assert(textChanges.at(-1) === 1 && pending.texts.join('|') === 'Added later', 'missed lazy content');
  await call('textOriginal', {session:2});
  await rejects(() => apply(pending, ['迟到']), 'SOURCE_CHANGED');
  assert(link.textContent === 'Open chapter' && root.querySelector('#lead').textContent === '  A short introduction.  ' &&
    changed.data === 'New website text' && draft.value === 'Unsaved changes' && document.documentElement.lang === 'en',
    'original text, document language or unsaved changes not restored');
  assert(Math.abs(section.getBoundingClientRect().top - top) < 2, 'restoring text moved the reading position');
  const warm = await next(3);
  assert(warm.texts.join('|') === 'Added later' && link.textContent === words[2], 'comparing resent unchanged text');
  const again = await next(5, 'ja');
  assert(again.texts.includes('Open chapter'), 'new language was translated from the old translation');
  await apply(again, again.texts.map(() => '日本語'), 5);
  const lead = root.querySelector('#lead');
  lead.contentEditable = 'true';
  await wait(0);
  assert(lead.textContent === '  A short introduction.  ', 'opening an editor exposed a translation as a draft');
  changed.data = 'Last edit';
  await call('textOriginal', {session:6});
  assert(changed.data === 'Last edit', 'restoring overwrote a later website edit');
  root.remove();
  assert(!(await next(7)).texts.length, 'empty page reported a translation');
  root.innerHTML = '<aside hidden></aside><canvas data-page-number="1" style="display:block;width:50vw;height:40vh"></canvas><a href="/read/3"><em>Next</em> chapter</a>';
  const hidden = root.firstElementChild;
  for (let i = 0; i < 320; i++) hidden.append(document.createTextNode('private'));
  document.body.append(root);
  const scan = await next(9, 'ja');
  assert(!scan.texts.length && scan.more, 'long DOM scan stalled the UI or skipped the rest of the page');
  const chapter = await next(9, 'ja');
  assert(chapter.texts.join('|') === 'Next|chapter', 'missed content after a scan window');
  await apply(chapter, ['次', 'へ'], 9);
  await wait(260);
  assert(reading.at(-1).nextChapter === root.querySelector('a').href && reading.at(-1).language === 'en',
    'translated page lost the original chapter link or reported the target as its source language');
  await call('textOriginal', {session:10});
  root.remove();
  result.removeAttribute('translate');
}
