-- J31 : classification métier multi-domaines des projets BTP.
-- Additif : conserve kind et toutes les données historiques ; aucun changement de production.
create table public.btp_domain_catalog (
  code text primary key check (code ~ '^[a-z][a-z0-9_]{1,39}$'),
  label text not null check (length(label) between 2 and 100),
  description text not null default '',
  sort smallint not null default 0,
  active boolean not null default true
);
alter table public.btp_domain_catalog enable row level security;
create policy btp_domain_catalog_read on public.btp_domain_catalog
  for select to authenticated using (true);
revoke all on public.btp_domain_catalog from anon;
grant select on public.btp_domain_catalog to authenticated;

create table public.btp_discipline_catalog (
  code text not null check (code ~ '^[a-z][a-z0-9_]{1,49}$'),
  domain_code text not null references public.btp_domain_catalog(code) on update cascade on delete restrict,
  label text not null check (length(label) between 2 and 100),
  sort smallint not null default 0,
  active boolean not null default true,
  primary key (code, domain_code)
);
alter table public.btp_discipline_catalog enable row level security;
create policy btp_discipline_catalog_read on public.btp_discipline_catalog
  for select to authenticated using (true);
revoke all on public.btp_discipline_catalog from anon;
grant select on public.btp_discipline_catalog to authenticated;

create table public.btp_project_classifications (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  domain_code text not null references public.btp_domain_catalog(code) on update cascade on delete restrict,
  discipline_code text,
  is_primary boolean not null default false,
  note text check (length(note) <= 500),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  foreign key (discipline_code, domain_code) references public.btp_discipline_catalog(code, domain_code) on update cascade on delete restrict,
  unique (id, tenant_id),
  unique nulls not distinct (project_id, domain_code, discipline_code)
);
create index btp_project_classifications_project_idx
  on public.btp_project_classifications (tenant_id, project_id, is_primary desc, domain_code);
alter table public.btp_project_classifications enable row level security;
create policy btp_project_classifications_select on public.btp_project_classifications
  for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp'));
create policy btp_project_classifications_insert on public.btp_project_classifications
  for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module('btp','write'));
create policy btp_project_classifications_update on public.btp_project_classifications
  for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','write'))
  with check (tenant_id = public.auth_tenant() and public.has_module('btp','write'));
create policy btp_project_classifications_delete on public.btp_project_classifications
  for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','write'));
revoke all on public.btp_project_classifications from anon;
grant select, insert, update, delete on public.btp_project_classifications to authenticated;
create trigger audit_btp_project_classifications
  after insert or update or delete on public.btp_project_classifications
  for each row execute function public.audit_row('btp');

insert into public.btp_domain_catalog(code,label,description,sort) values
 ('batiment_genie_civil','Bâtiments & génie civil','Construction neuve, réhabilitation, bâtiments industriels et ouvrages en béton.',1),
 ('routes_voiries','Routes & voiries','Routes, voiries urbaines, chaussées, carrefours et signalisation.',2),
 ('vrd_reseaux','VRD & réseaux','Voiries et réseaux divers, eau potable, électricité, télécoms et réseaux enterrés.',3),
 ('terrassements_amenagements','Terrassements & aménagements','Déblai, remblai, plateformes, nivellement et aménagement de sites.',4),
 ('ouvrages_art','Ouvrages d’art','Ponts, dalots, buses, murs de soutènement et ouvrages spéciaux.',5),
 ('hydraulique_assainissement','Hydraulique & assainissement','Drainage, eaux pluviales, eaux usées, adduction et ouvrages hydrauliques.',6),
 ('energie_infrastructures','Énergie & infrastructures techniques','Éclairage public, énergie, postes et équipements techniques.',7),
 ('urbanisme_amenagement','Urbanisme & aménagement opérationnel','Lotissements, espaces publics, aménagements urbains et équipements.',8)
on conflict (code) do update set label=excluded.label, description=excluded.description, sort=excluded.sort, active=true;

insert into public.btp_discipline_catalog(code,domain_code,label,sort) values
 ('gros_oeuvre','batiment_genie_civil','Gros œuvre',1),
 ('second_oeuvre','batiment_genie_civil','Second œuvre',2),
 ('charpente_couverture','batiment_genie_civil','Charpente & couverture',3),
 ('rehabilitation','batiment_genie_civil','Réhabilitation',4),
 ('geometrie_routiere','routes_voiries','Géométrie routière',1),
 ('chaussees','routes_voiries','Chaussées & revêtements',2),
 ('signalisation','routes_voiries','Signalisation & sécurité routière',3),
 ('eau_potable','vrd_reseaux','Adduction d’eau potable',1),
 ('electricite','vrd_reseaux','Réseaux électriques',2),
 ('telecoms','vrd_reseaux','Télécommunications',3),
 ('reseaux_secs','vrd_reseaux','Réseaux secs',4),
 ('reseaux_humides','vrd_reseaux','Réseaux humides',5),
 ('deblais_remblais','terrassements_amenagements','Déblais & remblais',1),
 ('plateformes','terrassements_amenagements','Plateformes & nivellement',2),
 ('ponts','ouvrages_art','Ponts & passerelles',1),
 ('dalots_buses','ouvrages_art','Dalots & buses',2),
 ('soutenement','ouvrages_art','Soutènement',3),
 ('drainage','hydraulique_assainissement','Drainage',1),
 ('assainissement_eu','hydraulique_assainissement','Assainissement eaux usées',2),
 ('assainissement_ep','hydraulique_assainissement','Assainissement eaux pluviales',3),
 ('eclairage_public','energie_infrastructures','Éclairage public',1),
 ('reseaux_energie','energie_infrastructures','Réseaux énergie',2),
 ('lotissement','urbanisme_amenagement','Lotissement',1),
 ('espaces_publics','urbanisme_amenagement','Espaces publics',2)
on conflict (code,domain_code) do update set label=excluded.label, sort=excluded.sort, active=true;

comment on table public.btp_project_classifications is
'Domaines et disciplines métier associés à un projet BTP ; plusieurs domaines possibles par projet, tenant-scoped et audités.';
 
-- Un projet ne peut avoir qu'un seul domaine principal.
create unique index btp_project_classifications_one_primary
  on public.btp_project_classifications (tenant_id, project_id)
  where is_primary;

