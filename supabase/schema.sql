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
  name text,
  effect text,
  unlock text,
  ps_code text,
  xbox_code text,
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
  fase text,
  quando text,
  resumo text,
  rende text,
  risco text,
  status text not null default 'relatado',
  px numeric,
  py numeric,
  rota jsonb not null default '[]'::jsonb,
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


-- 12) Rastreamento básico do funil usado pela página pública.
create table if not exists public.funil (
  id bigserial primary key,
  sid text not null,
  etapa text not null,
  camp text,
  src text,
  dev text,
  lang text,
  vip boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists funil_created_at_idx on public.funil (created_at desc);
create index if not exists funil_sid_idx on public.funil (sid);
alter table public.funil enable row level security;
drop policy if exists funil_insert_public on public.funil;
create policy funil_insert_public on public.funil
for insert to anon, authenticated with check (
  length(sid) between 1 and 100 and length(etapa) between 1 and 80
);
drop policy if exists funil_admin_read on public.funil;
create policy funil_admin_read on public.funil
for select to authenticated using (public.is_admin());
grant insert on public.funil to anon, authenticated;
grant select on public.funil to authenticated;

-- 13) Notícias exibidas na área de novidades e gerenciadas pelo admin.
create table if not exists public.noticias (
  id bigserial primary key,
  titulo text not null,
  resumo text not null,
  categoria text not null default 'Novidade',
  fonte_nome text,
  fonte_url text,
  publicado_em date not null default current_date,
  published boolean not null default true,
  created_at timestamptz not null default now()
);
alter table public.noticias enable row level security;
drop policy if exists noticias_public_read on public.noticias;
create policy noticias_public_read on public.noticias
for select to anon, authenticated using (published = true or public.is_admin());
drop policy if exists noticias_admin_manage on public.noticias;
create policy noticias_admin_manage on public.noticias
for all to authenticated using (public.is_admin()) with check (public.is_admin());
grant select on public.noticias to anon, authenticated;
grant insert, update, delete on public.noticias to authenticated;

-- 14) RPCs esperadas pelo painel atual.
-- Compras/eventos e Vice Pass só serão completos após integrar o provedor de pagamento.
create or replace function public.admin_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, auth, pg_temp
as $$
declare
  resultado jsonb;
begin
  if not public.is_admin() then
    raise exception 'Acesso restrito ao administrador' using errcode = '42501';
  end if;

  select jsonb_build_object(
    'compradores', coalesce((
      select jsonb_agg(jsonb_build_object(
        'email', v.email,
        'name', v.name,
        'status', v.status,
        'created_at', v.created_at,
        'cakto_order', v.cakto_order,
        'conta_criada', exists (
          select 1 from auth.users u where lower(u.email) = lower(v.email)
        ),
        'ultimo_login', (
          select u.last_sign_in_at from auth.users u
          where lower(u.email) = lower(v.email) limit 1
        ),
        'phone', null
      ) order by v.created_at desc)
      from public.vip_access v
    ), '[]'::jsonb),
    'leads', '[]'::jsonb,
    'eventos', '[]'::jsonb
  ) into resultado;

  return resultado;
end;
$$;

create or replace function public.vp_admin_status()
returns table (
  email text,
  vence_em timestamptz,
  status text,
  primeiro_acesso timestamptz,
  ultimo_acesso timestamptz,
  criado_em timestamptz
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_admin() then
    raise exception 'Acesso restrito ao administrador' using errcode = '42501';
  end if;
  -- Retorna vazio até existir integração própria do Vice Pass.
  return;
end;
$$;

revoke all on function public.admin_overview() from public;
revoke all on function public.vp_admin_status() from public;
grant execute on function public.admin_overview() to authenticated;
grant execute on function public.vp_admin_status() to authenticated;


commit;

-- IMPORTANTE — itens que ainda precisam de implementação antes do site ficar funcional:
-- 1) O index.html lê window.MAPA_CONFIG; o arquivo config.js define essa configuração.
-- 2) Criar a Edge Function de primeiro acesso/cadastro e o webhook do Mercado Pago.
-- 3) Migrar/revalidar compras existentes; este banco novo não recebe dados do banco antigo.
-- 4) O painel possui RPCs básicas; leads, eventos e Vice Pass dependem da integração de pagamento.
-- 5) Os campos usados pela interface de códigos e Lendário estão previstos; validar os dados reais antes de inserir conteúdo.
-- 6) O administrador deve criar sua conta no Supabase Auth usando stivyff@gmail.com.
