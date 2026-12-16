import { el } from '../../js/ui.js';
import { mount } from '../../js/modules/transport.js';

// Mêmes écrans que le module du hub, sans barre d'onglets propre.
export async function render(ctx, tab) {
  const root = el('div', { className: 'page' });
  await mount(root, { sb: ctx.sb, level: ctx.level, tab, hideTabs: true });
  return root;
}
