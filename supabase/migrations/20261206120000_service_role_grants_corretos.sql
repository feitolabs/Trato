-- ===========================================================================
-- 20261206120000_service_role_grants_corretos.sql
-- RASCUNHO (BANCO-PERM-SERVICE). NÃO aplicada no Supabase de produção (OK do João só para código local).
-- Achado da Segurança/QA: a 20261102190000 criou estas tabelas sem GRANT ao service_role e sem revogar o
-- TRUNCATE padrão. Esta migration só mexe em privilégios do service_role (nada para anon/authenticated,
-- RLS intacta, nenhum dado alterado):
--  (a) concede o mínimo que o backend usa (conferido em backend/src):
--      cupons               select, insert, update, delete (rotas_cupons.py, pagamentos/cupons.py)
--      alertas_risco        select, insert, update         (rotas_risco.py, persistencia/denuncias.py)
--      campanhas_notificacao select, insert                (rotas_notificacoes.py)
--      SELECT sozinho não bastaria: o backend também grava nelas.
--  (b) revoga TRUNCATE de service_role em 8 tabelas.
-- Idempotente (grant/revoke repetidos não mudam nada). Depende da 20261102190000 e da 20261118140000.
--
-- Rollback: supabase/rollback/20261206120000_service_role_grants_corretos_rollback.sql
-- ===========================================================================

begin;

grant select, insert, update, delete on public.cupons to service_role;
grant select, insert, update on public.alertas_risco to service_role;
grant select, insert on public.campanhas_notificacao to service_role;

revoke truncate on public.alertas_risco, public.campanhas_notificacao, public.contestacoes,
  public.cupom_usos, public.cupons, public.fechamentos_mensais, public.lgpd_pedidos_exclusao,
  public.papeis_alcada from service_role;

commit;
