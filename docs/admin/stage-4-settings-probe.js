async page => {
  const samples = [], failures = [];
  const out = '/home/kirill/storage/projects/delivest/delivest/docs/admin/stage-4/';
  for (const theme of ['light', 'dark']) {
    await page.goto('http://localhost:4100/staff/foundation-gallery?view=settings');
    await page.evaluate(t => localStorage.setItem('phx:theme', t), theme);
    for (const width of [390, 768, 1280, 1440, 1920]) {
      await page.setViewportSize({width, height: 1000});
      await page.reload();
      await page.locator('#gallery-setting-variants').waitFor();
      await page.evaluate(async () => {await document.fonts.ready; await Promise.all(document.getAnimations().map(a=>a.finished.catch(()=>{})));});
      const sample = await page.evaluate(() => {
        const rows = [...document.querySelectorAll('.foundation-setting-row')];
        return {overflow: document.documentElement.scrollWidth > innerWidth,
          rows: rows.map(e => ({id:e.id,overflow:e.scrollWidth>e.clientWidth,direction:getComputedStyle(e).flexDirection})),
          dangling: rows.flatMap(e=>[...e.querySelectorAll('[aria-describedby]')].flatMap(c=>(c.getAttribute('aria-describedby')||'').split(' ').filter(id=>id&&!document.getElementById(id)))),
          unnamed: rows.flatMap(e=>[...e.querySelectorAll('input:not([type=hidden]),select')].filter(c=>!c.labels?.length&&!c.getAttribute('aria-label')&&!c.getAttribute('aria-labelledby')).map(c=>c.id))};
      });
      samples.push({theme,width,...sample});
      if(sample.overflow||sample.rows.some(r=>r.overflow)||sample.dangling.length||sample.unnamed.length) failures.push({theme,width,...sample});
      if ([390,1440].includes(width)) await page.locator('#gallery-baseline-compact-form').screenshot({path:out+`gallery-${theme}-${width}.png`});
    }
    await page.setViewportSize({width:1440,height:1000});
    for(const width of [570,571]) {
      await page.locator('#gallery-setting-variants').evaluate((e,w)=>{e.style.width=w+'px';e.style.maxWidth='none';},width);
      const row = await page.locator('#gallery-setting-field').evaluate(e=>({direction:getComputedStyle(e).flexDirection,overflow:e.scrollWidth>e.clientWidth}));
      samples.push({theme,container:width,...row});
      if(row.overflow||row.direction!==(width===570?'column':'row')) failures.push({theme,container:width,...row});
    }
  }
  for(const section of ['preorders','kitchen']) {
    for(const theme of ['light','dark']) {
      await page.goto('http://localhost:4100/staff/branches/demo-center/edit/'+section);
      await page.evaluate(t=>localStorage.setItem('phx:theme',t),theme);
      await page.reload();await page.locator('#branch-form').waitFor();
      await page.locator('#branch-form').screenshot({path:out+`${section}-${theme}.png`});
      samples.push({section,theme,rows:await page.locator('#branch-form .foundation-setting-row').count(),keys:await page.locator('#branch-form').evaluate(e=>[...new FormData(e)].map(([k,v])=>[k,v]).filter(([k])=>k.startsWith('branch_form[')))});
    }
  }
  return {passed:failures.length===0,failures,samples};
}
