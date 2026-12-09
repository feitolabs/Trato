-- ===========================================================================
-- 20261209010000_vinculo_suspenso_removido.sql
-- RASCUNHO. NÃO aplicada em banco real (precisa do OK do João).
-- Vínculo suspenso não se apaga (a suspensão tem de sobreviver), mas o que o profissional
-- tirou do perfil deixa de ser listado e de contar para o nível exigido: `removida_em`.
-- Aditiva; sem ela o backend segue como antes.
-- Rollback: supabase/rollback/20261209010000_vinculo_suspenso_removido_rollback.sql
-- ===========================================================================
begin;

alter table public.profissional_categorias
  add column if not exists removida_em timestamptz null;

comment on column public.profissional_categorias.removida_em is
  'O profissional tirou este serviço do perfil, mas ele estava suspenso: o vínculo fica só para a suspensão não se perder.';

commit;
