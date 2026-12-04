-- Compta Garage : schéma complet de la base.
-- À exécuter dans Supabase > SQL Editor. Le script est relançable : il peut être
-- rejoué en entier après chaque mise à jour du site.

-- ===========================================================================
-- 1. Comptes et grades
-- ===========================================================================

-- Un grade regroupe des permissions (clés de fonctions). '*' donne accès à tout.
create table if not exists public.grades (
  id          bigint generated always as identity primary key,
  nom         text not null unique,
  permissions text[] not null default '{}'
);

-- Rang hiérarchique : 1 = le plus bas, plus le nombre est grand plus le grade est élevé.
alter table public.grades add column if not exists niveau int not null default 0;

-- Un profil par compte Supabase Auth. Sans grade, l'utilisateur n'a accès à rien.
create table if not exists public.profils (
  id         uuid primary key references auth.users (id) on delete cascade,
  nom        text,
  grade_id   bigint references public.grades (id) on delete set null,
  created_at timestamptz not null default now()
);

-- Score social, saisi à la main par la direction. Il fixe la fourchette de
-- salaire et le pourcentage de prime (voir bareme_score).
alter table public.profils
  add column if not exists score_social int not null default 0 check (score_social >= 0);

-- Vrai si le grade de l'utilisateur connecté contient la permission demandée.
-- À réutiliser dans les règles RLS de toutes les tables.
create or replace function public.a_permission(perm text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profils p
    join public.grades g on g.id = p.grade_id
    where p.id = (select auth.uid())
      and ('*' = any (g.permissions) or perm = any (g.permissions))
  );
$$;

-- Fiche d'un employé, créée par la direction AVANT que l'employé ait un compte.
-- Elle porte les informations privées (vrai nom, téléphone), visibles de la
-- direction seulement, et le code d'invitation à 6 caractères que l'employé
-- saisit à sa première connexion pour créer son compte (pseudo + mot de passe).
-- "profil_id" est nul tant que le code n'a pas été utilisé.
-- Une fois le compte créé, score social et grade vivent dans "profils" ; ceux
-- de la fiche ne servent qu'à l'initialiser.
create table if not exists public.fiches (
  id           bigint generated always as identity primary key,
  created_at   timestamptz not null default now(),
  code         text unique,
  prenom       text not null default '',
  nom          text not null default '',
  telephone    text not null default '',
  score_social int not null default 0 check (score_social >= 0),
  grade_id     bigint references public.grades (id) on delete set null,
  profil_id    uuid unique references public.profils (id) on delete cascade,
  activee_le   timestamptz
);

-- Compte bancaire de l'employé (pour le verser). Comme le téléphone, il reste dans
-- la fiche : visible de la direction uniquement.
alter table public.fiches add column if not exists compte_bancaire text not null default '';

-- Les comptes créés avant le système d'invitation reçoivent une fiche vide.
insert into public.fiches (profil_id, activee_le)
select p.id, p.created_at from public.profils p
where not exists (select 1 from public.fiches f where f.profil_id = p.id);

-- Nom affiché dans les ventes : "prénom nom" de la fiche. Seul le nom est recopié
-- sur le profil (lisible par les employés) ; le téléphone reste dans la fiche,
-- visible de la direction uniquement. Un déclencheur garde les deux synchronisés.
alter table public.profils add column if not exists nom_complet text;

create or replace function public.sync_nom_complet()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.profil_id is not null then
    update public.profils
    set nom_complet = nullif(trim(coalesce(new.prenom, '') || ' ' || coalesce(new.nom, '')), '')
    where id = new.profil_id;
  end if;
  return new;
end;
$$;

drop trigger if exists fiches_sync_nom on public.fiches;
create trigger fiches_sync_nom
  after insert or update of prenom, nom, profil_id on public.fiches
  for each row execute function public.sync_nom_complet();

update public.profils p
set nom_complet = nullif(trim(coalesce(f.prenom, '') || ' ' || coalesce(f.nom, '')), '')
from public.fiches f
where f.profil_id = p.id;

-- Crée le profil à l'inscription. Le tout premier compte devient Patron. Tous
-- les suivants doivent fournir un code d'invitation valide : sans lui,
-- l'inscription est refusée (personne ne peut s'inscrire seul).
create or replace function public.creer_profil()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  f public.fiches;
begin
  if not exists (select 1 from public.profils) then
    insert into public.profils (id, nom, grade_id)
    values (new.id, new.raw_user_meta_data ->> 'nom',
            (select id from public.grades where nom = 'Patron'));
    insert into public.fiches (profil_id, activee_le) values (new.id, now());
    return new;
  end if;

  select * into f from public.fiches
  where code = upper(trim(coalesce(new.raw_user_meta_data ->> 'code', '')))
    and profil_id is null
  for update;
  if not found then
    raise exception 'Code d''invitation invalide ou déjà utilisé';
  end if;

  insert into public.profils (id, nom, grade_id, score_social)
  values (new.id, new.raw_user_meta_data ->> 'nom', f.grade_id, f.score_social);
  update public.fiches set profil_id = new.id, activee_le = now() where id = f.id;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.creer_profil();

-- Grades du garage, du plus bas au plus haut.
-- Permissions existantes :
--   ventes.creer       valider un ticket de caisse
--   ventes.lire_tout   voir les ventes de tous les employés (sinon : les siennes)
--   partenaires.gerer  ajouter, renommer, désactiver des partenaires
--   reglages.modifier  changer les prix, la commission, la remise, le % de salaire
--   compta.globale     compta globale, charges, résultats par employé, archives,
--                      factures partenaires
--   equipe.gerer       attribuer score social et grade aux grades inférieurs
--   semaine.cloturer   clôturer la semaine (remise à zéro + archive)
--   admin.utilisateurs gérer tous les comptes sans restriction de grade
-- Les valeurs ci-dessous sont les droits de DÉPART. Le Patron les modifie ensuite
-- dans Réglages > Accès par grade : relancer ce script ne les écrase pas
-- (seul le Patron garde toujours '*').
insert into public.grades (nom, niveau, permissions)
values
  ('Stagiaire',        1, '{ventes.creer}'),
  ('Employé confirmé', 2, '{ventes.creer}'),
  ('Chef d''équipe',   3, '{ventes.creer}'),
  ('Manager',          4, '{ventes.creer,ventes.lire_tout,partenaires.gerer}'),
  ('Co-patron',        5, '{ventes.creer,ventes.lire_tout,partenaires.gerer,reglages.modifier,compta.globale,equipe.gerer}'),
  ('Patron',           6, '{*}')
on conflict (nom) do update
  set niveau = excluded.niveau,
      permissions = case when excluded.nom = 'Patron'
                         then excluded.permissions
                         else public.grades.permissions end;

-- Le premier compte créé sur le site reçoit le grade Patron (voir creer_profil).
-- Les suivants passent par un code d'invitation créé dans l'onglet Équipe.
-- Pour le donner à la main à un autre compte :
--   update public.profils
--   set grade_id = (select id from public.grades where nom = 'Patron')
--   where nom = 'pseudo';

-- ===========================================================================
-- 2. Tables de la caisse et de la comptabilité
-- ===========================================================================

-- Réparations à prix fixe : 100 % du prix est du bénéfice pour le garage.
create table if not exists public.tarifs (
  cle     text primary key,
  libelle text not null,
  prix    bigint not null check (prix >= 0),
  ordre   int not null default 0
);

insert into public.tarifs (cle, libelle, prix, ordre)
values
  ('pneu',        'Pneu',                   100, 1),
  ('carrosserie', 'Réparation carrosserie', 200, 2),
  ('moteur',      'Réparation moteur',      300, 3)
on conflict (cle) do nothing;

-- Catégorie d'un tarif : 'reparation' ou 'tombola'. Les deux sont à prix fixe et
-- 100 % bénéfice pour le garage, mais la compta les sépare.
alter table public.tarifs
  add column if not exists type text not null default 'reparation'
  check (type in ('reparation', 'tombola'));

insert into public.tarifs (cle, libelle, prix, ordre, type)
values ('tombola', 'Ticket de tombola', 300, 4, 'tombola')
on conflict (cle) do nothing;

-- Réglages numériques du garage.
--   commission_custom_pct  bénéfice du garage sur un custom, en % du prix d'usine
--   holding_pct            part du reste du garage (après primes) versée à la holding
create table if not exists public.reglages (
  cle    text primary key,
  valeur numeric not null check (valeur >= 0)
);

insert into public.reglages (cle, valeur)
values
  ('commission_custom_pct', 100),
  ('holding_pct', 10)
on conflict (cle) do nothing;

-- Ancien réglage : le salaire n'a plus de part variable (voir salaire_calcule).
delete from public.reglages where cle = 'salaire_pct_ventes';

-- Semaines comptables. Une seule est ouverte à la fois (fin nulle). La clôture
-- fige les résultats dans "resume" et ouvre la semaine suivante.
create table if not exists public.semaines (
  id           bigint generated always as identity primary key,
  debut        timestamptz not null default now(),
  fin          timestamptz,
  cloturee_par uuid references public.profils (id) on delete set null,
  resume       jsonb
);

create unique index if not exists semaines_une_ouverte on public.semaines ((true)) where fin is null;

insert into public.semaines (debut)
select now() where not exists (select 1 from public.semaines where fin is null);

create or replace function public.semaine_ouverte()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select id from public.semaines where fin is null;
$$;

-- Entreprises partenaires : leurs tickets ont une remise et partent sur facture.
create table if not exists public.partenaires (
  id         bigint generated always as identity primary key,
  nom        text not null unique check (length(trim(nom)) > 0),
  actif      boolean not null default true,
  created_at timestamptz not null default now()
);

-- Remise propre à chaque partenaire, en % (0 à 100). Elle est copiée sur chaque
-- vente au moment du ticket : changer la remise ne modifie pas les ventes passées.
-- Migration : l'ancien réglage global devient la remise des partenaires existants.
alter table public.partenaires add column if not exists remise_pct numeric;
update public.partenaires
set remise_pct = coalesce((select valeur from public.reglages where cle = 'remise_partenaire_pct'), 20)
where remise_pct is null;
alter table public.partenaires alter column remise_pct set default 20;
alter table public.partenaires alter column remise_pct set not null;
alter table public.partenaires drop constraint if exists partenaires_remise_pct_check;
alter table public.partenaires
  add constraint partenaires_remise_pct_check check (remise_pct >= 0 and remise_pct <= 100);
delete from public.reglages where cle = 'remise_partenaire_pct';

-- Matricule demandé sur le ticket pour ce partenaire (ex. NSPD) : il permet au
-- partenaire de voir qui, chez lui, fait le plus de réparations. Activé une seule
-- fois pour NSPD à la création de la colonne ; ensuite réglable par partenaire.
do $$
begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'partenaires' and column_name = 'matricule_requis'
  ) then
    alter table public.partenaires add column matricule_requis boolean not null default false;
    update public.partenaires set matricule_requis = true where upper(trim(nom)) = 'NSPD';
  end if;
end $$;

-- Journal des ventes, une ligne par ligne de ticket. "benefice" est ce que le
-- garage gagne réellement, remise déduite : le prix complet pour une réparation,
-- uniquement la commission pour un custom (le prix d'usine n'est pas un gain).
create table if not exists public.ventes (
  id         bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  employe_id uuid references public.profils (id) on delete set null,
  type       text not null check (type in ('reparation', 'custom')),
  libelle    text not null,
  quantite   int not null default 1 check (quantite > 0),
  prix_usine bigint not null default 0 check (prix_usine >= 0),
  benefice   bigint not null check (benefice >= 0)
);

create sequence if not exists public.ticket_seq;

alter table public.ventes
  add column if not exists semaine_id    bigint references public.semaines (id),
  add column if not exists ticket_id     bigint,
  add column if not exists partenaire_id bigint references public.partenaires (id),
  add column if not exists remise_pct    numeric not null default 0,
  -- Ligne partenaire : date à laquelle elle a été facturée au partenaire.
  add column if not exists facture_le    timestamptz;

-- Matricule du client chez le partenaire (voir partenaires.matricule_requis).
alter table public.ventes add column if not exists matricule text;

update public.ventes set semaine_id = public.semaine_ouverte() where semaine_id is null;

-- Le type d'une vente accepte aussi 'tombola'.
alter table public.ventes drop constraint if exists ventes_type_check;
alter table public.ventes
  add constraint ventes_type_check check (type in ('reparation', 'custom', 'tombola'));

create index if not exists ventes_created_at_idx on public.ventes (created_at desc);
create index if not exists ventes_semaine_idx on public.ventes (semaine_id);

-- Charges saisies à la main pour la semaine (loyer, pièces, etc.).
-- Les salaires s'y ajoutent automatiquement dans le calcul.
create table if not exists public.charges (
  id         bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  semaine_id bigint not null default public.semaine_ouverte() references public.semaines (id),
  libelle    text not null check (length(trim(libelle)) > 0),
  montant    bigint not null check (montant > 0),
  cree_par   uuid default auth.uid() references public.profils (id) on delete set null
);

-- ===========================================================================
-- 3. Droits d'accès (RLS)
-- ===========================================================================

alter table public.grades      enable row level security;
alter table public.profils     enable row level security;
alter table public.fiches      enable row level security;
alter table public.tarifs      enable row level security;
alter table public.reglages    enable row level security;
alter table public.semaines    enable row level security;
alter table public.partenaires enable row level security;
alter table public.ventes      enable row level security;
alter table public.charges     enable row level security;

drop policy if exists "grades_lecture" on public.grades;
drop policy if exists "grades_admin" on public.grades;
drop policy if exists "profils_lecture" on public.profils;
drop policy if exists "profils_admin" on public.profils;
drop policy if exists "tarifs_lecture" on public.tarifs;
drop policy if exists "tarifs_modif" on public.tarifs;
drop policy if exists "reglages_lecture" on public.reglages;
drop policy if exists "reglages_modif" on public.reglages;
drop policy if exists "semaines_lecture" on public.semaines;
drop policy if exists "partenaires_lecture" on public.partenaires;
drop policy if exists "partenaires_ajout" on public.partenaires;
drop policy if exists "partenaires_modif" on public.partenaires;
drop policy if exists "ventes_lecture" on public.ventes;
drop policy if exists "charges_lecture" on public.charges;
drop policy if exists "charges_ajout" on public.charges;
drop policy if exists "charges_suppression" on public.charges;

create policy "grades_lecture" on public.grades
  for select to authenticated using (true);
create policy "grades_admin" on public.grades
  for all to authenticated
  using (public.a_permission('admin.utilisateurs'))
  with check (public.a_permission('admin.utilisateurs'));

-- Profils : lisibles par tout utilisateur connecté (nom affiché dans les ventes).
-- Score et grade ne se modifient que par la fonction maj_employe.
create policy "profils_lecture" on public.profils
  for select to authenticated using (true);

-- Fiches (vrai nom, téléphone, codes d'invitation) : direction uniquement.
-- Aucune règle d'écriture : tout passe par creer_invitation, maj_fiche et
-- annuler_invitation.
drop policy if exists "fiches_lecture" on public.fiches;
create policy "fiches_lecture" on public.fiches
  for select to authenticated using (public.a_permission('equipe.gerer'));

create policy "tarifs_lecture" on public.tarifs
  for select to authenticated using (true);
create policy "tarifs_modif" on public.tarifs
  for update to authenticated
  using (public.a_permission('reglages.modifier'))
  with check (public.a_permission('reglages.modifier'));

create policy "reglages_lecture" on public.reglages
  for select to authenticated using (true);
create policy "reglages_modif" on public.reglages
  for update to authenticated
  using (public.a_permission('reglages.modifier'))
  with check (public.a_permission('reglages.modifier'));

-- Semaines (dont les archives) : direction uniquement.
create policy "semaines_lecture" on public.semaines
  for select to authenticated using (public.a_permission('compta.globale'));

create policy "partenaires_lecture" on public.partenaires
  for select to authenticated using (true);
create policy "partenaires_ajout" on public.partenaires
  for insert to authenticated with check (public.a_permission('partenaires.gerer'));
create policy "partenaires_modif" on public.partenaires
  for update to authenticated
  using (public.a_permission('partenaires.gerer'))
  with check (public.a_permission('partenaires.gerer'));

-- Ventes : chacun voit les siennes, 'ventes.lire_tout' voit tout.
-- Aucune règle d'écriture : les ventes n'entrent que par enregistrer_ticket,
-- qui calcule les montants côté serveur (un employé ne peut pas envoyer un
-- montant falsifié).
create policy "ventes_lecture" on public.ventes
  for select to authenticated
  using (employe_id = (select auth.uid()) or public.a_permission('ventes.lire_tout'));

-- Charges : direction uniquement, et seulement sur la semaine ouverte.
create policy "charges_lecture" on public.charges
  for select to authenticated using (public.a_permission('compta.globale'));
create policy "charges_ajout" on public.charges
  for insert to authenticated
  with check (public.a_permission('compta.globale') and semaine_id = public.semaine_ouverte());
create policy "charges_suppression" on public.charges
  for delete to authenticated
  using (public.a_permission('compta.globale') and semaine_id = public.semaine_ouverte());

-- ===========================================================================
-- 4. Barèmes
-- ===========================================================================

-- Barème du score social : pourcentage de prime et fourchette de salaire.
create or replace function public.bareme_score(p_score int)
returns table (prime_pct numeric, salaire_min bigint, salaire_max bigint)
language sql
immutable
set search_path = ''
as $$
  select b.prime_pct::numeric, b.salaire_min::bigint, b.salaire_max::bigint
  from (values
    (    0,  5.0,  6000, 12000),  -- moins de 5 000
    ( 5000,  7.5, 12000, 15000),  -- 5 000 à 8 000
    ( 8001, 10.0, 15000, 18000),  -- 8 001 à 12 000
    (12001, 15.0, 18000, 22500),  -- 12 001 à 18 000
    (18001, 20.0, 22500, 25000),  -- 18 001 à 20 000
    (20001, 30.0, 25000, 30000),  -- 20 001 à 25 000
    (25001, 35.0, 30000, 40000)   -- plus de 25 000
  ) as b (seuil, prime_pct, salaire_min, salaire_max)
  where b.seuil <= greatest(coalesce(p_score, 0), 0)
  order by b.seuil desc
  limit 1;
$$;

-- Salaire de la semaine : toujours le minimum du barème, ni plus ni moins.
-- Tout ce qui s'ajoute passe par la prime (voir calcul_semaine) : le
-- salaire_max du barème n'est plus utilisé, il n'y a pas de plafond de revenu.
create or replace function public.salaire_calcule(p_score int, p_benefice numeric)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select b.salaire_min::bigint from public.bareme_score(p_score) b;
$$;

-- Ancien système d'impôt, supprimé.
drop function if exists public.impot(numeric);

-- ===========================================================================
-- 5. Fonctions métier
-- ===========================================================================

drop function if exists public.enregistrer_reparations(jsonb);
drop function if exists public.enregistrer_custom(bigint);

-- Valide un ticket de caisse. p_lignes est un tableau :
--   [{"type": "reparation", "cle": "pneu", "quantite": 4},
--    {"type": "custom", "prix_usine": 10000}]
-- Avec un partenaire, la remise s'applique au bénéfice du garage et le ticket
-- part sur la facture du partenaire. Renvoie le numéro de ticket.
drop function if exists public.enregistrer_ticket(jsonb, bigint);
create or replace function public.enregistrer_ticket(
  p_lignes jsonb, p_partenaire bigint default null, p_matricule text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  l jsonb;
  t public.tarifs;
  q int;
  pu bigint;
  remise numeric := 0;
  exigee boolean := false;
  m text := '';
  commission numeric;
  tid bigint;
  sid bigint;
begin
  if not public.a_permission('ventes.creer') then
    raise exception 'Accès refusé';
  end if;
  if p_lignes is null or jsonb_typeof(p_lignes) <> 'array' or jsonb_array_length(p_lignes) = 0 then
    raise exception 'Ticket vide';
  end if;
  if jsonb_array_length(p_lignes) > 50 then
    raise exception 'Ticket trop long';
  end if;
  if p_partenaire is not null then
    perform 1 from public.partenaires where id = p_partenaire and actif;
    if not found then
      raise exception 'Partenaire inconnu ou désactivé';
    end if;
    select remise_pct, matricule_requis into remise, exigee
    from public.partenaires where id = p_partenaire;
    -- Le matricule n'est gardé que pour les partenaires qui le demandent.
    if exigee then
      m := upper(trim(coalesce(p_matricule, '')));
      if m = '' then
        raise exception 'Matricule obligatoire pour ce partenaire';
      end if;
      if length(m) > 30 then
        raise exception 'Matricule trop long';
      end if;
    end if;
  end if;
  select valeur into commission from public.reglages where cle = 'commission_custom_pct';
  commission := coalesce(commission, 100);
  sid := public.semaine_ouverte();
  tid := nextval('public.ticket_seq');

  for l in select value from jsonb_array_elements(p_lignes) loop
    if l ->> 'type' = 'reparation' then
      q := coalesce((l ->> 'quantite')::int, 1);
      -- Pas de limite métier : 1 000 000 est seulement un garde-fou contre une faute de frappe.
      if q < 1 or q > 1000000 then
        raise exception 'Quantité invalide';
      end if;
      select * into t from public.tarifs where cle = l ->> 'cle';
      if not found then
        raise exception 'Réparation inconnue : %', l ->> 'cle';
      end if;
      insert into public.ventes
        (employe_id, semaine_id, ticket_id, partenaire_id, type, libelle, quantite, benefice, remise_pct, matricule)
      values
        (auth.uid(), sid, tid, p_partenaire, t.type, t.libelle, q,
         round(t.prix * q * (100 - remise) / 100), remise, nullif(m, ''));
    elsif l ->> 'type' = 'custom' then
      pu := (l ->> 'prix_usine')::bigint;
      if pu is null or pu <= 0 then
        raise exception 'Prix d''usine invalide';
      end if;
      insert into public.ventes
        (employe_id, semaine_id, ticket_id, partenaire_id, type, libelle, prix_usine, benefice, remise_pct, matricule)
      values
        (auth.uid(), sid, tid, p_partenaire, 'custom', 'Custom', pu,
         round(pu * commission / 100 * (100 - remise) / 100), remise, nullif(m, ''));
    else
      raise exception 'Ligne de ticket invalide';
    end if;
  end loop;
  return tid;
end;
$$;

-- Ligne de l'employé connecté dans le calcul de la semaine ouverte : salaire
-- minimum, bénéfice rapporté, pourcentage et montant provisoire de sa prime.
-- (plpgsql et non sql : calcul_semaine est définie plus bas dans ce fichier, et
-- une fonction sql exigerait qu'elle existe déjà sur une base neuve.)
create or replace function public.mon_salaire()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ligne jsonb;
begin
  select e - 'nom_reel' into ligne
  from jsonb_array_elements(public.calcul_semaine(public.semaine_ouverte()) -> 'employes') e
  where e ->> 'id' = auth.uid()::text;
  return ligne;
end;
$$;

-- Calcul complet d'une semaine. Fonction interne : appelée par resume_semaine
-- et cloturer_semaine, jamais directement par le site.
--   bénéfice − (charges saisies + salaires) = reste (aucun impôt)
--   salaire d'un employé = le minimum de son barème, toujours
--   reste après primes = reste − primes
--   holding = holding_pct % du reste après primes (0 si ce reste n'est pas positif)
--   reste au garage = reste après primes − holding
--   prime d'un employé = le % de son barème appliqué au bénéfice que LUI
--   génère une fois rentable : (son bénéfice − son salaire minimum).
--   Pas de prime s'il n'a pas rapporté plus que son salaire minimum.
--   Garde-fou : le total des primes ne dépasse jamais le reste
--   du garage (réduction proportionnelle), et vaut 0 si ce reste est négatif.
create or replace function public.calcul_semaine(p_semaine bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  s public.semaines;
  v_emp jsonb;
  v_charges jsonb;
  v_benef numeric;
  v_repa numeric;
  v_tombola numeric;
  v_custom numeric;
  v_usine numeric;
  v_charges_saisies numeric;
  v_salaires numeric;
  v_reste numeric;
  v_primes numeric;
  v_holding_pct numeric;
  v_apres_primes numeric;
  v_holding numeric;
begin
  select * into s from public.semaines where id = p_semaine;

  select coalesce(sum(benefice), 0),
         coalesce(sum(benefice) filter (where type = 'reparation'), 0),
         coalesce(sum(benefice) filter (where type = 'tombola'), 0),
         coalesce(sum(benefice) filter (where type = 'custom'), 0),
         coalesce(sum(prix_usine), 0)
    into v_benef, v_repa, v_tombola, v_custom, v_usine
  from public.ventes where semaine_id = p_semaine;

  select coalesce(sum(montant), 0),
         coalesce(jsonb_agg(jsonb_build_object('id', id, 'libelle', libelle, 'montant', montant) order by id), '[]'::jsonb)
    into v_charges_saisies, v_charges
  from public.charges where semaine_id = p_semaine;

  -- Tout employé ayant un grade touche au moins le minimum de sa fourchette.
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', e.id, 'nom', e.nom, 'nom_reel', e.nom_reel, 'grade', e.grade, 'score', e.score,
           'nb_ventes', e.nb, 'benefice', e.benefice,
           'salaire_min', b.salaire_min, 'salaire_max', b.salaire_max,
           'salaire', public.salaire_calcule(e.score, e.benefice),
           'prime_pct', b.prime_pct)), '[]'::jsonb)
    into v_emp
  from (
    select p.id, p.nom, g.nom as grade, p.score_social as score,
           nullif(trim(coalesce(fi.prenom, '') || ' ' || coalesce(fi.nom, '')), '') as nom_reel,
           coalesce(v.nb, 0) as nb, coalesce(v.benefice, 0) as benefice
    from public.profils p
    left join public.grades g on g.id = p.grade_id
    left join public.fiches fi on fi.profil_id = p.id
    left join (
      select employe_id, count(*) as nb, sum(benefice) as benefice
      from public.ventes where semaine_id = p_semaine group by employe_id
    ) v on v.employe_id = p.id
    where p.grade_id is not null or v.nb > 0
  ) e
  cross join lateral public.bareme_score(e.score) b;

  select coalesce(sum((x ->> 'salaire')::numeric), 0) into v_salaires
  from jsonb_array_elements(v_emp) x;

  v_reste := v_benef - v_charges_saisies - v_salaires;

  select coalesce(jsonb_agg(x || jsonb_build_object('prime',
           case when v_reste > 0
                     and (x ->> 'benefice')::numeric > (x ->> 'salaire_min')::numeric
                then round(((x ->> 'benefice')::numeric - (x ->> 'salaire_min')::numeric)
                           * (x ->> 'prime_pct')::numeric / 100)
                else 0 end)
           order by (x ->> 'benefice')::numeric desc, x ->> 'nom'), '[]'::jsonb)
    into v_emp
  from jsonb_array_elements(v_emp) x;

  select coalesce(sum((x ->> 'prime')::numeric), 0) into v_primes
  from jsonb_array_elements(v_emp) x;

  -- Garde-fou : les primes ne mettent jamais le garage en négatif.
  if v_primes > v_reste and v_primes > 0 then
    select coalesce(jsonb_agg(x || jsonb_build_object('prime',
             floor((x ->> 'prime')::numeric * v_reste / v_primes))
             order by (x ->> 'benefice')::numeric desc, x ->> 'nom'), '[]'::jsonb)
      into v_emp
    from jsonb_array_elements(v_emp) x;
    select coalesce(sum((x ->> 'prime')::numeric), 0) into v_primes
    from jsonb_array_elements(v_emp) x;
  end if;

  -- Holding : prélevée sur ce qui reste au garage une fois les primes versées.
  select least(greatest(coalesce(valeur, 10), 0), 100) into v_holding_pct
  from public.reglages where cle = 'holding_pct';
  v_holding_pct := coalesce(v_holding_pct, 10);
  v_apres_primes := v_reste - v_primes;
  v_holding := case when v_apres_primes > 0 then round(v_apres_primes * v_holding_pct / 100) else 0 end;

  return jsonb_build_object(
    'semaine_id', p_semaine, 'debut', s.debut, 'fin', s.fin,
    'benefice', v_benef, 'benefice_reparations', v_repa, 'benefice_tombola', v_tombola,
    'benefice_customs', v_custom,
    'prix_usine', v_usine,
    'charges_saisies', v_charges_saisies, 'salaires', v_salaires,
    'reste', v_reste,
    'primes', v_primes, 'apres_primes', v_apres_primes,
    'holding_pct', v_holding_pct, 'holding', v_holding,
    'solde', v_apres_primes - v_holding,
    'employes', v_emp, 'charges', v_charges
  );
end;
$$;

-- Compta globale de la semaine ouverte (direction).
create or replace function public.resume_semaine()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.a_permission('compta.globale') then
    raise exception 'Accès refusé';
  end if;
  return public.calcul_semaine(public.semaine_ouverte());
end;
$$;

-- Clôture la semaine : fige les résultats dans l'archive et ouvre une nouvelle
-- semaine à zéro. Les ventes restent en base, rattachées à la semaine archivée.
create or replace function public.cloturer_semaine()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  sid bigint;
begin
  if not public.a_permission('semaine.cloturer') then
    raise exception 'Accès refusé';
  end if;
  sid := public.semaine_ouverte();
  update public.semaines
  set fin = now(),
      cloturee_par = auth.uid(),
      resume = public.calcul_semaine(sid) || jsonb_build_object('fin', now())
  where id = sid;
  insert into public.semaines default values;
end;
$$;

-- Marque comme facturées toutes les lignes en attente d'un partenaire.
create or replace function public.marquer_facture(p_partenaire bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.a_permission('compta.globale') then
    raise exception 'Accès refusé';
  end if;
  update public.ventes set facture_le = now()
  where partenaire_id = p_partenaire and facture_le is null;
end;
$$;

-- Attribue score social et grade à un employé. Sans 'admin.utilisateurs', on ne
-- gère que les grades strictement inférieurs au sien. Personne ne change son
-- propre grade (évite qu'un patron se retire l'accès par erreur).
create or replace function public.maj_employe(p_id uuid, p_score int, p_grade bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  mon_niveau int;
  cible_niveau int;
  cible_grade bigint;
  nouveau_niveau int;
begin
  if not public.a_permission('equipe.gerer') then
    raise exception 'Accès refusé';
  end if;
  if p_score is null or p_score < 0 then
    raise exception 'Score social invalide';
  end if;
  select p.grade_id, coalesce(g.niveau, 0) into cible_grade, cible_niveau
  from public.profils p left join public.grades g on g.id = p.grade_id
  where p.id = p_id;
  if not found then
    raise exception 'Employé introuvable';
  end if;
  if p_id = auth.uid() and cible_grade is distinct from p_grade then
    raise exception 'Vous ne pouvez pas changer votre propre grade';
  end if;
  if not public.a_permission('admin.utilisateurs') then
    select g.niveau into mon_niveau
    from public.profils p join public.grades g on g.id = p.grade_id
    where p.id = auth.uid();
    select niveau into nouveau_niveau from public.grades where id = p_grade;
    if cible_niveau >= mon_niveau or coalesce(nouveau_niveau, 0) >= mon_niveau then
      raise exception 'Vous ne pouvez gérer que les grades inférieurs au vôtre';
    end if;
  end if;
  update public.profils set score_social = p_score, grade_id = p_grade where id = p_id;
end;
$$;

-- Refuse l'attribution d'un grade égal ou supérieur au sien (sauf 'admin.utilisateurs').
create or replace function public.verifier_grade_attribuable(p_grade bigint)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  mon_niveau int;
  nouveau_niveau int;
begin
  if public.a_permission('admin.utilisateurs') then
    return;
  end if;
  select g.niveau into mon_niveau
  from public.profils p join public.grades g on g.id = p.grade_id
  where p.id = auth.uid();
  select niveau into nouveau_niveau from public.grades where id = p_grade;
  if coalesce(nouveau_niveau, 0) >= coalesce(mon_niveau, 0) then
    raise exception 'Vous ne pouvez gérer que les grades inférieurs au vôtre';
  end if;
end;
$$;

-- Code d'invitation : 6 caractères tirés au hasard (générateur cryptographique
-- de gen_random_uuid), sans les caractères qui se confondent (0/O, 1/I/L).
create or replace function public.nouveau_code()
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  octets bytea;
  c text;
begin
  loop
    -- Les 6 premiers octets d'un UUID v4 sont entièrement aléatoires.
    octets := uuid_send(gen_random_uuid());
    c := '';
    for i in 0..5 loop
      c := c || substr(alphabet, 1 + get_byte(octets, i) % length(alphabet), 1);
    end loop;
    exit when not exists (select 1 from public.fiches where code = c);
  end loop;
  return c;
end;
$$;

-- Crée la fiche d'un futur employé et renvoie son code d'invitation.
drop function if exists public.creer_invitation(text, text, text, int, bigint);
create or replace function public.creer_invitation(
  p_prenom text, p_nom text, p_telephone text, p_score int, p_grade bigint,
  p_compte_bancaire text default ''
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  c text;
begin
  if not public.a_permission('equipe.gerer') then
    raise exception 'Accès refusé';
  end if;
  if length(trim(coalesce(p_prenom, ''))) = 0 or length(trim(coalesce(p_nom, ''))) = 0 then
    raise exception 'Prénom et nom obligatoires';
  end if;
  if p_score is null or p_score < 0 then
    raise exception 'Score social invalide';
  end if;
  if p_grade is null or not exists (select 1 from public.grades where id = p_grade) then
    raise exception 'Grade obligatoire';
  end if;
  perform public.verifier_grade_attribuable(p_grade);
  c := public.nouveau_code();
  insert into public.fiches (code, prenom, nom, telephone, compte_bancaire, score_social, grade_id)
  values (c, trim(p_prenom), trim(p_nom), trim(coalesce(p_telephone, '')),
          trim(coalesce(p_compte_bancaire, '')), p_score, p_grade);
  return c;
end;
$$;

-- Modifie une fiche. Compte déjà créé : score et grade passent par maj_employe
-- (mêmes contrôles de hiérarchie). Invitation en attente : ils restent sur la fiche.
drop function if exists public.maj_fiche(bigint, text, text, text, int, bigint);
create or replace function public.maj_fiche(
  p_id bigint, p_prenom text, p_nom text, p_telephone text, p_score int, p_grade bigint,
  p_compte_bancaire text default ''
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  f public.fiches;
begin
  if not public.a_permission('equipe.gerer') then
    raise exception 'Accès refusé';
  end if;
  select * into f from public.fiches where id = p_id for update;
  if not found then
    raise exception 'Fiche introuvable';
  end if;
  if f.profil_id is not null then
    perform public.maj_employe(f.profil_id, p_score, p_grade);
  else
    if p_score is null or p_score < 0 then
      raise exception 'Score social invalide';
    end if;
    perform public.verifier_grade_attribuable(f.grade_id);
    perform public.verifier_grade_attribuable(p_grade);
  end if;
  update public.fiches
  set prenom = trim(coalesce(p_prenom, '')),
      nom = trim(coalesce(p_nom, '')),
      telephone = trim(coalesce(p_telephone, '')),
      compte_bancaire = trim(coalesce(p_compte_bancaire, '')),
      score_social = p_score,
      grade_id = p_grade
  where id = p_id;
end;
$$;

-- Supprime un employé : son compte (il ne peut plus se connecter), son profil et
-- sa fiche. Ses ventes et charges passées restent dans la compta, avec son nom
-- (voir garder_nom_avant_suppression). Mêmes règles de hiérarchie que maj_employe :
-- sans 'admin.utilisateurs', seulement les grades inférieurs au sien. Personne ne
-- peut supprimer son propre compte. Une invitation en attente est simplement retirée.
create or replace function public.supprimer_employe(p_fiche bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  f public.fiches;
  mon_niveau int;
  cible_niveau int;
begin
  if not public.a_permission('equipe.gerer') then
    raise exception 'Accès refusé';
  end if;
  select * into f from public.fiches where id = p_fiche;
  if not found then
    raise exception 'Fiche introuvable';
  end if;

  if f.profil_id is null then
    perform public.verifier_grade_attribuable(f.grade_id);
    delete from public.fiches where id = p_fiche;
    return;
  end if;

  if f.profil_id = auth.uid() then
    raise exception 'Vous ne pouvez pas supprimer votre propre compte';
  end if;
  if not public.a_permission('admin.utilisateurs') then
    select g.niveau into mon_niveau
    from public.profils p join public.grades g on g.id = p.grade_id
    where p.id = auth.uid();
    select coalesce(g.niveau, 0) into cible_niveau
    from public.profils p left join public.grades g on g.id = p.grade_id
    where p.id = f.profil_id;
    if cible_niveau >= coalesce(mon_niveau, 0) then
      raise exception 'Vous ne pouvez gérer que les grades inférieurs au vôtre';
    end if;
  end if;

  -- La suppression du compte entraîne celle du profil et de la fiche (cascade).
  delete from auth.users where id = f.profil_id;
end;
$$;

-- Supprime une invitation dont le code n'a pas encore été utilisé.
create or replace function public.annuler_invitation(p_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.a_permission('equipe.gerer') then
    raise exception 'Accès refusé';
  end if;
  delete from public.fiches where id = p_id and profil_id is null;
  if not found then
    raise exception 'Invitation introuvable ou déjà utilisée';
  end if;
end;
$$;

-- ===========================================================================
-- Espace partenaire : un code d'accès par partenaire (réutilisable par plusieurs
-- personnes), saisi une fois sur la tablette. Le code ne donne accès qu'à la
-- lecture des factures de CE partenaire, via portail_partenaire ci-dessous.
-- ===========================================================================

create table if not exists public.partenaire_codes (
  partenaire_id bigint primary key references public.partenaires (id) on delete cascade,
  code          text not null unique
);

alter table public.partenaire_codes enable row level security;
drop policy if exists "partenaire_codes_lecture" on public.partenaire_codes;
create policy "partenaire_codes_lecture" on public.partenaire_codes
  for select to authenticated using (public.a_permission('partenaires.gerer'));

-- Code à 6 caractères sans les caractères qui se confondent (0/O, 1/I/L).
create or replace function public.nouveau_code_partenaire()
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  octets bytea;
  c text;
begin
  loop
    octets := uuid_send(gen_random_uuid());
    c := '';
    for i in 0..5 loop
      c := c || substr(alphabet, 1 + get_byte(octets, i) % length(alphabet), 1);
    end loop;
    exit when not exists (select 1 from public.partenaire_codes where code = c);
  end loop;
  return c;
end;
$$;

create or replace function public.creer_code_partenaire()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.partenaire_codes (partenaire_id, code)
  values (new.id, public.nouveau_code_partenaire());
  return new;
end;
$$;

drop trigger if exists partenaires_code on public.partenaires;
create trigger partenaires_code
  after insert on public.partenaires
  for each row execute function public.creer_code_partenaire();

-- Les partenaires existants reçoivent leur code.
do $$
declare
  p record;
begin
  for p in select id from public.partenaires
           where not exists (select 1 from public.partenaire_codes c where c.partenaire_id = partenaires.id) loop
    insert into public.partenaire_codes (partenaire_id, code)
    values (p.id, public.nouveau_code_partenaire());
  end loop;
end $$;

-- Remplace le code d'un partenaire (l'ancien cesse aussitôt de fonctionner).
create or replace function public.regenerer_code_partenaire(p_id bigint)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  c text;
begin
  if not public.a_permission('partenaires.gerer') then
    raise exception 'Accès refusé';
  end if;
  if not exists (select 1 from public.partenaires where id = p_id) then
    raise exception 'Partenaire introuvable';
  end if;
  c := public.nouveau_code_partenaire();
  insert into public.partenaire_codes (partenaire_id, code) values (p_id, c)
  on conflict (partenaire_id) do update set code = excluded.code;
  return c;
end;
$$;

-- Tout ce que voit un partenaire connecté avec son code : ses factures (les
-- customs, payés directement par le client, n'en font pas partie), l'évolution
-- semaine par semaine, le détail des lignes et, s'il utilise des matricules, le
-- classement de ses réparations. Aucune donnée sur les employés du garage.
create or replace function public.portail_partenaire(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  p public.partenaires;
  sid bigint := public.semaine_ouverte();
  v_attente numeric;
  v_facture numeric;
  v_semaines jsonb;
  v_lignes jsonb;
  v_classement jsonb;
begin
  select pa.* into p
  from public.partenaire_codes c join public.partenaires pa on pa.id = c.partenaire_id
  where c.code = upper(trim(coalesce(p_code, '')));
  if not found then
    perform pg_sleep(0.5);  -- ralentit les essais au hasard
    raise exception 'Code invalide';
  end if;

  select coalesce(sum(benefice) filter (where facture_le is null), 0),
         coalesce(sum(benefice) filter (where facture_le is not null), 0)
    into v_attente, v_facture
  from public.ventes where partenaire_id = p.id and type <> 'custom';

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', x.id, 'debut', x.debut, 'fin', x.fin, 'lignes', x.lignes, 'total', x.total)
           order by x.id), '[]'::jsonb)
    into v_semaines
  from (
    select s.id, s.debut, s.fin, count(v.id) as lignes, coalesce(sum(v.benefice), 0) as total
    from public.semaines s
    left join public.ventes v
      on v.semaine_id = s.id and v.partenaire_id = p.id and v.type <> 'custom'
    where s.id in (select id from public.semaines order by id desc limit 8)
    group by s.id
  ) x;

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', x.id, 'date', x.created_at, 'ticket', x.ticket_id, 'libelle', x.libelle,
           'quantite', x.quantite, 'montant', x.benefice, 'matricule', x.matricule,
           'semaine_id', x.semaine_id, 'facture', x.facture_le is not null)
           order by x.created_at desc, x.id desc), '[]'::jsonb)
    into v_lignes
  from (
    select * from public.ventes
    where partenaire_id = p.id and type <> 'custom'
    order by created_at desc, id desc
    limit 300
  ) x;

  select coalesce(jsonb_agg(jsonb_build_object(
           'matricule', x.matricule, 'semaine', x.semaine, 'total', x.total)
           order by x.total desc, x.matricule), '[]'::jsonb)
    into v_classement
  from (
    select matricule,
           coalesce(sum(quantite) filter (where semaine_id = sid), 0) as semaine,
           sum(quantite) as total
    from public.ventes
    where partenaire_id = p.id and type = 'reparation' and matricule is not null
    group by matricule
    order by sum(quantite) desc, matricule
    limit 50
  ) x;

  return jsonb_build_object(
    'nom', p.nom, 'remise_pct', p.remise_pct, 'matricule_requis', p.matricule_requis,
    'semaine_id', sid, 'en_attente', v_attente, 'facture', v_facture,
    'semaines', v_semaines, 'lignes', v_lignes, 'classement', v_classement
  );
end;
$$;

-- Change les accès d'un grade (Réglages > Accès par grade). Réservé à qui a
-- 'admin.utilisateurs', donc au Patron. Le grade du Patron ('*') est intouchable
-- pour que personne ne puisse se retirer l'accès par erreur ; 'admin.utilisateurs'
-- n'est pas attribuable.
create or replace function public.maj_permissions(p_grade bigint, p_permissions text[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  autorisees constant text[] := array[
    'ventes.creer', 'ventes.lire_tout', 'partenaires.gerer', 'compta.globale',
    'equipe.gerer', 'reglages.modifier', 'semaine.cloturer'
  ];
  g public.grades;
begin
  if not public.a_permission('admin.utilisateurs') then
    raise exception 'Accès refusé';
  end if;
  select * into g from public.grades where id = p_grade;
  if not found then
    raise exception 'Grade introuvable';
  end if;
  if '*' = any (g.permissions) then
    raise exception 'Les accès du Patron ne se modifient pas';
  end if;
  if exists (select 1 from unnest(coalesce(p_permissions, '{}')) p where p <> all (autorisees)) then
    raise exception 'Permission inconnue';
  end if;
  update public.grades
  set permissions = (select coalesce(array_agg(distinct p), '{}') from unnest(coalesce(p_permissions, '{}')) p)
  where id = p_grade;
end;
$$;

-- Historique : quand un profil est supprimé, ses ventes et charges perdent le lien
-- (employe_id passe à null). On y recopie son nom juste avant pour que la compta
-- continue d'afficher qui a vendu.
alter table public.ventes add column if not exists employe_nom text;
alter table public.charges add column if not exists cree_par_nom text;

create or replace function public.garder_nom_avant_suppression()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.ventes
  set employe_nom = coalesce(old.nom_complet, old.nom)
  where employe_id = old.id;
  update public.charges
  set cree_par_nom = coalesce(old.nom_complet, old.nom)
  where cree_par = old.id;
  return old;
end;
$$;

drop trigger if exists profils_garder_nom on public.profils;
create trigger profils_garder_nom
  before delete on public.profils
  for each row execute function public.garder_nom_avant_suppression();

-- Totaux par type sur les ventes de la semaine ouverte visibles par l'utilisateur.
create or replace function public.totaux_ventes()
returns table (type text, nombre bigint, prix_usine numeric, benefice numeric)
language sql
stable
security invoker
set search_path = ''
as $$
  select v.type, count(*), coalesce(sum(v.prix_usine), 0), coalesce(sum(v.benefice), 0)
  from public.ventes v
  where v.semaine_id = public.semaine_ouverte()
  group by v.type;
$$;

-- Les fonctions ne sont appelables que par un utilisateur connecté ;
-- calcul_semaine reste interne.
revoke execute on function public.enregistrer_ticket(jsonb, bigint, text) from public, anon;
revoke execute on function public.mon_salaire() from public, anon;
revoke execute on function public.calcul_semaine(bigint) from public, anon, authenticated;
revoke execute on function public.resume_semaine() from public, anon;
revoke execute on function public.cloturer_semaine() from public, anon;
revoke execute on function public.marquer_facture(bigint) from public, anon;
revoke execute on function public.maj_employe(uuid, int, bigint) from public, anon;
revoke execute on function public.totaux_ventes() from public, anon;
revoke execute on function public.supprimer_employe(bigint) from public, anon;
grant execute on function public.supprimer_employe(bigint) to authenticated;
revoke execute on function public.maj_permissions(bigint, text[]) from public, anon;
grant execute on function public.maj_permissions(bigint, text[]) to authenticated;
revoke execute on function public.nouveau_code() from public, anon, authenticated;
revoke execute on function public.verifier_grade_attribuable(bigint) from public, anon;
revoke execute on function public.creer_invitation(text, text, text, int, bigint, text) from public, anon;
revoke execute on function public.maj_fiche(bigint, text, text, text, int, bigint, text) from public, anon;
revoke execute on function public.annuler_invitation(bigint) from public, anon;
grant execute on function public.verifier_grade_attribuable(bigint) to authenticated;
grant execute on function public.creer_invitation(text, text, text, int, bigint, text) to authenticated;
grant execute on function public.maj_fiche(bigint, text, text, text, int, bigint, text) to authenticated;
grant execute on function public.annuler_invitation(bigint) to authenticated;
revoke execute on function public.nouveau_code_partenaire() from public, anon, authenticated;
revoke execute on function public.regenerer_code_partenaire(bigint) from public, anon;
grant execute on function public.regenerer_code_partenaire(bigint) to authenticated;
-- Seule fonction ouverte sans connexion : la tablette du partenaire n'a pas de compte.
revoke execute on function public.portail_partenaire(text) from public;
grant execute on function public.portail_partenaire(text) to anon, authenticated;
grant execute on function public.enregistrer_ticket(jsonb, bigint, text) to authenticated;
grant execute on function public.mon_salaire() to authenticated;
grant execute on function public.resume_semaine() to authenticated;
grant execute on function public.cloturer_semaine() to authenticated;
grant execute on function public.marquer_facture(bigint) to authenticated;
grant execute on function public.maj_employe(uuid, int, bigint) to authenticated;
grant execute on function public.totaux_ventes() to authenticated;
