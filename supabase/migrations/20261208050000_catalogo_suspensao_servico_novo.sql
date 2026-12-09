-- ===========================================================================
-- 20261208050000_catalogo_suspensao_servico_novo.sql
-- RASCUNHO. NÃO aplicada em banco real (precisa do OK do João). Depois de 20261208030000.
-- Decisões do João (08/12):
--   (1) serviço novo bloqueado por falta de nível libera sozinho quando o nível é atingido;
--   (2) com suspensão em algum serviço da categoria, o serviço novo entra bloqueado.
-- Todo vínculo automático nasce bloqueado. `bloqueio = 'nivel'` o backend libera (a exigência
-- por categoria mora na configuração dele); `bloqueio` nulo é suspensão comum, nunca liberada
-- sozinha. Na dúvida (inclusive sem o backend novo), continua bloqueado.
-- Rollback: supabase/rollback/20261208050000_catalogo_suspensao_servico_novo_rollback.sql
-- ===========================================================================
begin;

do $$
begin
  if to_regclass('public.profissional_grupos') is null then
    raise exception 'Aplique antes a migration 20261208030000_catalogo_3_niveis.sql';
  end if;
end $$;

alter table public.profissional_categorias
  add column if not exists bloqueio text null;

alter table public.profissional_categorias
  drop constraint if exists profissional_categorias_bloqueio_check;
alter table public.profissional_categorias
  add constraint profissional_categorias_bloqueio_check
  check (bloqueio is null or (bloqueio = 'nivel' and suspensa_em is not null));

-- Quem mexe na suspensão sem falar do bloqueio assume a suspensão: deixa de ser "só nível".
create or replace function public.profissional_categorias_bloqueio() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.suspensa_em is distinct from old.suspensa_em
     and new.bloqueio is not distinct from old.bloqueio then
    new.bloqueio := null;
  end if;
  return new;
end $$;
revoke all on function public.profissional_categorias_bloqueio() from public, anon, authenticated;
grant execute on function public.profissional_categorias_bloqueio() to service_role;
create or replace trigger profissional_categorias_bloqueio
  before update on public.profissional_categorias
  for each row execute function public.profissional_categorias_bloqueio();

create or replace function public.vincular_servico_ao_grupo() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.ativa and new.grupo_id is not null then
    insert into public.profissional_categorias (profissional_id, categoria_id, suspensa_em, bloqueio)
    select g.profissional_id, new.id, now(),
           case when exists (
             select 1 from public.profissional_categorias o
               join public.categorias c on c.id = o.categoria_id
              where o.profissional_id = g.profissional_id and c.grupo_id = new.grupo_id
                and c.id <> new.id and o.suspensa_em is not null and o.bloqueio is null)
           then null else 'nivel' end
      from public.profissional_grupos g where g.grupo_id = new.grupo_id
    on conflict (profissional_id, categoria_id) do nothing;
  end if;
  return new;
end $$;
revoke all on function public.vincular_servico_ao_grupo() from public, anon, authenticated;
grant execute on function public.vincular_servico_ao_grupo() to service_role;

commit;
