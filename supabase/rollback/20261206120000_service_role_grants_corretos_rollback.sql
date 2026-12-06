-- Rollback da 20261206120000_service_role_grants_corretos.sql: volta ao estado anterior
-- (sem os grants novos e com o TRUNCATE de volta, que era o padrão da plataforma).
begin;

revoke select, insert, update, delete on public.cupons from service_role;
revoke select, insert, update on public.alertas_risco from service_role;
revoke select, insert on public.campanhas_notificacao from service_role;

grant truncate on public.alertas_risco, public.campanhas_notificacao, public.contestacoes,
  public.cupom_usos, public.cupons, public.fechamentos_mensais, public.lgpd_pedidos_exclusao,
  public.papeis_alcada to service_role;

commit;
