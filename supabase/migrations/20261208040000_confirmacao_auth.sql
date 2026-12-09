-- ===========================================================================
-- 20261208040000_confirmacao_auth.sql
-- RASCUNHO. NÃO aplicada em banco real (precisa do OK do João).
-- O backend (service_role) não lê auth.users. Esta função devolve só se o e-mail e o telefone da conta
-- foram confirmados (dois booleanos). Conta inexistente: nenhuma linha. Mesmo padrão de
-- privado.contas_auth (20261107130000): security definer, search_path vazio, EXECUTE só do service_role.
-- Rollback: supabase/rollback/20261208040000_confirmacao_auth_rollback.sql
-- ===========================================================================
begin;

create or replace function privado.confirmacao_auth(p_usuario uuid)
returns table (email_confirmado boolean, telefone_confirmado boolean)
language sql stable security definer set search_path = ''
as $$
  select u.email_confirmed_at is not null, u.phone_confirmed_at is not null
    from auth.users u
   where u.id = p_usuario;
$$;

revoke all on function privado.confirmacao_auth(uuid) from public, anon, authenticated;
grant execute on function privado.confirmacao_auth(uuid) to service_role;

commit;
