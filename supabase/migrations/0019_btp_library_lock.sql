-- J22 : bibliothèque d'ouvrages — un élément validé techniquement est figé (traçabilité des prix) ; on le duplique pour le faire évoluer.

create function public.btp_lib_lock() returns trigger language plpgsql set search_path = '' as $$
begin
  if pg_trigger_depth() > 1 then return coalesce(new, old); end if;   -- suppression en cascade de l'élément : autorisée
  if tg_table_name = 'btp_lib_items' then
    if old.validated and new.validated and (new.code, new.designation, new.unit, new.note) is distinct from (old.code, old.designation, old.unit, old.note) then
      raise exception 'élément validé : dupliquer pour le modifier'; end if;
    return new;
  end if;
  if exists (select 1 from public.btp_lib_items i where i.validated and i.tenant_id = coalesce(new.tenant_id, old.tenant_id) and i.id = coalesce(new.item_id, old.item_id))
     or (tg_op = 'UPDATE' and exists (select 1 from public.btp_lib_items i where i.validated and i.tenant_id = old.tenant_id and i.id = old.item_id)) then
    raise exception 'élément validé : dupliquer pour le modifier'; end if;
  return coalesce(new, old);
end $$;
create trigger btp_lib_items_lock before update on public.btp_lib_items for each row execute function public.btp_lib_lock();
create trigger btp_lib_components_lock before insert or update or delete on public.btp_lib_components for each row execute function public.btp_lib_lock();

create function public.btp_lib_duplicate(p_item uuid, p_code text) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); it public.btp_lib_items; v_id uuid; v_code text := upper(trim(coalesce(p_code, '')));
begin
  if auth.uid() is null or not public.has_module('btp', 'write') or public.auth_rank() < 2 or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  if v_code !~ '^[A-Z0-9._-]{1,30}$' then raise exception 'code invalide'; end if;
  select * into it from public.btp_lib_items where id = p_item and tenant_id = t;
  if not found then raise exception 'élément introuvable'; end if;
  insert into public.btp_lib_items (tenant_id, code, designation, unit, note) values (t, v_code, it.designation, it.unit, 'Copie de ' || it.code) returning id into v_id;
  insert into public.btp_lib_components (tenant_id, item_id, kind, label, unit, coef, unit_cost) select t, v_id, kind, label, unit, coef, unit_cost from public.btp_lib_components where item_id = p_item and tenant_id = t;
  return v_id;
end $$;
revoke execute on function public.btp_lib_duplicate(uuid, text) from public, anon;
grant execute on function public.btp_lib_duplicate(uuid, text) to authenticated;
