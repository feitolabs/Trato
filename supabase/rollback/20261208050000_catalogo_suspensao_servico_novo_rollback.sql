-- Rollback de 20261208050000. Rodar ANTES do rollback de 20261208030000.
-- Vínculos já bloqueados continuam suspensos (nada é liberado por desfazer).
begin;

create or replace function public.vincular_servico_ao_grupo() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.ativa and new.grupo_id is not null then
    insert into public.profissional_categorias (profissional_id, categoria_id)
    select g.profissional_id, new.id from public.profissional_grupos g where g.grupo_id = new.grupo_id
    on conflict (profissional_id, categoria_id) do nothing;
  end if;
  return new;
end $$;
revoke all on function public.vincular_servico_ao_grupo() from public, anon, authenticated;
grant execute on function public.vincular_servico_ao_grupo() to service_role;

drop trigger if exists profissional_categorias_bloqueio on public.profissional_categorias;
drop function if exists public.profissional_categorias_bloqueio();
alter table public.profissional_categorias
  drop constraint if exists profissional_categorias_bloqueio_check;
alter table public.profissional_categorias drop column if exists bloqueio;

commit;
