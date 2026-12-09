-- ===========================================================================
-- 20261209000000_termos_versao_111.sql
-- RASCUNHO. NÃO aplicada em banco real. Termos 1.1.1 (só troca o e-mail de suporte).
-- A tabela só aceitava "x.y"; passa a aceitar "x.y.z". Aplicar junto da publicação do backend
-- que traz o texto 1.1.1: é esta tabela que carimba a versão no contrato.
-- Rollback: supabase/rollback/20261209000000_termos_versao_111_rollback.sql
-- ===========================================================================
begin;

alter table public.termos_versoes drop constraint if exists termos_versoes_versao_check;
alter table public.termos_versoes add constraint termos_versoes_versao_check
  check (versao ~ '^[0-9]+\.[0-9]+(\.[0-9]+)?$');

insert into public.termos_versoes (versao, vigente_desde)
values ('1.1.1', date '2026-12-09')
on conflict (versao) do nothing;

commit;
