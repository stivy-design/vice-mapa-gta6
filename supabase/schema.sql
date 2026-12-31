-- Vice Mapa GTA 6 — estrutura inicial do banco Supabase
-- Revise este arquivo antes de executar no SQL Editor.
-- Este arquivo NÃO configura pagamentos nem importa dados do Supabase antigo.
-- Nunca coloque service_role, tokens ou senhas no front-end/GitHub.

begin;

create extension if not exists pgcrypto;

-- 1) Administradores
-- A conta precisa ser criada no Supabase Auth com este mesmo e-mail.
create table if not exists public.admin_users (
  email text primary key check (email = lower(email)),
  created_at timestamptz not null default now()
);

insert into public.admin_users (email)
values ('stivyff@gmail.com')
on conflict (email) do nothing;

-- Função central de autorização administrativa.
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.admin_users a
    where a.email = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;

revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to authenticated;

-- 2) Perfil do usuário
create table if not exists public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text not null,
  name text,
  cpf text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.profiles (user_id, email, name)
  values (
    new.id,
    lower(new.email),
    nullif(trim(coalesce(new.raw_user_meta_data ->> 'name', '')), '')
  )
  on conflict (user_id) do update
    set email = excluded.email,
        updated_at = now();
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_vicemapa on auth.users;
create trigger on_auth_user_created_vicemapa
after insert on auth.users
for each row execute procedure public.handle_new_user();

-- 3) Progresso sincronizado entre aparelhos
create table if not exists public.progress (
  user_id uuid primary key references auth.users(id) on delete cascade,
  found text[] not null default '{}',
  saved text[] not null default '{}',
  updated_at timestamptz not null default now()
);

-- 4) Registro de acesso VIP legado usado pela interface atual.
-- Somente backend confiável/service_role deve criar ou alterar liberações.
create table if not exists public.vip_access (
  id uuid primary key default gen_random_uuid(),
  email text not null unique,
  name text,
  status text not null default 'pending'
    check (status in ('pending', 'active', 'cancelled', 'refunded', 'chargeback')),
  created_at timestamptz not null default now(),
  cakto_order text,
  updated_at timestamptz not null default now()
);

-- 5) Compras e histórico de eventos de pagamento.
-- O webhook do Mercado Pago será implementado depois; não confiar em retorno do navegador.
create table if not exists public.purchases (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete set null,
  email text not null,
  provider text not null default 'mercado_pago',
  provider_payment_id text unique,
  provider_order_id text,
  product_code text not null,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'cancelled', 'refunded', 'chargeback')),
  amount numeric(12,2) check (amount is null or amount >= 0),
  currency text not null default 'BRL',
  customer_name text,
  customer_phone text,
  raw_event jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists purchases_email_idx on public.purchases (lower(email));
create index if not exists purchases_status_idx on public.purchases (status);

-- 6) Direitos de acesso por produto: VIP, Rei da Cidade e Lendário.
create table if not exists public.product_entitlements (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  product_code text not null
    check (product_code in ('vip', 'rei', 'lendario')),
  active boolean not null default true,
  source_purchase_id uuid references public.purchases(id) on delete set null,
  starts_at timestamptz not null default now(),
  expires_at timestamptz,
  created_at timestamptz not null default now(),
  unique (user_id, product_code)
);

create index if not exists product_entitlements_user_idx
  on public.product_entitlements (user_id, active);

-- Funções consultadas pela interface para verificar os produtos extras.
create or replace function public.is_rei()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.product_entitlements e
    where e.user_id = auth.uid()
      and e.product_code = 'rei'
      and e.active = true
      and (e.expires_at is null or e.expires_at > now())
  );
$$;

create or replace function public.is_lendario()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.product_entitlements e
    where e.user_id = auth.uid()
      and e.product_code = 'lendario'
      and e.active = true
      and (e.expires_at is null or e.expires_at > now())
  );
$$;

revoke all on function public.is_rei() from public;
revoke all on function public.is_lendario() from public;
grant execute on function public.is_rei() to authenticated;
grant execute on function public.is_lendario() to authenticated;

-- 7) Links privados exibidos apenas para assinantes VIP.
create table if not exists public.vip_links (
  chave text primary key,
  url text not null,
  updated_at timestamptz not null default now()
);

-- 8) Conteúdo VIP do mapa (estrutura compatível com os campos lidos pela interface).
create table if not exists public.vip_points (
  id bigserial primary key,
  title text not null,
  area text,
  cat text,
  px numeric,
  py numeric,
  real_life text,
  flags text,
  description text,
  steps jsonb,
  image_url text,
  created_at timestamptz not null default now()
);

create table if not exists public.vip_cheats (
  id bigserial primary key,
  title text,
  category text,
  description text,
  content jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

-- 9) Pontos extras do Rei da Cidade.
create table if not exists public.rei_points (
  id bigserial primary key,
  cat text,
  title text not null,
  area text,
  px numeric,
  py numeric,
  description text,
  steps jsonb,
  codigo text,
  image_url text,
  status text not null default 'pendente'
    check (status in ('pendente', 'relatado', 'confirmado', 'rejeitado')),
  created_at timestamptz not null default now()
);

-- 10) Itens do produto Lendário. O JSON permite evoluir os detalhes sem quebrar a tabela.
create table if not exists public.lendario_itens (
  id bigserial primary key,
  tipo text not null,
  ordem integer not null default 0,
  titulo text,
  descricao text,
  dados jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

-- 11) Denúncias/relatórios enviados pelos usuários no mapa.
create table if not exists public.rei_reports (
  id uuid primary key default gen_random_uuid(),
  point_id text not null,
  email text not null,
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);

-- RLS: todas as tabelas ficam protegidas por padrão.
alter table public.admin_users enable row level security;
alter table public.profiles enable row level security;
alter table public.progress enable row level security;
alter table public.vip_access enable row level security;
alter table public.purchases enable row level security;
alter table public.product_entitlements enable row level security;
alter table public.vip_links enable row level security;
alter table public.vip_points enable row level security;
alter table public.vip_cheats enable row level security;
alter table public.rei_points enable row level security;
alter table public.lendario_itens enable row level security;
alter table public.rei_reports enable row level security;

-- Usuários só consultam/alteram seu próprio perfil.
drop policy if exists profiles_read_own on public.profiles;
create policy profiles_read_own on public.profiles
for select to authenticated
using (user_id = auth.uid() or public.is_admin());

drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles
for update to authenticated
using (user_id = auth.uid() or public.is_admin())
with check (user_id = auth.uid() or public.is_admin());

-- Progresso é particular de cada conta.
drop policy if exists progress_read_own on public.progress;
create policy progress_read_own on public.progress
for select to authenticated
using (user_id = auth.uid() or public.is_admin());

drop policy if exists progress_insert_own on public.progress;
create policy progress_insert_own on public.progress
for insert to authenticated
with check (user_id = auth.uid());

drop policy if exists progress_update_own on public.progress;
create policy progress_update_own on public.progress
for update to authenticated
using (user_id = auth.uid() or public.is_admin())
with check (user_id = auth.uid() or public.is_admin());

-- A interface pode ler o próprio estado VIP, mas nunca liberar/editar acesso.
drop policy if exists vip_access_read_own on public.vip_access;
create policy vip_access_read_own on public.vip_access
for select to authenticated
using (lower(email) = lower(coalesce(auth.jwt() ->> 'email', '')) or public.is_admin());

-- Dados de compra e direitos só podem ser consultados pelo administrador.
drop policy if exists purchases_admin_all on public.purchases;
create policy purchases_admin_all on public.purchases
for all to authenticated
using (public.is_admin())
with check (public.is_admin());

drop policy if exists entitlements_admin_all on public.product_entitlements;
create policy entitlements_admin_all on public.product_entitlements
for all to authenticated
using (public.is_admin())
with check (public.is_admin());

-- O usuário só consulta os links quando tiver VIP ativo; admin também pode.
drop policy if exists vip_links_vip_read on public.vip_links;
create policy vip_links_vip_read on public.vip_links
for select to authenticated
using (
  public.is_admin()
  or exists (
    select 1 from public.vip_access v
    where lower(v.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
      and v.status = 'active'
  )
);

-- Conteúdo VIP só fica visível a quem tem VIP ativo.
drop policy if exists vip_points_vip_read on public.vip_points;
create policy vip_points_vip_read on public.vip_points
for select to authenticated
using (
  public.is_admin()
  or exists (
    select 1 from public.vip_access v
    where lower(v.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
      and v.status = 'active'
  )
);

drop policy if exists vip_cheats_vip_read on public.vip_cheats;
create policy vip_cheats_vip_read on public.vip_cheats
for select to authenticated
using (
  public.is_admin()
  or exists (
    select 1 from public.vip_access v
    where lower(v.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
      and v.status = 'active'
  )
);

-- Pontos do Rei da Cidade e itens Lendários exigem o respectivo direito.
drop policy if exists rei_points_entitled_read on public.rei_points;
create policy rei_points_entitled_read on public.rei_points
for select to authenticated
using (
  public.is_admin()
  or (
    status in ('confirmado', 'relatado')
    and (
      exists (
        select 1 from public.product_entitlements e
        where e.user_id = auth.uid() and e.product_code = 'rei'
          and e.active = true and (e.expires_at is null or e.expires_at > now())
      )
      or exists (
        select 1 from public.vip_access v
        where lower(v.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
          and v.status = 'active'
      )
    )
  )
);

drop policy if exists lendario_items_entitled_read on public.lendario_itens;
create policy lendario_items_entitled_read on public.lendario_itens
for select to authenticated
using (
  public.is_admin()
  or exists (
    select 1 from public.product_entitlements e
    where e.user_id = auth.uid() and e.product_code = 'lendario'
      and e.active = true and (e.expires_at is null or e.expires_at > now())
  )
);

-- Qualquer usuário autenticado pode enviar um relatório apenas em seu próprio e-mail.
drop policy if exists rei_reports_insert_own on public.rei_reports;
create policy rei_reports_insert_own on public.rei_reports
for insert to authenticated
with check (
  lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
);

drop policy if exists rei_reports_admin_read on public.rei_reports;
create policy rei_reports_admin_read on public.rei_reports
for select to authenticated
using (public.is_admin());

commit;

-- IMPORTANTE — itens que ainda precisam de implementação antes do site ficar funcional:
-- 1) Ajustar o front-end para usar window.CFG (o index atual declara window.MAPA_CONFIG).
-- 2) Criar a Edge Function de primeiro acesso/cadastro e o webhook do Mercado Pago.
-- 3) Migrar/revalidar compras existentes; este banco novo não recebe dados do banco antigo.
-- 4) Adaptar o painel: vp_admin_status/admin_overview e os campos exatos do relatório administrativo.
-- 5) Conferir os campos do conteúdo VIP/Lendário com os dados reais antes de inserir conteúdo.
-- 6) O administrador deve criar sua conta no Supabase Auth usando stivyff@gmail.com.
