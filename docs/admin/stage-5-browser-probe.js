async page => {
  const out = '/home/kirill/storage/projects/delivest/delivest/docs/admin/stage-5/';
  const samples = [];
  for (const theme of ['light', 'dark']) {
    await page.goto('http://localhost:4100/staff/b/demo-center/integrations/frontpad');
    await page.evaluate(t => localStorage.setItem('phx:theme', t), theme);
    for (const width of [390,768,1280,1440,1920]) {
      await page.setViewportSize({width,height:1000});
      await page.reload();
      await page.waitForFunction(()=>document.querySelector('.phx-connected'));
      await page.evaluate(async()=>{await document.fonts.ready;await Promise.all(document.getAnimations().map(a=>a.finished.catch(()=>{})));});
      samples.push({theme,width,...await page.locator('#frontpad-sections').evaluate(e=>({
        documentOverflow:document.documentElement.scrollWidth>innerWidth,
        localOverflow:e.scrollWidth>e.clientWidth,
        orientation:e.querySelector('[role=tablist]').getAttribute('aria-orientation'),
        duplicateIds:[...document.querySelectorAll('[id]')].map(e=>e.id).filter((id,i,ids)=>ids.indexOf(id)!==i),
        hiddenFocus:[...e.querySelectorAll('[data-section-panel][hidden] input')].some(i=>i.getClientRects().length>0)
      }))});
      if ([390,1440].includes(width)) await page.locator('#frontpad-settings').screenshot({path:out+`frontpad-${theme}-${width}.png`});
    }
    for(const width of [899,900]) {
      await page.locator('.staff-section-container').evaluate((e,w)=>{e.style.width=w+'px';e.style.maxWidth='none'},width);
      await page.waitForTimeout(100);
      samples.push({theme,container:width,...await page.locator('#frontpad-sections').evaluate(e=>({display:getComputedStyle(e).display,orientation:e.querySelector('[role=tablist]').getAttribute('aria-orientation')}))});
    }
  }
  return samples;
}
