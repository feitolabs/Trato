-- Rollback de 20261208030000_catalogo_3_niveis.sql. NÃO aplicado em banco real.
-- Devolve nomes, ordem, ativa e remoto das categorias, os pedidos e recorrências movidos e remove vínculos,
-- serviços novos e tabelas. PERDE: itens escolhidos nos pedidos e a escolha de grupo dos profissionais.
-- Serviço novo já usado por pedido (ou outra referência) criado depois NÃO é apagado: fica inativo.
begin;

drop trigger if exists categorias_vincular_grupo on public.categorias;
drop function if exists public.vincular_servico_ao_grupo();

do $volta$
declare
  c record;
  f record;
  v_usada boolean;
  v_tem boolean;
begin
  if to_regclass('privado.catalogo3n_estado') is null then
    raise notice 'Nada a desfazer';
    return;
  end if;

  alter table public.pedidos disable trigger pedidos_proteger;
  update public.pedidos p set categoria_id = (e.dados ->> 'de')::uuid
    from privado.catalogo3n_estado e
   where e.tipo = 'pedido' and e.id1 = p.id and p.categoria_id = (e.dados ->> 'para')::uuid;
  alter table public.pedidos enable trigger pedidos_proteger;
  update public.recorrencias r set categoria_id = (e.dados ->> 'de')::uuid
    from privado.catalogo3n_estado e
   where e.tipo = 'recorrencia' and e.id1 = r.id and r.categoria_id = (e.dados ->> 'para')::uuid;

  delete from public.profissional_categorias pc using privado.catalogo3n_estado e
   where e.tipo = 'vinculo' and pc.profissional_id = e.id1 and pc.categoria_id = e.id2;

  update public.categorias x set nome = e.dados ->> 'nome', ordem = (e.dados ->> 'ordem')::int,
         ativa = (e.dados ->> 'ativa')::boolean, aceita_remoto = (e.dados ->> 'aceita_remoto')::boolean
    from privado.catalogo3n_estado e where e.tipo = 'categoria' and e.id1 = x.id;

  if to_regclass('public.pedido_itens') is not null then delete from public.pedido_itens; end if;
  if to_regclass('public.categoria_itens') is not null then delete from public.categoria_itens; end if;
  if to_regclass('public.categoria_mapeamento') is not null then delete from public.categoria_mapeamento; end if;

  for c in select id1 as id from privado.catalogo3n_estado where tipo = 'categoria_nova' loop
    v_usada := false;
    -- toda chave estrangeira que aponta para categorias, menos perguntas e vínculos de profissional
    for f in
      select k.conrelid::regclass as tabela, a.attname as coluna
        from pg_constraint k join pg_attribute a on a.attrelid = k.conrelid and a.attnum = k.conkey[1]
       where k.contype = 'f' and k.confrelid = 'public.categorias'::regclass
         and k.conrelid not in ('public.categoria_perguntas'::regclass, 'public.profissional_categorias'::regclass,
             coalesce(to_regclass('public.categoria_itens'), 0), coalesce(to_regclass('public.categoria_mapeamento'), 0))
    loop
      execute format('select exists (select 1 from %s where %I = $1)', f.tabela, f.coluna) into v_tem using c.id;
      v_usada := v_usada or v_tem;
    end loop;
    if v_usada then
      update public.categorias set ativa = false where id = c.id;
    else
      delete from public.profissional_categorias where categoria_id = c.id;
      delete from public.categoria_perguntas where categoria_id = c.id;
      delete from public.categorias where id = c.id;
    end if;
  end loop;
end $volta$;

drop table if exists public.pedido_itens;
drop function if exists public.pedido_itens_validar();
drop table if exists public.categoria_itens;
drop table if exists public.categoria_mapeamento;
drop table if exists public.profissional_grupos;
drop index if exists public.categorias_grupo_idx;
alter table public.categorias drop column if exists grupo_id, drop column if exists aceita_presencial,
  drop column if exists exige_registro;
drop table if exists public.categoria_grupos;
drop table if exists privado.catalogo3n_estado;

commit;
