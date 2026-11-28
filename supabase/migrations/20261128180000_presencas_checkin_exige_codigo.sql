-- ===========================================================================
-- 20261128180000_presencas_checkin_exige_codigo.sql
-- RASCUNHO (DB-55-CHECKIN). NÃO aplicada no Supabase de produção (OK do João só para código local).
-- Termos v1.2, 5.5: o banco passa a recusar NOVO check_in com codigo_validado = false (inclui a
-- coluna omitida, cujo padrão é false). 'cliente_ausente' (grava false, 7.6) e 'check_out'
-- (inclusive sem o Código Final, 5.7) seguem como antes. Linhas antigas não são alteradas.
-- Só troca public.presencas_validar() (F3.4). O banco confia no valor enviado pelo backend:
-- ele não confere o código. LIMITE: o backend anterior a 28/11 gravava o check-in sem código como
-- true (padrão da função), então esta trava NÃO o barra; quem barra é o backend que exige o código.
-- Depende só da 20261029030100_f34_execucao.
--
-- Rollback: supabase/rollback/20261128180000_presencas_checkin_exige_codigo_rollback.sql
-- ===========================================================================

begin;

create or replace function public.presencas_validar()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  ctr public.contratos%rowtype;
  midia_pedido uuid;
begin
  select c.* into ctr from public.contratos c
    join public.agendamentos a on a.contrato_id = c.id where a.id = new.agendamento_id;
  if new.registrada_por is distinct from ctr.profissional_id then
    raise exception 'Só o profissional do contrato registra presença' using errcode = 'check_violation';
  end if;
  -- Termos 5.5: não existe mais check-in sem o Código de Início. Só vale para linha NOVA.
  if new.tipo = 'check_in' and new.codigo_validado is not true then
    raise exception 'checkin_sem_codigo: o check-in exige o Código de Início validado'
      using errcode = 'check_violation';
  end if;
  if new.tipo = 'check_out' and not exists (
       select 1 from public.presencas where agendamento_id = new.agendamento_id and tipo = 'check_in') then
    raise exception 'Check-out exige check-in antes' using errcode = 'check_violation';
  end if;
  if new.foto_midia_id is not null then
    select pedido_id into midia_pedido from public.midias where id = new.foto_midia_id;
    if midia_pedido is distinct from ctr.pedido_id then
      raise exception 'A foto é de outro pedido' using errcode = 'check_violation';
    end if;
  end if;
  new.registrada_em := now();  -- hora do servidor, nunca a do aparelho
  return new;
end;
$$;
revoke execute on function public.presencas_validar() from public, anon, authenticated;

commit;
