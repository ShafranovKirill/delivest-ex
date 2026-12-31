async page => {
  const failures = [], slices = [];
  const base = 'http://localhost:4100';
  for (const theme of ['light', 'dark']) {
    await page.goto(base + '/staff/foundation-gallery?view=list');
    await page.evaluate(t => localStorage.setItem('phx:theme', t), theme);
    await page.reload();
    await page.locator('#gallery-component-variants').waitFor();
    for (const width of [390, 768, 1280, 1440, 1920]) {
      await page.setViewportSize({width, height: 1000});
      await page.reload();
      await page.locator('#gallery-component-variants').waitFor();
      const sample = await page.locator('#gallery-component-variants').evaluate(async (el, params) => {
        await document.fonts.ready;
        await Promise.all(document.getAnimations().map(a => a.finished.catch(() => {})));
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        return {...params, documentOverflow: document.documentElement.scrollWidth > innerWidth,
          localOverflow: el.scrollWidth > el.clientWidth,
          danglingDescriptions: [...el.querySelectorAll('[aria-describedby]')].flatMap(e => (e.getAttribute('aria-describedby') || '').split(' ').filter(id => id && !document.getElementById(id))),
          buttons: [...el.querySelectorAll('button')].map(e => ({id:e.id, disabled:e.disabled, height:e.getBoundingClientRect().height, color:getComputedStyle(e).color, background:getComputedStyle(e).backgroundColor})),
          accessibleH1: [...document.querySelectorAll('h1')].filter(e => e.getBoundingClientRect().height > 0).length};
      }, {theme,width});
      if (sample.documentOverflow || sample.localOverflow || sample.danglingDescriptions.length || sample.accessibleH1 !== 1) failures.push({theme,width,reason:'geometry or semantics'});
      slices.push(sample);
    }
  }
  await page.locator('#gallery-button-primary').focus();
  const focus = [];
  for (let n=0;n<6;n++) { focus.push(await page.evaluate(() => document.activeElement.id)); await page.keyboard.press('Tab'); }
  if (focus.includes('gallery-button-busy') || focus.includes('gallery-button-disabled')) failures.push('disabled in Tab order');
  const description = await page.locator('#gallery-input-unit').getAttribute('aria-describedby');
  const href = await page.locator('#gallery-button-patch').getAttribute('href');
  await page.locator('#gallery-button-patch').focus();
  await page.waitForFunction(() => document.querySelector('[data-phx-main]')?.classList.contains('phx-connected'));
  await page.keyboard.press('Enter');
  await page.waitForFunction(target => location.href === target, base + href);
  const navigation = {href, url: page.url()};
  return {passed: failures.length === 0, failures, slices, focus, description, navigation};
}
