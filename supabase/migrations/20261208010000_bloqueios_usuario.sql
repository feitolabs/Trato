-- ===========================================================================
-- 20261208010000_bloqueios_usuario.sql
-- RASCUNHO (BANCO-BLOQUEIOS). NÃO aplicada em banco real.
-- Bloqueio entre cliente e profissional (requisito Google Play para chat).
-- Contrato: OpenBot/Shared/contrato-bloqueio.md; usada por backend/src/trato/persistencia/bloqueios_usuario.py.
-- Só o backend acessa: RLS ligada sem policy; service_role com SELECT, INSERT e DELETE (sem UPDATE e
-- sem TRUNCATE). anon e authenticated não têm nada: o bloqueado nunca descobre quem o bloqueou.
-- LGPD: a exclusão de conta do Trato ANONIMIZA (não apaga a linha de usuarios), então o ON DELETE
-- CASCADE só cobre remoção física; o gatilho abaixo apaga os bloqueios (dos dois lados, com o motivo)
-- quando usuarios.status passa a 'anonimizado'. Só acrescenta; nenhum dado existente é alterado.
--
-- Rollback: supabase/rollback/20261208010000_bloqueios_usuario_rollback.sql (apaga os bloqueios gravados)
-- ===========================================================================

begin;

create table if not exists public.bloqueios_usuario (
  bloqueador_id uuid not null references public.usuarios (id) on delete cascade,
  bloqueado_id  uuid not null references public.usuarios (id) on delete cascade,
  criado_em     timestamptz not null default now(),
  motivo        text check (motivo is null or char_length(motivo) <= 300),
  primary key (bloqueador_id, bloqueado_id),
  check (bloqueador_id <> bloqueado_id)
);
create index if not exists bloqueios_usuario_bloqueado_idx on public.bloqueios_usuario (bloqueado_id);

alter table public.bloqueios_usuario enable row level security;
revoke all on public.bloqueios_usuario from public, anon, authenticated, service_role;
grant select, insert, delete on public.bloqueios_usuario to service_role;

create or replace function public.bloqueios_apagar_ao_anonimizar()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.bloqueios_usuario where bloqueador_id = new.id or bloqueado_id = new.id;
  return null;
end;
$$;
revoke all on function public.bloqueios_apagar_ao_anonimizar() from public, anon, authenticated, service_role;

drop trigger if exists usuarios_apagar_bloqueios_trg on public.usuarios;
create trigger usuarios_apagar_bloqueios_trg after update of status on public.usuarios
  for each row when (new.status = 'anonimizado' and old.status is distinct from new.status)
  execute function public.bloqueios_apagar_ao_anonimizar();

commit;
