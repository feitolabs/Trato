-- Rollback de 20261125225300_aceites_termos_imutaveis.sql
-- RASCUNHO. NÃO aplicado no Supabase de produção.
-- Remove só os 2 gatilhos. Nenhum dado é apagado. Os privilégios ficam em select e insert
-- (os que a 20261101180000 concedeu); não devolve update nem delete a ninguém.
-- Devolve ao service_role references, trigger e truncate (o revoke all da migration os tirou; eram o
-- padrão de tabela nova do projeto). anon e authenticated já os perderam na 20261101180000.

begin;

drop trigger if exists lgpd_consentimentos_imutavel on public.lgpd_consentimentos;
drop trigger if exists lgpd_consentimentos_sem_truncate on public.lgpd_consentimentos;

grant references, trigger, truncate on table public.lgpd_consentimentos to service_role;

commit;
