// Run from server/assets: node scripts/generate_lucide_icons.mjs
// Exact Lucide SVG geometry, generated from the pinned package; no runtime JS is needed.
import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const assets = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const source = path.join(assets, 'node_modules/lucide-react');
const destination = path.join(assets, '../priv/lucide');
const pkg = JSON.parse(await fs.readFile(path.join(source, 'package.json'), 'utf8'));
if (pkg.version !== '1.87.0') throw new Error(`Expected lucide-react 1.87.0, got ${pkg.version}`);

// Old names are input aliases only, preserving existing stored/test/UI contracts.
const aliases = {
  'adjustments-horizontal': 'sliders-horizontal',
  'archive-box-arrow-down': 'archive-arrow-down',
  'arrow-down': 'arrow-down',
  'arrow-down-left': 'arrow-down-left',
  'arrow-down-tray': 'download',
  'arrow-left': 'arrow-left',
  'arrow-left-on-rectangle': 'log-out',
  'arrow-path': 'refresh-cw',
  'arrow-right': 'arrow-right',
  'arrow-right-circle': 'circle-arrow-right',
  'arrow-right-end-on-rectangle': 'log-in',
  'arrow-right-on-rectangle': 'log-out',
  'arrow-top-right-on-square': 'external-link',
  'arrow-up': 'arrow-up',
  'arrow-up-right': 'arrow-up-right',
  'arrow-up-tray': 'upload',
  'arrow-uturn-left': 'undo-2',
  'arrows-pointing-in': 'minimize',
  'arrows-pointing-out': 'maximize',
  'arrows-right-left': 'arrow-right-left',
  banknotes: 'banknote',
  'bars-3': 'menu',
  beaker: 'flask-conical',
  bell: 'bell',
  'bell-alert': 'bell-ring',
  'bell-slash': 'bell-off',
  bolt: 'zap',
  'book-open': 'book-open',
  'building-office-2': 'building-2',
  'building-storefront': 'store',
  calculator: 'calculator',
  calendar: 'calendar',
  'calendar-days': 'calendar-days',
  camera: 'camera',
  'chart-bar': 'chart-no-axes-combined',
  'chat-bubble-left': 'message-square',
  'chat-bubble-left-right': 'messages-square',
  check: 'check',
  'check-badge': 'badge-check',
  'check-circle': 'circle-check',
  'chevron-down': 'chevron-down',
  'chevron-right': 'chevron-right',
  'chevron-up': 'chevron-up',
  'chevron-up-down': 'chevrons-up-down',
  clock: 'clock',
  'cloud-arrow-up': 'cloud-upload',
  'cog-6-tooth': 'settings',
  'command-line': 'terminal',
  'computer-desktop': 'monitor',
  'credit-card': 'credit-card',
  cube: 'box',
  'device-phone-mobile': 'smartphone',
  'document-arrow-up': 'file-up',
  'document-magnifying-glass': 'file-search',
  'document-text': 'file-text',
  'ellipsis-horizontal': 'ellipsis',
  'exclamation-circle': 'circle-alert',
  'exclamation-triangle': 'triangle-alert',
  fire: 'flame',
  funnel: 'list-filter',
  gift: 'gift',
  'globe-alt': 'globe',
  'globe-europe-africa': 'earth',
  identification: 'contact-round',
  inbox: 'inbox',
  key: 'key-round',
  language: 'languages',
  'light-bulb': 'lightbulb',
  link: 'link',
  'list-bullet': 'list',
  'magnifying-glass': 'search',
  map: 'map',
  'map-pin': 'map-pin',
  megaphone: 'megaphone',
  minus: 'minus',
  moon: 'moon',
  'no-symbol': 'ban',
  pause: 'pause',
  'pencil-square': 'square-pen',
  phone: 'phone',
  photo: 'image',
  plus: 'plus',
  'plus-circle': 'circle-plus',
  printer: 'printer',
  'puzzle-piece': 'puzzle',
  'queue-list': 'list-ordered',
  'receipt-percent': 'badge-percent',
  'rectangle-stack': 'layers',
  'shield-check': 'shield-check',
  'shopping-bag': 'shopping-bag',
  'shopping-cart': 'shopping-cart',
  signal: 'radio',
  sparkles: 'sparkles',
  'speaker-wave': 'volume-2',
  'speaker-x-mark': 'volume-x',
  'square-3-stack-3d': 'layers-3',
  'squares-2x2': 'layout-grid',
  star: 'star',
  sun: 'sun',
  swatch: 'swatch-book',
  tag: 'tag',
  ticket: 'ticket',
  trash: 'trash-2',
  truck: 'truck',
  tv: 'tv',
  user: 'user-round',
  'user-circle': 'circle-user-round',
  'user-group': 'users-round',
  'user-plus': 'user-round-plus',
  users: 'users',
  'wrench-screwdriver': 'wrench',
  'x-circle': 'circle-x',
  'x-mark': 'x',
  'information-circle': 'info',
};

const extra = ['panel-left', 'settings-2', 'chevron-left', 'grip-vertical'];
const names = [...new Set([...Object.values(aliases), ...extra])].sort();
const escape = (value) => String(value).replaceAll('&', '&amp;').replaceAll('"', '&quot;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
const icons = {};
for (const name of names) {
  let modulePath = path.join(source, `dist/esm/icons/${name}.mjs`);
  let { __iconData } = await import(modulePath);
  while (!__iconData) {
    const contents = await fs.readFile(modulePath, 'utf8');
    const alias = contents.match(/export \{ default \} from '\.\/([a-z0-9-]+\.mjs)'/);
    if (!alias) throw new Error(`Missing Lucide data for ${name}`);
    modulePath = path.join(path.dirname(modulePath), alias[1]);
    ({ __iconData } = await import(modulePath));
  }
  if (!__iconData?.node?.length) throw new Error(`Missing Lucide data for ${name}`);
  icons[name] = __iconData.node.map(([tag, attributes]) => {
    if (!['path', 'rect', 'circle', 'ellipse', 'line', 'polyline', 'polygon'].includes(tag)) throw new Error(`Unexpected tag ${tag}`);
    return `<${tag} ${Object.entries(attributes).filter(([key]) => key !== 'key').map(([key, value]) => `${key}="${escape(value)}"`).join(' ')} />`;
  }).join('');
}
await fs.mkdir(destination, { recursive: true });
await fs.writeFile(path.join(destination, 'icons.json'), JSON.stringify({ version: pkg.version, aliases, icons }, null, 2) + '\n');
await fs.copyFile(path.join(source, 'LICENSE'), path.join(destination, 'LICENSE'));
console.log(`Generated ${names.length} Lucide icons and ${Object.keys(aliases).length} legacy aliases.`);
