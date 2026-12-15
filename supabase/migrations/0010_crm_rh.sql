-- J9 : CRM commercial centralisé + Ressources humaines (dossiers, présences, congés, affectations, évaluations, états de paie)
-- Paie : AUCUN taux légal (CNPS/ITS) n'est codé. Paramètres explicites, à valider par l'expert paie avant génération.
-- Les écritures de paie ne sont pas passées en comptabilité (à valider par l'expert-comptable).

create function public.auth_rank() returns int language sql stable security definer set search_path = '' as $$
  select case when public.auth_tenant() is null then 0 else public.role_rank(public.auth_role()) end $$;

-- ===================== CRM =====================
create table public.crm_stages (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text not null check (code ~ '^[a-z0-9_]{2,30}$'), label text not null check (length(label) between 2 and 60), sort int not null,
  kind text not null default 'open' check (kind in ('open','quote','won','lost')), active boolean not null default true,
  unique (tenant_id, code), unique (id, tenant_id)
);
create table public.crm_leads (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 160), company text check (length(company) <= 160),
  phone text check (length(phone) <= 30), whatsapp text check (length(whatsapp) <= 30),
  email text check (length(email) <= 160 and (email is null or email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')),
  source text not null default 'autre' check (source in ('whatsapp','facebook','instagram','linkedin','terrain','recommandation','site','appel','autre')),
  pole text not null references public.modules(code), need text check (length(need) <= 1000),
  owner_id uuid default auth.uid() references public.profiles(id), stage_id uuid not null, est_amount numeric(15,0) not null default 0 check (est_amount >= 0),
  next_action text check (length(next_action) <= 300), next_action_date date,
  party_id uuid references public.parties(id), lost_reason text check (length(lost_reason) <= 300), won_at timestamptz,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), foreign key (stage_id, tenant_id) references public.crm_stages(id, tenant_id)
);
create index on public.crm_leads (tenant_id, stage_id);
create index on public.crm_leads (tenant_id, next_action_date) where next_action_date is not null;
create index on public.crm_leads (owner_id);
create table public.crm_stage_log (
  id bigint generated always as identity primary key, tenant_id uuid not null, lead_id uuid not null, stage_id uuid not null,
  at timestamptz not null default now(), by_user uuid default auth.uid(),
  foreign key (lead_id, tenant_id) references public.crm_leads(id, tenant_id) on delete cascade, foreign key (stage_id, tenant_id) references public.crm_stages(id, tenant_id)
);
create index on public.crm_stage_log (lead_id);
create table public.crm_activities (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(), lead_id uuid not null,
  kind text not null check (kind in ('appel','whatsapp','email','visite','note','rappel')), direction text check (direction in ('sortant','entrant')),
  summary text not null check (length(summary) between 2 and 1000), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (lead_id, tenant_id) references public.crm_leads(id, tenant_id) on delete cascade
);
create index on public.crm_activities (lead_id, created_at desc);
create table public.crm_templates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 80), channel text not null check (channel in ('whatsapp','email')), subject text check (length(subject) <= 160),
  body text not null check (length(body) between 2 and 2000), active boolean not null default true, created_at timestamptz not null default now()
);
-- Point d'extension : file d'envoi pour les API officielles WhatsApp / email (aucun envoi automatique tant qu'aucun connecteur n'est branché)
create table public.crm_outbox (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, lead_id uuid not null, channel text not null check (channel in ('whatsapp','email')),
  to_addr text not null check (length(to_addr) <= 160), subject text check (length(subject) <= 160), body text not null check (length(body) <= 4000),
  status text not null default 'queued' check (status in ('queued','sent','failed','cancelled')), provider text, error text,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(), sent_at timestamptz,
  foreign key (lead_id, tenant_id) references public.crm_leads(id, tenant_id) on delete cascade
);
create index on public.crm_outbox (tenant_id, status);

create function public.seed_crm(p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.crm_stages (tenant_id, code, label, sort, kind) values
    (p_tenant,'nouveau','Nouveau prospect',1,'open'),(p_tenant,'qualifie','Prospect qualifié',2,'open'),(p_tenant,'contact','Contact établi',3,'open'),
    (p_tenant,'besoin','Besoin identifié',4,'open'),(p_tenant,'devis','Devis transmis',5,'quote'),(p_tenant,'negociation','Négociation',6,'quote'),
    (p_tenant,'signe','Contrat signé',7,'won'),(p_tenant,'client','Client actif',8,'won'),(p_tenant,'perdu','Perdu',9,'lost')
  on conflict (tenant_id, code) do nothing;
end $$;
create function public.crm_init() returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  perform public.seed_crm(public.auth_tenant());
end $$;

create function public.crm_lead_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    select id into new.stage_id from public.crm_stages where tenant_id = new.tenant_id and active order by sort limit 1;
    if new.stage_id is null then raise exception 'pipeline non initialisé'; end if;
    new.party_id := null; new.won_at := null; new.lost_reason := null;
  end if;
  if new.owner_id is not null and not exists (select 1 from public.profiles where id = new.owner_id and tenant_id = new.tenant_id and active) then raise exception 'responsable invalide'; end if;
  if not exists (select 1 from public.tenant_modules where tenant_id = new.tenant_id and module_code = new.pole) then raise exception 'activité non activée'; end if;
  return new;
end $$;
create trigger crm_leads_guard before insert or update of owner_id, pole on public.crm_leads for each row execute function public.crm_lead_guard();
create function public.crm_lead_log() returns trigger language plpgsql security definer set search_path = '' as $$
begin insert into public.crm_stage_log (tenant_id, lead_id, stage_id) values (new.tenant_id, new.id, new.stage_id); return null; end $$;
create trigger crm_leads_log after insert on public.crm_leads for each row execute function public.crm_lead_log();

create function public.crm_can_touch(p_lead uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.crm_leads where id = p_lead and tenant_id = public.auth_tenant()
    and (owner_id = auth.uid() or created_by = auth.uid() or public.auth_rank() >= 2)) $$;

create function public.crm_move_lead(p_id uuid, p_stage text, p_reason text default null) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); l public.crm_leads; s public.crm_stages; cur public.crm_stages; v_party uuid;
begin
  if not public.crm_can_touch(p_id) then raise exception 'prospect introuvable'; end if;
  select * into l from public.crm_leads where id = p_id and tenant_id = t for update;
  select * into s from public.crm_stages where tenant_id = t and code = p_stage and active;
  if not found then raise exception 'étape inconnue'; end if;
  select * into cur from public.crm_stages where id = l.stage_id;
  if cur.kind in ('won','lost') and public.auth_rank() < 2 then raise exception 'prospect clôturé : demandez à un responsable'; end if;
  if s.id = l.stage_id then return; end if;
  if s.kind = 'lost' and length(coalesce(trim(p_reason), '')) < 3 then raise exception 'motif de perte obligatoire'; end if;
  if s.kind = 'won' and l.party_id is null then
    insert into public.parties (tenant_id, name, roles, is_company, phone, whatsapp, email, notes)
    values (t, coalesce(nullif(l.company, ''), l.name), '{client}', l.company is not null and l.company <> '', l.phone, l.whatsapp, l.email, 'Issu du CRM')
    returning id into v_party;
    update public.crm_leads set party_id = v_party where id = p_id;
  end if;
  update public.crm_leads set stage_id = s.id, won_at = case when s.kind = 'won' then coalesce(won_at, now()) else null end,
    lost_reason = case when s.kind = 'lost' then left(trim(p_reason), 300) else null end where id = p_id;
  insert into public.crm_stage_log (tenant_id, lead_id, stage_id) values (t, p_id, s.id);
  insert into public.crm_activities (tenant_id, lead_id, kind, summary) values (t, p_id, 'note', 'Étape : ' || cur.label || ' → ' || s.label);
end $$;

create function public.crm_enqueue(p_lead uuid, p_channel text, p_subject text, p_body text) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); l public.crm_leads; v_to text; v_id uuid;
begin
  if not public.crm_can_touch(p_lead) then raise exception 'prospect introuvable'; end if;
  select * into l from public.crm_leads where id = p_lead and tenant_id = t;
  v_to := case p_channel when 'whatsapp' then coalesce(l.whatsapp, l.phone) when 'email' then l.email end;
  if v_to is null then raise exception 'coordonnée manquante pour ce canal'; end if;
  insert into public.crm_outbox (tenant_id, lead_id, channel, to_addr, subject, body) values (t, p_lead, p_channel, v_to, left(p_subject, 160), left(p_body, 4000)) returning id into v_id;
  insert into public.crm_activities (tenant_id, lead_id, kind, direction, summary) values (t, p_lead, case p_channel when 'whatsapp' then 'whatsapp' else 'email' end, 'sortant', 'Message préparé : ' || left(p_body, 200));
  return v_id;
end $$;

create function public.crm_stats(p_from date, p_to date) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb;
begin
  if public.auth_rank() < 2 then raise exception 'accès réservé aux responsables'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;
  with l as (select * from public.crm_leads where tenant_id = t and created_at::date between p_from and p_to),
  st as (select l.*, s.kind from l join public.crm_stages s on s.id = l.stage_id),
  q as (select distinct g.lead_id from public.crm_stage_log g join public.crm_stages s on s.id = g.stage_id where g.tenant_id = t and s.kind = 'quote' and g.at::date between p_from and p_to),
  w as (select lead_id, (select est_amount from public.crm_leads c where c.id = g.lead_id) amt from public.crm_stage_log g join public.crm_stages s on s.id = g.stage_id where g.tenant_id = t and s.kind = 'won' and g.at::date between p_from and p_to group by g.lead_id)
  select jsonb_build_object('leads', (select count(*) from l), 'quotes', (select count(*) from q), 'won', (select count(*) from w), 'lost', (select count(*) from st where kind = 'lost'),
    'revenue', (select coalesce(sum(amt), 0) from w), 'pipeline', (select coalesce(sum(est_amount), 0) from st where kind in ('open','quote')), 'open', (select count(*) from st where kind in ('open','quote')),
    'conversion', (select case when count(*) = 0 then 0 else round(100.0 * count(*) filter (where kind = 'won') / count(*), 1) end from st),
    'by_pole', coalesce((select jsonb_agg(jsonb_build_object('pole', pole, 'leads', n, 'won', w2)) from (select pole, count(*) n, count(*) filter (where kind = 'won') w2 from st group by pole order by pole) z), '[]'),
    'by_owner', coalesce((select jsonb_agg(jsonb_build_object('owner', coalesce(p.full_name, '—'), 'leads', n, 'won', w2, 'amount', a)) from (select owner_id, count(*) n, count(*) filter (where kind = 'won') w2, coalesce(sum(est_amount) filter (where kind = 'won'), 0) a from st group by owner_id) z left join public.profiles p on p.id = z.owner_id), '[]'))
  into r;
  return r;
end $$;

create view public.crm_lead_view with (security_invoker = true) as
select l.*, s.label as stage_label, s.kind as stage_kind, s.sort as stage_sort, p.full_name as owner_name,
  (l.next_action_date is not null and l.next_action_date < current_date and s.kind in ('open','quote')) as overdue
from public.crm_leads l join public.crm_stages s on s.id = l.stage_id left join public.profiles p on p.id = l.owner_id;

-- ===================== RH =====================
create table public.hr_settings (
  tenant_id uuid primary key default public.auth_tenant() references public.tenants(id) on delete cascade,
  monthly_hours numeric(6,2) not null default 173.33 check (monthly_hours > 0),
  overtime_multiplier numeric(4,2) not null default 1.00 check (overtime_multiplier between 1 and 3),
  social_rate_employee numeric(5,2) not null default 0 check (social_rate_employee between 0 and 50),
  social_rate_employer numeric(5,2) not null default 0 check (social_rate_employer between 0 and 100),
  params_validated boolean not null default false, validated_by uuid, validated_at timestamptz
);
create table public.hr_employees (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  matricule text, full_name text not null check (length(full_name) between 2 and 160), birth_date date, phone text check (length(phone) <= 30),
  email text check (length(email) <= 160), address text check (length(address) <= 300), emergency_contact text check (length(emergency_contact) <= 200),
  position text check (length(position) <= 120), pole text references public.modules(code),
  contract_type text not null default 'cdi' check (contract_type in ('cdi','cdd','journalier','stage','prestataire')),
  hire_date date not null default current_date, end_date date, status text not null default 'actif' check (status in ('actif','suspendu','sorti')),
  profile_id uuid references public.profiles(id), notes text check (length(notes) <= 1000),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, matricule), unique (id, tenant_id), check (end_date is null or end_date >= hire_date)
);
create unique index on public.hr_employees (profile_id) where profile_id is not null;
create table public.hr_pay_profiles (
  employee_id uuid primary key, tenant_id uuid not null, base_salary numeric(15,0) not null check (base_salary >= 0),
  pay_method text not null default 'especes' check (pay_method in ('especes','virement','mobile_money')), pay_ref text check (length(pay_ref) <= 60), social_no text check (length(social_no) <= 40),
  foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create table public.hr_attendance (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, employee_id uuid not null, day date not null,
  status text not null check (status in ('present','absent','retard','mission')), hours numeric(4,1) check (hours between 0 and 24), overtime numeric(4,1) not null default 0 check (overtime between 0 and 16),
  note text check (length(note) <= 300), marked_by uuid default auth.uid(), unique (employee_id, day),
  foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create index on public.hr_attendance (tenant_id, day);
create table public.hr_leaves (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, employee_id uuid not null,
  kind text not null check (kind in ('annuel','maladie','maternite','sans_solde','autre')), start_date date not null, end_date date not null, days int not null check (days between 1 and 366),
  reason text check (length(reason) <= 500), status text not null default 'demande' check (status in ('demande','approuve','refuse','annule')),
  decided_by uuid, decided_at timestamptz, decision_note text check (length(decision_note) <= 300), requested_by uuid default auth.uid(), created_at timestamptz not null default now(),
  check (end_date >= start_date), foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create index on public.hr_leaves (tenant_id, status, start_date);
create table public.hr_assignments (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null default public.auth_tenant(), employee_id uuid not null,
  title text not null check (length(title) between 2 and 160), pole text references public.modules(code), project_id uuid,
  start_date date not null default current_date, end_date date, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  check (end_date is null or end_date >= start_date), foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create table public.hr_evaluations (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null default public.auth_tenant(), employee_id uuid not null,
  period text not null check (period ~ '^[0-9]{4}(-S[12]|-T[1-4]|-[0-9]{2})?$'), score int not null check (score between 1 and 5),
  strengths text check (length(strengths) <= 1000), improvements text check (length(improvements) <= 1000), evaluator uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create table public.hr_payruns (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  period date not null check (period = date_trunc('month', period)::date), status text not null default 'brouillon' check (status in ('brouillon','valide','paye')),
  total_gross numeric(15,0) not null default 0, total_net numeric(15,0) not null default 0, total_employer numeric(15,0) not null default 0,
  created_by uuid default auth.uid(), validated_by uuid, validated_at timestamptz, paid_on date, created_at timestamptz not null default now(),
  unique (tenant_id, period), unique (id, tenant_id)
);
create table public.hr_pay_items (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, employee_id uuid not null, period date not null check (period = date_trunc('month', period)::date),
  kind text not null check (kind in ('prime','indemnite','retenue','avance','retenue_legale')), label text not null check (length(label) between 2 and 120), amount numeric(15,0) not null check (amount > 0),
  payrun_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade, foreign key (payrun_id, tenant_id) references public.hr_payruns(id, tenant_id) on delete set null (payrun_id)
);
create index on public.hr_pay_items (tenant_id, period);
create table public.hr_payslips (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, payrun_id uuid not null, employee_id uuid not null,
  base numeric(15,0) not null, overtime_hours numeric(6,1) not null default 0, overtime_amount numeric(15,0) not null default 0, gains numeric(15,0) not null default 0,
  gross numeric(15,0) not null, social_employee numeric(15,0) not null default 0, legal_deductions numeric(15,0) not null default 0, deductions numeric(15,0) not null default 0,
  net numeric(15,0) not null check (net >= 0), social_employer numeric(15,0) not null default 0, paid boolean not null default false,
  unique (payrun_id, employee_id), foreign key (payrun_id, tenant_id) references public.hr_payruns(id, tenant_id) on delete cascade, foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id)
);

create function public.hr_set_matricule() returns trigger language plpgsql security definer set search_path = '' as $$
begin new.matricule := 'EMP-' || lpad(public.acct_next(new.tenant_id, 'EMP')::text, 4, '0'); return new; end $$;
create trigger hr_employees_matricule before insert on public.hr_employees for each row execute function public.hr_set_matricule();
create function public.hr_emp_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.profile_id is not null and not exists (select 1 from public.profiles where id = new.profile_id and tenant_id = new.tenant_id) then raise exception 'utilisateur invalide'; end if;
  if new.pole is not null and not exists (select 1 from public.tenant_modules where tenant_id = new.tenant_id and module_code = new.pole) then raise exception 'activité non activée'; end if;
  return new;
end $$;
create trigger hr_employees_guard before insert or update of profile_id, pole on public.hr_employees for each row execute function public.hr_emp_guard();

create function public.my_employee() returns uuid language sql stable security definer set search_path = '' as $$
  select id from public.hr_employees where profile_id = auth.uid() and tenant_id = public.auth_tenant() $$;

-- ----- RPC RH -----
create function public.hr_mark(p_employee uuid, p_day date, p_status text, p_hours numeric, p_overtime numeric, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 2 then raise exception 'droit insuffisant'; end if;
  if p_day > current_date or p_day < current_date - 62 then raise exception 'date hors fenêtre (62 jours passés)'; end if;
  if not exists (select 1 from public.hr_employees where id = p_employee and tenant_id = t and status <> 'sorti') then raise exception 'employé introuvable'; end if;
  if exists (select 1 from public.hr_payruns where tenant_id = t and period = date_trunc('month', p_day)::date and status <> 'brouillon') then raise exception 'mois de paie validé : présence verrouillée'; end if;
  insert into public.hr_attendance (tenant_id, employee_id, day, status, hours, overtime, note) values (t, p_employee, p_day, p_status, p_hours, coalesce(p_overtime, 0), left(p_note, 300))
  on conflict (employee_id, day) do update set status = excluded.status, hours = excluded.hours, overtime = excluded.overtime, note = excluded.note, marked_by = auth.uid();
end $$;

create function public.hr_request_leave(p_employee uuid, p_kind text, p_start date, p_end date, p_reason text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_emp uuid := p_employee; v_id uuid;
begin
  if t is null then raise exception 'accès refusé'; end if;
  if public.auth_rank() < 2 then v_emp := public.my_employee(); end if;
  if v_emp is null or not exists (select 1 from public.hr_employees where id = v_emp and tenant_id = t and status <> 'sorti') then raise exception 'employé introuvable'; end if;
  if p_end < p_start or p_start < current_date - 31 then raise exception 'dates invalides'; end if;
  if exists (select 1 from public.hr_leaves where employee_id = v_emp and status in ('demande','approuve') and daterange(start_date, end_date, '[]') && daterange(p_start, p_end, '[]')) then raise exception 'chevauche un congé existant'; end if;
  insert into public.hr_leaves (tenant_id, employee_id, kind, start_date, end_date, days, reason) values (t, v_emp, p_kind, p_start, p_end, p_end - p_start + 1, left(p_reason, 500)) returning id into v_id;
  insert into public.notifications (tenant_id, user_id, title, body, level, link)
  select t, id, 'Demande de congé', (select full_name from public.hr_employees where id = v_emp) || ' : ' || p_start || ' → ' || p_end, 'info', '#/s/rh' from public.profiles where tenant_id = t and active and role in ('owner','admin','manager');
  return v_id;
end $$;

create function public.hr_decide_leave(p_id uuid, p_approve boolean, p_note text default null) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); lv public.hr_leaves; e public.hr_employees;
begin
  if public.auth_rank() < 2 then raise exception 'droit insuffisant'; end if;
  select * into lv from public.hr_leaves where id = p_id and tenant_id = t and status = 'demande' for update;
  if not found then raise exception 'demande introuvable'; end if;
  select * into e from public.hr_employees where id = lv.employee_id;
  if e.profile_id = auth.uid() then raise exception 'impossible de décider de son propre congé'; end if;
  update public.hr_leaves set status = case when p_approve then 'approuve' else 'refuse' end, decided_by = auth.uid(), decided_at = now(), decision_note = left(p_note, 300) where id = p_id;
  if e.profile_id is not null then
    insert into public.notifications (tenant_id, user_id, title, body, level, link) values (t, e.profile_id, 'Congé ' || case when p_approve then 'approuvé' else 'refusé' end, lv.start_date || ' → ' || lv.end_date, 'info', '#/s/rh');
  end if;
end $$;

create function public.hr_cancel_leave(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  update public.hr_leaves set status = 'annule' where id = p_id and tenant_id = t and status in ('demande','approuve') and start_date >= current_date
    and (public.auth_rank() >= 2 or employee_id = public.my_employee());
  if not found then raise exception 'annulation impossible'; end if;
end $$;

create function public.hr_set_pay_profile(p_employee uuid, p_base numeric, p_method text, p_ref text, p_social_no text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.hr_employees where id = p_employee and tenant_id = t) then raise exception 'employé introuvable'; end if;
  insert into public.hr_pay_profiles (employee_id, tenant_id, base_salary, pay_method, pay_ref, social_no) values (p_employee, t, round(p_base), p_method, left(p_ref, 60), left(p_social_no, 40))
  on conflict (employee_id) do update set base_salary = excluded.base_salary, pay_method = excluded.pay_method, pay_ref = excluded.pay_ref, social_no = excluded.social_no;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id) values (t, auth.uid(), 'PAYPROFILE', null, 'hr_pay_profiles', p_employee::text);
end $$;

create function public.hr_save_settings(p_hours numeric, p_ot numeric, p_soc_emp numeric, p_soc_er numeric, p_validated boolean) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 4 then raise exception 'réservé au propriétaire'; end if;
  insert into public.hr_settings (tenant_id, monthly_hours, overtime_multiplier, social_rate_employee, social_rate_employer, params_validated, validated_by, validated_at)
  values (t, p_hours, p_ot, p_soc_emp, p_soc_er, coalesce(p_validated, false), case when p_validated then auth.uid() end, case when p_validated then now() end)
  on conflict (tenant_id) do update set monthly_hours = excluded.monthly_hours, overtime_multiplier = excluded.overtime_multiplier, social_rate_employee = excluded.social_rate_employee,
    social_rate_employer = excluded.social_rate_employer, params_validated = excluded.params_validated, validated_by = excluded.validated_by, validated_at = excluded.validated_at;
  insert into public.audit_log (tenant_id, user_id, action, entity, meta) values (t, auth.uid(), 'HR_SETTINGS', 'hr_settings', jsonb_build_object('validated', coalesce(p_validated, false)));
end $$;

create function public.hr_add_pay_item(p_employee uuid, p_period date, p_kind text, p_label text, p_amount numeric) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_per date := date_trunc('month', p_period)::date; v_id uuid;
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.hr_employees where id = p_employee and tenant_id = t) then raise exception 'employé introuvable'; end if;
  if exists (select 1 from public.hr_payruns where tenant_id = t and period = v_per and status <> 'brouillon') then raise exception 'période de paie validée'; end if;
  insert into public.hr_pay_items (tenant_id, employee_id, period, kind, label, amount) values (t, p_employee, v_per, p_kind, trim(p_label), round(p_amount)) returning id into v_id;
  return v_id;
end $$;

create function public.hr_delete_pay_item(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  delete from public.hr_pay_items i where id = p_id and tenant_id = t and not exists (select 1 from public.hr_payruns r where r.id = i.payrun_id and r.status <> 'brouillon');
  if not found then raise exception 'élément introuvable ou période validée'; end if;
end $$;

create function public.hr_generate_payrun(p_period date) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_per date := date_trunc('month', p_period)::date; v_end date := (date_trunc('month', p_period) + interval '1 month - 1 day')::date;
  s public.hr_settings; run public.hr_payruns; e record; v_ot numeric; v_otamt numeric; v_gains numeric; v_ded numeric; v_leg numeric; v_gross numeric; v_soc numeric; v_net numeric;
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if v_per > date_trunc('month', current_date)::date then raise exception 'période future'; end if;
  select * into s from public.hr_settings where tenant_id = t;
  if not found or not s.params_validated then raise exception 'paramètres de paie non validés par le propriétaire'; end if;
  select * into run from public.hr_payruns where tenant_id = t and period = v_per for update;
  if found and run.status <> 'brouillon' then raise exception 'paie déjà validée'; end if;
  if not found then insert into public.hr_payruns (tenant_id, period) values (t, v_per) returning * into run; end if;
  update public.hr_pay_items set payrun_id = null where payrun_id = run.id;
  delete from public.hr_payslips where payrun_id = run.id;
  for e in select em.id, em.full_name, pp.base_salary from public.hr_employees em join public.hr_pay_profiles pp on pp.employee_id = em.id
           where em.tenant_id = t and em.status <> 'sorti' and em.hire_date <= v_end and (em.end_date is null or em.end_date >= v_per) loop
    select coalesce(sum(overtime), 0) into v_ot from public.hr_attendance where employee_id = e.id and day between v_per and v_end;
    v_otamt := round(v_ot * e.base_salary / s.monthly_hours * s.overtime_multiplier);
    select coalesce(sum(amount) filter (where kind in ('prime','indemnite')), 0), coalesce(sum(amount) filter (where kind in ('retenue','avance')), 0), coalesce(sum(amount) filter (where kind = 'retenue_legale'), 0)
      into v_gains, v_ded, v_leg from public.hr_pay_items where employee_id = e.id and period = v_per;
    v_gross := e.base_salary + v_otamt + v_gains; v_soc := round(v_gross * s.social_rate_employee / 100); v_net := v_gross - v_soc - v_ded - v_leg;
    if v_net < 0 then raise exception 'net négatif pour % : revoir retenues/avances', e.full_name; end if;
    insert into public.hr_payslips (tenant_id, payrun_id, employee_id, base, overtime_hours, overtime_amount, gains, gross, social_employee, legal_deductions, deductions, net, social_employer)
    values (t, run.id, e.id, e.base_salary, v_ot, v_otamt, v_gains, v_gross, v_soc, v_leg, v_ded, v_net, round(v_gross * s.social_rate_employer / 100));
    update public.hr_pay_items set payrun_id = run.id where employee_id = e.id and period = v_per;
  end loop;
  update public.hr_payruns set total_gross = coalesce((select sum(gross) from public.hr_payslips where payrun_id = run.id), 0), total_net = coalesce((select sum(net) from public.hr_payslips where payrun_id = run.id), 0),
    total_employer = coalesce((select sum(social_employer) from public.hr_payslips where payrun_id = run.id), 0) where id = run.id;
  return run.id;
end $$;

create function public.hr_validate_payrun(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r public.hr_payruns;
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  select * into r from public.hr_payruns where id = p_id and tenant_id = t and status = 'brouillon' for update;
  if not found then raise exception 'paie introuvable ou déjà validée'; end if;
  if not exists (select 1 from public.hr_payslips where payrun_id = p_id) then raise exception 'aucun bulletin'; end if;
  if r.created_by = auth.uid() and public.auth_rank() < 4 then raise exception 'validation par une autre personne (ou le propriétaire)'; end if;
  update public.hr_payruns set status = 'valide', validated_by = auth.uid(), validated_at = now() where id = p_id;
  insert into public.audit_log (tenant_id, user_id, action, entity, entity_id) values (t, auth.uid(), 'PAYRUN_VALIDATED', 'hr_payruns', p_id::text);
end $$;

create function public.hr_mark_paid(p_id uuid, p_date date default current_date) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if p_date > current_date then raise exception 'date future'; end if;
  update public.hr_payruns set status = 'paye', paid_on = p_date where id = p_id and tenant_id = t and status = 'valide';
  if not found then raise exception 'paie non validée'; end if;
  update public.hr_payslips set paid = true where payrun_id = p_id;
  insert into public.audit_log (tenant_id, user_id, action, entity, entity_id) values (t, auth.uid(), 'PAYRUN_PAID', 'hr_payruns', p_id::text);
end $$;

-- ===================== Audit + RLS + privilèges =====================
do $$
declare x text;
begin
  foreach x in array array['crm_stages','crm_leads','crm_activities','crm_templates','crm_outbox','hr_employees','hr_attendance','hr_leaves','hr_assignments','hr_evaluations','hr_payruns','hr_pay_items','hr_payslips'] loop
    if x not in ('crm_stages') then execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || x, x, ''); end if;
    execute format('alter table public.%I enable row level security', x);
    execute format('revoke all on public.%I from anon', x);
  end loop;
  foreach x in array array['crm_stage_log','hr_pay_profiles','hr_settings'] loop
    execute format('alter table public.%I enable row level security', x); execute format('revoke all on public.%I from anon', x);
  end loop;
end $$;

-- CRM
create policy crm_stages_s on public.crm_stages for select to authenticated using (tenant_id = public.auth_tenant());
create policy crm_stages_w on public.crm_stages for all to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3) with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy crm_leads_s on public.crm_leads for select to authenticated using (tenant_id = public.auth_tenant() and (owner_id = auth.uid() or created_by = auth.uid() or public.auth_rank() >= 2));
create policy crm_leads_i on public.crm_leads for insert to authenticated with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 1 and (owner_id = auth.uid() or public.auth_rank() >= 2));
create policy crm_leads_u on public.crm_leads for update to authenticated using (tenant_id = public.auth_tenant() and (owner_id = auth.uid() or created_by = auth.uid() or public.auth_rank() >= 2))
  with check (tenant_id = public.auth_tenant() and (owner_id = auth.uid() or public.auth_rank() >= 2));
create policy crm_leads_d on public.crm_leads for delete to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy crm_log_s on public.crm_stage_log for select to authenticated using (tenant_id = public.auth_tenant() and public.crm_can_touch(lead_id));
create policy crm_act_s on public.crm_activities for select to authenticated using (tenant_id = public.auth_tenant() and public.crm_can_touch(lead_id));
create policy crm_act_i on public.crm_activities for insert to authenticated with check (tenant_id = public.auth_tenant() and public.crm_can_touch(lead_id));
create policy crm_tpl_s on public.crm_templates for select to authenticated using (tenant_id = public.auth_tenant());
create policy crm_tpl_w on public.crm_templates for all to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 2) with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 2);
create policy crm_out_s on public.crm_outbox for select to authenticated using (tenant_id = public.auth_tenant() and (created_by = auth.uid() or public.auth_rank() >= 3));
-- RH
create policy hr_emp_s on public.hr_employees for select to authenticated using (tenant_id = public.auth_tenant() and (public.auth_rank() >= 2 or profile_id = auth.uid()));
create policy hr_emp_i on public.hr_employees for insert to authenticated with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_emp_u on public.hr_employees for update to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3) with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_att_s on public.hr_attendance for select to authenticated using (tenant_id = public.auth_tenant() and (public.auth_rank() >= 2 or employee_id = public.my_employee()));
create policy hr_lv_s on public.hr_leaves for select to authenticated using (tenant_id = public.auth_tenant() and (public.auth_rank() >= 2 or employee_id = public.my_employee()));
create policy hr_asg_s on public.hr_assignments for select to authenticated using (tenant_id = public.auth_tenant() and (public.auth_rank() >= 2 or employee_id = public.my_employee()));
create policy hr_asg_w on public.hr_assignments for all to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 2) with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 2);
create policy hr_ev_s on public.hr_evaluations for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_ev_i on public.hr_evaluations for insert to authenticated with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_pp_s on public.hr_pay_profiles for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_set_s on public.hr_settings for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_run_s on public.hr_payruns for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_item_s on public.hr_pay_items for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_slip_s on public.hr_payslips for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);

-- Colonnes : écritures directes limitées, tout le reste par RPC
revoke insert, update, delete on all tables in schema public from anon;
revoke insert, update, delete on public.crm_stage_log, public.crm_outbox, public.hr_pay_profiles, public.hr_settings, public.hr_attendance, public.hr_leaves, public.hr_pay_items, public.hr_payruns, public.hr_payslips from authenticated;
revoke update, delete on public.crm_activities, public.hr_evaluations from authenticated;
revoke delete on public.hr_employees, public.crm_stages from authenticated;
revoke update, insert on public.crm_stages from authenticated;
grant insert (code, label, sort, kind) on public.crm_stages to authenticated;
grant update (label, sort, active) on public.crm_stages to authenticated;
revoke insert (stage_id, party_id, lost_reason, won_at, created_by) on public.crm_leads from authenticated;
revoke update on public.crm_leads from authenticated;
grant update (name, company, phone, whatsapp, email, source, pole, need, owner_id, est_amount, next_action, next_action_date) on public.crm_leads to authenticated;
grant update on public.crm_templates to authenticated;
revoke insert (created_by) on public.crm_activities from authenticated;
revoke insert (matricule, created_by) on public.hr_employees from authenticated;
revoke update on public.hr_employees from authenticated;
grant update (full_name, birth_date, phone, email, address, emergency_contact, position, pole, contract_type, hire_date, end_date, status, profile_id, notes) on public.hr_employees to authenticated;
revoke update (employee_id, tenant_id) on public.hr_assignments from authenticated;
revoke insert (evaluator) on public.hr_evaluations from authenticated;
create view public.hr_employee_view with (security_invoker = true) as
select e.*, (e.end_date is not null and e.end_date <= current_date + 30 and e.status = 'actif') as contract_expiring from public.hr_employees e;
grant select on public.crm_lead_view, public.hr_employee_view to authenticated;
revoke all on public.crm_lead_view, public.hr_employee_view from anon;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

revoke execute on function public.auth_rank(), public.my_employee(), public.crm_can_touch(uuid), public.seed_crm(uuid), public.crm_lead_guard(), public.crm_lead_log(), public.hr_set_matricule(), public.hr_emp_guard() from public, anon;
grant execute on function public.auth_rank(), public.my_employee(), public.crm_can_touch(uuid) to authenticated;
revoke execute on function public.seed_crm(uuid), public.crm_lead_guard(), public.crm_lead_log(), public.hr_set_matricule(), public.hr_emp_guard() from authenticated;
revoke execute on function public.crm_init(), public.crm_move_lead(uuid,text,text), public.crm_enqueue(uuid,text,text,text), public.crm_stats(date,date), public.hr_mark(uuid,date,text,numeric,numeric,text),
  public.hr_request_leave(uuid,text,date,date,text), public.hr_decide_leave(uuid,boolean,text), public.hr_cancel_leave(uuid), public.hr_set_pay_profile(uuid,numeric,text,text,text),
  public.hr_save_settings(numeric,numeric,numeric,numeric,boolean), public.hr_add_pay_item(uuid,date,text,text,numeric), public.hr_delete_pay_item(uuid), public.hr_generate_payrun(date),
  public.hr_validate_payrun(uuid), public.hr_mark_paid(uuid,date) from public, anon;
grant execute on function public.crm_init(), public.crm_move_lead(uuid,text,text), public.crm_enqueue(uuid,text,text,text), public.crm_stats(date,date), public.hr_mark(uuid,date,text,numeric,numeric,text),
  public.hr_request_leave(uuid,text,date,date,text), public.hr_decide_leave(uuid,boolean,text), public.hr_cancel_leave(uuid), public.hr_set_pay_profile(uuid,numeric,text,text,text),
  public.hr_save_settings(numeric,numeric,numeric,numeric,boolean), public.hr_add_pay_item(uuid,date,text,text,numeric), public.hr_delete_pay_item(uuid), public.hr_generate_payrun(date),
  public.hr_validate_payrun(uuid), public.hr_mark_paid(uuid,date) to authenticated;

-- ===================== Cockpit : alertes CRM / RH =====================
create or replace function public.dg_cockpit(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb; v_alerts jsonb := '[]'::jsonb; n numeric; m numeric;
  v_poles jsonb; v_trend jsonb; v_cash numeric; v_ar jsonb; v_ap jsonb; v_appr jsonb; v_stock jsonb; v_btp jsonb; v_year boolean; v_ops jsonb; v_immo jsonb;
begin
  if t is null or public.role_rank(public.auth_role()) < 3 then raise exception 'accès réservé à la direction'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;

  -- Résultat par pôle (opérations externes uniquement ; transferts internes affichés à part)
  select coalesce(jsonb_agg(x order by x->>'pole'), '[]') into v_poles from (
    select jsonb_build_object('pole', tm.module_code,
      'produits', coalesce(e.p, 0), 'charges', coalesce(e.c, 0), 'resultat', coalesce(e.p, 0) - coalesce(e.c, 0),
      'interne_vendu', coalesce(i.v, 0), 'interne_achete', coalesce(i.a, 0)) x
    from public.tenant_modules tm
    left join (select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
               from public.acct_lines l join public.acct_entries en on en.id = l.entry_id
               where l.tenant_id = t and en.entry_date between p_from and p_to and l.pole is not null group by l.pole) e on e.pole = tm.module_code
    left join (select p, sum(v) v, sum(a) a from (
                 select from_pole p, amount v, 0::numeric a from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to
                 union all select to_pole, 0, amount from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to) u group by p) i on i.p = tm.module_code
    where tm.tenant_id = t) q;

  -- Tendance mensuelle (6 mois glissants jusqu'à p_to)
  select coalesce(jsonb_agg(jsonb_build_object('month', to_char(g, 'YYYY-MM'), 'produits', coalesce(s.p, 0), 'charges', coalesce(s.c, 0)) order by g), '[]') into v_trend
  from generate_series(date_trunc('month', p_to)::date - interval '5 months', date_trunc('month', p_to)::date, interval '1 month') g
  left join (select date_trunc('month', en.entry_date)::date mth, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
             from public.acct_lines l join public.acct_entries en on en.id = l.entry_id where l.tenant_id = t and l.pole is not null and en.entry_date >= date_trunc('month', p_to)::date - interval '5 months' and en.entry_date <= p_to group by 1) s on s.mth = g::date;

  select coalesce(sum(debit - credit), 0) into v_cash from public.acct_lines where tenant_id = t and cash_account_id is not null;

  -- Créances clients
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date),
    'top', coalesce((select jsonb_agg(z) from (select jsonb_build_object('number', i.number, 'party', p.name, 'due', i.due_date, 'amount', i.total_ttc - i.paid, 'days', current_date - i.due_date) z
        from public.acct_invoices i join public.parties p on p.id = i.party_id where i.tenant_id = t and i.doc_type = 'facture' and i.status in ('emise','payee_partielle') and i.due_date < current_date
        order by i.total_ttc - i.paid desc limit 5) y), '[]'))
  into v_ar from public.acct_invoices where tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');

  -- Dettes fournisseurs
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date))
  into v_ap from public.acct_bills where tenant_id = t and status in ('comptabilisee','payee_partielle');

  -- Validations en attente
  select jsonb_build_object('pending', count(*), 'older_48h', count(*) filter (where created_at < now() - interval '48 hours'), 'amount', coalesce(sum(amount), 0))
  into v_appr from public.approvals where tenant_id = t and status = 'pending';

  -- Stock matériaux
  select jsonb_build_object('value', coalesce(sum(round(stock_qty * avg_cost)), 0), 'low_count', count(*) filter (where alert_threshold > 0 and stock_qty <= alert_threshold),
    'low', coalesce((select jsonb_agg(z) from (select jsonb_build_object('ref', ref, 'name', name, 'qty', stock_qty, 'threshold', alert_threshold) z from public.mat_products
        where tenant_id = t and active and alert_threshold > 0 and stock_qty <= alert_threshold order by stock_qty limit 5) y), '[]'))
  into v_stock from public.mat_products where tenant_id = t and active;

  -- Chantiers : budget consommé
  select jsonb_build_object('active', count(*) filter (where p.status = 'en_cours'),
    'over_budget', coalesce((select jsonb_agg(z) from (select jsonb_build_object('code', p2.code, 'name', p2.name, 'budget', p2.budget, 'spent', s.spent) z
        from public.btp_projects p2 join (select project_id, sum(amount) spent from public.btp_expenses where tenant_id = t group by project_id) s on s.project_id = p2.id
        where p2.tenant_id = t and p2.status = 'en_cours' and p2.budget > 0 and s.spent > p2.budget order by s.spent - p2.budget desc limit 5) y), '[]'))
  into v_btp from public.btp_projects p where p.tenant_id = t;

  select exists (select 1 from public.acct_years where tenant_id = t and current_date between start_date and end_date and not closed) into v_year;

  -- Opérations : engins et transport
  select jsonb_build_object(
    'contracts_overdue', (select count(*) from public.eng_contracts where tenant_id = t and status = 'actif' and end_date < current_date),
    'machines_service_due', (select count(*) from public.eng_machines where tenant_id = t and active and next_service_hours is not null and hour_meter >= next_service_hours),
    'vehicles_docs', (select count(*) from public.trp_vehicles where tenant_id = t and active and ((insurance_expiry is not null and insurance_expiry <= current_date + 30) or (inspection_expiry is not null and inspection_expiry <= current_date + 30))),
    'drivers_licence', (select count(*) from public.trp_drivers where tenant_id = t and active and licence_expiry is not null and licence_expiry <= current_date + 30),
    'trips_unbilled', (select count(*) from public.trp_trips where tenant_id = t and status = 'livre' and customer_id is not null and invoice_id is null),
    'contracts_unbilled', (select count(*) from public.eng_contracts where tenant_id = t and status = 'termine' and customer_id is not null and invoice_id is null)) into v_ops;
  v_ops := v_ops || jsonb_build_object(
    'sou_late', (select count(*) from public.sou_orders where tenant_id = t and status in ('accepte','en_fabrication') and due_date is not null and due_date < current_date),
    'sou_unbilled', (select count(*) from public.sou_orders where tenant_id = t and status in ('termine','livre') and customer_id is not null and invoice_id is null),
    'fro_late', (select count(*) from public.fro_interventions where tenant_id = t and status in ('planifie','en_cours') and planned_date < current_date),
    'fro_service_due', (select count(*) from public.fro_equipment e join public.fro_contracts k on k.id = e.contract_id where e.tenant_id = t and e.active and k.status = 'actif' and e.next_service_due is not null and e.next_service_due <= current_date + 30),
    'fro_unbilled', (select count(*) from public.fro_interventions where tenant_id = t and status = 'termine' and invoice_id is null and coverage is distinct from 'garantie' and (labor_amount > 0 or exists (select 1 from public.fro_parts f where f.intervention_id = fro_interventions.id and f.unit_price > 0))),
    'fro_contracts_expiring', (select count(*) from public.fro_contracts where tenant_id = t and status = 'actif' and end_date <= current_date + 30));

  v_ops := v_ops || jsonb_build_object(
    'crm_overdue', (select count(*) from public.crm_leads l join public.crm_stages s on s.id = l.stage_id where l.tenant_id = t and s.kind in ('open','quote') and l.next_action_date < current_date),
    'crm_open_amount', (select coalesce(sum(l.est_amount), 0) from public.crm_leads l join public.crm_stages s on s.id = l.stage_id where l.tenant_id = t and s.kind in ('open','quote')),
    'hr_leaves_pending', (select count(*) from public.hr_leaves where tenant_id = t and status = 'demande' and created_at < now() - interval '3 days'),
    'hr_contracts_expiring', (select count(*) from public.hr_employees where tenant_id = t and status = 'actif' and end_date is not null and end_date <= current_date + 30));


  -- ImmoSuite (indicateurs, hors consolidation comptable)
  if exists (select 1 from public.tenant_modules where tenant_id = t and module_code = 'immo') then
    v_immo := public.immo_kpi_raw(p_from, p_to);
    if not coalesce((v_immo->>'available')::boolean, false) then
      v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'immo_offline', 'text', 'ImmoSuite non connecté : tables pi_* absentes', 'link', '#/m/immo');
    end if;
  end if;

  -- Alertes
  if (v_ar->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'ar_overdue', 'text', (v_ar->>'overdue_count') || ' facture(s) client échue(s)', 'amount', (v_ar->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_ap->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'ap_overdue', 'text', (v_ap->>'overdue_count') || ' facture(s) fournisseur échue(s)', 'amount', (v_ap->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_appr->>'older_48h')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'approvals_late', 'text', (v_appr->>'older_48h') || ' validation(s) en attente depuis plus de 48 h', 'link', '#/s/approvals'); end if;
  if (v_stock->>'low_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'stock_low', 'text', (v_stock->>'low_count') || ' produit(s) sous le seuil d''alerte', 'link', '#/m/materiaux'); end if;
  if jsonb_array_length(v_btp->'over_budget') > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'btp_over_budget', 'text', jsonb_array_length(v_btp->'over_budget') || ' chantier(s) au-dessus du budget', 'link', '#/m/btp'); end if;
  if v_cash < 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'cash_negative', 'text', 'Trésorerie négative', 'amount', v_cash, 'link', '#/s/tresorerie'); end if;
  if not v_year then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'no_open_year', 'text', 'Aucun exercice comptable ouvert pour aujourd''hui', 'link', '#/s/compta'); end if;
  if (v_ops->>'contracts_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'eng_overdue', 'text', (v_ops->>'contracts_overdue') || ' location(s) d''engin au-delà de la date de fin', 'link', '#/m/engins'); end if;
  if (v_ops->>'machines_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'eng_service', 'text', (v_ops->>'machines_service_due') || ' engin(s) à réviser (compteur atteint)', 'link', '#/m/engins'); end if;
  if (v_ops->>'vehicles_docs')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_docs', 'text', (v_ops->>'vehicles_docs') || ' véhicule(s) : assurance ou visite technique à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'drivers_licence')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_licence', 'text', (v_ops->>'drivers_licence') || ' permis de chauffeur à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ops_unbilled', 'text', ((v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int) || ' prestation(s) transport/engins à facturer', 'link', '#/m/transport'); end if;
  if (v_ops->>'sou_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'sou_late', 'text', (v_ops->>'sou_late') || ' commande(s) de fabrication en retard', 'link', '#/m/soudure'); end if;
  if (v_ops->>'fro_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_late', 'text', (v_ops->>'fro_late') || ' intervention(s) froid en retard', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_service', 'text', (v_ops->>'fro_service_due') || ' entretien(s) sous contrat à planifier (30 j)', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_contracts_expiring')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'fro_expiring', 'text', (v_ops->>'fro_contracts_expiring') || ' contrat(s) d''entretien expirent sous 30 j', 'link', '#/m/froid'); end if;
  if (v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ws_unbilled', 'text', ((v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int) || ' commande(s)/intervention(s) non facturée(s)', 'link', '#/s/facturation'); end if;
  if (v_ops->>'crm_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'crm_overdue', 'text', (v_ops->>'crm_overdue') || ' relance(s) commerciale(s) en retard', 'link', '#/s/crm'); end if;
  if (v_ops->>'hr_leaves_pending')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'hr_leaves', 'text', (v_ops->>'hr_leaves_pending') || ' demande(s) de congé en attente depuis plus de 3 jours', 'link', '#/s/rh'); end if;
  if (v_ops->>'hr_contracts_expiring')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'hr_contracts', 'text', (v_ops->>'hr_contracts_expiring') || ' contrat(s) de travail arrivent à échéance (30 j)', 'link', '#/s/rh'); end if;
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'ops', v_ops, 'immo', v_immo, 'alerts', v_alerts);
  return r;
end $$;

