async (page) => {
  const base = new URL(page.url()).origin;
  const path = '/staff/foundation-gallery?view=list';
  const expected = {
    light: {
      tokens: ['#f7f7f8','#fff','#232329','#65656e','#dedee3','#eeeef1','#484848','#fff','#484848','#eee','#484848','#205334','#e6f6ec','#c2e5cf','#694712','#fcf3dd','#eedeb5','#a12c3c','#fff0f2','#efcbd3','#a12c3c','#7e1f30','#fff'],
      page: 'rgb(247, 247, 248)', surface: 'rgb(255, 255, 255)', text: 'rgb(35, 35, 41)',
    },
    dark: {
      tokens: ['#18181c','#232327','#f5f4f4','#b6b4bd','#404047','#343439','#484848','#fff','#ddd','#383838','#bbb','#b4ecc5','#243c2f','#395840','#f5dc9e','#3c3425','#645536','#ff969d','#40272c','#67404b','#9a3244','#ac3e53','#fff'],
      page: 'rgb(24, 24, 28)', surface: 'rgb(35, 35, 39)', text: 'rgb(245, 244, 244)',
    },
  };
  const names = ['page','surface','text','help','line','line-hover','action','action-text','action-hover','accent-surface','focus','success-text','success-bg','success-line','warning-text','warning-bg','warning-line','error-text','error-bg','error-line','danger','danger-hover','danger-text'];
  const luminance = (hex) => {
    const full = hex.length === 4 ? '#' + [...hex.slice(1)].map(c => c + c).join('') : hex;
    const rgb = [1, 3, 5].map(i => parseInt(full.slice(i, i + 2), 16) / 255);
    const linear = rgb.map(value => value <= .04045 ? value / 12.92 : ((value + .055) / 1.055) ** 2.4);
    return linear[0] * .2126 + linear[1] * .7152 + linear[2] * .0722;
  };
  const contrast = (a, b) => {
    const values = [luminance(a), luminance(b)].sort((x, y) => y - x);
    return Math.round((values[0] + .05) / (values[1] + .05) * 100) / 100;
  };
  const rgb = (hex) => {
    const full = hex.length === 4 ? '#' + [...hex.slice(1)].map(c => c + c).join('') : hex;
    return `rgb(${[1, 3, 5].map(i => parseInt(full.slice(i, i + 2), 16)).join(', ')})`;
  };
  const failures = [];
  const slices = [];
  const priorTheme = await page.locator('html').evaluate(() => localStorage.getItem('phx:theme'));
  let report;
  try {
    for (const theme of ['light', 'dark']) {
      await page.goto(base + path, { waitUntil: 'domcontentloaded' });
      await page.getByRole('combobox', { name: 'Select a fixture product' }).waitFor({ state: 'visible' });
      await page.locator('html').evaluate((_, value) => localStorage.setItem('phx:theme', value), theme);
      await page.reload();
      await page.getByRole('combobox', { name: 'Select a fixture product' }).waitFor({ state: 'visible' });
      await page.getByRole('combobox', { name: 'Select a fixture product' }).click();
      const sample = await page.evaluate(async (tokenNames) => {
        await document.fonts.ready;
        const root = document.documentElement;
        const rootStyle = getComputedStyle(root);
        const popup = document.querySelector('[data-slot="combobox-content"]');
        const sidebar = document.querySelector('#main-sidebar');
        const existingBadge = document.querySelector('.staff-badge-error');
        const badge = existingBadge || document.createElement('span');
        if (!existingBadge) {
          badge.className = 'staff-badge staff-badge-error';
          document.body.append(badge);
        }
        const badgeStyle = getComputedStyle(badge);
        const badgeColors = { text: badgeStyle.color, background: badgeStyle.backgroundColor, border: badgeStyle.borderTopColor, source: existingBadge ? 'existing' : 'class probe' };
        if (!existingBadge) badge.remove();
        return {
          theme: root.getAttribute('data-theme'),
          staffMarker: root.getAttribute('data-staff-ui'),
          tokenValues: tokenNames.map(name => rootStyle.getPropertyValue('--staff-' + name).trim()),
          page: getComputedStyle(document.body).backgroundColor,
          sidebar: sidebar && getComputedStyle(sidebar).backgroundColor,
          portal: popup && getComputedStyle(popup).backgroundColor,
          portalText: popup && getComputedStyle(popup).color,
          portalInsideShell: !!popup?.closest('.foundation-shell'),
          bodyFontSize: getComputedStyle(document.body).fontSize,
          interLoaded: document.fonts.check('15px Inter', 'Товары'),
          h1: [...document.querySelectorAll('h1')].filter(el => el.getClientRects().length > 0).length,
          errorBadge: badgeColors,
        };
      }, names);
      const target = expected[theme];
      if (sample.theme !== theme || sample.staffMarker !== 'true') failures.push(`${theme}: initial theme/marker`);
      sample.tokenValues.forEach((value, index) => {
        if (value !== target.tokens[index]) failures.push(`${theme}: --staff-${names[index]}=${value}`);
      });
      if (sample.page !== target.page || sample.sidebar !== target.surface || sample.portal !== target.surface || sample.portalText !== target.text || sample.portalInsideShell) failures.push(`${theme}: computed page/sidebar/portal`);
      if (sample.bodyFontSize !== '15px' || !sample.interLoaded || sample.h1 !== 1) failures.push(`${theme}: typography/heading`);
      if (sample.errorBadge.text !== rgb(target.tokens[17]) || sample.errorBadge.background !== rgb(target.tokens[18]) || sample.errorBadge.border !== rgb(target.tokens[19])) failures.push(`${theme}: error badge computed colors`);
      sample.contrast = {
        textPage: contrast(target.tokens[2], target.tokens[0]),
        textSurface: contrast(target.tokens[2], target.tokens[1]),
        helpPage: contrast(target.tokens[3], target.tokens[0]),
        helpSurface: contrast(target.tokens[3], target.tokens[1]),
        action: contrast(target.tokens[7], target.tokens[6]),
        actionHover: contrast(theme === 'dark' ? target.tokens[0] : target.tokens[7], target.tokens[8]),
        focusPage: contrast(target.tokens[10], target.tokens[0]),
        focusSurface: contrast(target.tokens[10], target.tokens[1]),
        success: contrast(target.tokens[11], target.tokens[12]),
        warning: contrast(target.tokens[14], target.tokens[15]),
        error: contrast(target.tokens[17], target.tokens[18]),
        danger: contrast(target.tokens[22], target.tokens[20]),
        borderSurface: contrast(target.tokens[4], target.tokens[1]),
      };
      for (const [name, value] of Object.entries(sample.contrast)) {
        if (name !== 'borderSurface' && value < (name.startsWith('focus') ? 3 : 4.5)) failures.push(`${theme}: ${name} contrast ${value}`);
      }
      slices.push(sample);
      await page.keyboard.press('Escape');
    }
    await page.goto(base + '/', { waitUntil: 'domcontentloaded' });
    const publicSample = await page.locator('html').evaluate(() => {
      const root = document.documentElement;
      return { marker: root.getAttribute('data-staff-ui'), staffPage: getComputedStyle(root).getPropertyValue('--staff-page').trim(), bodyFontSize: getComputedStyle(document.body).fontSize };
    });
    if (publicSample.marker !== null || publicSample.staffPage || publicSample.bodyFontSize !== '16px') failures.push('public isolation');
    report = { passed: failures.length === 0, failures, slices, publicSample };
  } finally {
    await page.goto(base + path, { waitUntil: 'domcontentloaded' });
    await page.getByRole('combobox', { name: 'Select a fixture product' }).waitFor({ state: 'visible' });
    await page.locator('html').evaluate((_, value) => value === null ? localStorage.removeItem('phx:theme') : localStorage.setItem('phx:theme', value), priorTheme);
    await page.reload();
    await page.getByRole('combobox', { name: 'Select a fixture product' }).waitFor({ state: 'visible' });
  }
  await page.locator('html').evaluate((_, value) => { window.__stage2PaletteProbe = value; }, report);
  return report;
}
