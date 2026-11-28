-- Rollback de 20261128180000_presencas_checkin_exige_codigo.sql
-- Volta public.presencas_validar() ao texto da F3.4. Não mexe em dados. Pode rodar de novo.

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
