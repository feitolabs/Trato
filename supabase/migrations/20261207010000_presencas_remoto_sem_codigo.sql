-- ===========================================================================
-- 20261207010000_presencas_remoto_sem_codigo.sql
-- RASCUNHO (BANCO-PRESENCA-REMOTA). NÃO aplicada em banco real.
-- Achado MÉDIO da Segurança: no remoto, Iniciar/Entregar gravavam codigo_validado = true sem código
-- conferido (registro falso), porque o gatilho exigia true em todo check_in.
-- Muda só public.presencas_validar(): check_in com codigo_validado = false passa SOMENTE quando
-- pedidos.modalidade = 'remoto' (presencas.agendamento_id -> agendamentos.contrato_id ->
-- contratos.pedido_id -> pedidos). Presencial continua recusando. Não altera linhas, RLS nem grants.
-- Depende de 20261128180000 e 20261113120000. Idempotente (create or replace).
--
-- Rollback: supabase/rollback/20261207010000_presencas_remoto_sem_codigo_rollback.sql
--   (volta a exigir código também no remoto: desfazer o backend que grava false ANTES do rollback.)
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
  -- Termos 5.5: check-in presencial exige o Código de Início. No pedido REMOTO não há código a conferir:
  -- aceita false (em vez de gravar um true falso). Só vale para linha NOVA. Na dúvida (null), exige.
  if new.tipo = 'check_in' and new.codigo_validado is not true
     and not exists (select 1 from public.pedidos p
                      where p.id = ctr.pedido_id and p.modalidade = 'remoto') then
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

commit;
