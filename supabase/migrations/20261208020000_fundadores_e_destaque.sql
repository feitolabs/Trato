-- ===========================================================================
-- 20261208020000_fundadores_e_destaque.sql
-- RASCUNHO (DB-FUNDADORES-DESTAQUE). NÃO aplicada em banco real.
-- Selo Fundador (limite de 50 controlado no backend) e Destaque na Busca por
-- Indicação de Profissional (+7 dias de destaque ao indicador quando o
-- profissional indicado é verificado).
-- Contrato: OpenBot/Shared/contrato-fundadores-crescimento.md (seção 1).
--
-- Mudanças (somente aditivas e idempotentes; sem UPDATE de dados existentes):
--   1. Em public.perfis_profissional: colunas fundador (default false),
--      fundador_em (null) e destaque_busca_ate (null), sem grant para
--      anon/authenticated (acesso via backend/service_role).
--   2. Índices parciais em public.perfis_profissional:
--      idx_perfis_profissional_fundador (where fundador = true) e
--      idx_perfis_profissional_destaque_ate (where destaque_busca_ate is not null).
--   3. Tabela public.destaques_indicacao_profissional: idempotência por
--      indicado_usuario_id (unique), sem auto-indicação, dias em 1..30 (default 7),
--      FK com on delete cascade para public.usuarios(id).
--   4. RLS habilitada sem policy aberta; grants somente para service_role
--      (select, insert, delete; sem update e sem truncate); sem acesso para
--      public, anon e authenticated.
--
-- Rollback: supabase/rollback/20261208020000_fundadores_e_destaque_rollback.sql
-- ===========================================================================

begin;

alter table public.perfis_profissional
  add column if not exists fundador boolean not null default false,
  add column if not exists fundador_em timestamptz null,
  add column if not exists destaque_busca_ate timestamptz null;

comment on column public.perfis_profissional.fundador is
  'Indica se o profissional possui o Selo Fundador (limite de 50 gerido pelo backend). Sem grant público; acesso via service_role.';
comment on column public.perfis_profissional.fundador_em is
  'Data/hora em que o Selo Fundador foi concedido (NULL quando não é fundador). Sem grant público; acesso via service_role.';
comment on column public.perfis_profissional.destaque_busca_ate is
  'Data/hora limite do destaque na busca concedido por indicação (NULL se nunca teve). Sem grant público; acesso via service_role.';

create index if not exists idx_perfis_profissional_fundador
  on public.perfis_profissional (fundador)
  where fundador = true;

create index if not exists idx_perfis_profissional_destaque_ate
  on public.perfis_profissional (destaque_busca_ate)
  where destaque_busca_ate is not null;

create table if not exists public.destaques_indicacao_profissional (
  id                   uuid primary key default gen_random_uuid(),
  indicador_usuario_id uuid not null references public.usuarios (id) on delete cascade,
  indicado_usuario_id  uuid not null unique references public.usuarios (id) on delete cascade,
  dias                 integer not null default 7 check (dias > 0 and dias <= 30),
  concedido_em         timestamptz not null default now(),
  destaque_ate         timestamptz not null,
  constraint destaques_indicacao_profissional_sem_autoindicacao_check
    check (indicador_usuario_id <> indicado_usuario_id)
);

comment on table public.destaques_indicacao_profissional is
  'Registro idempotente de prêmios de destaque na busca por indicação de profissional (1 prêmio por indicado). Acesso exclusivo do backend (service_role).';

create index if not exists idx_destaques_indicacao_profissional_indicador
  on public.destaques_indicacao_profissional (indicador_usuario_id);

alter table public.destaques_indicacao_profissional enable row level security;
revoke all on table public.destaques_indicacao_profissional from public, anon, authenticated, service_role;
grant select, insert, delete on table public.destaques_indicacao_profissional to service_role;

commit;