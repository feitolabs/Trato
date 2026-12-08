-- Rollback da 20261208020000_fundadores_e_destaque.sql.
-- ATENÇÃO: apaga os registros de destaques_indicacao_profissional e as colunas
-- fundador, fundador_em e destaque_busca_ate de public.perfis_profissional.
begin;

drop table if exists public.destaques_indicacao_profissional;

drop index if exists public.idx_perfis_profissional_destaque_ate;
drop index if exists public.idx_perfis_profissional_fundador;

alter table public.perfis_profissional
  drop column if exists destaque_busca_ate,
  drop column if exists fundador_em,
  drop column if exists fundador;

commit;