-- Rollback de 20261209000000. Versão em vigor não se apaga (histórico dos contratos): a linha
-- '1.1.1' fica e a regra de formato continua aceitando-a. Desfazer o texto = publicar versão
-- nova ou voltar o backend. Antes da data de vigência a linha pode ser removida:
begin;

delete from public.termos_versoes
 where versao = '1.1.1' and vigente_desde > (now() at time zone interval '-3 hours')::date;

do $$
begin
  if not exists (select 1 from public.termos_versoes where versao !~ '^[0-9]+\.[0-9]+$') then
    alter table public.termos_versoes drop constraint if exists termos_versoes_versao_check;
    alter table public.termos_versoes add constraint termos_versoes_versao_check
      check (versao ~ '^[0-9]+\.[0-9]+$');
  end if;
end $$;

commit;
