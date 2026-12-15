-- J2 : services transverses — tiers, documents, notifications, validations
create function public.role_rank(r text) returns int language sql immutable as $$
  select case r when 'owner' then 4 when 'admin' then 3 when 'manager' then 2 else 1 end $$;

create function public.has_any_module(need text default 'read') returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.active and (
      p.role in ('owner','admin') or exists (
        select 1 from public.user_modules um
        join public.tenant_modules tm on tm.tenant_id = p.tenant_id and tm.module_code = um.module_code and tm.enabled
        where um.user_id = p.id and case need
          when 'read' then um.level in ('read','write','admin')
          when 'write' then um.level in ('write','admin')
          else um.level = 'admin' end))) $$;

create function public.audit_row() returns trigger language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  r := case when tg_op = 'DELETE' then old else new end;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id)
  values (r.tenant_id, auth.uid(), tg_op, nullif(tg_argv[0], ''), tg_table_name, r.id::text);
  return null;
end $$;

-- ===== Tiers partagés =====
create table public.parties (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 160),
  roles text[] not null default '{client}'
    check (cardinality(roles) between 1 and 5 and roles <@ array['client','fournisseur','prospect','employe','autre']),
  is_company boolean not null default false,
  phone text check (length(phone) <= 30),
  whatsapp text check (length(whatsapp) <= 30),
  email text check (length(email) <= 160 and (email is null or email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')),
  address text check (length(address) <= 300),
  city text check (length(city) <= 80),
  tax_id text check (length(tax_id) <= 40),
  notes text check (length(notes) <= 1000),
  active boolean not null default true,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (id, tenant_id)
);
create index on public.parties (tenant_id, lower(name));
create index on public.parties using gin (roles);

-- ===== Documents =====
create table public.documents (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  module_code text references public.modules(code),
  title text not null check (length(title) between 2 and 200),
  kind text not null default 'autre' check (kind in ('contrat','devis','facture','bon','photo','rapport','plan','technique','administratif','justificatif','autre')),
  storage_path text not null unique check (storage_path !~ '\.\.'),
  mime text not null check (mime in ('application/pdf','image/jpeg','image/png','image/webp',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')),
  size_bytes int not null check (size_bytes between 1 and 10485760),
  doc_group uuid not null default gen_random_uuid(),
  version int not null default 1 check (version >= 1),
  party_id uuid references public.parties(id),
  entity text check (length(entity) <= 60),
  entity_id text check (length(entity_id) <= 60),
  uploaded_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  unique (doc_group, version)
);
create index on public.documents (tenant_id, created_at desc);
create index on public.documents (entity, entity_id);

-- ===== Notifications =====
create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  title text not null, body text,
  level text not null default 'info' check (level in ('info','warn','alert')),
  link text check (link is null or link ~ '^#/[A-Za-z0-9/_-]*$'),
  module_code text,
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create index on public.notifications (user_id, read_at, created_at desc);

-- ===== Validations =====
create table public.approval_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('demande_achat','depense_exceptionnelle','paiement_fournisseur','remise_commerciale','annulation_facture','ajustement_stock','transfert_financier')),
  module_code text references public.modules(code),
  threshold numeric(15,0) not null default 0 check (threshold >= 0),
  approver_role text not null check (approver_role in ('manager','admin','owner')),
  enabled boolean not null default true,
  unique nulls not distinct (tenant_id, kind, module_code, threshold)
);

create table public.approvals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('demande_achat','depense_exceptionnelle','paiement_fournisseur','remise_commerciale','annulation_facture','ajustement_stock','transfert_financier')),
  module_code text references public.modules(code),
  entity text check (length(entity) <= 60), entity_id text check (length(entity_id) <= 60),
  title text not null check (length(title) between 2 and 200),
  amount numeric(15,0) not null default 0 check (amount >= 0),
  status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  required_role text check (required_role in ('manager','admin','owner')),
  requested_by uuid not null,
  decided_by uuid, decided_at timestamptz, decision_note text check (length(decision_note) <= 500),
  created_at timestamptz not null default now()
);
create index on public.approvals (tenant_id, status, created_at desc);

create function public.request_approval(p_kind text, p_module text, p_entity text, p_entity_id text, p_title text, p_amount numeric default 0)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_t uuid := public.auth_tenant(); v_rule record; v_id uuid; v_status text := 'pending'; v_req text;
begin
  if v_t is null then raise exception 'non autorisé'; end if;
  if p_module is null then
    if not public.has_any_module() then raise exception 'non autorisé'; end if;
  elsif not public.has_module(p_module) then raise exception 'module interdit'; end if;
  select * into v_rule from public.approval_rules
    where tenant_id = v_t and kind = p_kind and enabled and (module_code is null or module_code = p_module) and threshold <= coalesce(p_amount, 0)
    order by threshold desc, (module_code is not null) desc limit 1;
  if found then v_req := v_rule.approver_role;
  elsif exists (select 1 from public.approval_rules where tenant_id = v_t and kind = p_kind and enabled) then v_status := 'approved'; -- sous le plus petit seuil
  else v_req := 'admin'; end if; -- aucune règle : prudence
  insert into public.approvals (tenant_id, kind, module_code, entity, entity_id, title, amount, status, required_role, requested_by,
                                decided_by, decided_at, decision_note)
  values (v_t, p_kind, p_module, p_entity, p_entity_id, left(p_title, 200), coalesce(p_amount, 0), v_status, v_req, auth.uid(),
          case when v_status = 'approved' then auth.uid() end, case when v_status = 'approved' then now() end,
          case when v_status = 'approved' then 'Sous le seuil : validation automatique' end)
  returning id into v_id;
  if v_status = 'pending' then
    insert into public.notifications (tenant_id, user_id, title, body, level, link, module_code)
    select v_t, p.id, 'Validation requise', left(p_title, 200), 'warn', '#/s/approvals', p_module
    from public.profiles p where p.tenant_id = v_t and p.active and p.id <> auth.uid() and public.role_rank(p.role) >= public.role_rank(v_req);
  end if;
  return v_id;
end $$;

create function public.decide_approval(p_id uuid, p_approve boolean, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare a public.approvals; v_t uuid := public.auth_tenant();
begin
  select * into a from public.approvals where id = p_id and tenant_id = v_t for update;
  if not found then raise exception 'demande introuvable'; end if;
  if a.status <> 'pending' then raise exception 'demande déjà traitée'; end if;
  if public.role_rank(public.auth_role()) < public.role_rank(a.required_role) then raise exception 'rôle insuffisant'; end if;
  if a.requested_by = auth.uid() and exists (select 1 from public.profiles p where p.tenant_id = v_t and p.active and p.id <> auth.uid()
       and public.role_rank(p.role) >= public.role_rank(a.required_role)) then
    raise exception 'auto-validation interdite'; end if;
  if not p_approve and coalesce(trim(p_note), '') = '' then raise exception 'motif obligatoire'; end if;
  update public.approvals set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(),
    decided_at = now(), decision_note = left(nullif(trim(p_note), ''), 500) where id = p_id;
  insert into public.notifications (tenant_id, user_id, title, body, level, link, module_code)
  values (v_t, a.requested_by, case when p_approve then 'Demande approuvée' else 'Demande refusée' end, left(a.title, 200),
          case when p_approve then 'info' else 'alert' end, '#/s/approvals', a.module_code);
end $$;

create function public.cancel_approval(p_id uuid) returns void language sql security definer set search_path = '' as $$
  update public.approvals set status = 'cancelled' where id = p_id and requested_by = auth.uid() and status = 'pending' $$;

create function public.seed_default_rules(p_tenant uuid) returns void language sql security definer set search_path = '' as $$
  insert into public.approval_rules (tenant_id, kind, threshold, approver_role)
  select p_tenant, k, t.th, t.r from unnest(array['demande_achat','depense_exceptionnelle','paiement_fournisseur','transfert_financier']) k,
    (values (100000, 'manager'), (1000000, 'admin'), (5000000, 'owner')) t(th, r)
  union all select p_tenant, 'remise_commerciale', 50000, 'manager' union all select p_tenant, 'remise_commerciale', 500000, 'admin'
  union all select p_tenant, 'annulation_facture', 0, 'admin' union all select p_tenant, 'ajustement_stock', 0, 'manager'
  on conflict do nothing $$;

-- Audit
create trigger audit_parties   after insert or update or delete on public.parties        for each row execute function public.audit_row('');
create trigger audit_documents after insert or update or delete on public.documents      for each row execute function public.audit_row('');
create trigger audit_rules     after insert or update or delete on public.approval_rules for each row execute function public.audit_row('');
create trigger audit_approvals after insert or update or delete on public.approvals      for each row execute function public.audit_row('');

-- RLS
alter table public.parties enable row level security;
alter table public.documents enable row level security;
alter table public.notifications enable row level security;
alter table public.approval_rules enable row level security;
alter table public.approvals enable row level security;

create policy parties_s on public.parties for select to authenticated using (tenant_id = public.auth_tenant() and public.has_any_module());
create policy parties_i on public.parties for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_any_module('write'));
create policy parties_u on public.parties for update to authenticated using (tenant_id = public.auth_tenant() and public.has_any_module('write'))
  with check (tenant_id = public.auth_tenant() and public.has_any_module('write'));

create policy docs_s on public.documents for select to authenticated using (tenant_id = public.auth_tenant()
  and case when module_code is null then public.has_any_module() else public.has_module(module_code) end);
create policy docs_i on public.documents for insert to authenticated with check (tenant_id = public.auth_tenant() and uploaded_by = auth.uid()
  and storage_path like tenant_id::text || '/%'
  and case when module_code is null then public.has_any_module('write') else public.has_module(module_code, 'write') end);
create policy docs_d on public.documents for delete to authenticated using (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'));

create policy notif_s on public.notifications for select to authenticated using (user_id = auth.uid());
create policy notif_u on public.notifications for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy notif_d on public.notifications for delete to authenticated using (user_id = auth.uid());

create policy rules_s on public.approval_rules for select to authenticated using (tenant_id = public.auth_tenant() and public.has_any_module());
create policy rules_w on public.approval_rules for all to authenticated using (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'))
  with check (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'));
create policy appr_s on public.approvals for select to authenticated using (tenant_id = public.auth_tenant()
  and (requested_by = auth.uid() or public.role_rank(public.auth_role()) >= 2));

-- Privilèges : écritures uniquement via RLS / RPC
revoke all on public.parties, public.documents, public.notifications, public.approval_rules, public.approvals from anon;
revoke delete on public.parties from authenticated;
revoke update on public.documents from authenticated;
revoke insert, update, delete on public.approvals from authenticated;
revoke insert on public.notifications from authenticated;
revoke update on public.notifications from authenticated;
grant update (read_at) on public.notifications to authenticated;

revoke execute on function public.request_approval(text,text,text,text,text,numeric), public.decide_approval(uuid,boolean,text),
  public.cancel_approval(uuid), public.seed_default_rules(uuid), public.role_rank(text), public.has_any_module(text), public.audit_row() from public, anon;
grant execute on function public.request_approval(text,text,text,text,text,numeric), public.decide_approval(uuid,boolean,text),
  public.cancel_approval(uuid), public.role_rank(text), public.has_any_module(text) to authenticated;
revoke execute on function public.seed_default_rules(uuid) from authenticated;

-- Durcissement global : TRUNCATE contourne la RLS, jamais utile côté API
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

-- Lecture d'un fichier : même droit que la ligne `documents` correspondante
create function public.can_read_doc(p_path text) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.documents d where d.storage_path = p_path and d.tenant_id = public.auth_tenant()
    and case when d.module_code is null then public.has_any_module() else public.has_module(d.module_code) end) $$;
revoke execute on function public.can_read_doc(text) from public, anon;
grant execute on function public.can_read_doc(text) to authenticated;

-- Storage (si présent : Supabase) : bucket privé, 10 Mo, types limités
do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'storage') then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('docs', 'docs', false, 10485760, array['application/pdf','image/jpeg','image/png','image/webp',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'])
    on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
    execute $p$create policy docs_obj_s on storage.objects for select to authenticated using (bucket_id = 'docs' and public.can_read_doc(name))$p$;
    execute $p$create policy docs_obj_i on storage.objects for insert to authenticated with check (bucket_id = 'docs'
      and (storage.foldername(name))[1] = public.auth_tenant()::text and public.has_any_module('write'))$p$;
    execute $p$create policy docs_obj_d on storage.objects for delete to authenticated using (bucket_id = 'docs'
      and (storage.foldername(name))[1] = public.auth_tenant()::text and (public.auth_role() in ('owner','admin') or owner_id = auth.uid()::text))$p$;
  end if;
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.notifications;
  end if;
end $$;
