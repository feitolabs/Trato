-- Rollback da 20261208010000_bloqueios_usuario.sql. ATENÇÃO: apaga os bloqueios gravados.
-- O backend volta sozinho ao modo sem a tabela (rotas /v1/bloqueios respondem 503).
begin;

drop trigger if exists usuarios_apagar_bloqueios_trg on public.usuarios;
drop function if exists public.bloqueios_apagar_ao_anonimizar();
drop table if exists public.bloqueios_usuario;

commit;
