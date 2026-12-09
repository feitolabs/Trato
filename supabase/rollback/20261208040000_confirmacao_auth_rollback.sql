-- Rollback de 20261208040000_confirmacao_auth.sql. Não há dados a perder.
-- Reverter antes o backend que chama a função.
begin;
drop function if exists privado.confirmacao_auth(uuid);
commit;
