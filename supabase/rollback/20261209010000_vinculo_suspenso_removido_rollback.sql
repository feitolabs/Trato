-- Rollback de 20261209010000. Os vínculos continuam suspensos; voltam a aparecer no perfil.
begin;
alter table public.profissional_categorias drop column if exists removida_em;
commit;
