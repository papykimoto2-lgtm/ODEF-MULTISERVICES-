import { el, toast } from '../ui.js';

export async function unreadCount(sb) {
  const { count } = await sb.from('notifications').select('id', { count: 'exact', head: true }).is('read_at', null);
  return count || 0;
}

export async function mount(root, { sb, refreshBell }) {
  const { data, error } = await sb.from('notifications').select('*').order('created_at', { ascending: false }).limit(100);
  if (error) return toast(error.message, true);
  const mark = async (ids) => { await sb.from('notifications').update({ read_at: new Date().toISOString() }).in('id', ids); refreshBell(); };
  root.replaceChildren(
    el('div', { className: 'bar-top' }, el('span'), el('button', { className: 'ghost', textContent: 'Tout marquer comme lu', onclick: async () => {
      await mark(data.filter((n) => !n.read_at).map((n) => n.id)); mount(root, { sb, refreshBell }); } })),
    el('div', { className: 'list' }, ...(data.length ? data.map((n) => el('button', { className: 'row notif ' + n.level + (n.read_at ? ' read' : ''), onclick: async () => {
      if (!n.read_at) await mark([n.id]);
      if (n.link && /^#\/[A-Za-z0-9/_-]*$/.test(n.link)) location.hash = n.link; else mount(root, { sb, refreshBell });
    } }, el('strong', { textContent: n.title }), el('small', { textContent: `${n.body || ''} · ${n.created_at.slice(0, 16).replace('T', ' ')}` }))) : [el('p', { textContent: 'Aucune notification.' })])));
}
