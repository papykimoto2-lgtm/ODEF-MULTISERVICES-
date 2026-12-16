-- Données de démonstration (LOCAL UNIQUEMENT). Mot de passe des comptes : Demo-Odef-2026
insert into auth.users (id, email, encrypted_password) values
 ('d0000000-0000-0000-0000-000000000001', 'direction@odef.demo',  extensions.crypt('Demo-Odef-2026', extensions.gen_salt('bf'))),
 ('d0000000-0000-0000-0000-000000000002', 'manager@odef.demo',    extensions.crypt('Demo-Odef-2026', extensions.gen_salt('bf'))),
 ('d0000000-0000-0000-0000-000000000003', 'commercial@odef.demo', extensions.crypt('Demo-Odef-2026', extensions.gen_salt('bf'))),
 ('d0000000-0000-0000-0000-000000000004', 'chantier@odef.demo',   extensions.crypt('Demo-Odef-2026', extensions.gen_salt('bf'))),
 ('d0000000-0000-0000-0000-000000000005', 'comptable@odef.demo',  extensions.crypt('Demo-Odef-2026', extensions.gen_salt('bf')));
with t as (insert into public.tenants (name, slug) values ('ODEF Multiservices (démo)', 'odef') returning id),
 m as (insert into public.tenant_modules (tenant_id, module_code) select t.id, code from t, public.modules returning tenant_id)
insert into public.profiles (id, tenant_id, full_name, role)
select u.id, t.id, u.n, u.r from t, (values ('d0000000-0000-0000-0000-000000000001'::uuid, 'Direction ODEF', 'owner'), ('d0000000-0000-0000-0000-000000000002', 'Manager ODEF', 'manager'), ('d0000000-0000-0000-0000-000000000003', 'Commercial ODEF', 'user'), ('d0000000-0000-0000-0000-000000000004', 'Chef de chantier ODEF', 'user'), ('d0000000-0000-0000-0000-000000000005', 'Comptable ODEF', 'user')) u(id, n, r);
insert into public.user_modules (user_id, module_code, level) select 'd0000000-0000-0000-0000-000000000002', code, 'write' from public.modules;
insert into public.user_modules (user_id, module_code, level) values ('d0000000-0000-0000-0000-000000000003', 'btp', 'read'), ('d0000000-0000-0000-0000-000000000003', 'materiaux', 'read');
select public.seed_default_rules(id), public.seed_materiaux_catalog(id), public.seed_compta(id), public.seed_crm(id) from public.tenants where slug = 'odef';

-- Les fonctions métier s'exécutent « en tant que » la direction
select set_config('request.jwt.claims', '{"sub":"d0000000-0000-0000-0000-000000000001","role":"authenticated"}', false);
insert into public.parties (name, roles, phone, whatsapp, city) values
 ('Koffi Construction SARL', '{client}', '0707000001', '0707000001', 'Abidjan'), ('Mme Traoré Awa', '{client}', '0505000002', '0505000002', 'Anyama'),
 ('Quincaillerie Centrale', '{fournisseur}', '0102000003', null, 'Abidjan');
insert into public.btp_projects (name, client_name, status, budget) values ('Villa Duplex Anyama', 'Mme Traoré Awa', 'en_cours', 18000000), ('Magasin Adjamé', 'Koffi Construction SARL', 'en_cours', 6000000);
insert into public.btp_expenses (project_id, category, label, amount, paid) select id, 'materiaux', 'Ciment et fer (1er lot)', 7500000, true from public.btp_projects where name like 'Villa%';
insert into public.btp_expenses (project_id, category, label, amount, paid) select id, 'main_oeuvre', 'Maçons – quinzaine', 1800000, false from public.btp_projects where name like 'Villa%';
select public.mat_post_movement(p.tenant_id, p.id, 'entree_achat', 200, 5500, 'demo', null, null, 'Stock initial démo') from (select * from public.mat_products order by ref limit 3) p;
insert into public.eng_machines (code, name, kind, hourly_rate, daily_rate, hour_meter, next_service_hours) values ('PC-01', 'Poclain 210', 'poclain', 25000, 150000, 480, 500), ('BD-01', 'Bulldozer D6', 'bulldozer', 30000, 200000, 120, 600);
insert into public.trp_vehicles (plate, name, kind, capacity_t, insurance_expiry, inspection_expiry) values ('1234 AB 01', 'Benne 10 t', 'camion_benne', 10, current_date + 15, current_date + 200);
insert into public.trp_drivers (name, phone, licence_no, licence_expiry) values ('Kouamé Yao', '0707123456', 'P-100234', current_date + 400);
insert into public.sou_orders (customer_id, kind, title, price, due_date) select id, 'portail', 'Portail coulissant 4 m', 450000, current_date + 7 from public.parties where name like 'Koffi%';
insert into public.fro_contracts (customer_id, start_date, end_date, visits_per_year, annual_amount) select id, current_date - 30, current_date + 335, 2, 240000 from public.parties where name like 'Mme%';
insert into public.fro_equipment (customer_id, site, kind, brand, model, btu, install_date, warranty_end, next_service_due) select id, 'Salon', 'split', 'LG', 'S12', 12000, current_date - 100, current_date + 265, current_date + 10 from public.parties where name like 'Mme%';
insert into public.fro_interventions (customer_id, equipment_id, kind, planned_date, technician, description) select e.customer_id, e.id, 'entretien', current_date - 1, 'Diallo', 'Entretien semestriel du split salon' from public.fro_equipment e limit 1;
insert into public.fro_interventions (customer_id, kind, planned_date, technician, description) select id, 'visite', current_date + 2, 'Diallo', 'Visite technique pour devis climatisation' from public.parties where name like 'Koffi%';
insert into public.crm_leads (name, company, phone, source, pole, need, est_amount, next_action, next_action_date) values
 ('M. Diabaté', 'Diabaté & Fils', '0707111111', 'whatsapp', 'btp', 'Construction villa R+1', 25000000, 'Relancer pour le devis', current_date - 2),
 ('Mme Bamba', null, '0505222222', 'recommandation', 'froid', 'Installation de 4 climatiseurs', 1800000, 'Visite technique', current_date + 3),
 ('Entreprise Sylla', 'Sylla BTP', '0102333333', 'terrain', 'materiaux', 'Fourniture de tôles', 3200000, null, null);
insert into public.hr_employees (full_name, position, pole, contract_type, hire_date, end_date, profile_id) values
 ('Yao Soudeur', 'Soudeur', 'soudure', 'cdd', current_date - 200, current_date + 20, null), ('Diallo Technicien', 'Technicien froid', 'froid', 'cdi', current_date - 900, null, null);
select public.acct_issue_invoice(public.acct_save_invoice(
  jsonb_build_object('party_id', (select id from public.parties where name like 'Koffi%'), 'pole', 'btp', 'invoice_date', current_date - 45, 'due_date', current_date - 15),
  '[{"designation":"Acompte travaux magasin","qty":1,"unit_price":1500000,"vat_rate":18,"account_number":"705"}]'::jsonb));
select set_config('request.jwt.claims', '', false);

select set_config('request.jwt.claims', '{"sub":"d0000000-0000-0000-0000-000000000001","role":"authenticated"}', false);
-- BTP v2 : devis accepté -> chantier, répartition, situation validée, sous-traitance, journal, planning en retard
insert into public.parties (name, roles, phone, city) values ('Maçonnerie Traoré & Fils', '{fournisseur}', '0707000009', 'Anyama');
select public.btp_save_quote('{"client_name":"Koffi Construction SARL","title":"Résidence Les Palmiers R+2","coef":1.25,"tva_rate":18,"status":"envoye"}'::jsonb,
  '[{"designation":"Terrassement et fondations","unit":"fft","qty":1,"unit_cost":3600000},{"designation":"Gros œuvre","unit":"fft","qty":1,"unit_cost":7200000},{"designation":"Second œuvre","unit":"fft","qty":1,"unit_cost":4800000},{"designation":"Finitions","unit":"fft","qty":1,"unit_cost":2400000}]'::jsonb);
select public.btp_accept_quote(id) from public.btp_quotes where title like 'Résidence%';
select public.btp_set_phase_amounts(id, (select jsonb_agg(jsonb_build_object('phase_id', ph.id, 'amount', case ph.sort when 1 then 4500000 when 2 then 9000000 when 3 then 6000000 else 3000000 end)) from public.btp_phases ph where ph.project_id = p.id))
  from public.btp_projects p where name like 'Résidence%';
select public.btp_validate_situation(public.btp_create_situation(p.id, current_date - 10,
  (select jsonb_agg(jsonb_build_object('phase_id', ph.id, 'cum_pct', case ph.sort when 1 then 100 when 2 then 45 else 0 end)) from public.btp_phases ph where ph.project_id = p.id)))
  from public.btp_projects p where name like 'Résidence%';
update public.btp_phases ph set start_date = current_date - 60, end_date = current_date - 25 from public.btp_projects p where ph.project_id = p.id and p.name like 'Résidence%' and ph.sort = 1;
update public.btp_phases ph set start_date = current_date - 24, end_date = current_date - 3 from public.btp_projects p where ph.project_id = p.id and p.name like 'Résidence%' and ph.sort = 2;
update public.btp_phases ph set start_date = current_date - 2, end_date = current_date + 40 from public.btp_projects p where ph.project_id = p.id and p.name like 'Résidence%' and ph.sort = 3;
insert into public.btp_subcontracts (project_id, party_id, scope, amount) select p.id, s.id, 'Maçonnerie élévations', 4200000 from public.btp_projects p, public.parties s where p.name like 'Résidence%' and s.name like 'Maçonnerie Traoré%';
select public.btp_set_subcontract_status(id, 'actif') from public.btp_subcontracts;
select public.btp_pay_subcontract(id, 1500000, current_date - 5, 'Acompte 1') from public.btp_subcontracts;
insert into public.btp_site_log (project_id, log_date, weather, workers, work_done, incidents) select p.id, current_date - n, w, 14 - n, 'Élévation murs R+1, ferraillage dalle', case when n = 1 then 'Livraison ciment en retard de 2 h' end
  from public.btp_projects p, (values (1, 'pluie'), (2, 'soleil'), (3, 'nuageux')) v(n, w) where p.name like 'Résidence%';

-- Profils de poste (J11) : chef de chantier (périmètre restreint) et comptable
select set_config('request.jwt.claims', '{"sub":"d0000000-0000-0000-0000-000000000001","role":"authenticated"}', false);
select public.seed_job_profiles(id) from public.tenants where slug = 'odef';
select public.assign_job_profile('d0000000-0000-0000-0000-000000000004', (select id from public.job_profiles where code = 'chef_chantier'), 'Démo');
select public.assign_job_profile('d0000000-0000-0000-0000-000000000005', (select id from public.job_profiles where code = 'comptable'), 'Démo');
select public.btp_set_member((select id from public.btp_projects where name like 'Villa%'), 'd0000000-0000-0000-0000-000000000004', true);
